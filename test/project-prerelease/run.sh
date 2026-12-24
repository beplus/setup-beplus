#!/usr/bin/env bash
# shellcheck disable=SC2015 # `ok` always succeeds, so `test && ok … || no …` is an if-then-else here.
# project-prerelease's versions (project-prerelease/prerelease.mjs) in a throwaway Rush repository, against a fake
# `npm view … versions`: which packages a change file releases, x.y.(z+1)-<slug>.<n>, n past what the registry has, a
# lock-step policy's one version, the change files left as they were, and the slugs it refuses. Needs node and jq.
#
#   test/project-prerelease/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../../project-prerelease/prerelease.mjs"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# A fake npm: `npm view <name> versions --json` answers $work/registry/<name with / as __>, else E404. FAIL_NPM fails.
mkdir -p "$work/bin" "$work/registry"
cat > "$work/bin/npm" << 'SH'
#!/usr/bin/env bash
[[ -n "${FAIL_NPM:-}" ]] && { echo "npm ERR! code E401 Unable to authenticate" >&2; exit 1; }
echo "$*" >> "$REGISTRY/calls"
file="$REGISTRY/${2//\//__}"
[[ -f "$file" ]] || { echo "npm ERR! code E404 404 Not Found - GET $2 - Not found" >&2; exit 1; }
cat "$file"
SH
chmod +x "$work/bin/npm"
export PATH="$work/bin:$PATH" REGISTRY="$work/registry"

failures=0
ok() { echo "✓ $1"; }
no() { echo "✗ $1"; failures=$((failures + 1)); }
check() { # <case> <jq filter that must be true> <json>
  if jq -e "$2" <<< "$3" > /dev/null 2>&1; then ok "$1"; else no "$1: $2 is not true of $3"; fi
}

# The repository: a lock-step policy `libs` (a, b), an individual project c, an individual d with only a "none" change,
# e (no change file), and f, private.
repo() {
  rm -rf "$work/repo" && mkdir -p "$work/repo" && cd "$work/repo" || exit 1
  mkdir -p common/config/rush common/changes/@o/a common/changes/@o/c common/changes/@o/d common/changes/@o/f
  cat > rush.json << 'JSON'
{
  // JSONC, as Rush writes it
  "rushVersion": "5.167.0",
  "projects": [
    { "packageName": "@o/a", "projectFolder": "packages/a", "versionPolicyName": "libs" },
    { "packageName": "@o/b", "projectFolder": "packages/b", "versionPolicyName": "libs" },
    { "packageName": "@o/c", "projectFolder": "packages/c", "shouldPublish": true },
    { "packageName": "@o/d", "projectFolder": "packages/d", "shouldPublish": true },
    { "packageName": "@o/e", "projectFolder": "packages/e", "shouldPublish": true },
    { "packageName": "@o/f", "projectFolder": "packages/f", "shouldPublish": true },
    { "packageName": "@o/app", "projectFolder": "apps/app" },
  ]
}
JSON
  cat > common/config/rush/version-policies.json << 'JSON'
[
  /* the lock-step line */
  { "definitionName": "lockStepVersion", "policyName": "libs", "version": "1.4.2" }
]
JSON
  for p in a:1.4.2 b:1.4.2 c:0.3.9 d:2.0.0 e:5.0.0 f:1.0.0; do
    mkdir -p "packages/${p%%:*}"
    printf '{\n  "name": "@o/%s",\n  "version": "%s"%s\n}\n' "${p%%:*}" "${p#*:}" "$([[ ${p%%:*} == f ]] && echo ', "private": true')" > "packages/${p%%:*}/package.json"
  done
  mkdir -p apps/app && echo '{ "name": "@o/app", "version": "0.0.0" }' > apps/app/package.json
  echo '{ "changes": [{ "packageName": "@o/a", "comment": "x", "type": "none" }], "packageName": "@o/a" }' > common/changes/@o/a/one.json
  echo '{ "changes": [{ "packageName": "@o/c", "comment": "y", "type": "minor" }], "packageName": "@o/c" }' > common/changes/@o/c/two.json
  echo '{ "changes": [{ "packageName": "@o/d", "comment": "z", "type": "none" }], "packageName": "@o/d" }' > common/changes/@o/d/three.json
  echo '{ "changes": [{ "packageName": "@o/f", "comment": "p", "type": "patch" }], "packageName": "@o/f" }' > common/changes/@o/f/four.json
  : > "$REGISTRY/calls"
  rm -f "$REGISTRY"/@o__*
}

version() { jq -r .version "$1/package.json"; }

# 1. The first prerelease: nothing of this slug in the registry yet.
repo
said="$(node "$script" --slug review)" || no "the first prerelease ran"
check "the lock-step policy moves on a none change, with both its packages" '[.packages[].name] | index("@o/a") != null and index("@o/b") != null' "$said"
check "an individual project moves on a minor change" '[.packages[].name] | index("@o/c") != null' "$said"
check "a none change alone moves no individual project" '[.packages[].name] | index("@o/d") == null' "$said"
check "no change file, no prerelease" '[.packages[].name] | index("@o/e") == null' "$said"
check "a private package is never published" '[.packages[].name] | index("@o/f") == null' "$said"
check "n starts at 0" '.n == 0 and .slug == "review"' "$said"
[[ "$(version packages/a)" == 1.4.3-review.0 && "$(version packages/b)" == 1.4.3-review.0 ]] && ok "the policy's packages: x.y.(z+1)-review.0" || no "a, b are $(version packages/a), $(version packages/b)"
[[ "$(version packages/c)" == 0.3.10-review.0 ]] && ok "c: 0.3.10-review.0 (z+1 whatever the level: dev picks the real bump)" || no "c is $(version packages/c)"
[[ "$(version packages/d)" == 2.0.0 && "$(version packages/e)" == 5.0.0 ]] && ok "the rest keep their versions" || no "d, e moved"
[[ "$(jq -r '.[0].version' common/config/rush/version-policies.json)" == 1.4.3-review.0 ]] && ok "the policy's own version follows, in this checkout" || no "the policy is $(jq -r '.[0].version' common/config/rush/version-policies.json)"
[[ "$(find common/changes -name '*.json' | wc -l | tr -d ' ')" == 4 ]] && ok "every change file is still there, for dev's release" || no "change files went"

# 2. The registry has review.0 and review.3 of a's line (and another project's, and another x.y.z): n is 4, for all.
repo
echo '["1.4.2","1.4.3-review.0","1.4.3-review.3","1.4.3-other.9","1.4.4-review.7"]' > "$REGISTRY/@o__a"
echo '"0.3.9"' > "$REGISTRY/@o__c"
said="$(node "$script" --slug review)"
check "n is one past the highest of this slug and x.y.z, shared by every package" '.n == 4 and ([.packages[].version] | unique) == ["0.3.10-review.4","1.4.3-review.4"]' "$said"

# 3. A version that is a prerelease already (a library still on next.N) keeps its x.y.z.
repo
jq '.version = "0.1.0-next.12"' packages/c/package.json > x && mv x packages/c/package.json
said="$(node "$script" --slug review)"
check "0.1.0-next.12 gets 0.1.0-review.0" '[.packages[] | select(.name == "@o/c") | .version] == ["0.1.0-review.0"]' "$said"

# 4. A dry run writes nothing; the registry is asked with the userconfig given.
repo
node "$script" --slug review --dry-run --userconfig /tmp/npmrc-gh > /dev/null
[[ "$(version packages/c)" == 0.3.9 ]] && ok "a dry run writes nothing" || no "a dry run wrote $(version packages/c)"
grep -q -- '--userconfig /tmp/npmrc-gh' "$REGISTRY/calls" && ok "the registry is asked with the userconfig" || no "npm was asked: $(cat "$REGISTRY/calls")"

# 5. Slugs it refuses, and a registry it cannot ask.
repo
for bad in "" Review "a b" "-x" "x-" latest next dev catch-up alpha beta rc canary 2026 v2 "$(printf 'x%.0s' {1..41})"; do
  if node "$script" --slug "$bad" > /dev/null 2>&1; then no "the slug \"$bad\" was taken"; else ok "the slug \"$bad\" is refused"; fi
done
[[ "$(version packages/c)" == 0.3.9 ]] && ok "a refused slug writes nothing" || no "a refused slug wrote"
if FAIL_NPM=1 node "$script" --slug review > /dev/null 2> "$work/err"; then no "a registry that refuses was taken as empty"; else grep -q 'Cannot tell which versions' "$work/err" && ok "a registry that refuses stops it, never guessed as empty" || no "it said $(cat "$work/err")"; fi
[[ "$(version packages/c)" == 0.3.9 ]] && ok "…and writes nothing" || no "it wrote after the registry failed"

# 6. No change file: nothing to release.
repo
rm -rf common/changes
said="$(node "$script" --slug review)"
check "no change files: no packages" '.packages == []' "$said"

# 7. The target shape (one lockstep policy): every package, at the version the change files would release.
target() {
  repo
  jq -n '{ projects: [ "a", "b" | { packageName: "@o/\(.)", projectFolder: "packages/\(.)", versionPolicyName: "libs" } ] }' > rush.json
  rm -rf common/changes && mkdir -p common/changes/@o/a
  echo "{ \"changes\": [{ \"packageName\": \"@o/a\", \"comment\": \"x\", \"type\": \"$1\" }], \"packageName\": \"@o/a\" }" > common/changes/@o/a/one.json
}
target minor
said="$(node "$script" --slug review)"
check "a contract change previews the minor it will be" '([.packages[].version] | unique) == ["1.5.0-review.0"]' "$said"
check "…for every package of the repository" '(.packages | length) == 2' "$said"
[[ "$(jq -r '.[0].version' common/config/rush/version-policies.json)" == 1.5.0-review.0 ]] && ok "…and the policy follows, in this checkout" || no "the policy is $(jq -r '.[0].version' common/config/rush/version-policies.json)"
target patch
check "a patch previews the patch" '([.packages[].version] | unique) == ["1.4.3-review.0"]' "$(node "$script" --slug review)"
target none
check "only none files: no prerelease" '.packages == []' "$(node "$script" --slug review)"

# The action's own step: the slug from the branch, and its outputs.
yq '.runs.steps[] | select(.id == "versions") | .run' "$here/../../project-prerelease/action.yml" > "$work/step.sh"
repo
out="$work/out"; summary="$work/summary"; : > "$out"; : > "$summary"
GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" SLUG="" REF_NAME="effort/review" USERCONFIG="" SCRIPT="$script" bash "$work/step.sh" > /dev/null
grep -qx 'slug=review' "$out" && grep -qx 'count=3' "$out" && ok "the action: the slug from effort/review, three packages" || no "the action's outputs: $(cat "$out")"
grep -q '@o/c@0.3.10-review.0' "$summary" && ok "…and its summary lists them" || no "summary: $(cat "$summary")"
: > "$out"
if GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" SLUG="" REF_NAME="dev" USERCONFIG="" SCRIPT="$script" bash "$work/step.sh" > /dev/null 2>&1; then no "dev was taken for a project's branch"; else ok "the action refuses a branch that is not effort/<slug>"; fi

echo
if [[ $failures -eq 0 ]]; then echo "All project-prerelease cases pass."; else echo "$failures project-prerelease case(s) failed."; exit 1; fi
