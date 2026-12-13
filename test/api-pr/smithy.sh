#!/usr/bin/env bash
# api-pr.yml's own steps, run outside GitHub: `plan` reading an API package (and refusing what is not
# one), and `checks` installing the pinned Smithy CLI, refusing a wrong checksum. Needs bash ≥ 4, jq, yq,
# curl, unzip and sha256sum, and the network (one 28 MB download from the Smithy release). The CLI is a
# Linux image: on Linux the PATH step runs it and checks its version; elsewhere only its files are checked.
#
#   test/api-pr/smithy.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
workflow="$here/../../.github/workflows/api-pr.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

step() { yq ".jobs.$1.steps[] | select(.name == \"$2\") | .run" "$workflow" > "$work/$3.sh"; }
step plan "Read the API package" plan
step checks "Install the Smithy CLI" install
step checks "Put the Smithy CLI on PATH" path

failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; failed=1; }

echo "api-pr plan"

# A repository with an API package, as bepluscloud/ai and Mountaineer have it.
repo="$work/repo"
mkdir -p "$repo/packages/data/api"
cat > "$repo/packages/data/api/package.json" <<'JSON'
{ "name": "@acme/api", "scripts": { "api:check": "smithy build && beplus-api-codegen build/api/model/model.json --out src/generated --file api.ts --check" } }
JSON
echo '{ "version": "1.0", "sources": ["model"] }' > "$repo/packages/data/api/smithy-build.json"
mkdir -p "$repo/packages/other"
echo '{ "name": "@acme/other", "scripts": {} }' > "$repo/packages/other/package.json"
echo '{ "version": "1.0" }' > "$repo/packages/other/smithy-build.json"
mkdir -p "$repo/packages/bare"
echo '{ "name": "@acme/bare", "scripts": { "api:check": "true" } }' > "$repo/packages/bare/package.json"

# plan <package> <project> <smithy-version> [<sha256>]: its exit, and its outputs in $work/out
plan() {
  : > "$work/out"
  (cd "$repo" && INPUT_PACKAGE="$1" INPUT_PROJECT="$2" SMITHY_VERSION="$3" SMITHY_SHA256="${4:-}" \
    GITHUB_OUTPUT="$work/out" bash -e "$work/plan.sh") > "$work/log" 2>&1
}
output() { sed -n "s/^$1=//p" "$work/out"; }

if plan packages/data/api "" 1.56.0 && [ "$(output package)" = packages/data/api ] && [ "$(output project)" = @acme/api ]; then
  ok "the default package: packages/data/api, its project from package.json"
else bad "the default package was not read: $(cat "$work/log")"; fi

if plan packages/data/api/ @acme/api-other 1.56.0 && [ "$(output package)" = packages/data/api ] && [ "$(output project)" = @acme/api-other ]; then
  ok "a trailing slash is dropped, and \`project\` wins"
else bad "\`project\` or the trailing slash: $(cat "$work/log")"; fi

refuses() { # refuses <what> <expected message> <plan args…>
  local what="$1" message="$2"; shift 2
  if plan "$@"; then bad "$what was accepted"
  elif grep -qF "$message" "$work/log"; then ok "$what is refused"
  else bad "$what was refused without saying why: $(cat "$work/log")"; fi
}
refuses "a package outside the repository" "is not a relative directory" ../api "" 1.56.0
refuses "an absolute package" "is not a relative directory" /etc "" 1.56.0
refuses "a package that does not exist" "has no package.json" packages/missing "" 1.56.0
refuses "a package with no Smithy models" "has no smithy-build.json" packages/bare "" 1.56.0
refuses "a package without api:check" "has no \`api:check\` script" packages/other "" 1.56.0
refuses "a project that is no Rush name" "is not a Rush project name" packages/data/api 'x; rm -rf /' 1.56.0
refuses "a version that is no release" "is not a release version" packages/data/api "" 'latest'
refuses "a sha256 that is no sha256" "is not a sha256" packages/data/api "" 1.56.0 abc

echo "api-pr Smithy CLI"

# install <arch> <sha256>: the step, with a HOME of its own
install() {
  rm -rf "$work/home"; mkdir -p "$work/home"
  HOME="$work/home" RUNNER_ARCH="$1" SMITHY_VERSION=1.56.0 SMITHY_SHA256="$2" bash -e "$work/install.sh" > "$work/log" 2>&1
}
smithy="$work/home/.local/smithy/1.56.0"

if install X64 0000000000000000000000000000000000000000000000000000000000000000; then
  bad "a wrong sha256 was accepted"
elif grep -qF "does not have the sha256" "$work/log" && [ ! -e "$smithy" ]; then
  ok "a wrong sha256 is refused, and nothing is installed"
else bad "a wrong sha256: $(cat "$work/log")"; fi

if install X64 "" && [ -x "$smithy/bin/smithy" ] && [ -d "$smithy/lib" ]; then
  ok "1.56.0 for x86_64 matches its pinned sha256 and unpacks into ~/.local/smithy/1.56.0 ($(grep -o 'in [0-9]*s' "$work/log"))"
else bad "1.56.0 did not install: $(cat "$work/log")"; fi

if HOME="$work/home" RUNNER_ARCH=RISCV64 SMITHY_VERSION=1.56.0 SMITHY_SHA256="" bash -e "$work/install.sh" > "$work/log" 2>&1; then
  bad "an architecture with no release was accepted"
else ok "an architecture with no release is refused"; fi

if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ]; then
  : > "$work/path"
  if HOME="$work/home" SMITHY_VERSION=1.56.0 CACHE_HIT=false GITHUB_PATH="$work/path" bash -e "$work/path.sh" > "$work/log" 2>&1 \
    && [ "$(cat "$work/path")" = "$smithy/bin" ]; then
    ok "the CLI reports 1.56.0, and its bin/ goes on PATH"
  else bad "the PATH step: $(cat "$work/log")"; fi
  if HOME="$work/home" SMITHY_VERSION=1.55.0 CACHE_HIT=true GITHUB_PATH="$work/path" bash -e "$work/path.sh" > "$work/log" 2>&1; then
    bad "a CLI of another version was put on PATH"
  else ok "a CLI of another version is refused"; fi
else
  echo "  - the PATH step runs the Linux CLI: skipped on $(uname -s) $(uname -m)"
fi

exit "$failed"
