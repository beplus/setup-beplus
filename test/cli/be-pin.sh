#!/usr/bin/env bash
# The `cli` action's "Install @beplus/be" step (bepluscloud security CI-10), run as the action runs it:
# `be` comes from the pinned commit of beplus/be and is installed only when its sha256 is the pinned
# one. Needs bash, curl, yq and network access to raw.githubusercontent.com.
#
#   test/cli/be-pin.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../../cli/action.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

step='.runs.steps[] | select(.name == "Install @beplus/be")'
yq "$step | .run" "$action" > "$work/install.sh"
commit="$(yq "$step | .env.BE_COMMIT" "$action")"
sha256="$(yq "$step | .env.BE_SHA256" "$action")"

failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; failed=1; }

echo "Install @beplus/be"

# The pin is a full commit and a full sha256, and nothing is read from a branch.
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] && ok "BE_COMMIT is a full commit ($commit)" || bad "BE_COMMIT is not a full commit: '$commit'"
[[ "$sha256" =~ ^[0-9a-f]{64}$ ]] && ok "BE_SHA256 is a full sha256" || bad "BE_SHA256 is not a full sha256: '$sha256'"
if grep -Eq 'beplus/be/(main|dev)/|install\.sh|\| *bash' "$work/install.sh"; then
  bad "the step still reads beplus/be from a branch or pipes a script into bash"
else
  ok "the step reads only the pinned commit and runs no downloaded script"
fi

# The pinned be installs, executable, with the pinned checksum.
if BE_PREFIX="$work/good" BE_COMMIT="$commit" BE_SHA256="$sha256" bash "$work/install.sh" > "$work/good.log" 2>&1 \
  && [ -x "$work/good/bin/be" ] && [ "$(shasum -a 256 "$work/good/bin/be" | cut -d' ' -f1)" = "$sha256" ]; then
  ok "the pinned be is installed"
else
  bad "the pinned be was not installed:"; sed 's/^/      /' "$work/good.log"
fi

# A checksum that does not match installs nothing and fails the step.
if BE_PREFIX="$work/bad" BE_COMMIT="$commit" BE_SHA256="$(printf '0%.0s' {1..64})" bash "$work/install.sh" > "$work/bad.log" 2>&1; then
  bad "a wrong checksum passed"
elif [ -e "$work/bad/bin/be" ]; then
  bad "a wrong checksum still installed be"
elif grep -q '::error title=beplus/be::' "$work/bad.log"; then
  ok "a wrong checksum fails and installs nothing"
else
  bad "a wrong checksum failed without the annotation:"; sed 's/^/      /' "$work/bad.log"
fi

exit "$failed"
