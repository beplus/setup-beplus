#!/usr/bin/env bash
# change-files/none-for-shipped.mjs against a throwaway Rush-shaped git repository: a "none"
# change file is refused when the PR changes what its package ships, and accepted for docs, tests,
# devDependencies and scripts, for a lock-step package, and for a "none" already on the base.
#
#   test/change-files/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../../change-files/none-for-shipped.mjs"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
repo="$work/repo"

setup() {
  rm -rf "$repo"
  mkdir -p "$repo" && cd "$repo" || exit 1
  git init -q -b dev
  git config user.email test@example.com
  git config user.name test
  cat > rush.json << 'EOF'
// JSONC, as Rush writes it
{
  "rushVersion": "5.182.1",
  "projects": [
    { "packageName": "@beplus/lib", "projectFolder": "packages/core/lib", "shouldPublish": true },
    { "packageName": "@beplus/locked", "projectFolder": "packages/core/locked", "versionPolicyName": "together" },
  ],
}
EOF
  mkdir -p common/config/rush common/changes
  echo '[{ "policyName": "together", "definitionName": "lockStepVersion", "version": "1.0.0", "nextBump": "patch" }]' \
    > common/config/rush/version-policies.json
  for p in lib locked; do
    mkdir -p "packages/core/$p/src" "packages/core/$p/docs"
    cat > "packages/core/$p/package.json" << EOF
{
  "name": "@beplus/$p",
  "version": "1.0.0",
  "engines": { "node": ">=22.2.0 <=22.14.0" },
  "scripts": { "build": "tsc" },
  "devDependencies": { "typescript": "5.0.0" }
}
EOF
    echo 'export const a = 1;' > "packages/core/$p/src/index.ts"
    echo '# lib' > "packages/core/$p/README.md"
    echo 'docs' > "packages/core/$p/docs/intro.md"
  done
  git add -A && git commit -qm base
  git update-ref refs/remotes/origin/dev HEAD
  git checkout -qb pr
}

change_file() { # <package> <type> [name]
  mkdir -p "common/changes/$1"
  cat > "common/changes/$1/${3:-pr}_2026-12-14-00-00.json" << EOF
{ "changes": [{ "packageName": "$1", "comment": "x", "type": "$2" }], "packageName": "$1", "email": "t@example.com" }
EOF
}

commit() { git add -A && git commit -qm pr; }

expect() { # <name> <0|1>
  local out code
  out="$(node "$script" origin/dev 2>&1)"
  code=$?
  if [[ "$code" == "$2" ]]; then
    echo "ok   $1"
  else
    echo "FAIL $1: exit $code, expected $2"
    echo "$out" | sed 's/^/     /'
    failures=$((failures + 1))
  fi
}

setup; change_file @beplus/lib none; echo more >> packages/core/lib/docs/intro.md; echo x >> packages/core/lib/README.md; commit
expect 'none for docs and README only' 0

setup; change_file @beplus/lib none; echo 'export const b = 2;' >> packages/core/lib/src/index.ts; commit
expect 'none for a source change is refused' 1

setup; change_file @beplus/lib none; sed -i.bak 's/<=22.14.0/<=26.14.0/' packages/core/lib/package.json; rm packages/core/lib/package.json.bak; commit
expect 'none for a different engines range is refused' 1

setup; change_file @beplus/lib none; sed -i.bak 's/"5.0.0"/"5.1.0"/; s/"tsc"/"tsc -b"/' packages/core/lib/package.json; rm packages/core/lib/package.json.bak; commit
expect 'none for devDependencies and scripts only' 0

setup; change_file @beplus/lib none; mkdir -p packages/core/lib/src/__tests__; echo t > packages/core/lib/src/__tests__/a.test.ts; echo t > packages/core/lib/src/b.test.ts; commit
expect 'none for tests only' 0

setup; change_file @beplus/lib patch; echo 'export const b = 2;' >> packages/core/lib/src/index.ts; commit
expect 'patch for a source change' 0

setup; change_file @beplus/locked none; echo 'export const b = 2;' >> packages/core/locked/src/index.ts; commit
expect 'none for a lock-step package is left to its policy' 0

setup; change_file @beplus/lib none old; git add -A && git commit -qm 'none on dev' && git update-ref refs/remotes/origin/dev HEAD
change_file @beplus/lib patch; echo 'export const b = 2;' >> packages/core/lib/src/index.ts; commit
expect 'a none already on the base is not read' 0

setup; rm packages/core/lib/src/index.ts; change_file @beplus/lib none; commit
expect 'none for a deleted source file is refused' 1

setup; change_file @beplus/lib none; echo 'export const b = 2;' >> packages/core/locked/src/index.ts; commit
expect 'none for a package the PR does not touch' 0

# git quotes a name that is not plain ASCII, or has a quote in it, unless it is asked not to (-z).
setup; change_file @beplus/lib none; echo 'export const b = 2;' > packages/core/lib/src/příloha.ts; commit
expect 'none for a source file with an accent in its name is refused' 1

setup; change_file @beplus/lib none; echo 'export const b = 2;' > 'packages/core/lib/src/a"b.ts'; commit
expect 'none for a source file with a quote in its name is refused' 1

# The target shape: the types decide, so a lockstep package is held to them too.
target() { echo '[{ "policyName": "together", "definitionName": "lockStepVersion", "version": "1.0.0" }]' > common/config/rush/version-policies.json; }
setup; target; change_file @beplus/locked none; echo 'export const b = 2;' >> packages/core/locked/src/index.ts; commit
expect 'none for a source change in the target shape is refused' 1

setup; target; change_file @beplus/locked none; echo more >> packages/core/locked/docs/intro.md; commit
expect 'none for docs in the target shape' 0

if [[ "$failures" -gt 0 ]]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
