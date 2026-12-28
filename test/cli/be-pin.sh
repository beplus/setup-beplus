#!/usr/bin/env bash
# The `cli` action's "Install @beplus/be" step (bepluscloud security CI-10), run as the action runs it:
# `be` comes from the pinned commit of beplus/be and is installed only when its sha256 is the pinned
# one, and a GitHub that answers 503 for a while is asked again. Needs bash, curl, node, yq and
# network access to raw.githubusercontent.com.
#
#   test/cli/be-pin.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../../cli/action.yml"
work="$(mktemp -d)"
server=""
trap '[ -z "$server" ] || kill "$server" 2> /dev/null; rm -rf "$work"' EXIT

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

# GitHub answering 503 for a while is waited out. The step's own curl, sent to a server here that
# answers 503 four times (15 s; curl's three retries gave up after 7) and then serves the pinned be.
mkdir -p "$work/shim"
cat > "$work/server.mjs" <<'NODE'
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
const [be, log, portFile] = process.argv.slice(2);
let asked = 0;
const server = createServer((_, res) => {
  asked += 1;
  const code = asked <= 4 ? 503 : 200;
  appendFileSync(log, `${code}\n`);
  res.writeHead(code).end(code === 200 ? readFileSync(be) : "Service Unavailable");
});
server.listen(0, "127.0.0.1", () => writeFileSync(portFile, String(server.address().port)));
NODE
if [ -x "$work/good/bin/be" ]; then
  node "$work/server.mjs" "$work/good/bin/be" "$work/asked" "$work/port" &
  server=$!
  for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
  cat > "$work/shim/curl" <<SHIM
#!/usr/bin/env bash
args=()
for a in "\$@"; do args+=("\${a/#https:\/\/raw.githubusercontent.com/http://127.0.0.1:$(cat "$work/port")}"); done
exec "$(command -v curl)" "\${args[@]}"
SHIM
  chmod +x "$work/shim/curl"
  if PATH="$work/shim:$PATH" BE_PREFIX="$work/flaky" BE_COMMIT="$commit" BE_SHA256="$sha256" bash "$work/install.sh" > "$work/flaky.log" 2>&1 \
    && [ -x "$work/flaky/bin/be" ] && [ "$(tr '\n' ' ' < "$work/asked")" = "503 503 503 503 200 " ]; then
    ok "four 503s in a row are waited out"
  else
    bad "four 503s in a row failed the step (answered: $(tr '\n' ' ' < "$work/asked")):"; sed 's/^/      /' "$work/flaky.log"
  fi
else
  bad "no pinned be to serve, so the 503s were not tried"
fi

exit "$failed"
