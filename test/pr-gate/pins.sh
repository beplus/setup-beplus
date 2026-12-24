#!/usr/bin/env bash
# shellcheck disable=SC2015 # `ok` always succeeds, so `test && ok … || no …` is an if-then-else here.
# The PR gate's prerelease-pin check (pr-gate/action.yml `pins`, pr-gate/prerelease-pins.mjs, AR-D14), against a fake
# `gh api repos/<repo>/branches/<branch>` and a throwaway repository: an open effort's pin refused, a landed one and
# next.N let through, the head branch counted as open, and a lookup GitHub refuses failing closed. Needs bash ≥ 4,
# node and yq.
#
#   test/pr-gate/pins.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../../pr-gate/action.yml"
script="$here/../../pr-gate/prerelease-pins.mjs"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

yq '.runs.steps[] | select(.id == "pins") | .run' "$action" > "$work/pins.sh"

# A fake gh: `gh api repos/o/r/branches/effort%2F<id>` succeeds when <id> is a line of $BRANCHES, else HTTP 404.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'SH'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
[[ -n "${FAIL_GH:-}" ]] && { echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1; }
branch="${2##*/branches/}"; branch="${branch//%2F//}"
grep -qx "${branch#effort/}" "$BRANCHES" && [[ "$branch" == effort/* ]] && exit 0
echo "gh: Branch not found (HTTP 404)" >&2; exit 1
SH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" BRANCHES="$work/branches" CALLS="$work/calls"

failures=0
ok() { echo "✓ $1"; }
no() { echo "✗ $1"; failures=$((failures + 1)); }

repo="$work/repo"
mkdir -p "$repo/apps/console" "$repo/packages/lib" "$repo/common/config/rush" "$repo/node_modules/x" "$repo/common/temp/y"
cat > "$repo/apps/console/package.json" << 'JSON'
{
  "name": "@o/console",
  "dependencies": {
    "@beplus/actions": "0.3.2-review.1",
    "@beplus/uix": "^1.2.0",
    "@beplus/lib": "workspace:*",
    "@beplus/ai": "0.1.0-next.14",
    "aliased": "npm:@beplus/agents@~2.0.1-landed.3",
    "@beplus/two": "0.1.0-next.0 || 1.2.4-second.3",
    "@beplus/tagged": "by-tag",
    "@beplus/floats": "latest",
    "any": "x",
    "major": "v2"
  },
  "devDependencies": { "from-git": "github:o/thing#v1.0.0-review.1" }
}
JSON
echo '{ "name": "@o/lib", "peerDependencies": { "@beplus/guidelines": ">=0.1.1-rules.0 <1" } }' > "$repo/packages/lib/package.json"
echo '{ "dependencies": { "@beplus/actions": "0.3.2-review.1" } }' > "$repo/node_modules/x/package.json"
echo '{ "dependencies": { "@beplus/actions": "0.3.2-review.1" } }' > "$repo/common/temp/y/package.json"
cat > "$repo/common/config/rush/common-versions.json" << 'JSON'
{
  // JSONC
  "preferredVersions": { "@beplus/cli-sdk": "2.40.0-cli.2" },
  "allowedAlternativeVersions": { "typescript": ["5.6.3"] },
}
JSON

echo '{ /* JSONC */ "globalOverrides": { "@beplus/agents": "2.0.1-override.1" } }' > "$repo/common/config/rush/pnpm-config.json"

# The pins the script finds.
pins="$(node "$script" "$repo")"
lines() { printf '%s\n' "$pins" | grep -c "$1"; }
[[ "$(lines $'\treview$')" == 1 ]] && ok "an exact prerelease pin, once (node_modules and common/temp are not the repository's)" || no "review pins: $pins"
[[ "$(lines $'\tnext$')" == 2 ]] && ok "next.N is found (the step lets it through)" || no "next: $pins"
[[ "$(lines $'\tlanded$')" == 1 ]] && ok "an npm: alias is read as its version" || no "alias: $pins"
[[ "$(lines $'\trules$')" == 1 ]] && ok "a range with a prerelease, in a peer dependency" || no "range: $pins"
[[ "$(lines $'\tcli$')" == 1 ]] && ok "common-versions.json, as JSONC" || no "common-versions: $pins"
[[ "$(lines $'\tsecond$')" == 1 ]] && ok "every version of a range, not only its first" || no "second: $pins"
[[ "$(lines $'\tby-tag$')" == 1 ]] && ok "an effort's dist-tag" || no "by-tag: $pins"
[[ "$(lines $'\toverride$')" == 1 ]] && ok "pnpm-config.json's globalOverrides" || no "override: $pins"
[[ "$(printf '%s\n' "$pins" | cut -f 2 | grep -c -xE '@beplus/floats|any|major')" == 0 ]] && ok "latest, x and v2 are no effort's" || no "tags: $pins"
[[ "$(printf '%s\n' "$pins" | grep -c -E 'workspace|github:|uix|typescript')" == 0 ]] && ok "workspace:, git specs and plain versions are not prerelease pins" || no "too many: $pins"

run() { # <case> <head ref> <want exit> [env…]
  local out="$work/out" summary="$work/summary" code
  : > "$out"; : > "$summary"; : > "$CALLS"
  (cd "$repo" && env "${@:4}" GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" REPO=o/r NUMBER=42 HEAD_REF="$2" BASE=dev SCRIPT="$script" \
    bash -eo pipefail "$work/pins.sh" > "$work/log" 2>&1)
  code=$?
  [[ "$code" == "$3" ]] && ok "$1 (exit $code)" || no "$1: exit $code, want $3: $(cat "$work/log")"
}

# review is an open effort here; landed, rules and cli have no branch (they landed, or are not this repository's).
printf 'review\nother\n' > "$BRANCHES"
run "an open effort's prerelease is refused" claude/x 1
grep -q '@beplus/actions 0.3.2-review.1 (effort/review is open)' "$work/out" && ok "…and the output names the pin" || no "refused: $(cat "$work/out")"
grep -q '::error file=apps/console/package.json' "$work/log" && ok "…with an annotation on its file" || no "log: $(cat "$work/log")"
grep -q 'pins an open effort' "$work/summary" && ok "…and the summary says why" || no "summary: $(cat "$work/summary")"
grep -q 'effort%2Fnext' "$CALLS" && no "next was looked up" || ok "next.N is never an effort's: not even looked up"
[[ "$(grep -c 'effort%2Freview' "$CALLS")" == 1 ]] && ok "each effort is looked up once" || no "calls: $(cat "$CALLS")"

: > "$BRANCHES"
run "no open effort: it passes" claude/x 0
grep -qx 'refused=' "$work/out" && ok "…and says nothing is refused" || no "out: $(cat "$work/out")"

run "the PR's own head is effort/<id>: open without asking" effort/review 1
grep -q 'effort%2Freview' "$CALLS" && no "the head branch was looked up" || ok "…not looked up"

run "GitHub refusing the lookup fails closed" claude/x 1 FAIL_GH=1
grep -q 'could not tell whether effort/review is open' "$work/out" && ok "…and says it could not tell" || no "out: $(cat "$work/out")"

# A repository with no prerelease pin never asks GitHub.
rm -rf "$repo" && mkdir -p "$repo" && echo '{ "dependencies": { "a": "1.0.0" } }' > "$repo/package.json"
run "no prerelease pin: it passes" claude/x 0 FAIL_GH=1
[[ -s "$CALLS" ]] && no "GitHub was asked" || ok "…without asking GitHub"

# A slug project-prerelease refuses is no effort's here either.
words() { sed -n "s/^const $1 = .*\[\(.*\)\].*/\1/p" "$2"; }
reserved="$(words RESERVED "$here/../../project-prerelease/prerelease.mjs")"
[[ -n "$reserved" && "$(words NOT_AN_EFFORT "$script")" == "$reserved" ]] && ok "the reserved slugs are project-prerelease's" || no "reserved: $reserved, here: $(words NOT_AN_EFFORT "$script")"

# The sparse checkout has every file the script reads.
sparse="$(yq '.runs.steps[] | select(.name == "Fetch the pins") | .with.sparse-checkout' "$action")"
[[ "$sparse" == *common-versions.json* && "$sparse" == *pnpm-config.json* && "$sparse" == *'**/package.json'* ]] && ok "the checkout brings every file the script reads" || no "sparse: $sparse"

# Where it runs: only a stack whose root is dev, once the stack step has not decided.
cond="$(yq '.runs.steps[] | select(.id == "pins") | .if' "$action")"
[[ "$cond" == *"steps.stack.outputs.root == inputs.pins-base"* && "$cond" == *"decided == 'false'"* && "$cond" == *"inputs.prerelease-pins == 'true'"* ]] \
  && ok "it runs for a stack into dev that the stack step left undecided, unless turned off" || no "its if: $cond"
[[ "$(yq '.inputs.prerelease-pins.default' "$action")" == true && "$(yq '.inputs.pins-base.default' "$action")" == dev ]] && ok "on by default, guarding dev" || no "defaults"

echo
if [[ $failures -eq 0 ]]; then echo "All prerelease-pin cases pass."; else echo "$failures prerelease-pin case(s) failed."; exit 1; fi
