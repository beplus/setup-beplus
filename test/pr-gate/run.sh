#!/usr/bin/env bash
# The PR gate's scripts (pr-gate/action.yml: `stack`, `decide`; `pins` in pins.sh, `fetch` in private.sh), run
# against a fake `gh` and a throwaway git repository. Needs bash ≥ 4, git, node and yq. Rush's impact is not run here
# (it needs a Rush repository); the paths, `always` and the fail-open answers are.
#
#   test/pr-gate/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../../pr-gate/action.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

yq '.runs.steps[] | select(.id == "stack") | .run' "$action" > "$work/stack.sh"
yq '.runs.steps[] | select(.id == "decide") | .run' "$action" > "$work/decide.sh"
always="$(yq '.inputs.always.default' "$action")"

# A fake gh: `pulls?base=<b>` answers the PRs based on <b>, `pulls?head=<owner>:<h>` the PR
# whose head is <h>, from $work/prs (number base head repo [draft] per line; draft defaults to
# false). FAIL_GH makes it fail; FAIL_HEAD=<h> fails every lookup of <h>, and with
# FAIL_ONCE=<file> only the first. A PR's head commit is `sha-<h>`, and `compare/<a>...<b>` answers
# "ahead" (b holds a), or "diverged" when $BEHIND names b's branch (with BEHIND_ONCE=<file>, only the first time), or
# fails with FAIL_COMPARE.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
[[ -n "${FAIL_GH:-}" ]] && { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
base="" head="" jq="" compare=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -f) case "$2" in base=*) base="${2#base=}" ;; head=*) head="${2#*:}" ;; esac; shift 2 ;;
    --jq) jq="$2"; shift 2 ;;
    repos/*/compare/*) compare="${1##*...sha-}"; shift ;;
    *) shift ;;
  esac
done
if [[ -n "${FAIL_HEAD:-}" && "$head" == "$FAIL_HEAD" ]] && { [[ -z "${FAIL_ONCE:-}" ]] || [[ ! -e "$FAIL_ONCE" ]]; }; then
  [[ -z "${FAIL_ONCE:-}" ]] || touch "$FAIL_ONCE"
  echo "HTTP 502: Bad Gateway" >&2; exit 1
fi
if [[ -n "$compare" ]]; then
  [[ -z "${FAIL_COMPARE:-}" ]] || { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
  status=ahead
  if [[ " ${BEHIND:-} " == *" $compare "* && ! -e "${BEHIND_ONCE:-/nonexistent}" ]]; then
    status=diverged; [[ -z "${BEHIND_ONCE:-}" ]] || touch "$BEHIND_ONCE"
  fi
  printf '{"status":"%s"}' "$status" | jq -r "$jq"; exit
fi
json="["
sep=""
while read -r n b h r d; do
  [[ -z "$n" ]] && continue
  if { [[ -n "$base" && "$b" == "$base" ]] || [[ -n "$head" && "$h" == "$head" ]]; }; then
    json+="$sep{\"number\":$n,\"draft\":${d:-false},\"base\":{\"ref\":\"$b\"},\"head\":{\"ref\":\"$h\",\"sha\":\"sha-$h\",\"repo\":{\"full_name\":\"$r\"}}}"
    sep=","
  fi
done < "$PRS"
json+="]"
printf '%s' "$json" | jq -r "$jq"
EOF
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" PRS="$work/prs"
# What the action hands the step: `base-branches`, `pins-base` and the repository's default branch.
bases="$(yq '.inputs.base-branches.default + " " + .inputs.pins-base.default' "$action") trunk"
export BASES="$bases"
# The wait before a PR above that does not hold this one is asked for again.
export SETTLE_SECONDS=0
# The steps run as GitHub runs `shell: bash`: with -e and pipefail.

failures=0
has() { # <case> <key> <wanted substring> <outputs file>
  local got
  got="$(sed -n "s/^$2=//p" "$4" | tail -n 1)"
  if [[ "$got" == *"$3"* ]]; then echo "✓ $1 ($2 has \"$3\")"; else echo "✗ $1: $2 is \"$got\", want it to have \"$3\""; failures=$((failures + 1)); fi
}
expect() { # <case> <key> <want> <outputs file>
  local got
  got="$(sed -n "s/^$2=//p" "$4" | tail -n 1)"
  if [[ "$got" == "$3" ]]; then echo "✓ $1 ($2=$got)"; else echo "✗ $1: $2 is \"$got\", want \"$3\""; failures=$((failures + 1)); fi
}

stack() { # <case> <draft> <head> <base> <want decided> <want run|root> [head repo]
  local out="$work/out"
  : > "$out"
  GITHUB_OUTPUT="$out" EVENT=pull_request REPO=o/r OWNER=o DRAFT="$2" NUMBER=9 HEAD_REF="$3" \
    HEAD_SHA="sha-$3" HEAD_REPO="${7:-o/r}" BASE_REF="$4" STACK=top-only bash -eo pipefail "$work/stack.sh" > /dev/null 2>&1
  expect "$1" decided "$5" "$out"
  if [[ "$5" == true ]]; then expect "$1" run "$6" "$out"; else expect "$1" root "$6" "$out"; fi
}

# The stack: #1 dev <- a, #2 a <- b, #3 b <- c (the top); #4 dev <- x, alone; #5 a fork's PR.
# Drafts above (bepluscloud/ai#885 merged untested under draft #886):
#   #6 dev <- p, ready, with only the draft #7 p <- q above it;
#   #8 dev <- r, ready, the draft #10 r <- s, and the ready #11 s <- t on top;
#   #12 dev <- u, ready, the drafts #13 u <- v and #14 v <- w above it;
#   #15 dev <- y, ready, with the draft #16 and the ready #17 both based on y.
cat > "$PRS" << 'EOF'
1 dev a o/r
2 a b o/r
3 b c o/r
4 dev x o/r
5 dev c fork/r
6 dev p o/r false
7 p q o/r true
8 dev r o/r false
10 r s o/r true
11 s t o/r false
12 dev u o/r false
13 u v o/r true
14 v w o/r true
15 dev y o/r false
16 y y1 o/r true
17 y y2 o/r false
EOF

stack "a draft runs nothing" true c b true false
stack "the bottom of a stack skips" false a dev true false
stack "the middle of a stack skips" false b a true false
has "…and its reason names the PR above" reason "#3 is based on #9's branch" "$work/out"
stack "the top of a stack runs, from dev" false c b false dev
stack "a PR alone runs, from dev" false x dev false dev
stack "a fork's PR is never below another" false c dev false dev fork/r
stack "a ready PR beside a draft above covers it" false y dev true false
has "…and its reason names the ready one" reason "#17 is based on #9's branch" "$work/out"

stack "a PR with only a draft above runs its own checks" false p dev false dev
expect "…and names the draft" drafts "#7" "$work/out"
stack "the draft above it runs nothing" true q p true false
stack "a PR with two drafts above runs its own checks" false u dev false dev
expect "…and names both" drafts "#13, #14" "$work/out"

stack "a PR below a draft below a ready top skips" false r dev true false
has "…and its reason names the top past the draft" reason "#11 (ready) is above #9 in its stack, past the draft #10" "$work/out"
stack "the draft in the middle runs nothing" true s r true false
stack "the ready top past a draft runs, from dev" false t s false dev

# A PR is covered only by one whose head holds its head: b was pushed after c, or c never held b.
BEHIND=c stack "a PR whose new commit the top does not hold runs its own checks" false b a false dev
expect "…and names the one above" behind "#3" "$work/out"
BEHIND=t stack "the same past a draft" false r dev false dev
expect "…and names it" behind "#11" "$work/out"
BEHIND=c BEHIND_ONCE="$work/behind-once" stack "a stack pushed bottom first: the top holds it when asked again" false b a true false
[[ -e "$work/behind-once" ]] || { echo "✗ …the top was never behind"; failures=$((failures + 1)); }
BEHIND=b stack "a PR two below: the ready one on it decides" false a dev false dev
FAIL_COMPARE=1 stack "GitHub not saying whether the top holds it fails open" false b a false dev
expect "…and is no PR's \"behind\"" behind "" "$work/out"

out="$work/out"; : > "$out"
GITHUB_OUTPUT="$out" EVENT=push bash -eo pipefail "$work/stack.sh" > /dev/null 2>&1
expect "a push runs" run true "$out"

: > "$out"
FAIL_GH=1 GITHUB_OUTPUT="$out" EVENT=pull_request REPO=o/r OWNER=o DRAFT=false NUMBER=1 HEAD_REF=a \
  HEAD_SHA=sha-a HEAD_REPO=o/r BASE_REF=dev STACK=top-only bash -eo pipefail "$work/stack.sh" > /dev/null 2>&1
expect "GitHub refusing the list fails open" decided false "$out"

expect "…and takes the PR's base as the root" root dev "$out"

# The walk down to the root (PG-D4). A stack of PRs, one per line: dev <- t1 <- t2 … <- t<n>.
tower() { local i; echo "101 dev t1 o/r"; for ((i = 2; i <= $1; i++)); do echo "$((100 + i)) t$((i - 1)) t$i o/r"; done; }
refuses() { # <case> <head> <base> <wanted substring of the error>
  local log status
  : > "$out"
  log="$(GITHUB_OUTPUT="$out" EVENT=pull_request REPO=o/r OWNER=o DRAFT=false NUMBER=9 HEAD_REF="$2" RETRY_SECONDS=0 \
    HEAD_SHA="sha-$2" HEAD_REPO=o/r BASE_REF="$3" STACK=top-only bash -eo pipefail "$work/stack.sh" 2>&1)"
  status=$?
  if [[ $status -ne 0 && "$log" == *"::error"*"$4"* && -z "$(sed -n '/^root=/p' "$out")" ]]; then
    echo "✓ $1 (exit $status, no root, \"$4\")"
  else
    echo "✗ $1: exit $status, root \"$(sed -n 's/^root=//p' "$out")\", log: $log"; failures=$((failures + 1))
  fi
}

tower 22 > "$PRS"
stack "the top of 22 PRs finds dev (beplus/worker#28)" false t22 t21 false dev
tower 101 > "$PRS"
stack "the top of a stack at the limit finds dev" false t101 t100 false dev
tower 102 > "$PRS"
refuses "a stack past the limit is refused" t102 t101 "more than 100 PRs are below it"

tower 5 > "$PRS"
FAIL_HEAD=t2 refuses "a lookup failing part way is refused" t5 t4 "GitHub did not answer for the PR below t2 (HTTP 502"
FAIL_HEAD=t4 refuses "the first lookup failing is refused too" t5 t4 "GitHub did not answer for the PR below t4 (HTTP 502"
export FAIL_HEAD=t2 FAIL_ONCE="$work/failed-once" RETRY_SECONDS=0
stack "a lookup failing once is asked again" false t5 t4 false dev
[[ -e "$FAIL_ONCE" ]] || { echo "✗ …the lookup never failed"; failures=$((failures + 1)); }
unset FAIL_HEAD FAIL_ONCE RETRY_SECONDS

printf '%s\n' "1 k3 k1 o/r" "2 k1 k2 o/r" "3 k2 k3 o/r" "4 k3 top o/r" > "$PRS"
refuses "bases in a circle are refused" top k3 "go round in a circle"

# A base branch is the floor: a release PR (dev -> main) with stacks on dev moves no stack's root, and is in no stack.
cat > "$PRS" << 'EOF'
1 main dev o/r
2 dev a o/r
3 a b o/r
4 prod stage o/r
5 stage hotfix o/r
6 main trunk o/r
7 trunk z o/r
EOF
stack "an open dev -> main leaves a stack's root at dev" false b a false dev
stack "…and a lone PR's" false x dev false dev
stack "an open stage -> prod leaves a hotfix's root at stage" false hotfix stage false stage
stack "the repository's default branch is a floor too" false z trunk false trunk
stack "the release PR itself runs: the PRs into dev are not above it" false dev main false main
cat >> "$PRS" << 'EOF'
8 _versions/v2.53.0 feature o/r
9 _versions/v2.54.0 other o/r
10 main _versions/v2.54.0 o/r
EOF
stack "a PR into a release branch: that branch is its root" false feature _versions/v2.53.0 false _versions/v2.53.0
stack "…and with the release branch's own PR open, that one's base" false other _versions/v2.54.0 false main
stack "the release branch's PR is covered by a ready one that holds its head" false _versions/v2.54.0 main true false
BASES="dev trunk" stack "a caller's own base branches decide" false hotfix stage false prod

# Decide: a repository whose dev has one commit, and a stack two commits ahead of it.
repo="$work/repo"
git init -q -b dev "$repo"
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m root
git -C "$repo" update-ref refs/remotes/origin/dev HEAD
git -C "$repo" checkout -q -b c
mkdir -p "$repo/packages/apps/desktop" "$repo/.github/workflows"
echo a > "$repo/packages/apps/desktop/main.ts"
git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m desktop
head_sha="$(git -C "$repo" rev-parse HEAD)"

decide() { # <case> <projects> <paths> <want run>
  : > "$out"
  (cd "$repo" && GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null DECIDED=false FETCHED="${FETCHED-true}" ROOT=dev NUMBER=9 \
    HEAD_SHA="$head_sha" PROJECTS="$2" PATHS="$3" ALWAYS="$always" bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1)
  expect "$1" run "$4" "$out"
}

decide "the top with no project or path runs" "" "" true
: > "$out"
(cd "$repo" && GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null DECIDED=false ROOT=dev NUMBER=6 DRAFTS="#7" \
  HEAD_SHA="$head_sha" PROJECTS="" PATHS="" ALWAYS="$always" bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1)
expect "a PR with only drafts above runs" run true "$out"
has "…and says why" reason "Only drafts are above #6 (#7)" "$out"
decide "a path the stack changes runs" "" "packages/apps/desktop/*" true
decide "a path the stack does not change skips" "" "packages/apps/console/*" false
FETCHED="" decide "a root that could not be fetched fails open" "" "packages/apps/console/*" true
decide "projects with no rush.json fail open" "@x/console" "" true

echo b > "$repo/.github/workflows/ci.yml"
git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m workflow
head_sha="$(git -C "$repo" rev-parse HEAD)"
decide "a workflow change runs whatever the paths" "" "packages/apps/console/*" true

: > "$out"
(cd "$repo" && GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null DECIDED=false ROOT=dev NUMBER=6 BEHIND="#7" \
  HEAD_SHA="$head_sha" PROJECTS="" PATHS="" ALWAYS="$always" bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1)
expect "a PR the one above does not hold runs" run true "$out"
has "…and says why" reason "#7 is above #6 but does not hold its head ${head_sha:0:8}" "$out"

# A name git would quote: not plain ASCII, or with a quote or a line break in it.
git -C "$repo" checkout -q -b names dev
mkdir -p "$repo/packages/data/migrations" "$repo/docs"
echo a > "$repo/packages/data/migrations/2026é.sql"
git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m accent
head_sha="$(git -C "$repo" rev-parse HEAD)"
decide "a changed file with an accent in its name matches its glob" "" "packages/data/*" true
has "…and the reason names it" reason "2026é.sql" "$out"
git -C "$repo" checkout -q -b quoted dev
echo a > "$repo/docs/a \"b\".md"; echo a > "$repo/docs/a"$'\t'"b.md"; echo a > "$repo/docs/x"$'\n'"run=false"
git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m quotes
head_sha="$(git -C "$repo" rev-parse HEAD)"
decide "a changed file with a quote in its name does too" "" 'docs/a "b".md' true
decide "…and one with a tab" "" $'docs/a\tb.md' true
decide "a line break in a name writes no second answer" "" "docs/x*" true
[[ "$(grep -c '^run=' "$out")" == 1 ]] && echo "✓ …one run= line" || { echo "✗ …$(grep -c '^run=' "$out") run= lines"; failures=$((failures + 1)); }

# What every install reads runs everything.
for file in common/config/rush/.pnpmfile.cjs common/autoinstallers/rush-lint/package.json; do
  git -C "$repo" checkout -q -B config dev
  mkdir -p "$repo/$(dirname "$file")"; echo a > "$repo/$file"
  git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m config
  head_sha="$(git -C "$repo" rev-parse HEAD)"
  decide "$file runs whatever the paths" "" "packages/apps/console/*" true
done

: > "$out"
GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null DECIDED=true RUN=false REASON=draft bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1
expect "an answer the stack step gave stands" run false "$out"

# One gate for many checks (`checks`): each has its own answer. A fake Rush says what the stack impacts, and counts how often
# it is asked.
git -C "$repo" checkout -q -B many dev
mkdir -p "$repo/packages/data/api" "$repo/common/scripts"
echo a > "$repo/packages/data/api/model.smithy"
git -C "$repo" add -A && git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m api
head_sha="$(git -C "$repo" rev-parse HEAD)"
echo '{}' > "$repo/rush.json"
cat > "$repo/common/scripts/install-run-rush.js" << 'EOF'
require("fs").appendFileSync(process.env.ASKED, "asked\n");
if (process.env.FAIL_RUSH) process.exit(1);
console.log("Rush 5\n" + JSON.stringify({ projects: [{ name: "@x/api" }, { name: "@x/service" }] }, null, 2));
EOF
many='{"service":{"projects":"@x/service @x/other"},"desktop":{"projects":"@x/desktop"},"api":{"paths":"packages/data/api/*\nother/*"},"db":{"paths":"packages/data/database/*"},"every-top":{}}'
checks() { # <case> <checks> <want: name=run …> [<projects>]
  local got status=0
  : > "$out"; : > "$work/asked"
  (cd "$repo" && ASKED="$work/asked" GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$work/summary" DECIDED="${DECIDED-false}" RUN="${RUN-}" REASON=why FETCHED="${FETCHED-true}" \
    ROOT=dev TOP="${TOP-true}" NUMBER=9 HEAD_SHA="$head_sha" PROJECTS="${4:-}" PATHS="" CHECKS="$2" ALWAYS="$always" bash -eo pipefail "$work/decide.sh" > /dev/null 2>&1) || status=$?
  got="$(sed -n 's/^checks=//p' "$out" | jq -r 'to_entries | map("\(.key)=\(.value.run)") | join(" ")' 2>/dev/null)"
  [[ "$status" == 0 ]] || got=refused
  if [[ "$got" == "$3" ]]; then echo "✓ $1 ($got)"; else echo "✗ $1: \"$got\", want \"$3\""; failures=$((failures + 1)); fi
}
: > "$work/summary"
checks "each check has its own answer" "$many" "service=true desktop=false api=true db=false every-top=true"
expect "…and the whole runs" run true "$out"
[[ "$(wc -l < "$work/asked")" -eq 1 ]] && echo "✓ …and Rush is asked once" || { echo "✗ …Rush was asked $(wc -l < "$work/asked") times"; failures=$((failures + 1)); }
[[ "$(sed -n 's/^checks=//p' "$out" | jq -c .service)" == '{"run":"true","root":"dev","top":"true"}' ]] && echo "✓ …with the root and the top" || { echo "✗ …without the root and the top"; failures=$((failures + 1)); }
grep -q '^- \*\*desktop\*\* skips: ' "$work/summary" && echo "✓ …and the summary says why, check by check" || { echo "✗ …the summary has no line for a check"; failures=$((failures + 1)); }
checks "none runs when the stack changes nothing they read" '{"desktop":{"projects":"@x/desktop"},"db":{"paths":"db/*"}}' "desktop=false db=false"
expect "…and the whole does not" run false "$out"
checks "paths alone never ask Rush" '{"db":{"paths":"db/*"}}' "db=false"
[[ ! -s "$work/asked" ]] && echo "✓ …it was not asked" || { echo "✗ …it was asked"; failures=$((failures + 1)); }
FAIL_RUSH=1 checks "a Rush that cannot answer runs the checks that need it, and no other" "$many" "service=true desktop=true api=true db=false every-top=true"
FETCHED="" checks "a root that could not be fetched runs them all" "$many" "service=true desktop=true api=true db=true every-top=true"
DECIDED=true RUN=false TOP=false checks "a draft, or a PR the top covers, runs none" "$many" "service=false desktop=false api=false db=false every-top=false"
DECIDED=true RUN=true TOP=false checks "an event that is no pull request runs them all" "$many" "service=true desktop=true api=true db=true every-top=true"
checks "a list is refused" '["service"]' refused
checks "no checks at all are refused" '{}' refused
checks "an unknown key is refused" '{"db":{"path":"db/*"}}' refused
checks "a name that is no plain word is refused" '{"a b":{}}' refused
checks "projects beside checks are refused" "$many" refused "@x/service"
git -C "$repo" clean -qfd; git -C "$repo" checkout -q .

# The prerelease-pin check (AR-D14) has its own cases.
echo
"$here/pins.sh" || failures=$((failures + 1))

# The gate in a private repository: the fetch of the root, with the job's token.
echo
"$here/private.sh" || failures=$((failures + 1))

if [[ "$failures" -gt 0 ]]; then
  echo "$failures case(s) failed."
  exit 1
fi
echo "All cases passed."
