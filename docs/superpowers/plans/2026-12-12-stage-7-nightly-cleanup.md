# Stage 7: Nightly Cleanup — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A nightly GitHub Actions run removes what is certainly unused on the server and reminds about stale envs.

**Architecture:** `cleanup.yml` calls `deploy/ci/cleanup.ps1`. The script reads the server and GitHub, asks one pure function (`Get-CleanupPlan`) what to do, then does it with the existing `destroy.ps1` and image prune.

**Tech Stack:** GitHub Actions, PowerShell 7, `gh`, Pester 5.5+, actionlint.

**Spec:** [`../specs/2026-12-11-stage-7-nightly-cleanup-design.md`](../specs/2026-12-11-stage-7-nightly-cleanup-design.md). Test numbers below (T1-T20) are its test plan.

## Global Constraints

- **Never commit.** After each task: report in Ukrainian, stop, the user reviews and commits. The user creates the branch (`feature/nightly-cleanup`).
- **An env is never removed because of its age.** `prod` / `production`: no action at all, not even a reminder.
- Stale: `now - DeployedAt >= stale_days` days (default 7). A database without an env is dropped only when older than 24 h.
- A lookup that fails must fail: all reading happens before the first change; one failed removal does not stop the others, the run ends non-zero.
- Workflow rules of 6b: no `${{ }}` in `run:`, secrets per step, `persist-credentials: false`, only `actions/*`, no secret or IP in a log.
- Do not weaken existing tests. Run: `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Minimal"` (never `-CI` in the repo root); `pwsh ./tools/workflow-check.ps1` after a workflow change. Both need Docker for some checks.
- Claude does not run workflows or change GitHub settings.
- Docs per CLAUDE.md in the task that changes how to use it; `docs/STATUS.md` after every task.

## Review Focus

- An env with an empty or unreadable `ee.deployed-at` → only reported, never destroyed (Task 1).
- `DeployedAt` (`...Z`) and `closed_at` compared on a machine that is not in UTC → the same answer (Task 1).
- The server answers for the envs but the database query fails → red, nothing removed, not "nothing to clean" (Task 2).
- `gh api` fails for one branch out of several → nothing at all is removed (Task 3).
- A person's comment that copies the reminder marker → never edited or deleted (Task 3).

---

### Task 1: The plan of a cleanup and its texts (pure)

**Files:**
- Create: `deploy/lib/EphemeralEnvs.Cleanup.psm1`
- Test: `tests/deploy/Cleanup.Tests.ps1`

**Interfaces:**
- Consumes: `Assert-SafeRefName`, `ConvertTo-CodeSpan` (Ci module; export the latter), `Test-ProductionEnv` (Deploy module).
- Produces:
  - `Get-CleanupPlan -Envs <object[]> -Databases <object[]> -PullRequests <hashtable> -Repository <owner/name> -Now <datetime> [-StaleDays 7]`
    - env: `Env, Branch, DeployedAt` (label string or DateTime); database: `Env, AgeHours` (`$null` = unknown).
    - `PullRequests[branch]` = `@{ Number; State ('open'|'closed'); ClosedAt; Repo }[]` (`Repo` = head repository, may be `$null`).
    - returns objects `{ Action = 'destroy'|'drop'|'remind'|'report'; Env; Branch; Days; Pr; Reason }`; "nothing" is not returned. `Pr` = `0` when none.
  - `Get-ReminderMarker -Env` → `<!-- ee-reminder:<env> -->`; `New-ReminderComment -Env -Days` → marker line, then ``⏰ Env `<env>` was last deployed <n> days ago and still takes room on the server.`` and ``Not needed? Actions → preview → Run workflow → destroy, env `<env>` ``.
  - `New-CleanupSummary -Plan <object[]> [-Images <string[]>] [-Failures <string[]>] [-DryRun]` → Markdown; dry run says "Would remove" / "Would remind"; empty everything → `Nothing to clean up.`

- [ ] **Step 1: Write the failing tests** (spec T1-T11, T17). One `It` per row of the spec, with `-Now 2026-12-20T00:00:00Z` and repository `me/repo`. The assertions that fix the edges:
  - open PR, deployed `-Now` minus 7 days → one `remind` with that `Pr` and `Days = 7`; minus 7 days plus 1 minute → nothing.
  - closed PR, `ClosedAt` after `DeployedAt` → `destroy`; before → never `destroy`.
  - closed + open PR → no `destroy`; a closed PR with `Repo = 'stranger/repo'` or `$null` → ignored.
  - env `prod` and `production`, env row and database row → empty plan.
  - database `AgeHours` 25 → `drop`; 24 → `drop`; 23 → nothing; `$null` → nothing.
  - branch `a;b` or `''` → one `report`; `DeployedAt` `''` or `'x'` → one `report`.
  - `DeployedAt = '2026-12-13T00:00:00Z'` as string and as DateTime give the same plan.
  - summary of an empty plan contains `Nothing to clean up.`; with `-DryRun` a destroy line starts under `Would remove`.
- [ ] **Step 2: Run to see them fail.** Expected: FAIL, module not found.
- [ ] **Step 3: Implement** the module. Times are compared as UTC (`[DateTimeOffset]`, a string without offset is UTC). Rule order as in the spec's table; texts go through `ConvertTo-CodeSpan`.
- [ ] **Step 4: Run all Pester.** Expected: all pass.

### Task 2: What is on the server, strictly; prune that can only look

**Files:**
- Modify: `deploy/lib/EphemeralEnvs.Deploy.psm1` (`Get-DeployedEnvs`, `Invoke-EnvImagePrune`, new functions, exports)
- Test: `tests/deploy/Inventory.Tests.ps1`

**Interfaces:**
- Produces:
  - `ConvertFrom-DatabaseAgeLines -Lines <string[]> -EnvNames <string[]>` → `{ Env; AgeHours }` of the `ee_*` databases no env name maps to; a line is `ee_name|<seconds>`; an empty or non-numeric age → `AgeHours = $null`.
  - `Get-ServerInventory` (inside `Use-DockerEnv`) → `{ Envs = rows of Get-DeployedEnvs without orphans; Databases = the above }`. **Throws** when the database query fails.
  - `Get-DeployedEnvs -SkipDatabases` (rows of envs only; default behaviour unchanged).
  - `Invoke-EnvImagePrune [-DryRun] [-PassThru]`: `-PassThru` returns the removed (dry run: removable) image references; `-DryRun` removes nothing.

Age query (my call: a database has no creation time, its `PG_VERSION` file does):

```sql
SELECT datname, EXTRACT(EPOCH FROM now() - (pg_stat_file('base/' || oid || '/PG_VERSION')).modification)::bigint
FROM pg_database WHERE datname LIKE 'ee\_%' ORDER BY 1;
```

- [ ] **Step 1: Write the failing tests:** `ee_a_b|90000` with env `a-b` → nothing; with no envs → `Env = 'a-b'`, `AgeHours = 25`; `ee_x|` → `AgeHours = $null`; a blank line is skipped. `Get-ServerInventory` with mocked `Get-DeployedEnvs` and an `Invoke-PlatformSql` that throws → throws. `Invoke-EnvImagePrune -DryRun -PassThru` with `docker` mocked in the module → returns the unused reference and never calls `docker image rm`.
- [ ] **Step 2: Run to see them fail.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all Pester.** Expected: all pass.
- [ ] **Step 5: Try the query on the local platform** (read-only): `pwsh -NoProfile -c "Import-Module ./deploy/lib/EphemeralEnvs.Deploy.psm1; Use-DockerEnv { Get-ServerInventory }"`. Expected: the local envs and orphan databases with ages in hours. If Docker is down, say so and leave the step open.

### Task 3: `cleanup.ps1` and the reminder comment

**Files:**
- Create: `deploy/ci/cleanup.ps1`, `deploy/ci/remove-reminder.ps1`
- Modify: `deploy/ci/set-comment.ps1`, `deploy/ci/update-comment.ps1`
- Test: `tests/deploy/CleanupScript.Tests.ps1`

**Interfaces:**
- Consumes: Task 1 (all), Task 2 (`Get-ServerInventory`, `Invoke-EnvImagePrune`).
- Produces:
  - `cleanup.ps1 [-StaleDays <0..365> = 7] [-DryRun]`; reads `GITHUB_REPOSITORY`, `GITHUB_STEP_SUMMARY`, `EE_*`, `GH_TOKEN`.
  - `set-comment.ps1 -Marker <string>` (default: the preview marker of `-Env`); the body must start with it.
  - `remove-reminder.ps1 -Env -Pr`: deletes the bot's reminder comment of that env, nothing when none. `update-comment.ps1` calls it when it has a PR (after a deploy and after a destroy).

- [ ] **Step 1: Write the failing tests** (T12-T16). Harness: copy `deploy/ci` and `deploy/lib` to `TestDrive`; replace `EphemeralEnvs.Deploy.psm1` with a fake (`Use-DockerEnv`, `Get-ServerInventory` and `Invoke-EnvImagePrune` driven by env variables, `Test-ProductionEnv`) and `destroy.ps1` with one that appends its arguments to a log and throws for an env named in `FAKE_FAIL`; run the script in a child `pwsh -Command` that first defines `function global:gh` (answers from env variables, logs every call, sets `$global:LASTEXITCODE`). Assert:
  - inventory throws → exit ≠ 0, destroy log empty; `gh` fails for the second branch → the same.
  - two envs to destroy, the first fails → both attempted, exit ≠ 0, the summary names the failure.
  - `-DryRun` → destroy log empty, `gh` log has no `POST`/`PATCH`/`DELETE`, the prune got `-DryRun`, summary says `Would`.
  - a real run: `destroy.ps1` gets `-Server -Env <e> -AsBranch <branch>` for an env, `-Server -Env <e>` for a database; the preview comment of a destroyed env is edited with `-Pr` of its closed PR.
  - reminder: no comment yet → one `POST`; the bot's comment exists → `PATCH`, no `POST`.
  - `remove-reminder.ps1`: bot comment → `DELETE`; the same marker from another user → no `DELETE`.
  - `update-comment.ps1` with a PR → the reminder of the env is deleted.
- [ ] **Step 2: Run to see them fail.** Expected: FAIL.
- [ ] **Step 3: Implement.** `cleanup.ps1`: inventory → pull requests per distinct safe branch (`gh api "repos/<repo>/pulls?head=<owner>:<branch>&state=all&per_page=100"`) → plan → unless dry run: destroy/drop one by one with `try`, comments, reminders → prune (after the destroys) → summary (file and host) → exit 1 on failures.
- [ ] **Step 4: Run all Pester.** Expected: all pass.

### Task 4: The workflow, docs and acceptance

**Files:**
- Create: `.github/workflows/cleanup.yml`, `tests/deploy/CleanupWorkflow.Tests.ps1`
- Modify: `docs/environments.md` (new section after "Preview from GitHub"), `docs/decisions.md`, `docs/STATUS.md`, `README.md` only if a link changes

**Interfaces:**
- Consumes: `cleanup.ps1` (Task 3).

- [ ] **Step 1: Write the failing tests** (T18): triggers exactly `schedule` with cron `17 2 * * *` and `workflow_dispatch` with `dry_run` (boolean, `default: true`) and `stale_days` (`default: '7'`); no `pull_request`; top permissions `contents: read`, the job's `contents: read` + `pull-requests: write`; `environment: preview`; `timeout-minutes`; `concurrency` group `cleanup`, `cancel-in-progress: false`; checkout with `persist-credentials: false`; no `${{` in a `run:`; only `actions/*`.
- [ ] **Step 2: Run to see them fail.** Expected: FAIL.
- [ ] **Step 3: Implement** the workflow: the steps of the `list` job of `preview.yml`, then `cleanup.ps1` with `env:` `GH_TOKEN`, `EE_BASIC_AUTH_PASSWORD`, `STALE_DAYS: ${{ inputs.stale_days || '7' }}`, `DRY_RUN: ${{ github.event_name == 'workflow_dispatch' && inputs.dry_run && 'true' || 'false' }}`.
- [ ] **Step 4: Run all Pester and `pwsh ./tools/workflow-check.ps1`.** Expected: all pass.
- [ ] **Step 5: Write the docs:** what runs when, the rules table, how to run by hand, that GitHub switches a schedule off after 60 days without activity; the decisions in `decisions.md`.
- [ ] **Step 6: The user's acceptance (T19, T20), after the merge** (GitHub shows **Run workflow** only for a workflow that is on `master`; merge by day, so the dry run is checked before 02:17 UTC):
  1. Run `cleanup` with `dry_run` on → the summary matches what `preview` → `list` shows; nothing changed.
  2. Open a PR of a test branch, deploy it by button, run `cleanup` with `dry_run` off, `stale_days=0` → one reminder comment; a second run edits it.
  3. Close the PR and cancel its `preview` destroy run → run `cleanup` for real → the env is removed, the comments say so.
  4. Claude scans the run logs for IP, password and key, then closes the stage in `STATUS.md`.
