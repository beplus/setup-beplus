#!/usr/bin/env bash
# library-publish.yml's own steps against a throwaway repository and an `npm` that keeps two registries in folders:
# what a release does with a version a registry has already (SB-R2), which versions an effort branch may publish
# (SB-R2), and which ones a promotion takes along (SB-R3). Needs bash ≥ 4, git, jq, node (with npm), openssl and yq; no network.
#
#   test/library-publish/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
workflow="$here/../../.github/workflows/library-publish.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; [ -f "$work/log" ] && sed 's/^/      /' "$work/log"; failed=1; }

step() { JOB="$1" STEP="$2" yq '.jobs[strenv(JOB)].steps[] | select(.name == strenv(STEP)) | .run' "$workflow" > "$work/$3.sh"; }
step release "Refuse a version somebody else published" refuse
step release "Publish to GitHub Packages, then CodeArtifact" publish
step prerelease "Publish to GitHub Packages, then CodeArtifact, under the project's dist-tag" prerelease
step promote "Find what this CodeArtifact is missing" missing

# npm, with a registry in a folder: $REGISTRY/github (asked with --userconfig) and $REGISTRY/codeartifact, a file
# <name>@<version> each, the tarball's bytes. NO_HASH: the registry names none; SHA1: only the older one.
semver="$(npm root -g)"
mkdir -p "$work/bin"
cat > "$work/bin/npm" <<'NPM'
#!/usr/bin/env bash
where=codeartifact args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --userconfig) where=github; shift 2 ;;
    --tag) tag="$2"; shift 2 ;;
    --json) shift ;;
    *) args+=("$1"); shift ;;
  esac
done
folder="$REGISTRY/$where"
set -- "${args[@]}"
case "$1" in
  root) echo "$NPM_ROOT" ;;
  view)
    name="${2%@*}"; [ -n "$name" ] || name="$2"
    if [ "$3" = versions ]; then
      found="$(cd "$folder" && find . -type f | sed 's#^\./##' | grep -F "$name@" | sed 's/.*@//' | jq -Rnc '[inputs]')"
      [ "$found" != "[]" ] || { echo "npm error code E404" >&2; exit 1; }
      jq -nc --argjson v "$found" '{versions: $v, "dist-tags": {}}'; exit
    fi
    [ -f "$folder/$2" ] || { echo "npm error code E404" >&2; exit 1; }
    if [ "$3" = version ]; then echo "${2##*@}"; exit; fi
    [ -z "${NO_HASH:-}" ] || exit 0
    sha1="$(openssl dgst -sha1 "$folder/$2" | awk '{ print $NF }')"
    [ -z "${SHA1:-}" ] || { echo "\"$sha1\""; exit; }
    jq -nc --arg i "sha512-$(openssl dgst -sha512 -binary "$folder/$2" | openssl base64 -A)" --arg s "$sha1" '{"dist.integrity": $i, "dist.shasum": $s}' ;;
  publish)
    spec="$(tar -xOzf "$2" package/package.json | jq -r '"\(.name)@\(.version)"')"
    mkdir -p "$(dirname "$folder/$spec")"
    cp "$2" "$folder/$spec"; echo "$where $spec $tag" >> "$CALLS" ;;
  *) echo "unexpected: npm $*" >&2; exit 97 ;;
esac
NPM
chmod +x "$work/bin/npm"
export PATH="$work/bin:$PATH" NPM_ROOT="$semver" REGISTRY="$work/registry" CALLS="$work/calls" RUNNER_TEMP="$work/temp"
export GITHUB_REPOSITORY_OWNER=beplus GITHUB_STEP_SUMMARY=/dev/null NODE_AUTH_TOKEN=x BE_PACKAGES_DIR="$work/packages" BE_GITHUB_NPMRC="$work/temp/.npmrc-github"

manifest() { printf '{"name":"%s","version":"%s"}\n' "$1" "$2"; }
# tarball <file> <name> <version> <content>
tarball() {
  local dir; dir="$(mktemp -d "$work/pack.XXXX")"
  mkdir -p "$dir/package"; manifest "$2" "$3" > "$dir/package/package.json"; echo "$4" > "$dir/package/index.js"
  tar -czf "$1" -C "$dir" package
}
# planted <github|codeartifact> <name> <version> <content>
planted() { mkdir -p "$REGISTRY/$1/$(dirname "$2")"; tarball "$REGISTRY/$1/$2@$3" "$2" "$3" "$4"; }
# mirror <name> <version>: the build's own bytes, in both registries
mirror() { for where in github codeartifact; do mkdir -p "$REGISTRY/$where/$(dirname "$1")"; cp "$BE_PACKAGES_DIR/$3" "$REGISTRY/$where/$1@$2"; done; }

# A repository at 0.4.0 where this run has cut @beplus/lib 0.5.0 and left @beplus/old at 0.4.0. `committed`: the
# version commit is made, as on a re-run.
fresh() {
  rm -rf "$work/repo" "$REGISTRY" "$BE_PACKAGES_DIR" "$RUNNER_TEMP" "$CALLS" "$work/log"
  mkdir -p "$work/repo/packages/lib" "$work/repo/packages/old" "$REGISTRY/github" "$REGISTRY/codeartifact" "$BE_PACKAGES_DIR" "$RUNNER_TEMP"
  : > "$CALLS"
  cd "$work/repo" || exit 1
  git init -q -b dev; git config user.email t@example.invalid; git config user.name t; git config commit.gpgsign false
  manifest @beplus/lib 0.4.0 > packages/lib/package.json; manifest @beplus/old 0.4.0 > packages/old/package.json
  git add packages; git commit -qm base
  manifest @beplus/lib 0.5.0 > packages/lib/package.json
  if [ "${1:-}" = committed ]; then git add packages; git commit -qm "chore: publish packages"; fi
  tarball "$BE_PACKAGES_DIR/lib.tgz" @beplus/lib 0.5.0 built
  tarball "$BE_PACKAGES_DIR/old.tgz" @beplus/old 0.4.0 built
}
# run <step> [VAR=value …]: as GitHub runs a step with no `shell`.
run() { local name="$1"; shift; env "$@" bash -e "$work/$name.sh" > "$work/log" 2>&1; }
said() { grep -qF -- "$1" "$work/log"; }
published() { grep -qxF "$1" "$CALLS"; }

echo "release: a version a registry has already"
fresh
if run refuse HAS_CHANGES=true && run publish HAS_CHANGES=true && published "github @beplus/lib@0.5.0 dev" && published "codeartifact @beplus/lib@0.5.0 latest"; then ok "a version no registry has is published to both"; else bad "a new version was not published"; fi
[ "$(cat "$RUNNER_TEMP/cut.txt")" = "@beplus/lib@0.5.0" ] && ok "…and only the version this run moved counts as cut" || bad "cut: $(cat "$RUNNER_TEMP/cut.txt")"

for where in github codeartifact; do
  fresh; planted "$where" @beplus/lib 0.5.0 planted
  if run refuse HAS_CHANGES=true; then bad "a planted 0.5.0 in $where passed"
  elif said "::error title=Already published::@beplus/lib@0.5.0" && [ "$(grep -o 'sha512-[A-Za-z0-9+/=]*' "$work/log" | sort -u | wc -l | tr -d ' ')" = 2 ]; then ok "a planted 0.5.0 in $where stops the release before its commit, naming both hashes"
  else bad "a planted 0.5.0 in $where failed without saying so"; fi
done
fresh; planted github @beplus/lib 0.5.0 planted
if run refuse HAS_CHANGES=true SHA1=1; then bad "a registry with only a sha1 let a planted version through"; else ok "a registry that names only a sha1 is compared by it"; fi
if run refuse HAS_CHANGES=true NO_HASH=1; then bad "a registry with no hash let a planted version through"; else ok "a registry that names no hash is refused too: the version cannot be there yet"; fi
fresh; mirror @beplus/lib 0.5.0 lib.tgz
if run refuse HAS_CHANGES=true && run refuse HAS_CHANGES=true SHA1=1; then ok "the same bytes pass, by either hash"; else bad "the same bytes were refused"; fi
fresh; planted github @beplus/old 0.4.0 before
if run refuse HAS_CHANGES=true && run publish HAS_CHANGES=true && said "released before" && ! said "::"; then ok "an older version whose content moved since is left, with one line"; else bad "an older version is not left as it is"; fi

fresh; run refuse HAS_CHANGES=true; planted github @beplus/lib 0.5.0 planted
if run publish HAS_CHANGES=true; then bad "a version planted after the check passed"
elif said "::error title=Already published::" && published "codeartifact @beplus/old@0.4.0 latest"; then ok "one planted after the check fails the run, and the other packages still go out"
else bad "one planted after the check failed without saying so"; fi

echo "release: a re-run of its version commit"
fresh committed; mirror @beplus/lib 0.5.0 lib.tgz
if run refuse HAS_CHANGES=false && run publish HAS_CHANGES=false && ! said "::"; then ok "what the first run published is skipped"; else bad "a re-run does not skip what it published"; fi
# The first run stopped in the middle, one version for the whole repository: @beplus/lib in both registries, @beplus/half
# in GitHub Packages alone, @beplus/none in neither.
fresh
for name in half none; do
  mkdir -p "packages/$name"; manifest "@beplus/$name" 0.4.0 > "packages/$name/package.json"; git add "packages/$name"; git commit -qm "$name"
  manifest "@beplus/$name" 0.5.0 > "packages/$name/package.json"; tarball "$BE_PACKAGES_DIR/$name.tgz" "@beplus/$name" 0.5.0 built
done
git add packages; git commit -qm "chore: publish packages"
mirror @beplus/lib 0.5.0 lib.tgz; mirror @beplus/half 0.5.0 half.tgz; rm "$REGISTRY/codeartifact/@beplus/half@0.5.0"
if run refuse HAS_CHANGES=false && [ "$(wc -l < "$RUNNER_TEMP/cut.txt" | tr -d ' ')" = 3 ] && run publish HAS_CHANGES=false && ! said "::" && ! grep -q "@beplus/lib@" "$CALLS" \
  && [ "$(grep 0.5.0 "$CALLS" | sort | tr '\n' ';')" = "codeartifact @beplus/half@0.5.0 latest;codeartifact @beplus/none@0.5.0 latest;github @beplus/none@0.5.0 dev;" ]; then ok "a run that stopped half way: only what is missing goes out"; else cat "$CALLS" >> "$work/log"; bad "a half-done release is not completed"; fi
fresh committed; planted github @beplus/lib 0.5.0 planted
if run refuse HAS_CHANGES=false && run publish HAS_CHANGES=false && said "::warning title=Published content differs::@beplus/lib@0.5.0"; then ok "other content is a warning: a rebuild may differ"; else bad "other content on a re-run is not a warning"; fi

echo "prerelease: what an effort branch may publish"
pre() { # <version> <slug> <ref>
  fresh; tarball "$BE_PACKAGES_DIR/pre.tgz" @beplus/lib "$1" built
  run prerelease SLUG="$2" GITHUB_REF_NAME="$3" PRERELEASES="[{\"name\":\"@beplus/lib\",\"version\":\"$1\"}]"
}
if pre 0.5.0-review.1 review effort/review && [ "$(cat "$CALLS")" = $'github @beplus/lib@0.5.0-review.1 review\ncodeartifact @beplus/lib@0.5.0-review.1 review' ]; then ok "x.y.z-<slug>.<n>, and nothing else that was packed"; else bad "the branch's prerelease did not go out alone"; fi
for case in "0.5.0 review effort/review" "0.5.0-other.1 review effort/review" "0.5.0-review.1.2 review effort/review" "0.5.0-review review effort/review" "0.5.0-review.1 review effort/other" "0.5.0-dev.1 dev dev"; do
  read -r version slug ref <<< "$case"
  if pre "$version" "$slug" "$ref"; then bad "$version from $ref was published"
  elif [ -s "$CALLS" ]; then bad "$version from $ref failed after publishing"
  elif said "nothing was published"; then ok "$version from $ref is refused"
  else bad "$version from $ref failed without saying so"; fi
done
fresh; tarball "$BE_PACKAGES_DIR/pre.tgz" @beplus/lib 0.5.0-review.1 built; planted codeartifact @beplus/lib 0.5.0-review.1 planted
if run prerelease SLUG=review GITHUB_REF_NAME=effort/review PRERELEASES='[{"name":"@beplus/lib","version":"0.5.0-review.1"}]'; then bad "a planted prerelease was skipped"
elif said "::error title=Already published::"; then ok "a prerelease that is there with other content fails"; else bad "a planted prerelease failed without saying so"; fi

echo "promote: which earlier versions go along"
words() { sed -n "s/.*const $1 = .*\[\('.*'\)\].*/\1/p" "$2"; }
reserved="$(words RESERVED "$here/../../project-prerelease/prerelease.mjs")"
[ -n "$reserved" ] && [ "$(words reserved "$workflow")" = "$reserved" ] && ok "the slugs no project has are project-prerelease's" || bad "reserved: $reserved, in the workflow: $(words reserved "$workflow")"
fresh; rm -rf "$REGISTRY"; mkdir -p "$REGISTRY/codeartifact"
for version in 0.4.0-next.3 0.4.0 0.4.3-review.2 0.4.3-review-2.1 0.4.9 0.5.0-review.1 0.5.0 0.6.0-review.1; do planted github @beplus/lib "$version" x; done
for version in 1.0.0-dev.20261201 1.0.0-dev.20261202; do planted github @beplus/lib-docs "$version" x; done
planted github @beplus/line 1.0.0-beta.1 x; planted github @beplus/line 1.0.0-beta.2 x
echo "@beplus/lib@0.5.0" > "$RUNNER_TEMP/promote.txt"; echo "@beplus/line@1.0.0-beta.2" >> "$RUNNER_TEMP/promote.txt"
echo "@beplus/lib-docs@1.0.0-dev.20261202" > "$RUNNER_TEMP/docs.txt"
run missing; code=$?
want='@beplus/lib@0.4.0-next.3 catch-up missing
@beplus/lib@0.4.0 catch-up missing
@beplus/lib@0.4.9 catch-up missing
@beplus/lib@0.5.0 latest missing
@beplus/line@1.0.0-beta.1 catch-up missing
@beplus/line@1.0.0-beta.2 latest missing
@beplus/lib-docs@1.0.0-dev.20261201 catch-up missing
@beplus/lib-docs@1.0.0-dev.20261202 latest missing'
[ "$code" = 0 ] && [ "$(cat "$RUNNER_TEMP/released.txt")" = "$want" ] && ok "dev's versions, next.N, the docs' dev.<time> and the carried version's own line; no project's prerelease" || { cat "$RUNNER_TEMP/released.txt" >> "$work/log"; bad "not dev's versions"; }
said "3 project prerelease(s) stay in dev" && ok "…and the log names the ones that stay" || bad "the log does not name them"

echo "the order: no credential beside the packages' code"
index() { JOB="$1" yq ".jobs[strenv(JOB)].steps | to_entries | .[] | select($2) | .key" "$workflow" | "$3" -n 1; }
for job in release prerelease; do
  code="$(index "$job" '.value.run // "" | test("install-run-rush|AFTER_VERSION")' tail)"
  first="$(index "$job" '(.value.uses // "" | test("configure-aws-credentials|setup-beplus/git@")) or (.value.run // "" | test("codeartifact auth"))' head)"
  [ -n "$code" ] && [ -n "$first" ] && [ "$code" -lt "$first" ] && ok "$job: AWS, CodeArtifact and the release App come after install, build and pack" || bad "$job: step $first takes a credential before step $code runs the packages' code"
done
last="$(index release '.value.uses // "" | test("configure-aws-credentials|setup-beplus/git@")' tail)"; refuse="$(index release '.value.name == "Refuse a version somebody else published"' head)"
commit="$(index release '.value.name == "Commit version changes"' head)"
[ "$last" -lt "$commit" ] && [ "$refuse" -lt "$commit" ] && ok "release: the check and every credential come before the version commit" || bad "release: something that can fail comes after the version commit"

exit "$failed"
