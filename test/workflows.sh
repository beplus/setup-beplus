#!/usr/bin/env bash
# The rules every reusable workflow here keeps, read from the files, and the steps that hold them, run: who may ask for
# an AWS token (SB-R1), a check that cannot be "skipped" by a failure before it (SB-R8), database URLs only where
# something connects (SB-R11), the docs engine at an exact version and before any AWS credential (SB-R12), no checkout
# token beside pull request code that needs none (SB-R4, SB-R14), no expression inside a script (SB-R15), and no tag
# taken for a branch (SB-R16). And what keeps the minutes down: which jobs run on the small runner, one cache key that is
# both saved and restored, and library-ci.yml's one job doing what a caller's `packages` and `test` jobs did. Needs bash ≥ 4, jq and yq; no network.
#
#   test/workflows.sh
# shellcheck disable=SC2016 # the expressions below are the workflows' own text
set -uo pipefail

cd "$(dirname "$0")/../.github/workflows" || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0
ok() { echo "  ✓ $1"; }
bad() { echo "  ✗ $1"; failed=1; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: is \"$2\", want \"$3\""; fi; }
step() { JOB="$2" STEP="$3" yq '.jobs[strenv(JOB)].steps[] | select(.name == strenv(STEP)) | .run' "$1" > "$work/step.sh"; }

echo "id-token: write only where a job takes an AWS role"
for file in *.yml; do
  while IFS=$'\t' read -r job token role; do
    if [ "$token" = true ] && [ "$role" = false ]; then bad "$file: $job can mint an OIDC token and takes no role"; fi
    if [ "$token" = false ] && [ "$role" = true ]; then bad "$file: $job takes a role and cannot mint the token for it"; fi
  done < <(yq -o=json '.' "$file" | jq -r '
    .permissions as $all | .jobs | to_entries[] | select(.value.steps) |
    [ .key, ((.value.permissions // $all // {}) | (type == "object" and .["id-token"] == "write")),
      ([.value.steps[] | (.uses // "")] | any(test("configure-aws-credentials@|setup-beplus/(cdk-package|provisioning)@"))) ] | @tsv')
done
[ "$failed" = 0 ] && ok "every workflow"

echo "a job that decides whether a check runs, and fails, fails the check"
declare -A checks=([app-ci.yml]="checks secrets" [api-pr.yml]=checks [db-migrations-pr.yml]=checks [infra-diff.yml]="diff comment" [docs-pages.yml]=build [docs-coverage.yml]=coverage [library-ci.yml]=validate)
for file in "${!checks[@]}"; do
  for job in ${checks[$file]}; do
    before=plan; [[ "$file" =~ ^(docs|library)- ]] && before=gate
    condition="$(yq ".jobs.$job.if" "$file")"
    first="$(yq ".jobs.$job.steps[0].if" "$file")"
    yq ".jobs.$job.steps[0].run" "$file" > "$work/step.sh"
    if ! [[ "$condition" =~ !cancelled\(\)|always\(\) ]] || ! [[ "$condition" == *"needs.$before.result != 'success'"* || "$condition" == *"needs.$before.result == 'failure'"* ]]; then
      bad "$file: $job is skipped when $before fails: $condition"
    elif [[ "$first" != "needs.$before.result != 'success'" && "$first" != "needs.$before.result == 'failure'" ]]; then bad "$file: $job does not start by failing: $first"
    elif bash -e "$work/step.sh" > /dev/null; then bad "$file: $job's first step passes"
    else ok "$file: $job runs, and fails"; fi
  done
done
is "infra-diff.yml: a failed plan still makes one leg" "$(yq '.jobs.diff.strategy.matrix' infra-diff.yml | grep -oE "'\{.*\}'" | tr -d "'" | jq -r '.include | length')" 1

echo "the answer of a caller's one gate (pr-gate.yml): no gate of its own starts beside it"
for file in app-ci.yml api-pr.yml db-migrations-pr.yml library-ci.yml docs-pages.yml; do
  is "$file: takes it, and none is none" "$(yq '.on.workflow_call.inputs.gate | [.type, .default] | join("|")' "$file")" "string|"
  is "$file: each step or job of its own gate needs it empty" "$(yq -o=json '.jobs' "$file" | jq -r '[.. | objects | .if? // empty | strings | select(test("inputs\\.pr-gate")) | test("inputs\\.gate == \u0027\u0027")] | (length > 0 and all)')" true
done
for file in app-ci.yml api-pr.yml db-migrations-pr.yml; do
  is "$file: its run is the answer's" "$(yq '.jobs.plan.outputs.run' "$file")" "\${{ fromJSON(inputs.gate || '{}').run || steps.gate.outputs.run || 'true' }}"
  is "$file: its root too" "$(yq '.jobs.plan.outputs.root' "$file")" "\${{ fromJSON(inputs.gate || '{}').root || steps.gate.outputs.root }}"
done
is "app-ci.yml: a stack's top is scanned for secrets whatever the answer" "$(yq '.jobs.plan.outputs.top' app-ci.yml)" "\${{ fromJSON(inputs.gate || '{}').top || steps.gate.outputs.top }}"

echo "db-drift-env.yml: the connection strings"
is "none for the whole job" "$(yq '.jobs.drift.env | keys | map(select(test("POSTGRES"))) | length' db-drift-env.yml)" 0
for name in "Rush install" "Rush build"; do
  is "none for $name" "$(NAME="$name" yq '.jobs.drift.steps[] | select(.name == strenv(NAME)) | .env | keys | join(",")' db-drift-env.yml)" PROJECT
done
step db-drift-env.yml drift "Guard — secrets present"
for env in DEV STAGE PROD; do
  is "the guard learns only that $env's is set" "$(yq ".jobs.drift.steps[] | select(.id == \"guard\") | .env.BE_POSTGRES_URL_$env" db-drift-env.yml)" "\${{ secrets.BE_POSTGRES_URL_$env != '' && 'set' || '' }}"
  is "the comparison gets $env's only when it compares it" "$(yq ".jobs.drift.steps[] | select(.id == \"drift\") | .env.BE_POSTGRES_URL_$env" db-drift-env.yml)" "\${{ contains(format(' {0} ', needs.plan.outputs.environments), ' ${env,,} ') && secrets.BE_POSTGRES_URL_$env || '' }}"
done
if ENVIRONMENTS="dev prod" BE_POSTGRES_URL_DEV=set BE_POSTGRES_URL_PROD="" bash -e "$work/step.sh" > "$work/out"; then bad "a missing one passes the guard"; elif grep -q "BE_POSTGRES_URL_PROD secrets are not set" "$work/out"; then ok "a missing one fails the guard"; else bad "the guard failed without saying so"; fi
if ENVIRONMENTS="dev prod" BE_POSTGRES_URL_DEV=set BE_POSTGRES_URL_PROD=set bash -e "$work/step.sh"; then ok "both set pass it"; else bad "both set do not pass the guard"; fi

echo "docs-pages.yml: @beplus/docs-build"
mkdir -p "$work/bin" "$work/temp"
printf '#!/usr/bin/env bash\necho "npm $*" >> "$CALLS"\n[ "$1 $2" = "config get" ] && echo "$MAPPED"\nexit 0\n' > "$work/bin/npm"; chmod +x "$work/bin/npm"
step docs-pages.yml build "Install the engine that packs it"
engine() { : > "$work/calls"; PATH="$work/bin:$PATH" CALLS="$work/calls" RUNNER_TEMP="$work/temp" DOCS_BUILD="$1" MAPPED="$2" bash -e "$work/step.sh" > "$work/out" 2>&1; }
default="$(yq '.on.workflow_call.inputs.docs-build-version.default' docs-pages.yml)"
if engine "$default" https://npm.beplus.cloud/ && grep -q "^npm install --ignore-scripts .*--@beplus:registry=https://npm.beplus.cloud/ .*@beplus/docs-build@$default\$" "$work/calls"; then ok "the default, $default, is installed with no scripts from the private registry"; else bad "the default is not installed as it must be: $(cat "$work/calls" "$work/out")"; fi
for case in "latest https://npm.beplus.cloud/" "^1.0.0 https://npm.beplus.cloud/" "$default https://registry.npmjs.org/" "$default undefined"; do
  read -r version mapped <<< "$case"
  if engine "$version" "$mapped"; then bad "$version from $mapped passed"; elif grep -q "^npm install" "$work/calls"; then bad "$version from $mapped was installed"; else ok "$version from $mapped is refused"; fi
done
JOBSTEPS="$(yq -o=json '.jobs.package.steps' docs-pages.yml)"
at() { jq "map(((.uses // \"\") + (.run // \"\")) | test(\"$1\")) | index(true)" <<< "$JOBSTEPS"; }
[ "$(at 'npm install')" -lt "$(at 'configure-aws-credentials@')" ] && ok "it is installed and run before the publishing role is taken" || bad "the publishing role is taken before the engine is installed"
if grep -nE '^[^#]*\bnpx (-y|--yes)' ./*.yml; then bad "a floating npx"; else ok "no workflow runs a package npx fetches"; fi

echo "no checkout token beside a pull request's code"
for job in "library-ci.yml validate" "docs-coverage.yml coverage" "app-ci.yml secrets" "library-publish.yml prerelease"; do
  read -r file name <<< "$job"
  is "$file: $name's checkout keeps none" "$(yq ".jobs.$name.steps[] | select(.uses // \"\" | test(\"^actions/checkout@\")) | .with.persist-credentials" "$file")" false
done
if yq '.jobs.validate' library-ci.yml | grep -q 'BE_RELEASE_GITHUB_APP'; then bad "library-ci.yml reads the release App's key"; else ok "library-ci.yml never reads the release App's key"; fi
yq '.jobs.validate.steps[] | select(.name == "Verify change files (on PR with package changes)") | .run' library-ci.yml | grep -q -- '--no-fetch' && ok "…and rush change asks nobody for the branch the checkout brought" || bad "rush change fetches with no credentials"

echo "no expression inside a script"
found="$(for file in *.yml ../../*/action.yml; do
  yq -o=json '.' "$file" | FILE="$file" jq -r '[.jobs[]?.steps[]?, .runs.steps[]?][] | . as $s | ((.run // "") + (.with.script // "")) | select(test("\\$\\{\\{")) | "\(env.FILE): \($s.name // $s.id)"'
done)"
# cdk-package's come from beplus.estate.json through `beplus infra`, and from infra workflows' own matrix.
found="$(grep -v '^../../cdk-package/action.yml: ' <<< "$found")"
is "every workflow and action but cdk-package" "$found" ""

echo "a tag is not a branch"
for job in "provisioning.yml update-provisioning" "library-publish.yml plan" "library-publish.yml prerelease" "library-publish.yml promote"; do
  read -r file name <<< "$job"
  [[ "$(yq ".jobs.$name.if" "$file")" == *"github.ref_type == 'branch'"* ]] && ok "$file: $name" || bad "$file: $name runs for a tag"
done
is "docs-pages.yml: publish-branch" "$(yq '.jobs.build.steps[] | select(.id == "publish") | .env.BRANCH' docs-pages.yml)" "\${{ github.ref_type == 'branch' && github.ref_name || '' }}"

echo "runners: a job that only decides, scans or uploads takes the small one"
small="\${{ vars.BE_RUNNER_SMALL || 'ubuntu-slim' }}"
for job in "api-pr.yml plan" "app-ci.yml plan" "app-ci.yml secrets" "db-drift-env.yml plan" "db-migrations-pr.yml plan" "docs-coverage.yml gate" \
  "docs-pages.yml gate" "docs-pages.yml bucket" "docs-pages.yml package" "infra-diff.yml plan" "infra-diff.yml comment" "library-ci.yml gate" "library-publish.yml plan"; do
  read -r file name <<< "$job"
  is "$file: $name" "$(yq ".jobs.$name.runs-on" "$file")" "$small"
done
# ubuntu-slim is a container with one core: no service, and 15 minutes at most.
is "no job there has a service or a longer timeout" "$(for file in *.yml; do yq -o=json '.' "$file" | FILE="$file" jq -r '.jobs | to_entries[] | select((.value["runs-on"] | tostring | test("BE_RUNNER_SMALL")) and (.value.services or ((.value["timeout-minutes"] // 0) | tonumber? // 99) > 15)) | "\(env.FILE) \(.key)"'; done)" ""
for job in "app-ci.yml checks" "library-ci.yml validate" "rush-cache.yml save"; do
  read -r file name <<< "$job"
  is "$file: $name takes the caller's runner, then BE_RUNNER" "$(yq ".jobs.$name.runs-on" "$file")" "\${{ inputs.runner || vars.BE_RUNNER || 'ubuntu-latest' }}"
done

echo "the library cache: saved as it is restored (a cache is found by its key and its paths)"
restored="$(yq -o=json '.jobs.validate.steps[] | select(.id == "cache") | .with' library-ci.yml | jq -cS '{path, key, "restore-keys"}')"
for name in release prerelease; do
  is "library-publish.yml: $name" "$(JOB="$name" yq -o=json '.jobs[strenv(JOB)].steps[] | select(.name == "Cache Rush and pnpm") | .with' library-publish.yml | jq -cS '{path, key, "restore-keys"}')" "$restored"
done
is "rush-cache.yml: the same paths" "$(yq '.jobs.save.steps[] | select(.name == "Save the cache") | .with.path' rush-cache.yml)" "$(jq -r .path <<< "$restored")"

echo "library-ci.yml: a newer push cancels the run it replaces, and only that pull request's"
is "the group" "$(yq '.jobs.validate.concurrency.group' library-ci.yml)" "library-ci-\${{ github.workflow }}-\${{ github.event.pull_request.number || github.run_id }}"

echo "library-ci.yml: the packages, from rush.json or the caller"
mkdir -p "$work/repo"
cat > "$work/repo/rush.json" <<'JSON'
/* block */ {
  "$schema": "https://developer.microsoft.com/json-schemas/rush/v5/rush.schema.json", // a URL, no comment
  "projects": [
    { "packageName": "@x/a", "projectFolder": "packages/a", "shouldPublish": true },
    { "packageName": "@x/site", "projectFolder": "packages/site" },
    // { "packageName": "@x/old", "projectFolder": "packages/old", "shouldPublish": true },
    { "packageName": "@x/b", "projectFolder": "packages/b", "versionPolicyName": "lib", },
    { "packageName": "@x/c", "projectFolder": "packages/c", "versionPolicyName": "lib" },
  ],
}
JSON
for name in a b c; do mkdir -p "$work/repo/packages/$name"; echo "{ \"name\": \"@x/$name\", \"private\": $([ "$name" = c ] && echo true || echo false) }" > "$work/repo/packages/$name/package.json"; done
packages() { yq '.jobs.validate.steps[] | select(.name == "The packages it publishes") | .run' library-ci.yml > "$work/packages.sh"; : > "$work/env"; (cd "$work/repo" && GITHUB_ENV="$work/env" PACKAGES="$1" bash -e "$work/packages.sh" > /dev/null) && sed '1d;$d' "$work/env" | grep . | paste -sd, -; }
is "none given: every project it publishes, by shouldPublish or a version policy, and no private one" "$(packages "")" "packages/a,packages/b"
is "given: the caller's" "$(packages $'packages/only\n')" "packages/only"

echo "library-ci.yml: checks"
step library-ci.yml validate "Checks"; cp "$work/step.sh" "$work/checks.sh"
checks() { : > "$work/summary"; (cd "$work/repo" && GITHUB_STEP_SUMMARY="$work/summary" CHECKS="$1" bash "$work/checks.sh" > "$work/out" 2>&1); }
if checks $'# a comment\n\ntrue\necho "a | b" | grep -q b'; then ok "all pass"; else bad "passing checks fail: $(cat "$work/out")"; fi
if checks $'false\ncat\ntouch after'; then bad "a failed check passes"; elif [ -f "$work/repo/after" ]; then ok "a failed check fails the job, after the rest have run"; else bad "a failed check stops the rest"; fi
if checks "# nothing"; then bad "a list with no command passes"; else ok "a list with no command is refused"; fi

echo "library-ci.yml: Postgres"
step library-ci.yml validate "Point the suites at the Postgres service"; cp "$work/step.sh" "$work/url.sh"
url() { : > "$work/env"; GITHUB_ENV="$work/env" VARIABLE="$1" bash -e "$work/url.sh" > /dev/null; }
if url FLOWS_TEST_URL; then is "the variable" "$(cat "$work/env")" "FLOWS_TEST_URL=postgres://pg:pg@localhost:5432/library"; else bad "FLOWS_TEST_URL is refused"; fi
for name in PATH "A_URL B" $'A=1\nB_URL'; do if url "$name" || [ -s "$work/env" ]; then bad "\"$name\" is taken for a variable's name"; else ok "\"${name//$'\n'/\\n}\" is refused"; fi; done

exit "$failed"
