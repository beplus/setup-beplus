#!/usr/bin/env bash
# shellcheck disable=SC2015 # `ok` always succeeds, so `test && ok … || no …` is an if-then-else here.
# version/version.mjs on throwaway Rush repositories, with the real Rush every beplus repository pins: what each shape
# and each set of change files releases, that `apply` makes exactly that, and what it refuses. A `rushVersion` bump
# passes this before any repository takes it. Needs node, jq and the npm registry (install-run-rush fetches Rush).
#
#   test/version/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../../version/version.mjs"
RUSH_VERSION="${RUSH_VERSION:-5.182.1}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
ok() { echo "✓ $1"; }
no() { echo "✗ $1"; failures=$((failures + 1)); }
check() { if jq -e "$2" <<< "$3" > /dev/null 2>&1; then ok "$1"; else no "$1: $2 is not true of $3"; fi; }

# One Rush for every fixture: what install-run-rush.js would fetch in each.
if ! npm install --silent --no-audit --no-fund --prefix "$work/rush" "@microsoft/rush@$RUSH_VERSION" > /dev/null 2>&1; then
  echo "Cannot install @microsoft/rush@$RUSH_VERSION"; exit 1
fi

# repo <version> <policy extras> [<file>=<package>:<type>[:custom] …]: a and b published in lockstep, app private.
repo() {
  rm -rf "$work/repo"; mkdir -p "$work/repo" && cd "$work/repo" || exit 1
  mkdir -p common/config/rush common/scripts common/changes packages/a packages/b packages/app
  cat > rush.json << JSON
{
  // JSONC, as Rush writes it
  "rushVersion": "$RUSH_VERSION",
  "pnpmVersion": "10.34.10",
  "nodeSupportedVersionRange": ">=20",
  "projectFolderMinDepth": 2,
  "projectFolderMaxDepth": 2,
  "projects": [
    { "packageName": "@o/a", "projectFolder": "packages/a", "versionPolicyName": "o-packages", "shouldPublish": true },
    { "packageName": "@o/b", "projectFolder": "packages/b", "versionPolicyName": "o-packages" },
    { "packageName": "@o/app", "projectFolder": "packages/app" },
  ]
}
JSON
  cat > common/config/rush/version-policies.json << JSON
/** One lockstep version; "policyName" and "version" are named in this comment on purpose. */
[
  {
    "definitionName": "lockStepVersion",
    "policyName": "o-packages",
    "version": "$1"$2
  }
]
JSON
  echo "require('$work/rush/node_modules/@microsoft/rush/lib/start.js');" > common/scripts/install-run-rush.js
  [[ -f "$work/rush/node_modules/@microsoft/rush/lib/start.js" ]] || echo "require('$work/rush/node_modules/@microsoft/rush/bin/rush');" > common/scripts/install-run-rush.js
  echo "{ \"name\": \"@o/a\", \"version\": \"$1\" }" > packages/a/package.json
  echo "{ \"name\": \"@o/b\", \"version\": \"$1\", \"dependencies\": { \"@o/a\": \"workspace:*\" } }" > packages/b/package.json
  echo '{ "name": "@o/app", "version": "0.0.0", "private": true }' > packages/app/package.json
  shift 2
  local spec name rest pkg type custom
  for spec in "$@"; do
    name="${spec%%=*}"; rest="${spec#*=}"; pkg="${rest%%:*}"; rest="${rest#*:}"; type="${rest%%:*}"; custom=""
    [[ "$rest" == *:custom ]] && custom=', "customFields": { "contract": "api", "upgrade": "Call b instead of a." }'
    mkdir -p "common/changes/@o/$pkg"
    echo "{ \"changes\": [{ \"packageName\": \"@o/$pkg\", \"comment\": \"$name\", \"type\": \"$type\"$custom }], \"packageName\": \"@o/$pkg\" }" > "common/changes/@o/$pkg/$name.json"
  done
  git init -q -b dev && git config user.email t@example.com && git config user.name t && git add -A && git commit -qm init
}
version() { jq -r .version "packages/$1/package.json"; }
policy() { grep -o '^    "version": "[^"]*"' common/config/rush/version-policies.json | cut -d'"' -f4; }

# released <case> <version before> <version after> <type> [change files…]
released() {
  local name="$1" from="$2" to="$3" type="$4"; shift 4
  repo "$from" "" "$@"
  local planned; planned="$(node "$script" --mode plan)" || { no "$name: plan failed"; return; }
  check "$name: planned $from → $to ($type)" ".shape == \"target\" and .type == \"$type\" and .from == \"$from\" and .to == \"$to\"" "$planned"
  git diff --quiet && ok "$name: a plan changes nothing" || no "$name: the plan changed files"
  if ! node "$script" --mode apply > "$work/said" 2> "$work/err"; then no "$name: apply failed: $(tail -n 3 "$work/err")"; return; fi
  [[ "$(version a) $(version b) $(policy)" == "$to $to $to" ]] && ok "$name: both packages and the policy are at $to" || no "$name: a $(version a), b $(version b), policy $(policy)"
  grep -q nextBump common/config/rush/version-policies.json && no "$name: nextBump is left in the file" || ok "$name: no nextBump is left"
  diff <(git show HEAD:common/config/rush/version-policies.json | sed "s/^    \"version\": \"$from\"/    \"version\": \"$to\"/") common/config/rush/version-policies.json > /dev/null && ok "$name: only the version moved in version-policies.json" || no "$name: version-policies.json changed otherwise"
  [[ -z "$(find common/changes -name '*.json')" ]] && ok "$name: every change file is gone" || no "$name: change files are left"
}

released "a patch" 0.4.2 0.4.3 patch one=a:patch
released "a minor among patches takes every package" 0.4.2 0.5.0 minor one=a:patch two=b:minor:custom three=a:none
check "Rush keeps a change's customFields in the changelog" '.entries[0].comments.minor[0].customFields.upgrade == "Call b instead of a."' "$(cat packages/b/CHANGELOG.json)"
released "a prerelease line graduates by a patch" 0.1.0-next.79 0.1.0 patch one=a:patch
released "a prerelease line graduates by a minor to the same version" 0.2.0-next.0 0.2.0 minor one=a:minor:custom
released "from 1.0 up, a major is a contract change" 2.52.0 3.0.0 major one=a:major:custom

repo 0.4.2 "" one=a:none
check "only none files: no release" '.type == "none" and .to == "0.4.2"' "$(node "$script" --mode plan)"
node "$script" --mode apply > /dev/null 2>&1 && git diff --quiet && [[ -f common/changes/@o/a/one.json ]] && ok "…and apply leaves them for the next one" || no "apply touched a repository with nothing to release"
repo 0.4.2 ""
check "no change file: no release" '.type == "none" and .files == []' "$(node "$script" --mode plan)"
repo 0.4.2 "" one=app:patch
check "a change file for a package that is not published releases nothing" '.type == "none"' "$(node "$script" --mode plan)"

repo 0.4.2 "" one=a:major
said="$(node "$script" --mode plan 2>&1)" && no "a major below 1.0 was taken" || { grep -q 'refused below 1.0.*one.json' <<< "$said" && ok "a major below 1.0 is refused, naming its file" || no "it said: $said"; }

repo 1.0.0-next.33 "" one=a:patch
said="$(node "$script" --mode plan 2>&1)" && no "1.0.0-next.33 graduated to 1.0.0" || { grep -q 'would graduate to 1.0.0' <<< "$said" && ok "a 1.0.0 prerelease never becomes the estate's first 1.0.0" || no "it said: $said"; }

repo 0.4.2 ""
check "a forced minor" '.type == "minor" and .to == "0.5.0"' "$(node "$script" --mode plan --force minor)"
node "$script" --mode apply --force minor > /dev/null 2> "$work/err" && [[ "$(version a) $(version b)" == "0.5.0 0.5.0" ]] && ok "…with no change file, is made" || no "the forced release: $(tail -n 3 "$work/err")"
repo 0.4.2 "" one=a:minor:custom
check "a forced patch never lowers what the change files ask" '.type == "minor"' "$(node "$script" --mode plan --force patch)"
node "$script" --mode plan --force prerelease > /dev/null 2>&1 && no "a forced prerelease was taken" || ok "a forced prerelease is refused"

# The shapes R1 migrates: legacy, with the reason, and never an error.
repo 0.4.2 ', "nextBump": "patch"' one=a:none
check "a committed nextBump is legacy" '.shape == "legacy" and (.reasons | join(" ") | contains("nextBump"))' "$(node "$script" --mode plan)"
node "$script" --mode apply > /dev/null 2>&1 && no "apply ran on a legacy shape" || ok "…and apply refuses it"
repo 0.1.0-next.7 ', "nextBump": "prerelease"' one=a:none
check "a prerelease line with nextBump is legacy" '.shape == "legacy"' "$(node "$script" --mode plan)"
repo 0.4.2 ""; echo '[{ "definitionName": "individualVersion", "policyName": "o-packages" }]' > common/config/rush/version-policies.json
check "individual versions are legacy" '.shape == "legacy" and (.reasons | join(" ") | contains("individualVersion"))' "$(node "$script" --mode plan)"
repo 0.4.2 ""; echo '[{ "definitionName": "lockStepVersion", "policyName": "o-packages", "version": "0.4.2" }, { "definitionName": "lockStepVersion", "policyName": "other", "version": "1.0.0" }]' > common/config/rush/version-policies.json
check "two policies are legacy" '.shape == "legacy"' "$(node "$script" --mode plan)"
repo 0.4.2 ""; sed -i.bak 's/"projectFolder": "packages\/b", "versionPolicyName": "o-packages"/"projectFolder": "packages\/b", "shouldPublish": true/' rush.json
check "a published project outside the policy is legacy, by name" '.shape == "legacy" and (.reasons | join(" ") | contains("@o/b"))' "$(node "$script" --mode plan)"
repo 0.4.2 ""; echo '{ "name": "@o/b", "version": "0.4.1" }' > packages/b/package.json
said="$(node "$script" --mode plan 2>&1)" && no "a package behind its policy was taken" || { grep -q 'ensure-version-policy' <<< "$said" && ok "a package behind its policy is refused, with the command that fixes it" || no "it said: $said"; }

# The reason `apply` exists: Rush alone refuses a minor on this shape. If this ever passes, version.mjs can be simpler.
repo 0.4.2 "" one=a:minor
node common/scripts/install-run-rush.js version --bump > "$work/err" 2>&1 && no "Rush alone bumps a lockstep minor now: version.mjs no longer needs nextBump" || { grep -q 'Invalid version' "$work/err" && ok "Rush alone still refuses a lockstep minor (why apply writes nextBump)" || no "Rush failed another way: $(tail -n 2 "$work/err")"; }

# A pull request's machine may have no Git identity (library-ci.yml's `configure-git: false`), and Rush refuses to version
# without an email. `apply` gives it one for that command only.
repo 0.4.2 "" one=a:patch
git config --unset user.email; git config --unset user.name
if GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null node "$script" --mode apply > "$work/err" 2>&1 && [[ "$(version a) $(version b) $(policy)" == "0.4.3 0.4.3 0.4.3" ]]; then
  ok "apply works on a machine with no Git identity"
else no "apply without a Git identity: $(tail -n 2 "$work/err")"; fi
[[ -z "$(git config --local user.email)" ]] && ok "…and leaves the repository without one" || no "apply set a Git identity"

# The action's step: its outputs.
command -v yq > /dev/null && {
  yq '.runs.steps[] | select(.id == "version") | .run' "$here/../../version/action.yml" > "$work/step.sh"
  repo 0.4.2 "" one=a:minor:custom
  out="$work/out"; : > "$out"
  GITHUB_OUTPUT="$out" MODE=plan FORCE="" SCRIPT="$script" bash "$work/step.sh" > /dev/null
  [[ "$(tr '\n' ' ' < "$out")" == "shape=target type=minor from=0.4.2 to=0.5.0 releases=true " ]] && ok "the action's outputs" || no "outputs: $(cat "$out")"
  repo 0.4.2 ', "nextBump": "patch"' one=a:none
  : > "$out"; GITHUB_OUTPUT="$out" MODE=plan FORCE="" SCRIPT="$script" bash "$work/step.sh" > /dev/null
  [[ "$(tr '\n' ' ' < "$out")" == "shape=legacy type= from= to= releases=false " ]] && ok "…for a legacy shape" || no "outputs: $(cat "$out")"
}

echo
if [[ $failures -eq 0 ]]; then echo "All version cases pass (Rush $RUSH_VERSION)."; else echo "$failures version case(s) failed."; exit 1; fi
