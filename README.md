# @beplus/setup-beplus

Composite GitHub Action collection for setting up the beplus Environment in GitHub Actions workflows.

---

## Available Actions

### [`cli`](./cli/README.md)
Installs the beplus CLI (`@beplus/be` and `beplus`) with optional npm authentication —
the version the repository pins in `beplus.estate.json` → `cli.version` (`be auto`).
A repository without a pin gets `latest` and a warning that it floats; see
[Pinning the CLI](./cli/README.md#pinning-the-cli). `BE_CLI_PLUGINS` installs CLI
plugins the CLI does not bundle, each at an exact version; see
[Plugins](./cli/README.md#plugins).

`be` itself comes from one commit of beplus/be (`BE_COMMIT` in `cli/action.yml`) and is
installed only when its sha256 is `BE_SHA256`; nothing is read from a branch or piped into
bash. To move to a newer `be`, set both from its release commit:
`git -C <beplus/be> show <commit>:bin/be | shasum -a 256`. `be` then checks the CLI's
tarball against the release's SHA256SUMS.

```yaml
- uses: beplus/setup-beplus/cli@v2
  with:
    BE_NPM_AUTH: false
```

### [`setup-git`](./git/README.md)
Configures Git for secure operations using a GitHub App token.

```yaml
- uses: beplus/setup-beplus/git@v2
```

### [`pr-gate`](./pr-gate/PR-GATE.md)
Decides whether a pull request's checks run: never on a draft, only on the top PR
of a stack (its tree holds every PR below it), and only when the stack impacts the
Rush projects (or changes the paths) the check reads. A stack into `dev` that pins an
open project's prerelease is refused (PG-D8). Every reusable workflow below
takes it as `pr-gate: true`, off by default. A repository with several workflows on a pull request asks once, with
`pr-gate.yml`, and hands each its answer. See [PR-GATE.md](./pr-gate/PR-GATE.md).

```yaml
- id: gate
  uses: beplus/setup-beplus/pr-gate@v2
  with:
    projects: "@bepluscloud/console"
```

### [`version`](./version/action.yml)
A library repository's next version, from its change files (R1 of the beplus Ecosystem). Every published
package of a repository shares one version, and the highest type among the change files moves it:

| The change files | From 0.4.2 | From 0.1.0-next.9 | From 2.52.0 (the CLI) |
|---|---|---|---|
| only `none` | no release | no release | no release |
| `patch` | 0.4.3 | 0.1.0 | 2.52.1 |
| `minor` | 0.5.0 | 0.1.0 | 2.53.0 |
| `major` | refused | refused | 3.0.0 |

- **The target shape** is one `lockStepVersion` policy, named by every published project, with no `nextBump` and no
  `mainProject`. `shape` says whether a repository is in it. One that is not (`legacy`) releases as it did before,
  and the output says what is missing.
- **`mode: plan`** changes nothing. **`mode: apply`** runs `rush version --bump` with that type and checks what Rush
  made: every package and the policy at the planned version, no change file left.
- Rush moves a lockstep policy by its `nextBump`, or by `--override-bump`, and never reads a change file's type for
  it. So `apply` writes `nextBump` into the policy for that one command and takes it out again; nobody commits one.
- **`force`** releases at least that type whatever the change files say, for a dispatch.

```yaml
- id: version
  uses: beplus/setup-beplus/version@v2
- if: steps.version.outputs.releases == 'true'
  run: echo "${{ steps.version.outputs.from }} becomes ${{ steps.version.outputs.to }}"
```

### [`change`](./change/action.yml)
Runs [`@beplus/change-tools`](https://github.com/beplus/change) at the one version pinned in the action: `check` a pull
request's change files, `preview` the release they make, `write` it into the repository's `CHANGELOG.md` and
`CHANGELOG.json` (before `version`'s `apply`, which deletes the change files), or print a version's `notes`. A new
version of the tool reaches every repository when `v2` moves. It is installed with no install script, from the private
registry npm maps `@beplus` to, with its peer `zod` at the version pinned beside it.

### [`provisioning`](./provisioning/README.md)
Installs beplus Provisioning at the version pinned in the action, then takes the AWS role and runs it.

### [`change-files`](./change-files/action.yml)
Holds a pull request's change files to the rule. library-ci.yml runs it on every pull request (`none-check`, on by
default).

- **In every repository**, a change file of type `none` is refused for a package whose shipped files the pull request
  changes: its source, or its `package.json` beyond `devDependencies` and `scripts` (`engines`, `dependencies`,
  `exports`, …). It would merge and release nothing. `none` stays right for docs, tests, a README, devDependencies and
  scripts. In a repository not in the target shape, a lock-step package is left to its policy.
- **In the target shape**, `change` checks each change file too. Below 1.0 a contract change is a `minor` and says so:
  its `customFields` name the `contract` (`api`, `db`, `events`, `config`, `peer`, `cli` or `ui`) and the `upgrade`,
  what a product must do. A `major` is refused below 1.0. A change to a Smithy model, a new migration, a peer or an
  engines range with no contract change is a warning: only its author knows whether a product has to act.

```yaml
- uses: beplus/setup-beplus/change-files@v2
  with:
    base: origin/dev
    title: ${{ github.event.pull_request.title }}
```

### [`project-prerelease`](./project-prerelease/action.yml)
A project branch's prerelease versions (AR-D14, R1-D9): every package its change files release gets
`x.y.z-<slug>.<n>`, `x.y.z` the version they would release, written into its `package.json` in the checkout only. In
a repository not in the target shape, `x.y.z` is one patch up. `rush version --bump` never runs and nothing is
committed, so the change files stay for the real release on `dev`. `n` is one past the highest `-<slug>.<n>` of that
`x.y.z` in the registry. library-publish.yml's `prerelease` job runs it on a push to `effort/**` (the branches' name
until R2 renames them), then publishes under the dist-tag `<slug>`.

```yaml
- id: versions
  uses: beplus/setup-beplus/project-prerelease@v2
  with:
    userconfig: ${{ runner.temp }}/.npmrc-github
```

### How these actions install

With npm, an action here installs an exact version, with `--ignore-scripts`, and a `@beplus` package only from the
private registry (never registry.npmjs.org: with nothing mapped, the run fails). One that takes AWS credentials makes
its global installs first. `test/installs.sh` holds every `action.yml` to it, with no network.

### Reusable workflows

The thirteen `beplus/*` library repositories each carried a copy of the same PR
check and the same publish pipeline — 6,836 lines that differed, in most of them,
by the package list alone. Both now live here once:

```yaml
# .github/workflows/ci.yml
jobs:
  validate:
    uses: beplus/setup-beplus/.github/workflows/library-ci.yml@v2
    secrets: inherit
    with:
      packages: |
        packages/core/docs
```

```yaml
# .github/workflows/publish.yml — dev releases, stage and prod promote
on:
  push:
    branches: [dev, stage, prod, "effort/**"] # no `paths`: see "No paths filter" below
jobs:
  publish:
    uses: beplus/setup-beplus/.github/workflows/library-publish.yml@v2
    secrets: inherit
    with:
      packages: |
        packages/core/docs
      publish-to: "--to @beplus/docs"
      force-change-files: true
```

Every optional step is an input that defaults to OFF, so adopting these changes
nothing: a repository states what it already did. `scripts/verify-callers.mjs`
checked that, resolving each caller against the shared workflow and comparing the
enabled steps to the file it replaced.

#### Tests in library-ci

`library-ci.yml` builds every project (`rush rebuild`) and, with **`tests: true`**
(since v2.18.0), runs the repository's bulk `test` command after it:
`rush test --verbose`, over every project, as the build is (the job's PR gate
selects no projects, so there is no impacted set to narrow to). A repository whose
`common/config/rush/command-line.json` has no bulk `test` command gets a notice
and a line in the job summary saying no tests ran, and the step passes. Until
v2.18.0 the step only echoed "Tests will be added in the future", so a library
without a `test` job of its own ran its tests on developers' machines only.

It is off by default. Turn it on rather than write a `test` job beside this one:
that job installs and builds the repository a second time.

```yaml
    uses: beplus/setup-beplus/.github/workflows/library-ci.yml@v2
    with:
      packages: |
        packages/core/api-core
      tests: true
```

A project without a `test` script is skipped only if the command says
`"ignoreMissingScript": true`; give a project that needs tools the runner lacks
(the Smithy CLI, say) no `test` script, or a separate one.

#### One job for a library

A library's `ci.yml` is one call. What its own `gate`, `packages` and `test` jobs
did, this workflow does, on one install and one build:

```yaml
jobs:
  validate:
    uses: beplus/setup-beplus/.github/workflows/library-ci.yml@v2
    permissions:
      id-token: write
      contents: read
      pull-requests: write
    secrets: inherit
    with:
      # no `packages`: every project rush.json publishes
      cache: true
      pr-gate: true
      postgres-url-variable: FLOWS_TEST_URL # a throwaway Postgres 16, its address in this variable
      checks: |
        node common/scripts/install-run-rush.js typecheck
        node common/scripts/install-run-rush.js test --verbose
        node common/scripts/install-run-rush.js check:topology
```

A newer push to the pull request cancels the check it replaces.

### Which machine a job runs on

GitHub bills each job by the whole minute, so a job of ten seconds costs a minute.

| Jobs | Runner | To change it |
|---|---|---|
| The ones that only decide, scan or upload (`gate`, `plan`, `secrets`, `comment`, the docs uploads) | `ubuntu-slim`: 1 core, a third of the price, 15 minutes at most | the variable `BE_RUNNER_SMALL` |
| `app-ci.yml`'s checks, `library-ci.yml`'s Validate Changes, `rush-cache.yml` | `ubuntu-latest` | the input `runner`, else the variable `BE_RUNNER` |
| The rest | `ubuntu-latest` | |

Both variables are a repository's or an organization's. `BE_RUNNER_SMALL=ubuntu-latest`
puts the small jobs back without a change to any workflow, and `BE_RUNNER=ubuntu-24.04-arm`
tries a repository on arm64. A dependency cache is per architecture: `rush-cache.yml` takes the
same `runner`.

#### One version per commit, built once, promoted

A library publishes the way cli_v2 releases the CLI. A version is cut once, on dev,
and stage and prod publish those same bytes — never a build of their own:

| Branch | The run | Its CodeArtifact | GitHub Packages | GitHub releases |
|---|---|---|---|---|
| `dev` | versions and packs once; commits, tags, pushes; then GitHub Packages first, then dev's CodeArtifact | `latest` | `dev` | pre-releases |
| `stage` | builds nothing: publishes the tarballs dev published, fetched from GitHub Packages | `latest` | `stage` | — |
| `prod` | the same, for prod | `latest` | `latest` | full releases |

- **stage and prod promote the versions their commit carries.** Fast-forward them to
  a commit dev released. A version GitHub Packages does not have is refused.
- **And every version before it.** A fast-forward promotes the commits in between
  too, so each promotion also publishes every earlier version dev released that
  the environment's CodeArtifact lacks: release on dev as often as you like and
  promote when you are ready, and stage and prod still end up with every version,
  so a lockfile that pinned one on dev installs there too. "Earlier" is semver, up
  to the commit's own version; dev's newer releases wait for their own promotion.
  A version the registry refuses (one archived there on purpose) is a warning, not
  a failed run, and the next promotion tries it again. prod makes each one's GitHub
  release a full release; none of them takes "Latest" from the newest.
- **"Latest" on GitHub** is one release: in the target shape the repository's version, `v0.Y.Z`. Before that it is
  the version prod promoted of the package
  `latest-release` names, else of the repository's only package, else of the one named
  after the repository (`@beplus/cdk` in beplus/cdk). With none of them, prod leaves the
  badge alone. It is set on every prod promotion, so it always matches prod's `latest`.
- **Dist-tags.** Each CodeArtifact is its environment's own registry, so a promoted
  version becomes its `latest`: what an install in that environment gets. The
  earlier versions go out first, under a temporary `catch-up` tag, so `latest` never
  moves back. Removing that tag needs `codeartifact:PutPackageMetadata` on the
  `npm-publishing` role; a tag a run could not remove goes on the next one. GitHub
  Packages is the one registry every environment shares, so its tags show how far a
  version got. A project's prerelease (`x.y.z-<slug>.<n>`) is not one of the earlier
  versions: it stays in dev.
- **The repository's docs package goes the same way.** docs-pages.yml publishes
  its portal as `@<owner>/<site id>-docs` to GitHub Packages and dev's CodeArtifact,
  recording the commit it was built from (`gitHead`). A promotion carries the newest
  version whose commit that branch holds, and every earlier one the environment
  lacks, with the libraries. The name comes from `packages/sites/*/docs.config.*`'s
  `site.id`; a repository with no portal promotes its libraries alone.
- **A repository with no library here** (its libraries release another way, as
  cli_v2's do, or it has none) still promotes its docs package: its publish
  workflow triggers on `stage` and `prod` only and calls this with
  `libraries: false`, `packages: ""`, `publish-to: ""` and
  `force-change-files: false`.
- **No `[skip ci]` on the version commit.** GitHub skips a push whose head commit
  says `[skip ci]`, and stage and prod fast-forward to exactly that commit. The dev
  run skips the version commit by its message instead.
- **Pushed before published.** A dev run releases dev as it is when the run starts,
  and pushes its version commit and tags, atomically, before either registry sees a
  version. If something is merged to dev while it builds, the push is rejected and
  nothing is published; the run that merge started (queued behind this one) releases
  both.
- **A version that is there already is compared, not only skipped.** A dev run that has
  just cut a version and finds it in a registry with other content (by the registry's
  sha512, else sha1) stops before the version commit: something else published it. A
  re-run of a version commit warns instead, naming both hashes, because a rebuild may
  come out different.
- **No publishing credential beside the packages' code.** The AWS role, CodeArtifact's
  token and the release App's token come after install, build, `after-version` and pack.
  A build that needs one of them has to get it another way.
- **Every version gets a changelog entry, a tag and a release.** In the target shape: one entry for the repository in
  its root `CHANGELOG.md` and `CHANGELOG.json`, the tag `v0.Y.Z` beside Rush's tag per package, and one GitHub
  pre-release with the notes, `CHANGELOG.json` and every tarball. In the others, one release per package, and Rush writes no
  changelog for a prerelease (`0.1.0-next.N`), so the workflow writes the entry
  from the change files and deletes them, as Rush does for a final version.
- **No `paths` filter.** A caller triggers on every push to the three branches. GitHub
  matches `paths` against the first 300 changed files only, and a promotion's diff
  has no change file (the version commit deletes them), so a filter could keep a
  push to stage or prod from promoting anything. On dev, the `plan` job does the
  filter's work instead: it decides in seconds whether there is anything to release
  (force, a change file above `none`, or dev on a version commit), so a push with
  nothing to release never installs or builds.
- **Project branches** (AR-D14 of "Agents review agents"). A push to `effort/<slug>`
  publishes a prerelease of every package the branch's change files release:
  `x.y.z-<slug>.<n>` (`project-prerelease/`), to GitHub Packages and dev's
  CodeArtifact under the dist-tag `<slug>`, never `dev` or `latest`. Nothing is
  committed, `rush version --bump` never runs, and no tag or release is made, so the
  change files stay for dev's real release, which picks the bump the author chose. `n`
  is one past the highest `-<slug>.<n>` of that `x.y.z` in GitHub Packages, so each
  merge into the branch is a new version. A caller opts in by adding `effort/**` to
  its push branches. The job claims the `dev` environment (its role and its
  CodeArtifact), so that environment's deployment branches must admit `effort/**`.
  A product pins the prerelease on its own project branch; the PR gate refuses it in a
  PR into `dev` (PG-D8).
- **Other branches.** The workflow does nothing on any branch but these three and
  `effort/**`.
- **`promote`** is how a caller opted in while the older per-environment pipeline
  still existed. It is ignored now; drop it when you next touch the caller.

`stage` and `prod` each need, as `dev` does:
- a GitHub environment with the variables `BE_ENVIRONMENT` and `BE_AWS_ACCOUNT_ID`;
- the role `github-actions-<owner>-<repo>-<env>-npm-publishing` in that account (`<owner>` is the
  repository's: `beplus` for beplus/*, `bepluscloud` for bepluscloud/*).

They install nothing, so they need no `BE_NPM_TOKEN`.

An estate's pull-request `cdk diff` — one sticky comment per CDK app — is one more.
The three estates carried a 186-line copy each; the role, the region and the
comment marker were the only differences, and all three are derived (the role
`github-actions-<owner>-<repo>-<env>-cdk-diff` from the calling repository, the
region from `beplus.estate.json` → `defaultRegion`, the marker from `naming.product`),
so it has no inputs. The trigger, the permissions and the concurrency group stay
in the repository:

```yaml
# .github/workflows/infra-diff.yml
name: infra diff
on:
  pull_request:
    paths:
      - "packages/aws/**"
      - "packages/apps/<app>/.bepluscloud/**"
      - ".github/workflows/infra-diff.yml"
      - "beplus.estate.json"
permissions:
  id-token: write
  contents: read
  pull-requests: write
concurrency:
  group: infra-diff-${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: true
jobs:
  infra-diff:
    uses: beplus/setup-beplus/.github/workflows/infra-diff.yml@v2
    secrets: inherit
```

It cannot deploy: the composite always runs in `mode: diff` as the read-only
`…-cdk-diff` role, and nothing a caller passes can change either. It installs the
CLI the repository pins (`cli.version`). `node scripts/verify-callers.mjs infra-diff
--repo <estate>` proves a caller plus this workflow reproduce the file it replaced,
step for step.

An estate's database gates are two more. MRKIT and Mountaineer each carried
`db-migrations-pr.yml` (146 / 137 lines) and `db-drift-env.yml` (105 / 91);
bepluscloud had neither. Both now run the repository's own `beplus db` commands —
`@beplus/database-tools`, resolved from the repository's install, never bundled
in the CLI — over `beplus.estate.json`'s `database` section:

- **`db-migrations-pr.yml`** — on a pull request: a pgvector Postgres service
  (`pgvector/pgvector:0.8.7-pg16`), the pinned CLI, `beplus npm auth` with the
  stub-200 registry check (`BE_NPM_CHECK`, below), `rush install` / `rush build
  --to <the database project>`, then `beplus db check`, `db check pending`,
  `db check chains` and `db check rebuild --compare`. It reaches no database but
  its own service. Where the repository commits `schema.snapshot.json` beside its
  schema file and its `@beplus/database-tools` takes snapshots (0.1.21 on), the
  rebuild compares that too, and the run uploads it as the artifact
  `schema-snapshot`: the head's schema, as structured JSON. Where its tools
  declare `lint` (0.1.22 on), it then holds the pull request to the database
  rules, `BE-GUX-DB-*`: the repository's `beplus-db-tools check lint` against
  where the change left its base branch (the PR gate's root branch, else the
  pull request's base). Each finding is annotated on its line and listed in the
  run's summary; an error fails the check, a warning only shows. Older tools
  print a notice and pass.
- **`db-drift-env.yml`** — nightly and on demand: `beplus db diff migrations
  <env>` for each environment, then each environment against the next, all
  aggregated so one drift does not hide another. Connection strings are the
  secrets `BE_POSTGRES_URL_DEV` / `_STAGE` / `_PROD`, as before, and only the step
  that connects has them, for the environments it compares; there is no
  database-read OIDC role in any account yet, nor a `db diff` through the tunnel,
  so it assumes no AWS role.

The rush project (`database.package` → its package.json `name`), the test
database (`naming.prefix` + `_test`) and the environments (`environments`) come
from the manifest; the inputs are for what cannot:

| Input | Workflow | Default | |
|---|---|---|---|
| `github-environment` | both | none | The GitHub environment the job claims, when `BE_NPM_TOKEN` (and the connection strings) are environment secrets there — MRKIT: `dev` |
| `environments` | drift | `beplus.estate.json` → `environments` | e.g. `dev prod`; dev, stage and prod are mapped |
| `project` | both | `database.package`'s package.json `name` | The Rush project to install (and build) |

```yaml
# .github/workflows/db-migrations-pr.yml — keep your own triggers
name: DB Migrations (PR-safe)
on:
  pull_request:
    paths:
      - "packages/modules/database/drizzle/**"
      - ".github/workflows/db-migrations-pr.yml"
      # … the schema sources, drizzle.config.ts, package.json
permissions:
  contents: read
concurrency:
  group: db-migrations-pr-${{ github.workflow }}-${{ github.head_ref || github.ref }}
  cancel-in-progress: true
jobs:
  checks:
    uses: beplus/setup-beplus/.github/workflows/db-migrations-pr.yml@v2
    secrets: inherit
```

```yaml
# .github/workflows/db-drift-env.yml
name: DB Drift (dev/prod)
on:
  workflow_dispatch:
  schedule:
    - cron: "0 6 * * *"
permissions:
  contents: read
concurrency:
  group: db-drift-env-${{ github.workflow }}
  cancel-in-progress: false
jobs:
  drift:
    uses: beplus/setup-beplus/.github/workflows/db-drift-env.yml@v2
    secrets: inherit
```

Keep the job ids (`checks`, `drift`): the check is then named
`checks / migration integrity + rebuild` — a required status check that named
`migration integrity + rebuild` has to be renamed once. The pinned CLI must bundle
`@beplus/cli-plugin-database` with `db check pending | rebuild | chains` and the
repository must have installed `@beplus/database-tools`; `beplus db` refuses
cleanly otherwise. `node scripts/verify-callers.mjs db --repo <estate>` proves a
caller plus these workflows reproduce the files it replaced: it runs the shared
plan step on the estate's own manifest, compares every job and step, and runs the
drift job's rewritten guard and comparison side by side with the copies'.

An estate on the beplus API pattern gets **`api-pr.yml`**: its Smithy models
checked on a pull request (API Quality Control, phase A0, APQ-D5). The package's
`npm run api:check` builds the models and fails when the committed generated code
(`src/generated/api.ts`, `openapi.ts`) is not what they generate. It needs the
Smithy CLI, which no CI job had.

- **plan** reads the API package (`package`, default `packages/data/api`: it must
  have a `smithy-build.json` and an `api:check` script) and its Rush project (its
  package.json `name`, unless `project` names it). With `pr-gate`, only a stack
  that changes a file under the package (or `gate-paths`) runs.
- **checks** sets up Node, the pinned beplus CLI and `beplus npm auth`, then
  `rush install --to <project>` (nothing is built). It installs the Smithy CLI
  release `smithy-version` (1.56.0, the version the products' `smithy-build.json`
  name), a jlink image with its own JVM, checked by its pinned sha256 and cached by
  version, and caches the Maven artifacts `smithy-build.json` names. Then it runs
  `npm run api:check` in the package.
- The later phases add their steps to the same job: the API snapshot, its diff
  against the base, the `BE-GUX-API-*` lint, the upload and the summary.

```yaml
# .github/workflows/api-pr.yml — keep your own triggers
name: API (PR-safe)
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  push:
    branches: [dev]
    paths: ["packages/data/api/**"]   # fills the Smithy cache every PR into dev reads
permissions:
  contents: read
  pull-requests: read
concurrency:
  group: api-pr-${{ github.workflow }}-${{ github.head_ref || github.ref }}
  cancel-in-progress: true
jobs:
  checks:
    if: github.event_name != 'pull_request' || !github.event.pull_request.draft
    uses: beplus/setup-beplus/.github/workflows/api-pr.yml@v2
    with:
      pr-gate: true
      github-environment: dev   # only where BE_NPM_TOKEN is an environment secret
    secrets: inherit
```

An estate's application gets **`app-ci.yml`**: its own type check and tests on a
pull request, and its integration suites against a real Postgres with every
migration chain applied. `library-ci.yml` is a library's gate (change files,
version policies, bundle sizes); no estate ran an app's tests in CI at all.

- **plan** reads the project's folder from `rush.json` (the `projectFolder` of the
  `project` input) and, with `postgres`, the test database's name the way
  db-migrations-pr.yml does (`naming.prefix` + `_test`).
- **checks** sets up Node, installs the pinned CLI, runs `beplus npm auth` with the
  stub-200 registry check over the project's `@beplus` dependencies, then
  `rush install --to <project>` and `rush build --to-except <project>`.
- **With `postgres`** it starts `pgvector/pgvector:0.8.7-pg16`, points
  `BE_POSTGRES_URL` at it, and runs `beplus db migrate`: the repository's own
  migrator declaration, every embedded chain included, as a container migrates at
  start.
- Then `setup` runs, one command per line, stopping at the first failure. Then
  **every** line of `checks` runs, in the project's folder, even after one has
  failed. The job fails if any did; each failure is an annotation, and the job
  summary lists every check with its result and time.

```yaml
# .github/workflows/console-ci.yml — keep your own triggers
name: console CI
on:
  pull_request:
    branches: [dev]
permissions:
  contents: read
concurrency:
  group: console-ci-${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: true
jobs:
  console:
    uses: beplus/setup-beplus/.github/workflows/app-ci.yml@v2
    with:
      project: "@bepluscloud/console"
      github-environment: dev   # only where BE_NPM_TOKEN is an environment secret
      postgres: true
      setup: |
        npx react-router typegen
      checks: |
        npm run typecheck
        npx vitest run --exclude "**/*.integration.test.ts"
        npx vitest run .integration.test.ts
    secrets: inherit
```

| Input | Default | |
|---|---|---|
| `project` | required | The Rush project; its folder is where `setup` and `checks` run |
| `checks` | required | One command per line; every one runs |
| `parallel` | `1` | How many checks run at a time; see below |
| `setup` | none | One command per line, before the checks; the first failure stops the job |
| `postgres` | `false` | The pgvector service, `BE_POSTGRES_URL`, and (`migrate`) the migrations |
| `migrate` | `true` | With `postgres`: `beplus db migrate` against the service |
| `build` | `dependencies` | `dependencies` (`--to-except`), `project` (`--to`) or `none` |
| `working-directory` | the project's folder | Where `setup` and `checks` run |
| `github-environment` | none | The environment holding `BE_NPM_TOKEN` (bepluscloud, MRKIT: `dev`) |
| `node-version` | empty | Repository variable `BE_NODE_VERSION`, then `22.14` |
| `timeout-minutes` | `40` | The checks job's |
| `uix-check` | `false` | Runs `uix-check` (the bin of `@beplus/uix` 0.66.0+) as the first check; see below |
| `secret-scan` | `true` | gitleaks over the stack's new commits, in a job of its own; see below |

**`parallel: 2`** runs two checks at a time (3 three, and so on). Most checks use one core, and the
machine has two or more.
- They start in the order given, and the next one starts when one ends, so put the longest first.
- Every check still runs, and the result, the annotations and the summary's table are the same. A check's log is
  printed whole when it ends, not line by line; a run that is cancelled or out of time prints what the unfinished
  ones had said.
- Two checks that write the same files must be one line (`run-s -c a b` runs both, one after the other, and fails if
  either did). Two that need much memory must not meet: the summary says how much of the machine's was in use at most.

**`uix-check: true`** runs the View checks of One View in the app's CI:
`uix.view-on-uix`, `uix.view-definition`, `uix.filter-coverage`,
`uix.filter-one-home` and `uix.single-copy`, with every rule the product's
profile adopts.
- It runs the way `npm run check:i18n` runs in a caller's `checks`: one more
  check in the list, first, counted and shown in the summary like the others.
- It runs in the working directory, so it is the bin of the project's own
  `@beplus/uix` (`node_modules/.bin/uix-check`). Its `--root` is the repository,
  where it reads the profile (`guidelines/uix.md`) and `uix-ratchet.json`.
- It fails on a MUST violation and on a ratchet entry with nothing left to
  allow, so the ratchet only goes down.
- A project without the bin (no `@beplus/uix`, or one older than 0.66.0) fails
  the check at once, with an annotation saying so.
- With `pr-gate`, a change under `guidelines/` or to `uix-ratchet.json` runs
  the checks too. No Rush project holds those files, so the project's impact
  alone would miss them.

```yaml
    with:
      project: "@bepluscloud/console"
      pr-gate: true
      uix-check: true
      checks: |
        npm run check:i18n
        npm run typecheck
```

**`secret-scan`** (on unless turned off) runs gitleaks in a job of its own,
`<caller job> / secrets`. It scans the commits the stack adds since it left its root
(`dev`), so in a stack the top PR's run covers the PRs below it. With `pr-gate`, a
draft and a PR the top covers are not scanned, and a top PR is, also when it does not
change the project. A pull request whose root is not found fails, never scans less. A
push scans the pushed commits; one with no commit before it (a new branch, a force
push) scans the head commit alone, with a warning. gitleaks is a pinned release, checked
by its sha256, and its findings are redacted: each is an annotation with its rule,
file, line, commit and fingerprint, never the value. A false positive (a test's
fake key) is allowed on its line with a `gitleaks:allow` comment, or by its
fingerprint in the repository's `.gitleaksignore`; a `.gitleaks.toml` at the root
is the repository's own config. It reads no secret. A repository with several
app-ci callers turns it off on all but one, so one stack is scanned once.

The check is named `<caller job> / checks` (`console / checks`). It reaches no
database but its own service, reads no connection secret and assumes no AWS
role. A caller without a `paths` filter can make it a required status check.

A repository's docs site — `@beplus/docs-site` from beplus/docs — is built and
published to the docs bucket by one more:

```yaml
# .github/workflows/docs.yml — keep your own triggers
jobs:
  docs:
    uses: beplus/setup-beplus/.github/workflows/docs-pages.yml@v2
    permissions:
      contents: read
      packages: write
      id-token: write
    secrets: inherit
    with:
      working-directory: packages/sites/portal
      prebuild: node common/scripts/install-run-rush.js build --to @beplus/cli
      publish-branch: prod
```

It builds the site at the root and publishes it on a push to `publish-branch`; a
pull request builds and stops. A caller that still grants `pages: write` needs no
change: the workflow asks for nothing of Pages any more.

After a publish, the `package` job also publishes the site as a **docs package**
(`beplus-docs package`, `beplus-docs/package@1`): every rendered page, the
search index, the files the pages point at and the release bundle's Markdown,
as `@beplus/<site id>-docs@1.0.0-dev.<UTC time>`. It goes out as a library's
version does: GitHub Packages first (dist-tag `dev`), then the CodeArtifact of
`package-environment` (`dev`, dist-tag `latest`), with the commit it was built
from as its `gitHead`. stage and prod get it from the repository's promotion
(library-publish.yml), once their branch holds that commit. bepluscloud's console
pins these packages for its Products, and the desktop's Library reads them. The
job runs in that GitHub environment and assumes the repository's npm-publishing
role, the one its library releases use. Without a role it says so in the
summary, and the site reaches the bucket all the same. `package: false` turns it off;
`docs-build-version` picks the `@beplus/docs-build` that packs, one exact version
(the default is pinned in docs-pages.yml), installed without install scripts from the
registry the job mapped `@beplus` to, before the job takes the publishing role.

⚠️ **The caller grants `packages: write`** to the job that calls docs-pages.yml,
for GitHub Packages, as its publish workflow does. A caller that does not cannot
start the workflow at all: grant it before moving `v2` past a docs-pages.yml that
asks for it.

Every publishing run puts the site into the **docs bucket** (One CMS P7b,
PD-D5), from which the console serves product docs: the public pages at
`https://docs.beplus.io/<site id>/<route>`, every page, signed in, at
`https://app.beplus.cloud/products/<site id>/<route>`. The build job cuts the
same build once per audience (`public`, `customers`, `internal`, by each page's
`visibility`) at the product's version (`site.version`, `site.versionFrom`, else
the latest tag — `site.versionTag`'s, if the config names the product's own
tags), and the `bucket` job uploads it with `beplus docs publish` (CLI ≥ 2.44.0)
as `<product>/<version>/<audience>.tgz`, then `release.json`, which docs-server
registers. A version already there with the same bytes is skipped; other bytes
are refused — a version's docs do not change, and a docs change rides the
product's next release.

- **Prod's bucket.** The `bucket` job runs in the GitHub environment
  `docs-bucket-environment` (`prod`): its `BE_ENVIRONMENT` and
  `BE_AWS_ACCOUNT_ID` name the account, whose bucket is
  `/be/<env>/docs/bucket/name`. It takes its own role,
  `github-actions-<owner>-docs-publish`, which that account trusts for this
  workflow only, in that environment (bepluscloud/ai's `packages/aws/base`,
  BEDocsStack) — never the npm plane's. Only prod has a bucket.
- **Independent of the docs package.** The `package` job and the `bucket` job
  each start from the real build; either can fail without the other.
- **A failed upload fails the run.** The bucket is where the site is
  published. A refused upload (the version is already there) does not, nor does
  a site that cannot be packed (no version yet) or an environment that refuses
  the branch (one limited to `prod`): those are reported in the run's summary.
  `docs-bucket: false` turns it off.

**No GitHub Pages** (One CMS P7b-6, v2.27.0): the Pages deploy and the project
switcher went, since the bucket is where a site lives. A repository's Pages site
keeps what its last deploy left there — the redirects to
`https://docs.beplus.io/<site id>/` v2.26.0 published — until somebody turns
Pages off in the repository's settings. The `retire` and `redirect-to` inputs
went with it.

```
gate ─▶ build ─┬─▶ bucket    (the site's packages, to prod's docs bucket)
               └─▶ package   (the docs package, to GitHub Packages and CodeArtifact)
```

The **docs gate** is `docs-coverage.yml`: on every pull request it counts how
much of the repository's surface — the exports, operations, commands and
settings the docs config's `surface` lists — its pages cover (`beplus-docs
coverage`, `@beplus/docs-build >= 1.0.0-next.23`), and keeps one comment on the
pull request with the coverage, its change and the items the change touched
with no docs:

```yaml
jobs:
  docs-coverage:
    uses: beplus/setup-beplus/.github/workflows/docs-coverage.yml@v2
    permissions:
      contents: read
      pull-requests: write
    secrets: inherit
    with:
      working-directory: packages/sites/portal
```

It fails a pull request only when coverage drops below the base's committed
`docs-coverage.json`, or — once that file says `locked: true`, which the update
that reaches 100% sets — when an item changed and no page covering it did (or
`beplus-docs ack <id> --reason "…"` says why none needs to), or an item is not
covered. The base's file decides, never the head's.

What an agent reads of that site goes onto the package's GitHub release too:
`docs-bundle.yml` packs the build into `docs-bundle.tgz` (`beplus-docs pack`,
the `beplus-docs/release-bundle@1` contract) and attaches it, where bepluscloud's
`beplus-knowledge` App and the local `beplus kb` read it as a knowledge Area —
the Pages site itself is private. It is one more job in the publish workflow,
after `library-publish`:

```yaml
# .github/workflows/publish.yml
jobs:
  publish:
    uses: beplus/setup-beplus/.github/workflows/library-publish.yml@v2
    # … as it is
  docs-bundle:
    needs: publish
    if: github.ref_name == 'dev'
    uses: beplus/setup-beplus/.github/workflows/docs-bundle.yml@v2
    permissions:
      contents: write
      pages: read
    secrets: inherit
    with:
      working-directory: packages/sites/portal
      package: packages/core/cli # the package whose release carries the bundle
      prebuild: node common/scripts/install-run-rush.js build --to @beplus/cli
```

- **A job, not `on: release`.** library-publish creates its releases with
  `GITHUB_TOKEN`, and an event that token causes starts no workflow.
- **On dev only.** The releases are made there; stage and prod promote them, and
  keep their assets.
- **The release is found, not passed:** the tag of `package`'s newest
  `CHANGELOG.json` entry on the branch. The site is built from that tag, so the
  bundle is the release's even when dev has moved on.
- **Once per release.** A release that has no GitHub release, or already carries
  `docs-bundle.tgz`, is left alone (`overwrite: true` replaces it), so a push that
  released nothing does nothing. It warns when the site's `site.version` is not
  the released version.
- **Backfill** an earlier release with `tag`, e.g. `tag: "@beplus/cli_v2.11.0"`
  from a `workflow_dispatch` caller — built from that tag, so its portal must
  already have `pack`.

The other inputs are docs-pages.yml's: `build`, `output`, `environment` and
`node-version`. It needs `@beplus/docs-site >= 1.0.0-next.19` (beplus/docs#31).

An estate's desktop app — an Electron shell over its deployed console
(bepluscloud's beplus app, Mountaineer's, MRKIT's) — is released for macOS,
Windows and Linux by **`desktop-release.yml`**. bepluscloud released all three
from one tag; the other two carried a Mac-only copy of its first half that
differed by names alone. Those names are the inputs (BE-281, under I-34):

```yaml
# .github/workflows/desktop-release.yml — keep your own triggers
name: Desktop Release
on:
  push:
    tags: ["mountaineer/desktop/v*"]
  workflow_dispatch:
permissions:
  contents: read
  id-token: write
concurrency:
  group: desktop-release
  cancel-in-progress: false
jobs:
  release:
    uses: beplus/setup-beplus/.github/workflows/desktop-release.yml@v2
    with:
      app-dir: packages/apps/desktop
      project: "@mountaineer/desktop"
      product: Mountaineer
      tag-prefix: mountaineer/desktop/v
      feed-url: https://desktop.mountaineer.im/mountaineer
      release-role: arn:aws:iam::270953801504:role/github-actions-ironmountain-cz-monorepo-main-desktop-release
      release-bucket: be-desktop-releases-270953801504
      s3-prefix: mountaineer
      environment: shared
      windows: ${{ vars.BE_DESKTOP_WINDOWS }}
      linux: ${{ vars.BE_DESKTOP_LINUX }}
      npm-target: ${{ vars.BE_NPM_TARGET }}
    secrets: # every one, by name, whatever level it lives at
      BE_NPM_TOKEN: ${{ secrets.BE_NPM_TOKEN }}
      BE_GITHUB_APP_ID: ${{ secrets.BE_GITHUB_APP_ID }}
      BE_GITHUB_APP_PRIVATE_KEY: ${{ secrets.BE_GITHUB_APP_PRIVATE_KEY }}
      BE_APPSTORE_CONNECT_KEY_ID: ${{ secrets.BE_APPSTORE_CONNECT_KEY_ID }}
      BE_APPSTORE_CONNECT_KEY_ISSUER_ID: ${{ secrets.BE_APPSTORE_CONNECT_KEY_ISSUER_ID }}
      BE_APPSTORE_CONNECT_KEY_CONTENT: ${{ secrets.BE_APPSTORE_CONNECT_KEY_CONTENT }}
      BE_FASTLANE_MATCH_PASSWORD: ${{ secrets.BE_FASTLANE_MATCH_PASSWORD }}
      AZURE_TENANT_ID: ${{ secrets.AZURE_TENANT_ID }}
      AZURE_CLIENT_ID: ${{ secrets.AZURE_CLIENT_ID }}
      AZURE_CLIENT_SECRET: ${{ secrets.AZURE_CLIENT_SECRET }}
```

Every estate's caller is this file, with its own `with:` values: bepluscloud's,
Mountaineer's and MRKIT's differ in nothing else.

- **plan** refuses a tag whose commit the repository's default branch does not
  hold (from the event, never an input), reads `app-dir`'s package.json version,
  refuses a tag that is not `<tag-prefix><version>`, and decides which platforms
  build.
- **build-mac** (on a tag) claims `environment` for its secrets and builds both
  architectures in one electron-builder run, signed and notarized through the
  package's fastlane `build` lane, from the match store `signing-repo`
  (beplus/apple-signing by default). Then it checks the
  signature, Gatekeeper and the staple, and smoke-tests the packaged app.
- **build-windows** (when `windows` is `unsigned` or `signed`) builds one NSIS
  installer for x64 and arm64. `signed` goes through Azure Trusted Signing
  (`BE_WIN_SIGNING_*`, `AZURE_*`). `unsigned` checks that the pack names no
  publisher, so its copies take the first signed update.
- **check-windows** (after build-windows, on ubuntu) runs `beplus electron
  check win` on the Windows pack. The beplus CLI cannot be set up on a Windows
  runner yet (`be` has no Windows build), so build-windows hands the two exes,
  the installer and latest.yml over as the artifact `windows-pack`.
- **build-linux** (when `linux` is `on`) builds a .deb and an AppImage for x64
  and arm64 on ubuntu-22.04, writes `SHA256SUMS-<version>-linux.txt`, and
  smoke-tests the AppImage and the installed .deb under Xvfb.
- **publish** (on a tag) claims **no** environment, because the release role
  trusts the tag's subject. It refuses a version already in the bucket, uploads
  the installers immutable and then each platform's manifest uncached, and reads
  the feed back.
- **The release role** should trust the tag's subject only together with
  `job_workflow_ref` =
  `beplus/setup-beplus/.github/workflows/desktop-release.yml@refs/tags/v2` (the
  ref the caller uses), and reach only its `s3-prefix/*` in the bucket. Then a
  workflow that a tag's commit brings along can't take the role, and nothing
  publishes without plan's checks. bepluscloud's role does this
  (`packages/aws/desktop`).
- **Run workflow** (any branch) packs Windows unsigned and Linux for a try,
  keeps them as the run's artifacts `windows-try` and `linux-try`, and
  publishes nothing.

After each pack, **`beplus electron check mac|win|linux`** checks it: the
Electron fuses, both architectures, the installers and manifests, the .debs'
insides, and the Windows and Linux icons (the rounded tile). That is
[`@beplus/cli-plugin-electron`](https://github.com/beplus/desktop/tree/dev/packages/cli/plugin-electron),
one copy for every estate (BE-281). The CLI does not bundle it, so each job
installs it with the [`cli`](./cli/README.md#plugins) action's `BE_CLI_PLUGINS`, at
the exact version the workflow names (`BE_ELECTRON_PLUGIN`). A setup-beplus
release moves that version, so a caller changes nothing. The same plugin draws
an app's icons from its artwork (`beplus electron icons`), and
`beplus docs show electron` is its guide.

What the app must provide: `bundle exec fastlane build` for the Mac, the npm
scripts `dist:win`, `dist:win:local` and `dist:linux`, and a packer that writes
`BE_DESKTOP_UPDATE_URL` into app-update.yml. The check reads its names from
electron-builder.yml: `productName`, `linux.executableName`, a `protocols`
scheme, `win.icon` and `linux.icon`, and package.json's `desktopName` (fpm also
wants `homepage` for the .deb). The file names are electron-builder's
defaults for the Mac; `nsis.artifactName` is `<product>-Setup-${version}.${ext}`,
`appImage.artifactName` is `<product>-${version}-${arch}.${ext}`, and
`deb.artifactName` is `<product>_${version}_${arch}.${ext}`, which installs to
`/opt/<product>/<executable>`. A smoke run (`BE_DESKTOP_SMOKE=1`) prints a JSON line
last, holding `"smoke":"ok"` and `"version":"<version>"`.

| Input | Default | |
|---|---|---|
| `app-dir`, `project`, `product` | required | The package's folder, its Rush project, electron-builder's productName (no spaces) |
| `executable` | `product`, lower case | `linux.executableName` |
| `tag-prefix`, `feed-url` | required | The tag without its version; the feed installed copies read |
| `release-role`, `release-bucket`, `s3-prefix` | required | publish's role, the feed's bucket, and the key prefix the feed's path serves |
| `environment` | required | The GitHub environment holding the build secrets (`shared`, `main`) |
| `signing-repo` | `beplus/apple-signing` | The fastlane match store, as owner/name (MRKIT: `mrkithq/apple-signing`) |
| `mac` | `true` | Build and publish the Mac on a tag |
| `windows` | none | `unsigned` or `signed`; pass `vars.BE_DESKTOP_WINDOWS` |
| `linux` | none | `on`; pass `vars.BE_DESKTOP_LINUX` |
| `npm-target` | `beplus.cloud` | npm.<target>; pass `vars.BE_NPM_TARGET` |
| `test`, `test-windows`, `test-linux` | `npm test` | The tests in `app-dir` per platform |
| `linux-apt` | none | Extra apt packages for the Linux job |
| `linux-check` | none | More checks of the installed x64 .deb after its smoke run (the beplus app: its Terminal) |
| `build-env` | none | `KEY=VALUE` lines for every pack and smoke run (not secrets) |
| `smoke-match` | none | A string the smoke line must also hold (e.g. the console's origin) |
| `node-version`, `aws-region` | `BE_NODE_VERSION` then `22.14`, `us-east-1` | |

Secrets go **by name**, all ten of them as above, because GitHub passes
`inherit` only to a workflow of the same organization or enterprise. A
repository's or an organization's secret reaches the workflow only through the
caller's `secrets:` block; one the block leaves out arrives empty (Mountaineer's
and MRKIT's first tags failed that way: `BE_APPSTORE_CONNECT_KEY_CONTENT isn't
set`). A secret in `environment` is read by the jobs that claim it and wins over
a passed one. build-mac checks its seven secrets before it builds, and
build-windows its npm token (and `AZURE_*` for a signed release), naming each one
that is empty.

The Apple team that signs the Mac app, and names the match store's branch, is
`BE_APPLE_DEVELOPER_TEAM_ID` and `BE_APPLE_DEVELOPER_TEAM_NAME`. Variables are
the caller's own, so nothing passes them: a repository's, organization's or
`environment`'s variable wins when set (a product with its own team, as MRKIT),
and otherwise the app's `fastlane/.env.default` stands (the beplus team).
build-mac stops before the build when neither names one. Without it, match
fails late with `fatal: '' is not a valid branch name`.

### Pinned by commit

Every action the shared workflows and actions use is pinned by commit, with its
version as the line's comment (`actions/checkout@<sha> # v4.4.0`): a tag can be
moved to other code, a commit cannot (bepluscloud security CI-10). This
repository's own actions are the exception, which callers pin by its major tag
(`@v2`). `test/pins.sh` (Test supply chain) fails a `uses:` that is neither. To
move an action, take the commit its new tag names (`git ls-remote --tags
https://github.com/<owner>/<repo>`) and write both.

---

## Quick Start

```yaml
name: Example Workflow

on: push

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1

      # The version pinned in beplus.estate.json → cli.version
      - uses: beplus/setup-beplus/cli@v2

      - uses: beplus/setup-beplus/git@v2

      - run: beplus --version
```

---

## Documentation

See each action's README for detailed configuration options, prerequisites, and troubleshooting:

- [beplus CLI Action](./cli/README.md)
- [beplus Git Action](./git/README.md)
