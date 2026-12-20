# Stage 5b, step 1: security of the code and of the workflows

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract | None | |
| Data | None | |
| Design | Actions pinned by commit SHA, zizmor inside the existing job `workflow-checks`, CodeQL by GitHub's default setup, Dependabot version updates ([alternatives](#alternatives)) | [Design](#design) |
| Security | A moved tag can no longer change what runs; the token is not left on disk after checkout; new findings in workflows fail a check; code is scanned for data-flow vulnerabilities | [Design](#design) |
| Compatibility | Dependabot will open PRs: the preview jobs must skip them, they get no secrets | [Dependabot](#4-dependabot-version-updates) |
| Performance | `workflow-checks` gets one more container run (seconds); CodeQL runs next to the CI, not inside it | |
| Dependencies | zizmor (Docker image pinned by digest); no new packages or actions | [zizmor](#2-zizmor) |
| Tests | 8 Pester scenarios + the user's acceptance on GitHub | [Test plan](#test-plan) |

**Assumptions (not in the requirements):** see [Assumptions](#assumptions).

**Open questions:** 0.

## Task

The build, the analyzers and the AI review look at a change. This step covers what they do not: data flow through the
code (CodeQL), the workflows that hold the secrets (zizmor, SHA pins) and dependencies that get old (Dependabot).

Success: zizmor reports nothing on `master` and fails the check on a new finding; CodeQL results are visible in the
Security tab; Dependabot opens grouped update PRs that go green without anybody's help.

Not done on purpose: Trivy and hadolint (step 5b-2), auto-merge of Dependabot PRs, fixing the 7 open alerts by hand
(Dependabot brings them), making CodeQL a required check, an own CodeQL workflow.

## Measurements (2026-12-16, on `master`)

- zizmor (offline, default persona): 27 findings of two kinds. 19 x `unpinned-uses` (High): `actions/checkout@v7`,
  `actions/setup-dotnet@v6`, `actions/setup-node@v7`. 8 x `artipacked` (Low): a checkout without `persist-credentials: false`.
  No injection, no excessive permissions.
- CodeQL default setup: `not-configured`; available languages: actions, csharp, javascript-typescript.
- Dependabot: no `dependabot.yml`; 7 open alerts (1 high), all npm dev dependencies of the Bruno CLI in `tests/bruno`.
- No job uses the git credentials after its checkout (the jobs that need history use `fetch-depth: 0`).

## Design

### 1. Pinned actions

- Every `uses:` of another repository is `owner/repo@<40-character commit SHA> # vX.Y.Z`, with the exact release the major
  tag points to on the day of the change. GitHub-owned actions too.
- Every `actions/checkout` has `persist-credentials: false`.

### 2. zizmor

- `tools/workflow-check.ps1` runs zizmor after actionlint: same copy of `.github/workflows`, image pinned by tag and digest,
  `--offline`, default persona, no network and no token needed. Both tools always run, so one failure does not hide the other.
- Any finding fails the script, like actionlint. A finding that is wrong for one place is silenced there with
  `# zizmor: ignore[rule]` and the reason on the line.
- No new job and no new script: locally it stays `./tools/workflow-check.ps1`.
- `workflow-checks` is not a required check today. To make it block a merge, the user adds it to `protect-master` (acceptance).

### 3. CodeQL

- Default setup, switched on by the user: Settings -> Advanced Security -> Code scanning -> CodeQL analysis -> Set up -> Default.
  No file in the repo.
- Informational. After the first scans the findings are triaged once, and whether it becomes required is decided then.

### 4. Dependabot version updates

- `.github/dependabot.yml`, weekly, ecosystems: `github-actions` (`/`), `nuget` (`/`), `npm` (`/tests/bruno`), `docker` (the three
  Dockerfile folders under `src/`).
- Minor and patch updates are **one grouped PR per ecosystem**; a major update is its own PR. A cooldown of 7 days, so a
  release that is pulled or compromised in its first days is not proposed.
- Nothing is merged automatically.
- `preview.yml`: the two jobs that react to `pull_request` (`deploy` on a push, `destroy` on close) get
  `github.event.pull_request.user.login != 'dependabot[bot]'`. A Dependabot PR gets no Environment secrets, so without the
  guard they fail red. An env deployed by the button from such a branch is still removed by the nightly cleanup.
- The AI review already skips Dependabot (B2). The other CI jobs need no secrets.

### 5. Docs

`docs/development.md` (CI and pull requests, workflow checks: zizmor, how to silence a finding, how to update a pin, what to do
with a Dependabot PR, where CodeQL results are), `docs/decisions.md`, `docs/STATUS.md`.

## Alternatives

| Option | Trade-off | Chosen |
|---|---|---|
| CodeQL default setup | One switch, GitHub keeps it current; little control, not visible in the repo | **Yes** |
| CodeQL workflow in the repo | Own queries, triggers and build; one more workflow to maintain | No, until a need appears |
| zizmor in `workflow-check.ps1` (Docker) | Same command locally and in CI, same pattern as actionlint | **Yes** |
| `zizmor-action` + SARIF | Findings in the Security tab; a third-party action and `security-events: write` | No |
| Pin only third-party actions | Less noise in diffs; needs a zizmor exception for `actions/*` | No: Dependabot updates the SHAs anyway |
| Renovate instead of Dependabot | More flexible; one more App with write access | No |

## Assumptions

- "Weekly, grouped, 7 days cooldown" is the right amount of PRs for a one-person PoC; it is one file to change.
- Docker image digests pinned inside `tools/*.ps1` stay manual: Dependabot does not read them.
- That Dependabot's grouped PRs go green as they are cannot be proved before the first ones arrive. A red one is information
  (a breaking minor), not a failure of this step.

## Test plan

Level: Pester in `tests/deploy/` (text checks on the workflow files and the script, like the existing workflow tests), plus
the existing gates and the user's acceptance. New tests are written first and seen red.

| # | Scenario | Level |
|---|---|---|
| 1 | Every `uses:` of another repository, in **every** file of `.github/workflows`, is a 40-character SHA with a `# vX.Y.Z` comment (a new workflow is covered without editing the test) | Pester |
| 2 | Every `actions/checkout` step, in every workflow, has `persist-credentials: false` in that same step (counted per step, not per file) | Pester |
| 3 | `workflow-check.ps1` pins the zizmor image by digest | Pester |
| 4 | `workflow-check.ps1` exits 1 when zizmor finds something and actionlint does not | Pester (docker mocked) |
| 5 | `workflow-check.ps1` exits 1 when actionlint fails and zizmor is clean, and zizmor still ran | Pester (docker mocked) |
| 6 | `workflow-check.ps1` exits 0 when both are clean | Pester (docker mocked) |
| 7 | `dependabot.yml` has the four ecosystems with their directories, weekly, a group for minor and patch, a cooldown | Pester |
| 8 | Both `pull_request` branches of the job conditions in `preview.yml` exclude a Dependabot author; the `workflow_dispatch` branches are unchanged | Pester |
| - | zizmor and actionlint are clean on the real workflows | `tools/workflow-check.ps1`, local and CI |
| - | The pinned SHAs really work: all CI jobs green on the PR of this step | CI |
| A | Acceptance: CodeQL switched on and its first scan is in the Security tab; `workflow-checks` added to `protect-master`; after the merge Dependabot opens its PRs and `preview` is skipped on them | the user |

## Decisions during implementation

- Task 1, pins (2026-12-17, the commits the major tags point to): `actions/checkout` v7.0.1 `3d3c42e5aac5ba805825da76410c181273ba90b1`,
  `actions/setup-dotnet` v6.1.0 `0f4a354dd5547a28c70b7853dbd95d5b67886e73`, `actions/setup-node` v7.2.0
  `8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce`. After the edit zizmor reports no findings.
- Task 2: zizmor 1.33.1. The container also gets `--network none`: `--offline` is zizmor's promise, this is Docker's. Checked for
  real: clean workflows pass, one pin put back to `@v7` in a copy fails with `unpinned-uses`.
- Task 3: as designed. The preview guard checks the author, so it also holds after a push by the owner to such a branch.
- Final review: **an exception to "a major is its own PR"**: majors of the Docker base images are ignored. No CI job builds the
  Dockerfiles and the preview is skipped on Dependabot's PRs, so `aspnet:11.0` would merge green and break every preview deploy.
  For the same reason the docs ask for a preview run before merging a Docker or Bruno update.
