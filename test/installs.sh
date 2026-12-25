#!/usr/bin/env bash
# What this repository's composite actions install with npm, held to four rules (hardening P-1, C-4): an exact
# version, no install script but the ones named, @beplus from the private registry and never registry.npmjs.org, and
# nothing installed once the job has AWS credentials. Each step runs as the action runs it, against an `npm` and a
# `beplus` that only write down what they were asked. Needs bash and yq; no network.
#
#   test/installs.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; [ -f "$work/out" ] && sed 's/^/      /' "$work/out"; failed=1; }

mkdir -p "$work/bin" "$work/home"
npmrc="$work/home/.npmrc"
cat > "$work/bin/npm" <<'NPM'
#!/usr/bin/env bash
echo "npm $*" >> "$CALLS"
case "$1 ${2:-}" in
  "config get") echo "${MAPPED:-undefined}" ;;
  "root -g") echo "$GLOBAL" ;;
  rebuild*) [ -z "${REBUILD_FAILS:-}" ] || [[ "${!#}" != $REBUILD_FAILS ]] ;;
esac
NPM
cat > "$work/bin/beplus" <<'BEPLUS'
#!/usr/bin/env bash
echo "beplus $*" >> "$CALLS"
exit "${BEPLUS_EXIT:-0}"
BEPLUS
chmod +x "$work/bin/npm" "$work/bin/beplus"

# What a global install of beplus Provisioning leaves: two Lambdas without their bundles.
modules="$work/global/@beplus/provisioning/node_modules"
mkdir -p "$modules/@beplus-serverless/aws_provisioning-dynamodb-stream/dist" "$modules/@beplus-serverless/mobile_integration" "$modules/uuid"

# run <action> <step name> [VAR=value …]: the step's own shell, with its `env` (an expression is empty, as an input
# nobody passed), then the given values.
run() {
  local action="$1" step="$2" file="$work/step.sh"; shift 2
  STEP="$step" yq '.runs.steps[] | select(.name == strenv(STEP) or .id == strenv(STEP)) | .run' "$action/action.yml" > "$file"
  local literal=()
  while IFS= read -r pair; do [ -n "$pair" ] && literal+=("$pair"); done < <(
    STEP="$step" yq '.runs.steps[] | select(.name == strenv(STEP) or .id == strenv(STEP)) | .env // {} | to_entries | .[] | .key + "=" + (.value | sub("^\$\{\{.*", ""))' "$action/action.yml")
  : > "$work/calls"
  # `env -i`: nothing of this shell's (a token, a registry) reaches the step.
  env -i PATH="$work/bin:$PATH" HOME="$work/home" CALLS="$work/calls" GLOBAL="$work/global" RUNNER_TEMP="$work" \
    ${literal[@]+"${literal[@]}"} "$@" bash "$file" > "$work/out" 2>&1
}
asked() { grep -qE -- "$1" "$work/calls"; }
private=MAPPED=https://npm.beplus.cloud/

echo "cli: beplus npm auth"
if run cli "beplus npm auth" BE_NPM_TARGET=beplus.cloud BE_NPM_TOKEN=x && asked '^beplus npm auth$'; then ok "a target and a token authenticate"; else bad "a target and a token did not authenticate"; fi
for case in "BE_NPM_TOKEN|BE_NPM_TARGET=example.com|BE_NPM_TOKEN=|example.com" "BE_NPM_TARGET|BE_NPM_TOKEN=x|BE_NPM_TARGET=|beplus.cloud" "BE_NPM_TARGET BE_NPM_TOKEN|A=|B=|beplus.cloud"; do
  IFS='|' read -r missing one two host <<< "$case"
  rm -f "$npmrc"
  if ! run cli "beplus npm auth" "$one" "$two"; then bad "an empty $missing failed a job that may install nothing private"
  elif asked '^beplus'; then bad "an empty $missing still ran beplus npm auth"
  elif ! grep -q "::warning title=beplus npm auth::$missing did not reach" "$work/out"; then bad "an empty $missing passed without saying so"
  elif [ "$(grep -cE "^@beplus[a-z-]*:registry=https://npm\.$host/$" "$npmrc")" != 9 ]; then bad "an empty $missing left a private scope unmapped"
  else ok "an empty $missing warns, and maps the private scopes to npm.$host with no token"; fi
  if run cli "beplus npm auth" "$one" "$two" PLUGINS=$'other@1.0.0\n@beplus/cli-plugin-electron@0.1.0'; then bad "an empty $missing passed with a @beplus plugin to install"
  elif grep -q "::error title=beplus npm auth::$missing did not reach" "$work/out"; then ok "and fails with a @beplus plugin to install"
  else bad "an empty $missing failed without saying so"; fi
done
printf 'fund=false\n@beplus:registry=https://mapped.example/' > "$npmrc"
if run cli "beplus npm auth" && run cli "beplus npm auth" && [ "$(grep -c '^@beplus:registry=' "$npmrc")" = 1 ] && grep -qx '@beplus:registry=https://mapped.example/' "$npmrc" && [ "$(wc -l < "$npmrc" | tr -d ' ')" = 10 ]; then
  ok "a scope already mapped stays as it is, and a second run adds nothing"
else bad "$npmrc is not as it must be: $(cat "$npmrc")"; fi
rm -f "$npmrc"

echo "cli: Install beplus CLI plugins"
for mapped in "" https://registry.npmjs.org/; do
  if run cli "Install beplus CLI plugins" PLUGINS=@beplus/cli-plugin-electron@0.1.0 MAPPED="$mapped"; then bad "a @beplus plugin passed with @beplus mapped to '$mapped'"
  elif asked '^beplus'; then bad "a @beplus plugin was installed with @beplus mapped to '$mapped'"
  else ok "a @beplus plugin is refused with @beplus mapped to '${mapped:-nothing}'"; fi
done
run cli "Install beplus CLI plugins" PLUGINS=@beplus/cli-plugin-electron@0.1.0 "$private" BEPLUS_EXIT=1
if asked '^beplus plugin install @beplus/cli-plugin-electron@0\.1\.0'; then ok "and asked for with the private registry mapped"; else bad "a @beplus plugin was not asked for with the private registry mapped"; fi

echo "change: @beplus/change-tools"
for mapped in "" https://registry.npmjs.org/ http://npm.beplus.cloud/; do
  if run change run COMMAND=install MAPPED="$mapped"; then bad "passed with @beplus mapped to '$mapped'"
  elif asked '^npm install'; then bad "installed with @beplus mapped to '$mapped'"
  else ok "refused with @beplus mapped to '${mapped:-nothing}'"; fi
done
if run change run COMMAND=install "$private" && asked '^npm install .*--ignore-scripts .*--@beplus:registry=https://npm\.beplus\.cloud/ .*@beplus/change-tools@[0-9]+\.[0-9]+\.[0-9]+ zod@[0-9]+\.[0-9]+\.[0-9]+$'; then
  ok "exact versions of the tool and of zod, no scripts, the private registry"
else bad "the install is not as it must be: $(grep '^npm install' "$work/calls")"; fi

echo "provisioning"
step="Install beplus Provisioning packages"
for mapped in "" https://registry.npmjs.org/ https://registry.npmjs.org; do
  if run provisioning "$step" MAPPED="$mapped"; then bad "passed with @beplus mapped to '$mapped'"
  elif asked '^npm install'; then bad "installed with @beplus mapped to '$mapped'"
  else ok "refused with @beplus mapped to '${mapped:-nothing}'"; fi
done
for version in latest ^0.327.0 "0.327.0 evil" 0.327; do
  if run provisioning "$step" "$private" INPUT_VERSION="$version"; then bad "version '$version' passed"
  elif asked '^npm install'; then bad "version '$version' was installed"
  else ok "version '$version' is refused"; fi
done
if run provisioning "$step" "$private" && asked '^npm install -g --ignore-scripts --@beplus:registry=https://npm\.beplus\.cloud/ .*@beplus/provisioning@[0-9]+\.[0-9]+\.[0-9]+$'; then
  ok "an exact version by default, no scripts, the private registry"
else bad "the install is not as it must be: $(grep '^npm install' "$work/calls")"; fi
if [ "$(grep -c '^npm rebuild' "$work/calls")" = 2 ] && asked '^npm rebuild -g --ignore-scripts=false @beplus-serverless/aws_provisioning-dynamodb-stream$'; then
  ok "only the @beplus-serverless Lambdas run their install script"
else bad "not only the Lambdas ran a script: $(grep '^npm rebuild' "$work/calls")"; fi
if run provisioning "$step" "$private" INPUT_VERSION=0.300.1 PLUGIN_MOBILE_ENABLED=true && asked '@beplus/provisioning@0\.300\.1 @beplus/provisioning-plugin-mobile@0\.300\.1$'; then
  ok "a caller's version is used, for the Mobile plugin too"
else bad "a caller's version was not used"; fi
if run provisioning "$step" "$private" REBUILD_FAILS='*dynamodb-stream'; then bad "a Lambda without its bundle passed"
elif ! grep -q "::error title=beplus Provisioning::Could not bundle" "$work/out"; then bad "a Lambda without its bundle failed without saying so"
else ok "a Lambda that cannot be bundled fails the step"; fi
if run provisioning "$step" "$private" REBUILD_FAILS='*mobile_integration'; then ok "the Mobile plugin's does not while the plugin is off"; else bad "the Mobile plugin's Lambda failed the step with the plugin off"; fi
if run provisioning "$step" "$private" REBUILD_FAILS='*mobile_integration' PLUGIN_MOBILE_ENABLED=1; then bad "the Mobile plugin's Lambda passed without its bundle, with the plugin on"; else ok "and does once it is on"; fi

rm -f "$work/out"
echo "every action"
for file in ./*/action.yml; do
  # The first step that takes AWS credentials, and the last that installs something global: never in that order.
  credentials="$(yq '.runs.steps | to_entries | .[] | select(.value.uses // "" | test("^aws-actions/configure-aws-credentials@")) | .key' "$file" | head -n 1)"
  last="$(yq '.runs.steps | to_entries | .[] | select(.value.run // "" | test("npm install (-g|--location=global|--global)")) | .key' "$file" | tail -n 1)"
  if [ -n "$last" ] && [ -n "$credentials" ]; then
    if [ "$last" -lt "$credentials" ]; then ok "$file: global installs come before the AWS credentials"; else bad "$file: step $last installs with the AWS credentials step $credentials took"; fi
  fi
done
while IFS= read -r line; do
  [[ "$line" == *--ignore-scripts* ]] || bad "$line: an npm install without --ignore-scripts"
  [[ "$line" == *@latest* || "$line" == *"npx "* ]] && bad "$line: a floating version, or npx"
done < <(grep -nE '^[^#]*\b(npm (install|i|add|exec) |npx |pnpm dlx |(curl|wget) .*\| *(ba)?sh)' ./*/action.yml | grep -vE 'echo |: >-|description')
[ "$failed" -eq 0 ] && ok "every npm install names --ignore-scripts, none floats, and nothing is piped into a shell"
exit "$failed"
