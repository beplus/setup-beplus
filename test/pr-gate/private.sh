#!/usr/bin/env bash
# The gate in a private repository (pr-gate/action.yml: `fetch`, then `decide`): a git host that answers
# only the job's token, and the partial clone actions/checkout leaves with persist-credentials: false.
# Rush is not run here; what it reads of the fork (the lockfile there) must be in the clone already.
# Needs bash ≥ 4, git, node and yq.
#
#   test/pr-gate/private.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../../pr-gate/action.yml"
work="$(mktemp -d)"
host=""
trap '[[ -z "$host" ]] || kill "$host" 2>/dev/null; rm -rf "$work"' EXIT
# No credential helper, and nobody to ask: a runner has neither.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

yq '.runs.steps[] | select(.id == "fetch") | .run' "$action" > "$work/fetch.sh"
yq '.runs.steps[] | select(.id == "decide") | .run' "$action" > "$work/decide.sh"
always="$(yq '.inputs.always.default' "$action")"

failures=0
check() { # <case> <got> <want>
  if [[ "$2" == "$3" ]]; then echo "✓ $1"; else echo "✗ $1: \"$2\", want \"$3\""; failures=$((failures + 1)); fi
}

# dev has a lockfile and an app; the PR changes both, and moves a file from one package to another.
src="$work/src" lock=common/config/rush/pnpm-lock.yaml
git init -q -b dev "$src"
mkdir -p "$src/common/config/rush" "$src/app" "$src/old" "$src/new"
echo "lock: 1" > "$src/$lock"; echo a > "$src/app/main.ts"; seq 1 50 > "$src/old/moved.ts"
git -C "$src" add -A && git -C "$src" commit -q -m root
git -C "$src" checkout -q -b pr
echo "lock: 2" > "$src/$lock"; echo b > "$src/app/main.ts"; git -C "$src" mv old/moved.ts new/moved.ts
git -C "$src" add -A && git -C "$src" commit -q -m change
head_sha="$(git -C "$src" rev-parse pr)"
git -C "$src" checkout -q dev
git -C "$src" commit -q --allow-empty -m "dev moves on"
mkdir "$work/host"
git clone -q --bare "$src" "$work/host/r.git"
git -C "$work/host/r.git" config uploadpack.allowFilter true
git -C "$work/host/r.git" config uploadpack.allowAnySHA1InWant true

token=the-jobs-token
: > "$work/log"
node "$here/private-host.mjs" "$work/host" "$token" "$work/log" "$work/port" &
host=$!
for _ in $(seq 100); do [[ -e "$work/port" ]] && break; sleep 0.1; done
[[ -e "$work/port" ]] || { echo "✗ the private host did not start"; exit 1; }
server="http://127.0.0.1:$(cat "$work/port")"
basic="$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')"

checkout() { # <directory>: as actions/checkout leaves it
  git init -q "$1"
  git -C "$1" remote add origin "$server/r.git"
  local auth=(-c "http.$server/.extraheader=AUTHORIZATION: basic $basic")
  git -C "$1" "${auth[@]}" fetch -q --no-tags --filter=blob:none origin "+refs/heads/*:refs/remotes/origin/*"
  git -C "$1" "${auth[@]}" -c advice.detachedHead=false checkout -q --detach "$head_sha"
  : > "$work/log"
}
out="$work/out"
fetch() { # <directory> <token>
  : > "$out"
  (cd "$1" && GITHUB_OUTPUT="$out" GITHUB_SERVER_URL="$server" TOKEN="$2" ROOT=dev HEAD_SHA="$head_sha" \
    bash -eo pipefail "$work/fetch.sh" > "$work/fetch.log" 2>&1)
}
decide() { # <directory> <paths>
  local fetched
  fetched="$(sed -n 's/^fetched=//p' "$out")"
  : > "$out"
  (cd "$1" && GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null DECIDED=false FETCHED="$fetched" ROOT=dev NUMBER=9 \
    HEAD_SHA="$head_sha" PROJECTS="" PATHS="$2" ALWAYS="$always" bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1)
  sed -n 's/^run=//p' "$out"
}

repo="$work/repo"
checkout "$repo"
git -C "$repo" fetch -q origin dev 2> /dev/null
check "the clone alone cannot fetch" "$?" 128
fork="$(git -C "$repo" merge-base "$head_sha" origin/dev)"
check "…and lacks the fork's lockfile" "$(git -C "$repo" show "$fork:$lock" 2> /dev/null)" ""

fetch "$repo" "$token"
fetched="$(cat "$out")"
check "the job's token fetches the root" "$fetched" "fetched=true"
: > "$work/log"
check "…and brings the fork's lockfile, for Rush" "$(git -C "$repo" show "$fork:$lock" 2> /dev/null)" "lock: 1"
check "a path the stack does not change skips" "$(decide "$repo" "packages/apps/console/*")" false
echo "$fetched" > "$out"
check "a path the stack changes runs" "$(decide "$repo" "app/*")" true
echo "$fetched" > "$out"
check "a path a file was moved out of runs" "$(decide "$repo" "old/*")" true
check "nothing after the fetch asks the host" "$(cat "$work/log")" ""

check "the token is not in the clone" "$(grep -rlF -e "$token" -e "$basic" "$repo/.git" "$out")" ""
check "…and is logged only to be masked" "$(grep -F -e "$token" -e "$basic" "$work/fetch.log")" "::add-mask::$basic"
check "Decide, which runs the PR's own code, has no token" \
  "$(yq '.runs.steps[] | select(.id == "decide") | .env | to_entries | .[] | select(.value | test("token")) | .key' "$action")" ""
check "no checkout keeps its credentials" \
  "$(yq '[.runs.steps[] | select(.uses == "actions/checkout*") | .with.persist-credentials] | unique | join(",")' "$action")" false

checkout "$work/refused"
fetch "$work/refused" another-token
check "a refused token fails nothing, and says so" "$? $(grep -c 'Could not fetch dev; the checks run' "$work/fetch.log")" "0 1"
check "…and the checks run" "$(decide "$work/refused" "packages/apps/console/*")" true

echo "fetched=true" > "$out"
cat > "$work/git" << 'SH'
#!/usr/bin/env bash
[[ "$1" == diff ]] && { echo "fatal: unable to read tree" >&2; exit 128; }
exec "$REAL_GIT" "$@"
SH
mkdir "$work/bin" && mv "$work/git" "$work/bin/git" && chmod +x "$work/bin/git"
REAL_GIT="$(command -v git)"; export REAL_GIT
check "a diff git cannot give is not \"nothing changed\": the checks run" \
  "$(PATH="$work/bin:$PATH" decide "$repo" "packages/apps/console/*")" true

if [[ "$failures" -gt 0 ]]; then echo "$failures case(s) failed."; exit 1; fi
echo "The gate reads a private repository."
