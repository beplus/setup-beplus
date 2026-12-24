#!/usr/bin/env bash
# The rules every reusable workflow here keeps, read from the files, and the steps that hold them, run: who may ask for
# an AWS token (SB-R1), a check that cannot be "skipped" by a failure before it (SB-R8), database URLs only where
# something connects (SB-R11), the docs engine at an exact version and before any AWS credential (SB-R12), no checkout
# token beside pull request code that needs none (SB-R4, SB-R14), no expression inside a script (SB-R15), and no tag
# taken for a branch (SB-R16). Needs bash ≥ 4, jq and yq; no network.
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

exit "$failed"
