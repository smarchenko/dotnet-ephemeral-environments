# Stage 5b, step 1: security of the code and of the workflows. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every action is pinned by commit SHA, a zizmor finding fails `workflow-checks`, and Dependabot can open update PRs that do not go red for lack of secrets.

**Architecture:** Pins and `persist-credentials: false` are edits of the existing workflows, held by one new Pester file that reads every workflow. zizmor is a second container in the existing `tools/workflow-check.ps1`. Dependabot is one config file plus an author guard in `preview.yml`. CodeQL is a repository setting: docs and an acceptance step only.

**Tech Stack:** GitHub Actions, zizmor (Docker), actionlint, Dependabot, PowerShell 7, Pester 6.2.0.

**Spec:** `docs/superpowers/specs/2026-12-17-stage-5b-1-security-scans-design.md`

## Global Constraints

- **Never commit.** Stop after each task, report in Ukrainian: what was added, how it works, how to run and test it, and a commit message.
- Pin format: `owner/repo@<40 lowercase hex> # vX.Y.Z`, the exact release the current major tag points to.
- zizmor: image pinned by tag and `@sha256:` digest, `--offline`, default persona.
- Dependabot: weekly, minor and patch in one group per ecosystem, majors separate, cooldown 7 days, no auto-merge.
- No assertion of an existing test is changed or weakened; report every edited existing test file.
- LF line endings. English in code, comments and docs. PowerShell passes `./tools/script-analysis.ps1`.

## Review Focus

1. A SHA that is the object id of an annotated tag instead of its commit: it looks pinned and fails on the runner. Resolve and verify the commit (Task 1, step 3).
2. `uses:` written as `- uses:` and as `uses:` under a named step: the test must see both, or it is blind like the `- run:` scanner was in B2 (Task 1, fixture cases).
3. A docker or network failure of zizmor must read as a failed check, never as "no findings" (Task 2, any non-zero exit fails).
4. A workflow that is valid only with persisted credentials: none is known; the PR's own CI run proves it (Task 3, acceptance).
5. The Dependabot guard must not change what the Run workflow button does: the condition is added inside the `pull_request` branch only (Task 3, exact test).

---

### Task 1: Pinned actions and checkouts without a token

**Files:**
- Create: `tests/deploy/WorkflowPins.Tests.ps1`
- Modify: `.github/workflows/ci.yml`, `cleanup.yml`, `preview.yml`, `ai-review.yml`; the spec ("Decisions during implementation"), `docs/STATUS.md`

**Interfaces:**
- Produces: all workflows clean under zizmor's `unpinned-uses` and `artipacked`, which Task 2's real run relies on.

- [ ] **Step 1: Write the tests.** Two functions in `BeforeAll`, both over lines so fixtures can call them: `Get-UnpinnedUses([string[]] $Lines)` returns every `uses:` value that is neither local (`./`) nor `owner/repo[/path]@[0-9a-f]{40} # v\d+\.\d+\.\d+`; `Get-CheckoutsKeepingToken([string[]] $Lines)` splits steps at `- ` of the steps' indentation and returns each `actions/checkout` step that has no `persist-credentials: false`. Tests:
  - fixtures: `- uses: a/b@v1` is reported; `uses: a/b@v1` under `- name: x` is reported; 40-hex without a version comment is reported; 40-hex with `# v1.2.3` and `./local` are not.
  - fixtures: two checkouts where only the first has `persist-credentials: false` give exactly one result; a `persist-credentials: false` of the *next* step does not excuse the previous one.
  - real files: for each `*.yml` in `.github/workflows` (`-ForEach`, with a guard that at least 4 files were found), both functions return nothing.
- [ ] **Step 2: Run** `pwsh -NoProfile -c "Invoke-Pester tests/deploy/WorkflowPins.Tests.ps1 -Output Detailed"`. Expected: fixture tests pass, real-file tests FAIL on `ci.yml` and the other files that use a tag.
- [ ] **Step 3: Resolve the SHAs** for `actions/checkout` v7, `actions/setup-dotnet` v6, `actions/setup-node` v7: `gh api repos/<r>/commits/<major-tag> -q .sha` (the commits endpoint dereferences annotated tags), then find the `vX.Y.Z` tag with the same commit. Record the three in the spec.
- [ ] **Step 4: Edit the workflows:** every `uses:` of the three actions to the pin format; add `persist-credentials: false` to each checkout that lacks it, keeping its other `with:` keys.
- [ ] **Step 5: Run** the new file (all pass), then `./tools/script-tests.ps1`, `./tools/script-analysis.ps1`, `./tools/workflow-check.ps1`. Expected: all exit 0.

### Task 2: zizmor in the workflow check

**Files:**
- Create: `tests/deploy/WorkflowCheck.Tests.ps1`
- Modify: `tools/workflow-check.ps1`; `docs/development.md` ("Workflow checks"), the spec, `docs/STATUS.md`

**Interfaces:**
- Consumes: clean workflows from Task 1.
- Produces: `./tools/workflow-check.ps1`, exit 0 only when actionlint and zizmor both exit 0.

- [ ] **Step 1: Write the tests** (spec scenarios 3-6). Each behaviour case runs the script in a child `pwsh` whose wrapper defines `function docker`: it appends `actionlint` or `zizmor` (by the image in `$args`) to a file in `$TestDrive` and sets `$global:LASTEXITCODE` from the case. Assertions:
  - script text matches `zizmor:v?[0-9.]+@sha256:[0-9a-f]{64}`
  - actionlint 0, zizmor 14 → exit code exactly 1; calls are `actionlint`, `zizmor`
  - actionlint 1, zizmor 0 → exit code exactly 1; calls are `actionlint`, `zizmor`
  - actionlint 0, zizmor 125 (docker could not run) → exit code exactly 1
  - both 0 → exit code 0; calls are `actionlint`, `zizmor`
- [ ] **Step 2: Run them.** Expected: FAIL (no zizmor image, one call recorded); the existing behaviour of a failing actionlint stops before zizmor.
- [ ] **Step 3: Pin the image:** pull the latest stable `ghcr.io/zizmorcore/zizmor` release tag, read its digest the way the comment above `$actionlintImage` describes.
- [ ] **Step 4: Change the script:** run both containers on the same read-only copy, collect the names of the tools that exited non-zero, print `FAILED: <tool>` (and on GitHub one `::error` per tool), `exit 1` if any. Update `.DESCRIPTION`.
- [ ] **Step 5: Run** the new tests (pass), `./tools/workflow-check.ps1` for real (Expected: both sections, `Workflow checks passed.`), `./tools/script-tests.ps1`, `./tools/script-analysis.ps1`.
- [ ] **Step 6: Prove it for real once,** on a copy of the repo in the scratchpad: change one pin back to `@v7` and run the script there. Expected: exit 1 with `unpinned-uses`.
- [ ] **Step 7: Docs:** "Workflow checks" in `docs/development.md`: what zizmor checks, `# zizmor: ignore[rule]` with a reason, how to update a pinned action and the two images.

### Task 3: Dependabot, the preview guard, docs

**Files:**
- Create: `.github/dependabot.yml`, `tests/deploy/Dependabot.Tests.ps1`
- Modify: `.github/workflows/preview.yml`, `docs/development.md`, `docs/decisions.md`, `docs/STATUS.md`, the spec

- [ ] **Step 1: Write the tests** (spec scenarios 7-8, text checks):
  - `dependabot.yml` has exactly four `package-ecosystem` entries: `github-actions` `/`, `nuget` `/`, `npm` `/tests/bruno`, `docker` with `/src/EphemeralEnvs.Api`, `/src/EphemeralEnvs.DbTool`, `/src/EphemeralEnvs.Web`; each entry has `interval: weekly`, a group with `update-types: [minor, patch]` and `default-days: 7` under `cooldown`.
  - the `if:` of job `deploy` and of job `destroy`, extracted and compared exactly: today's text plus `github.event.pull_request.user.login != 'dependabot[bot]'` inside the `pull_request` parenthesis; the `workflow_dispatch` line is byte-for-byte what it is today.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Create `.github/dependabot.yml`** (version 2, `directories:` for docker).
- [ ] **Step 4: Edit the two conditions in `preview.yml`** and the rules comment at the top of that file.
- [ ] **Step 5: Docs:** `docs/development.md` CI section: Dependabot PRs (when they come, what runs on them, how to treat a major), where CodeQL results are and how it is switched on. `docs/decisions.md`: one entry. `docs/STATUS.md`: awaiting review, then acceptance.
- [ ] **Step 6: Final checks,** each exit 0: `./tools/script-tests.ps1`, `./tools/script-analysis.ps1`, `./tools/workflow-check.ps1`.
- [ ] **Step 7: Acceptance guide for the user** (in the report): PR with all jobs green (this proves the SHAs and the checkouts without a token) → add `workflow-checks` to `protect-master` → switch on CodeQL default setup and look at the first scan in the Security tab → after the merge, Insights → Dependency graph → Dependabot shows four ecosystems, and on its first PR the `preview` jobs are skipped.
