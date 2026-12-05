#!/usr/bin/env bash
# Every action the shared workflows and actions use is pinned by commit (bepluscloud security CI-10): a
# tag can be moved to other code, a commit cannot. The version is the line's comment, for people and
# for Dependabot. Allowed without a commit: this repository's own actions (./… and
# beplus/setup-beplus/…, which callers pin by its major tag) and docker:// images by digest.
#
#   test/pins.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
failed=0
while IFS= read -r line; do
  file="${line%%:*}"; rest="${line#*:}"; n="${rest%%:*}"; text="${rest#*:}"
  ref="$(sed -E 's/^[[:space:]]*(- )?uses:[[:space:]]*//; s/[[:space:]]+#.*$//' <<< "$text" | tr -d "\"'")"
  case "$ref" in
    ./* | beplus/setup-beplus/* | docker://*@sha256:*) continue ;;
  esac
  if [[ "$ref" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}$ ]] && [[ "$text" =~ \#\ v[0-9] ]]; then continue; fi
  echo "  ✗ $file:$n: $ref is not pinned by commit with its version as a comment"
  failed=1
done < <(grep -nE '^[[:space:]]*(- )?uses:' .github/workflows/*.yml ./*/action.yml | sed -E 's#^\./##')

[ "$failed" -eq 0 ] && echo "  ✓ every action is pinned by commit"
exit "$failed"
