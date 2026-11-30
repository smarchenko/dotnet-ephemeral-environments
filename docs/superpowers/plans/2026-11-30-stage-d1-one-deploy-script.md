# Stage D1: One Deploy Script — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove `deploy/local`; the developer's env is `./deploy/deploy.ps1 -Env dev`, and the IDE (F5, `dotnet ef`) uses that env's database.

**Architecture:** The IDE connects to the platform Postgres (`localhost:5442`, database `ee_dev`) as superuser with `Options=-c role=ee_dev`, so objects and rights match the env's containers. Env `dev` skips the owner check, so it follows whatever branch is checked out. The live `flags.json` mechanism, used only by `deploy/local`, is removed.

**Tech Stack:** .NET 10, EF Core + Npgsql, PowerShell 7.2 + Pester, Docker Compose.

**Spec:** `docs/superpowers/specs/2026-11-30-stage-d1-one-deploy-script-design.md`

## Global Constraints

- **Never commit** (CLAUDE.md): every task ends with "Stop and report" (what was added, how it works; the test guide only after the user's review, in Ukrainian). The user commits, then says to continue.
- IDE connection string, verbatim: `Host=localhost;Port=5442;Database=ee_dev;Username=postgres;Password=postgres;Options=-c role=ee_dev`.
- The env that follows the checkout is named exactly `dev`; it skips the owner check; every other env keeps it.
- No `-ResetDb` switch and no wrapper script: a clean DB of a branch = `deploy.ps1 -Env dev`, then `db-reset.ps1 -Env dev` (docs only).
- Platform ports unchanged (5442 Postgres, 8080 proxy, 8090 dashboard).
- Scripts: PowerShell 7.2+, ASCII only, logic in `deploy/lib/EphemeralEnvs.Deploy.psm1`.
- Build: `TreatWarningsAsErrors`, `dotnet format --verify-no-changes` clean, `dotnet test` and Pester green.
- Do not remove the user's running `ephemeral-envs-local` containers/volume or env `master`: the docs tell the user how; ask before any such removal.
- `docs/STATUS.md` after every task.

## Review Focus

1. Branch switch, then `deploy.ps1 -Env dev` → deploys without `-Force` (also from a detached HEAD). Pinned: Pester in Task 1.
2. `dotnet ef database update` run from the host against `ee_dev` → new tables owned by `ee_dev`, and the next containerized `migrate` can alter them. Pinned: manual step in Task 2.
3. API run from the IDE keeps the read side read-only (`Options` merge with the role option). Pinned: integration test in Task 2.
4. `db-reset.ps1 -Env dev` while the API runs in the IDE → the IDE API recovers on the next request (no restart, password change irrelevant for superuser). Pinned: manual step in Task 2.
5. No stale reference to `deploy/local`, `local-environment.md`, `up.ps1` or port 5432 left in code, scripts or current docs (history in old specs/plans/STATUS is fine). Pinned: grep step in Task 4.

---

### Task 1: Env `dev` follows the checkout (no owner check)

**Files:**
- Modify: `deploy/lib/EphemeralEnvs.Deploy.psm1` (owner check in `Invoke-EnvDeploy`, ~line 619)
- Test: `tests/deploy/EnvName.Tests.ps1` (or a new `tests/deploy/EnvOwner.Tests.ps1`)

**Interfaces:**
- Produces: `$script:CheckoutEnvName = 'dev'`; `Assert-EnvOwner -EnvName <string> -Owner <string|null> -Branch <string> [-Force]` (exported): returns nothing; throws `"Env '<env>' was deployed from branch '<owner>' (you are deploying '<branch>'). Use -Force to replace it."` (wording changed at the user's request after Task 1 review) when another branch owns a non-`dev` env without `-Force`; writes the existing yellow "taking it over (-Force)" line with `-Force`; does nothing for `dev`, a free env or the same branch.

- [ ] **Step 1: Failing Pester tests** (`Describe 'Assert-EnvOwner'`):
  - `-EnvName feat -Owner master -Branch feat` → throws `*runs branch 'master'*-Force*`.
  - same with `-Force` → does not throw.
  - `-EnvName feat -Owner $null -Branch feat` and `-Owner feat` → do not throw.
  - `-EnvName dev -Owner master -Branch 'feature-x'` and `-Branch '(detached)'` → do not throw.
- [ ] **Step 2: Run** `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"`. Expected: the new tests FAIL (command not found), the rest pass.
- [ ] **Step 3: Implement** `Assert-EnvOwner` and call it from `Invoke-EnvDeploy` in place of the inline check. The deploy summary already shows the branch.
- [ ] **Step 4: Run** Pester. Expected: all PASS; module ASCII-only.
- [ ] **Step 5: Check in Docker:** on `master` `./deploy/deploy.ps1 -Env dev`; `git switch -c d1-scratch` (no changes) and `./deploy/deploy.ps1 -Env dev` → no `-Force` error, summary `Branch d1-scratch`; back on `master`, delete the scratch branch. Keep env `dev` for Task 2.
- [ ] **Step 6: STATUS, stop and report.**

### Task 2: IDE and `dotnet ef` use the `dev` env's database

**Files:**
- Modify: `src/EphemeralEnvs.Api/appsettings.Development.json` (`ConnectionStrings:Default`), `src/EphemeralEnvs.Data/DesignTimeDbContextFactory.cs` (`DefaultConnectionString`, doc comment)
- Test: `tests/EphemeralEnvs.Api.Tests/ReadDbContextTests.cs` (Testcontainers Postgres, `ApiFactory(connectionString)`)

**Interfaces:**
- Consumes: env `dev` from Task 1 (database `ee_dev`, role `ee_dev`).

- [ ] **Step 1: Guard test** `RawSql_IsRejectedByDatabase_WhenConnectionHasOptions`: like `RawSql_IsRejectedByDatabase`, but the factory's connection string gets `Options=-c statement_timeout=5000` appended (an option every role may set; the container's superuser setup is not needed). Expected: the raw write is still rejected (SQLSTATE `25006`). The merge in `Application/DependencyInjection.ReadOnly` exists since stage 0, so this test passes at once: it pins the IDE case (Review Focus 3). Prove it can fail: temporarily make `ReadOnly` keep an existing `Options` unchanged (no read-only option appended), watch the test fail, restore.
- [ ] **Step 2: Change** both connection strings to the Global Constraints value (`EE_DB` still overrides the design-time one).
- [ ] **Step 3: Run** `dotnet test` and `dotnet format --verify-no-changes`. Expected: PASS, clean.
- [ ] **Step 4: Check against env `dev`:**
  1. `dotnet run --project src/EphemeralEnvs.Api` → `GET http://localhost:5136/products` 200 with demo data; `dotnet run --project src/EphemeralEnvs.Web` → `http://localhost:5080` lists them.
  2. `dotnet ef migrations list --project src/EphemeralEnvs.Data` → lists the migrations as applied.
  3. Ownership (Review Focus 2): as the IDE connects (user `postgres`, `PGOPTIONS='-c role=ee_dev'`, via `docker exec ee-platform-postgres-1 psql -d ee_dev`), create a throwaway table, check `pg_tables.tableowner` = `ee_dev`, drop it. (`dotnet ef database update` itself is not run: nothing to apply, and rolling back would be destructive.)
  4. `./deploy/db-reset.ps1 -Env dev` while the IDE API runs → next `GET /products` 200 (Review Focus 4).
- [ ] **Step 5: STATUS, stop and report.**

### Task 3: Remove `deploy/local` and the live flags file

**Files:**
- Delete: `deploy/local/` (all), `src/EphemeralEnvs.ServiceDefaults/FlagsFileExtensions.cs`
- Modify: `src/EphemeralEnvs.Api/Program.cs`, `src/EphemeralEnvs.Web/Program.cs` (drop `AddFlagsFile` and its comment), `tests/EphemeralEnvs.Api.Tests/FeaturesTests.cs` (drop `Features_FollowFlagsFileChanges_WithoutRestart`), `.gitignore` (drop the `deploy/local/config/*/flags.json` block), `deploy/platform/compose.yml` (port comment: no "5432 belongs to deploy/local")

- [ ] **Step 1: Delete and edit** as listed. `grep -rn "FlagsFile\|deploy/local" src tests deploy .gitignore` → nothing.
- [ ] **Step 2: Run** `dotnet build`, `dotnet test`, `dotnet format --verify-no-changes`, Pester. Expected: green; test count lower by one (the flags-file test).
- [ ] **Step 3: Check:** `./deploy/deploy.ps1 -Env dev` still deploys (Dockerfiles do not reference `deploy/local`); `-Flags ProductStats` still works.
- [ ] **Step 4: STATUS, stop and report.** In the report, give the user the one-time cleanup of the old stack (`docker compose -p ephemeral-envs-local down --volumes`); do not run it.

### Task 4: Docs

**Files:**
- Delete: `docs/local-environment.md`
- Modify: `docs/development.md` (workflow around spec 4.1: IDE + `dev` env, before-commit `deploy.ps1 -Env dev`; connection strings; `dotnet ef`; DbTool from the host with `ConnectionStrings__Default` = the Global Constraints string; "what to run after which change" table; "Run with a flag from the IDE" without `flags.json`), `docs/environments.md` (section "The dev env": loop, owner-check exception, clean DB of a branch = deploy then db-reset and when it is needed; troubleshooting "migrations of another branch"; remove "two setups"/`deploy/local` text; move the useful step-by-step checks from `local-environment.md`), `README.md` (quick start: `deploy.ps1 -Env dev` + F5; docs table), `CLAUDE.md` (docs list without `local-environment.md`), `docs/architecture.md` (layout rows), parent spec D1 row → **Done** + link, `docs/STATUS.md`.

- [ ] **Step 1: Write** the docs.
- [ ] **Step 2: Verify:** every relative link and anchor in `README.md`, `CLAUDE.md`, `docs/*.md` resolves; `grep -rn "deploy/local\|local-environment\|up\.ps1\|5432" README.md CLAUDE.md docs/*.md src deploy tests` → only intended mentions (none in current docs except history in STATUS) (Review Focus 5); a fresh reader can follow README quick start: `./deploy/deploy.ps1 -Env dev`, F5 Api + Web, page shows products.
- [ ] **Step 3: Stop and report.** Then the final whole-stage review.
