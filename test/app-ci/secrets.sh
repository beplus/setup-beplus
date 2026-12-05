#!/usr/bin/env bash
# app-ci.yml's `secrets` job (bepluscloud security CI-10), its own steps run against a throwaway repository
# with an origin: a `dev` root and a stack of two pull requests on it. Needs bash ≥ 4, git, jq, yq and
# curl. On Linux it installs gitleaks with the job's own pinned, checksummed step; elsewhere it uses the
# gitleaks on PATH (the job's install is Linux-only, as the runners are).
#
#   test/app-ci/secrets.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
workflow="$here/../../.github/workflows/app-ci.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

yq '.jobs.secrets.steps[] | select(.name == "Install gitleaks") | .run' "$workflow" > "$work/install.sh"
yq '.jobs.secrets.steps[] | select(.name == "Scan the new commits") | .run' "$workflow" > "$work/scan.sh"
install_env() { yq ".jobs.secrets.steps[] | select(.name == \"Install gitleaks\") | .env.$1" "$workflow"; }

failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; failed=1; }

echo "app-ci secrets"

# The job is gated like `checks` and reads no secret.
[ "$(yq '.jobs.secrets.if' "$workflow")" = "inputs.secret-scan && needs.plan.outputs.run == 'true'" ] \
  && ok "the job runs where checks run, with secret-scan" || bad "the job's condition is not the PR gate's"
[ "$(yq '.on.workflow_call.inputs.secret-scan.default' "$workflow")" = "true" ] && ok "secret-scan is on by default" || bad "secret-scan is not on by default"
if yq '.jobs.secrets' "$workflow" | grep -Eq '\$\{\{ *secrets\.'; then bad "the job reads a secret"; else ok "the job reads no secret"; fi
[ "$(yq '.jobs.plan.outputs.root' "$workflow")" = '${{ steps.gate.outputs.root }}' ] && ok "plan hands on the stack's root" || bad "plan does not output the gate's root"

export RUNNER_TEMP="$work/runner" GITHUB_PATH="$work/github_path" GITHUB_STEP_SUMMARY="$work/summary"
mkdir -p "$RUNNER_TEMP"; : > "$GITHUB_PATH"
if [ "$(uname -s)" = Linux ]; then
  if GITLEAKS_VERSION="$(install_env GITLEAKS_VERSION)" GITLEAKS_SHA256_X64="$(install_env GITLEAKS_SHA256_X64)" \
     GITLEAKS_SHA256_ARM64="$(install_env GITLEAKS_SHA256_ARM64)" bash "$work/install.sh" > "$work/install.log" 2>&1; then
    PATH="$(cat "$GITHUB_PATH"):$PATH"; ok "the pinned gitleaks installs"
  else
    bad "the pinned gitleaks did not install:"; sed 's/^/      /' "$work/install.log"
  fi
  if GITLEAKS_VERSION="$(install_env GITLEAKS_VERSION)" GITLEAKS_SHA256_X64="$(printf '0%.0s' {1..64})" \
     GITLEAKS_SHA256_ARM64="$(printf '0%.0s' {1..64})" RUNNER_TEMP="$work/runner-bad" bash -c 'mkdir -p "$RUNNER_TEMP"; bash "$0"' "$work/install.sh" > "$work/install-bad.log" 2>&1; then
    bad "a wrong checksum installed gitleaks"
  else
    ok "a wrong checksum installs nothing"
  fi
fi
command -v gitleaks > /dev/null || { bad "no gitleaks to run"; exit 1; }

# origin with `dev`; a stack: pr1 (on dev) and pr2 (on pr1).
git init -q --bare "$work/origin.git"
git clone -q "$work/origin.git" "$work/repo" 2> /dev/null
cd "$work/repo" || exit 1
git config user.email t@example.invalid; git config user.name t; git config commit.gpgsign false
git checkout -q -b dev
echo "hello" > README.md; git add README.md; git commit -qm root; git push -q origin dev
token="ghp_$(printf 'A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8')"
scan() { # <root> <expect status> <what>
  local out status
  out="$(ROOT="$1" BEFORE="" bash "$work/scan.sh" 2>&1)"; status=$?
  if [ "$status" -ne "$2" ]; then bad "$3 (exit $status, wanted $2)"; echo "$out" | sed 's/^/      /'; return; fi
  if echo "$out" | grep -q "${token:4}"; then bad "$3, but the value reached the log"; return; fi
  ok "$3"
}

git checkout -q -b pr1
echo "clean" > a.txt; git add a.txt; git commit -qm "pr1: clean"
git checkout -q -b pr2
echo "more" > b.txt; git add b.txt; git commit -qm "pr2: clean"
scan dev 0 "a clean stack passes"

git checkout -q pr1
printf 'const token = "%s";\n' "$token" > leak.ts; git add leak.ts; git commit -qm "pr1: a key"
git checkout -q pr2; git rebase -q pr1
scan dev 1 "a key in the PR below the top fails the top PR's scan, redacted"
grep -q "finding(s)" "$GITHUB_STEP_SUMMARY" && ok "the summary counts the findings" || bad "the summary does not count the findings"

git checkout -q -b pr3 dev
printf 'const token = "%s"; // gitleaks:allow (a test fixture)\n' "$token" > fixture.ts; git add fixture.ts; git commit -qm "pr3: a fixture"
scan dev 0 "a line marked gitleaks:allow passes"

git checkout -q dev
scan "" 0 "no root: the head commit alone is scanned"

exit "$failed"
