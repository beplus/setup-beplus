# The PR gate: run each check once, where it counts

One mechanism, in every beplus estate (bepluscloud/ai, every `beplus/*` library,
MRKIT, Mountaineer), that decides whether a pull request's checks run. Every
reusable workflow here takes it as `pr-gate: true`. A repository's own workflow
adds it as one job (see [Your own workflow](#your-own-workflow)).

## Why

Measured on bepluscloud/ai over 11 days (2026-11-05 to 11-16, every run):
console CI was 3,823 minutes of `checks`, about 13 minutes a run.

| What the run was on | Share of console minutes |
|---|---|
| a PR that changes the console, top of its stack or alone | 53% |
| a PR that changes the console, but **lower in a stack** | 29% |
| a PR lower in a stack that **does not touch the console** | 11% |
| a PR alone or on top that **does not touch the console** (desktop, docs) | 7% |

So about 47% ran for nothing. The library repositories had the opposite
problem: `ci.yml` ran on PRs into `dev` only, so a stack's bottom PR ran and its
top never did.

## The rules (PG-D1 to PG-D8; say if one is wrong)

- **PG-D1: A draft runs nothing.** Agents open drafts, test each branch locally,
  link the stack, then mark the PRs ready. `ready_for_review` starts the run.
- **PG-D2: In a stack, only the top PR runs.** Its head holds every change of the
  PRs below it, and a stack merges in one go (`gh stack merge`), so `dev` ends at
  the top's tree. A PR skips only when a **ready** PR is above it: one based on
  its branch, or on the branch of a draft that is. The checks a lower PR skips
  report "skipped", with the reason in the run's summary ("#681 is based on
  #680's branch…").
  - **The PR above must hold this one's head commit.** The gate asks GitHub to compare the
    two heads. A ready PR above that was not rebased onto a new commit of this one, or that
    only names this branch as its base, tests none of it: then this PR runs its own checks,
    and says so ("#681 is above #680 but does not hold its head…"). Rebase the stack to have
    the top cover it, and push its branches together (one `git push` that names them all):
    for a stack pushed branch by branch the gate asks once more, 20 seconds later, and no
    longer. When GitHub does not answer, the checks run (PG-D6).
  - **A release PR (`dev` into `main`) is in no stack.** The PRs into `dev` are not "above"
    it, so it runs its own checks.
  - **A draft above covers nothing.** A draft runs nothing (PG-D1), so a PR whose
    only PRs above are drafts runs its own checks, and its summary says so
    ("Only drafts are above #885 (#886)…"). Before this rule, bepluscloud/ai#885
    reported "skipped" under the draft #886 and merged into `dev` without
    console CI.
  - **A ready PR above a draft above a PR** (#1 ← draft #2 ← ready #3): #3 is the
    top and runs, and its tree holds #2's and #1's changes, so #1 skips ("#3
    (ready) is above #1 in its stack, past the draft #2…") and the draft #2 runs
    nothing. The stack cannot merge until #2 is marked ready. Once it is, #3
    above it covers it and it skips. #1 can merge on its own before that, as
    any lower PR can (see "A PR merged on its own" below).
  - **A top PR turned back into a draft** leaves the PRs below it with their
    "skipped". Nothing re-runs them by itself. Push to the PR below, or mark it
    ready again, to give it its own run.
  - **What this gives up:** the commits between the bottom and the top of a
    stack are not each tested on `dev` (`git bisect` is coarser by a stack).
    Releases are cut from `dev`'s head, which is what the top tested.
  - **A PR merged on its own** (it leaves the stack, or the stack is merged part
    way) has nothing above it, so its next run is its own. It needs a run before
    it merges: push to it, or mark it ready again (`beplus gh pr ready <n> --undo`,
    then `beplus gh pr ready <n>`).
  - **Which PR broke it** is usually clear from the failing test. Otherwise run
    that suite on the lower branches locally, as every branch is tested before it
    is marked ready.
- **PG-D3: Only what the stack changes.** With `projects`, Rush's own
  `rush list --impacted-by git:<fork point>` decides. That covers dependencies
  between workspace projects and the lockfile, project by project: a lockfile
  change marks only the projects whose dependencies moved. With `paths`, a
  changed file matching one of the globs decides. Either one is enough.
  A moved file counts at both its paths.
  - **In a private repository** the gate fetches the root branch with the job's own
    token, so the job needs `contents: read`. That one step has the token, in its
    environment. The checkout keeps no credentials, because the step that decides runs
    the pull request's own code (Rush's `install-run`, its plugins). The clone is
    partial, so the same step brings the files the stack changes as they were on the
    root (Rush reads the lockfile there), and nothing after it asks GitHub. In v2.33.1
    and before, the fetch had no credentials: every check ran on every PR of a private
    repository, with the warning "Could not fetch dev; the checks run."
- **PG-D4: The diff is the whole stack's.** It runs from where the stack left its
  root branch (`dev`, `main`, `_versions/…`): the gate follows each PR's base down
  while an open PR has that branch as its head. Never from the PR's own base,
  which for the top of a stack is the PR below it.
  - **A base branch is the floor.** `dev`, `stage`, `prod`, `main` (the `base-branches`
    input), the repository's default branch and `pins-base` end the walk, whatever open PR
    has one as its head: an open `dev` into `main` leaves every stack's root at `dev`, with
    its environment and its prerelease pins check (PG-D8). `effort/<slug>` and `_versions/…`
    are not floors: with an open PR from one, the root is that PR's base.
  - **The root is found, or the gate fails.** Callers run their jobs in the root's
    environment, and one that does not exist has no secrets: beplus/worker#28, 21 steps
    above `dev`, got the branch 20 steps down as its root, ran without the npm token, and
    failed on package checksums. So the gate follows up to 100 PRs down, asks again when a
    lookup fails, and otherwise stops with an error that says why. Only a caller without
    `pull-requests: read` gets the PR's own base as the root (PG-D6).
- **PG-D5: Files every build reads run everything** (`always`): workflows,
  `rush.json`, the root `package.json`, `beplus.estate.json`, Rush's config JSON,
  `.npmrc` and `.pnpmfile.cjs`, `common/autoinstallers/` and `common/scripts/`. The
  lockfile is not among them, because Rush attributes it per project.
- **PG-D6: It fails open.** If GitHub cannot be asked (the caller did not grant
  `pull-requests: read`), the root branch cannot be fetched, or git or Rush cannot
  answer, the checks run, with a warning saying why. The gate never stops a check it could not reason about. The exception is
  a stack whose root it may look for and cannot reach (PG-D4).
- **PG-D7: Skipped inside the workflow, never by `on.*.paths`.** A job skipped by
  `if:` reports "skipped", which a required check accepts. A workflow a `paths:`
  filter left out reports nothing, and a required check waits forever. A
  `paths:` filter also sees only the top PR's own commits, so with PG-D2 it
  would skip the one run that covers the stack. **Turning the gate on means
  removing the caller's `pull_request` `paths:`/`branches:` filter**, and
  passing the paths as `gate-paths` where the workflow takes them.

- **PG-D8: dev never takes an open project's prerelease** (AR-D14 of "Agents review
  agents"). A project's branch (`effort/<slug>` until R2) publishes `x.y.z-<slug>.<n>` under
  the dist-tag `<slug>` (`project-prerelease/`), and a product working on that project
  pins it. Landing in `dev`, the pin must be the library's real `x.y.z`. So the gate's
  `pins` step refuses a stack whose root is `pins-base` (`dev`) while any
  `package.json` (none under `node_modules` or `common/temp`) or Rush's
  `common-versions.json` or `pnpm-config.json` (`globalOverrides`) pins a version whose
  prerelease id is an open project's slug, in any part of a range, or the dist-tag that is
  the slug. A version that `.pnpmfile.cjs` sets is code, and is not read.
  - **"Open"** is the simplest rule that holds: an `effort/<id>` branch exists in
    **this** repository, or is the PR's own head. A project has its branch in every
    repository it works in (AR-D1), so a product pinning a project's prerelease is in
    that project and has the branch. A slug with no branch here (a project that landed,
    or one this repository is not in) passes. The pinned package's own repository is
    not asked: a package's name does not say which repository it lives in.
  - **`next` is never a project's**, and is not looked up: libraries still on
    `next.N` are untouched. `project-prerelease` refuses `next` (and `latest`, `dev`,
    `stage`, `prod`, `catch-up`, `alpha`, `beta`, `rc`, `canary`) as a slug.
  - **It fails closed**, unlike PG-D6: a pin whose project GitHub would not look up
    refuses the PR too. Only a prerelease pin reaches the lookup, and the gate
    guards `dev`.
  - **Where it runs:** the stack's top (its tree holds every PR below it), never a
    draft or a PR the top covers. With no `projects` or `paths`, it checks out the
    `package.json` files and the two Rush files alone (sparse, depth 1). The step fails, so the gate's job
    fails; every reusable workflow here then fails its check job, so a required
    check never reads "skipped" for a refused PR, or for a gate or plan job that
    failed any other way. Off: `prerelease-pins: false`.

## Rolling it out

`pr-gate` is **off by default in every reusable workflow**, so moving `v2`
changes no caller. Each caller turns it on in one change:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]  # PG-D1
    # no `paths:` and no `branches:` (PG-D7)

permissions:
  contents: read
  pull-requests: read   # PG-D2: which PRs are based on this one

jobs:
  console:
    uses: beplus/setup-beplus/.github/workflows/app-ci.yml@v2
    with:
      project: "@bepluscloud/console"
      pr-gate: true          # draft, top of the stack, and @bepluscloud/console's impact
      # gate-paths: |        # instead of the project's impact, for a check that reads a few files
      #   packages/apps/console/app/*
```

| Workflow | What `pr-gate: true` decides by |
|---|---|
| `app-ci.yml` | draft, top-only, `project`'s Rush impact (or `gate-paths` instead) |
| `library-ci.yml` | draft, top-only. Claims the environment of the stack's root, not the PR's base |
| `docs-pages.yml` | draft, top-only, and `gate-paths` when given, for pull requests (a push builds and publishes as before) |
| `db-migrations-pr.yml` | draft, top-only, the database project's Rush impact (or `gate-paths` instead) |
| `api-pr.yml` | draft, top-only, a change under the API `package` (or one of `gate-paths` besides) |
| `infra-diff.yml` | draft, top-only with `gate-paths` (else every ready PR, as its `paths:` caller had it) |

A called workflow cannot ask for more than its caller grants, and asking fails
every caller that does not grant it. So none of these names
`pull-requests: read`. Where a workflow had a workflow-wide `permissions`, that
block moved to the jobs, and the gate's job takes the caller's token as it is.

## One gate for many checks

GitHub bills every job at least a minute. A repository with six workflows on a pull request starts six gates, and pays
six minutes also when all six answer "nothing to run": in bepluscloud/ai about 410 gate minutes a day (2026-12-28 to
12-31). `pr-gate.yml` is one job that answers for all of them, and a check that does not run never starts.

One workflow of the repository has the `pull_request` trigger. It asks the gate, and calls the checks:

```yaml
jobs:
  gate:
    if: ${{ !github.event.pull_request.draft }}
    uses: beplus/setup-beplus/.github/workflows/pr-gate.yml@v2
    with:
      checks: |
        {
          "service": { "projects": "@bepluscloud/service" },
          "api": { "paths": "packages/data/api/*" },
          "library": {}
        }
  service:
    needs: gate
    if: ${{ fromJSON(needs.gate.outputs.checks || '{}').service.run == 'true' }}
    uses: beplus/setup-beplus/.github/workflows/app-ci.yml@v2
    with:
      project: "@bepluscloud/service"
      gate: ${{ toJSON(fromJSON(needs.gate.outputs.checks).service) }}
```

- **`checks`** takes each check's `projects` and `paths`, as the action does. A check with neither (`{}`) runs on every
  stack's top.
- **`gate`** hands a workflow its answer: whether it runs, the stack's root and whether the PR is the top. `app-ci.yml`,
  `api-pr.yml`, `db-migrations-pr.yml`, `library-ci.yml` and `docs-pages.yml` take it, and start no gate of their own then.
  Without it they work as before.
- **The secret scan** of `app-ci.yml` runs on every stack's top, also when the project's checks have nothing to do. Start
  that check with `.run == 'true' || ….top == 'true'`.
- **A gate that fails is red, and no check starts.** A ruleset that requires checks by name must require the gate too:
  the others report "skipped", which it accepts.
- **One minute a push stays.** GitHub's event does not say what is above a PR in its stack, so one job has to ask.

## Your own workflow

```yaml
jobs:
  gate:
    runs-on: ubuntu-latest
    outputs:
      run: ${{ steps.gate.outputs.run }}
    steps:
      - id: gate
        uses: beplus/setup-beplus/pr-gate@v2
        with:
          projects: "@mcl/console"        # or paths:, or neither (draft + top-only)
  test:
    needs: gate
    if: needs.gate.outputs.run == 'true'
    # …
```

A job further down that `needs: test` and has an `if:` of its own must spell out
its status (`!cancelled() && needs.test.result == 'success' && …`). An implicit
`success()` treats a skipped job anywhere up the chain as not succeeded.

**A refused PR (PG-D8)** fails the gate's step, so the gate's job fails. A job that
`needs` it with `if: needs.gate.outputs.run == 'true'` is then skipped, and a required
check accepts "skipped". So give the gate step `continue-on-error: true`, an output
`refused: ${{ steps.gate.outcome == 'failure' && 'true' || '' }}`, run the check job
when it is `true` too, and fail that job's first step then, as library-ci.yml and
app-ci.yml do.

## The cache every PR reads

A cache is scoped to the ref that saved it. A PR reads its own, its base's and
the default branch's, never another PR's. Saving from a PR (about 40 s a run)
therefore served only that PR's next push. `app-ci.yml`, `library-ci.yml` and
`db-migrations-pr.yml` now **restore on a PR and save only off one**, and
[`rush-cache.yml`](../.github/workflows/rush-cache.yml) saves the one they all
read, from the default branch, under the key they restore.
