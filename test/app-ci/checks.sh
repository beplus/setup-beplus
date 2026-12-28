#!/usr/bin/env bash
# app-ci.yml's "Checks" step, its own script run on small commands: every check runs and one failure fails the job, one
# at a time or several (`parallel`), with the same summary either way. Needs bash ≥ 5.1 and yq; no network.
#
#   test/app-ci/checks.sh
# shellcheck disable=SC2016 # the commands below are the checks' own text
set -uo pipefail

workflow="$(cd "$(dirname "$0")" && pwd)/../../.github/workflows/app-ci.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
yq '.jobs.checks.steps[] | select(.name == "Checks") | .run' "$workflow" > "$work/step.sh"
mkdir "$work/project"
cd "$work/project" || exit 1

failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; sed 's/^/      /' "$work/out"; failed=1; }
run() { # <parallel> <checks>, as GitHub runs a `run` step
  : > "$work/summary"
  PARALLEL="$1" CHECKS="$2" UIX_CHECK="${UIX:-false}" DIRECTORY=packages/app GITHUB_WORKSPACE="$work" GITHUB_STEP_SUMMARY="$work/summary" \
    bash -e "$work/step.sh" > "$work/out" 2>&1
}
said() { grep -qF -- "$1" "$work/out"; }
table() { grep '^| [✅❌]' "$work/summary" | sed -E 's/[0-9]+s/Ns/'; }

echo "app-ci checks"
[ "$(yq '.on.workflow_call.inputs.parallel.default' "$workflow")" = 1 ] && ok "one at a time by default" || bad "parallel is not 1 by default"

list=$'# a comment\n\n  echo "a | b" | grep b\nfalse\ncat; echo "the input is empty"\ntouch last'
for parallel in 1 2 9; do
  rm -f last
  if run "$parallel" "$list"; then bad "$parallel at a time: a failed check passes"
  elif [ ! -f last ]; then bad "$parallel at a time: a failed check stops the rest"
  elif ! said "::error title=Check failed in packages/app::false exited with 1."; then bad "$parallel at a time: no annotation"
  elif ! said "the input is empty"; then bad "$parallel at a time: a check's output is lost"
  elif ! grep -q "^1 of 4 failed.$" "$work/summary"; then bad "$parallel at a time: the summary does not count it"
  else ok "$parallel at a time: every check runs, and one failure fails the job"; fi
  [ "$parallel" = 1 ] && table > "$work/table"
  if diff "$work/table" <(table) > /dev/null && [ "$(wc -l < "$work/table")" -eq 4 ]; then ok "$parallel at a time: the summary lists them in the order given"; else bad "$parallel at a time: another table: $(table)"; fi
  if run "$parallel" $'true\ntrue\ntrue' && grep -q "^All 3 passed.$" "$work/summary"; then ok "$parallel at a time: all pass"; else bad "$parallel at a time: passing checks fail"; fi
  if run "$parallel" "# nothing"; then bad "$parallel at a time: a list with no command passes"; else ok "$parallel at a time: a list with no command is refused"; fi
done
for parallel in 0 1.5 "" -1 two; do if run "$parallel" true; then bad "parallel: \"$parallel\" is taken"; else ok "parallel: \"$parallel\" is refused"; fi; done

# Each check marks its start and its end; the most that were open at once is how many ran together.
together() {
  : > "$work/marks"
  run "$1" "$(for _ in 1 2 3 4 5; do echo "echo + >> '$work/marks'; sleep 0.4; echo - >> '$work/marks'"; done)" || return 1
  awk '{ n += ($0 == "+") ? 1 : -1; if (n > most) most = n } END { print most }' "$work/marks"
}
for parallel in 1 2 3; do most="$(together "$parallel")"; [ "$most" = "$parallel" ] && ok "$parallel at a time is $parallel at a time" || bad "$parallel at a time ran $most together"; done

# The next one starts when any ends, not when the whole batch does.
rm -f long
run 2 $'sleep 1.5; touch long\ntrue\ntest ! -f long' && ok "a short check makes room while a long one runs" || bad "the third check waited for the first"

# Two logs do not mix, and one with no last newline leaves the next command its own line.
run 2 $'for i in 1 2 3 4; do echo "one $i"; sleep 0.1; done\nfor i in 1 2 3 4; do echo "two $i"; sleep 0.1; done; printf end'
if [ "$(grep -oE '^(one|two) [0-9]' "$work/out" | cut -d' ' -f1 | uniq | wc -l)" -eq 2 ]; then ok "each check's log is in one piece"; else bad "the logs are mixed"; fi
if [ "$(grep -c '^::endgroup::$' "$work/out")" -eq 2 ]; then ok "each log's group is closed"; else bad "a log swallowed the end of its group"; fi

# Cancelled or out of time: GitHub interrupts the step.
: > "$work/summary"
PARALLEL=2 CHECKS=$'echo half way; sleep 20\nsleep 20' UIX_CHECK=false DIRECTORY=packages/app GITHUB_STEP_SUMMARY="$work/summary" bash -e "$work/step.sh" > "$work/out" 2>&1 &
step=$!
sleep 1; kill -TERM "$step"; wait "$step"; rc=$?
if [ "$rc" -ne 0 ] && said "half way" && said "was still running after"; then ok "a run that is stopped prints what the unfinished checks said"; else bad "a stopped run (exit $rc) loses the unfinished checks' logs"; fi

stopped_memory="$(grep -cE '^::warning::The checks were stopped after [0-9]+s\. At most [0-9.]+ of [0-9.]+ GB' "$work/out")"

# uix-check is the first check, and fails where the project has none.
if UIX=true run 2 true; then bad "a missing uix-check passes"; elif said "has no node_modules/.bin/uix-check" && [ "$(table | head -1 | grep -c uix-check)" -eq 1 ]; then ok "a missing uix-check fails, first in the list"; else bad "a missing uix-check is not reported"; fi

if [ -r /proc/meminfo ]; then run 2 "sleep 1" && grep -qE "At most [0-9.]+ of [0-9.]+ GB of memory was in use" "$work/summary" && [ "$stopped_memory" = 1 ] && ok "the summary, and a stopped run, say how much memory was in use" || bad "the summary, or a stopped run, does not say how much memory was in use"; fi

exit "$failed"
