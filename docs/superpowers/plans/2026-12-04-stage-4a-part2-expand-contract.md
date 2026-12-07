# Stage 4a, part 2: the checks, expand/contract, Squawk

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CI turns the bad rename red, then `products.name` becomes `title` on the running `prod` in five releases with no
failed request caused by the schema.

**Architecture:** A console tool reads the EF operations of a PR's new migrations; a script runs the base version's API and
Bruno collection against the PR's schema; DbTool gets idempotent batched backfills run after roll-out; the rename is five
small releases.

**Tech Stack:** .NET 10, EF Core 10 + Npgsql, xUnit + Testcontainers, PowerShell 7 + Pester, GitHub Actions, Bruno, Squawk.

**Spec:** `docs/superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md` (part 1:
`2026-12-03-stage-4a-part1-migration-safety.md`).

| Task | Issue #1 checklist | Recommended branch |
|---|---|---|
| 5, 6 | 5 checks | `feature/migration-safety-check`, `feature/old-version-compat` |
| 7 | 6 expand | `feature/expand-product-title` |
| 8 | 7 backfill | `feature/backfill-product-title` |
| 9 | 8 switch | `feature/switch-to-title` |
| 10 | 9 stop writing | `feature/stop-writing-name` |
| 11 | 10 contract | `feature/drop-name-column` |
| 12 | 11 Squawk, checklist | `feature/squawk` |

## Global Constraints

- Never commit, push, merge, **create branches** (recommend the name, the user creates it) or change GitHub settings.
  Stop after each task; report in Ukrainian; give the run/test guide when the user has reviewed.
- One task = one PR (`Part of #1`; the last one may say `Closes #1`). TDD for code and script helpers. After each task:
  `docs/STATUS.md`, the docs the task names; decisions to `docs/decisions.md`.
- The API contract does not change: requests, responses and error keys keep `name` / `Name`.
- Tasks 7-11: each release must work with the version before it; the user deploys it to `prod` under `load.ps1`
  with `-PauseAfterMigrate` before the next task starts. Expected every time: only `502/503/404` around the recreate.
- Required check names, exactly: `build-test`, `migration-safety`, `old-version-compat`. A required job must always
  report (no `paths:` filter): with nothing to check it passes and says so.
- Public repository: no secrets in workflows. `DOCKER_CONTEXT=desktop-linux`; LF; English; warnings are errors.

## Review Focus

1. A PR without a migration: both new checks pass quickly and say they had nothing to check (Tasks 5, 6).
2. A migration operation the tool does not know: treated as contract, not silently safe (Task 5).
3. A backfill interrupted halfway and started again: finishes, no error, journal written once (Task 8).
4. Deploying a commit from before backfills existed: no failure for the missing compose service (Task 8).
5. The contract migration on a database where the backfill never ran: fails and drops nothing (Task 11).

---

### Task 5: Static check `migration-safety`

**Files:**
- Create: `src/EphemeralEnvs.Data/ContractMigrationAttribute.cs`; `tools/EphemeralEnvs.MigrationCheck/` (csproj,
  `Program.cs`, `OperationClassifier.cs`, `PullRequestRules.cs`, `GitChanges.cs`);
  `tests/EphemeralEnvs.MigrationCheck.Tests/`
- Modify: `EphemeralEnvs.slnx`, `.github/workflows/ci.yml`, `docs/migrations.md`, `docs/development.md`, `docs/architecture.md`, README

**Interfaces:**
- Produces: `[ContractMigration(string reason)]` (class attribute, namespace `EphemeralEnvs.Data`, reason required);
  `OperationClassifier.Classify(IReadOnlyList<MigrationOperation>) -> IReadOnlyList<Finding>` where
  `record Finding(string Operation, string Problem, string SafeAlternative)`;
  `record ChangedFile(char Status, string Path)`;
  `PullRequestRules.Check(IReadOnlyList<NewMigration>, IReadOnlyList<ChangedFile>) -> IReadOnlyList<string> errors`,
  `record NewMigration(string Id, bool IsContract, IReadOnlyList<Finding> Findings)`;
  CLI `dotnet run --project tools/EphemeralEnvs.MigrationCheck -- --base <git ref>`, exit 0 ok, 1 violation, 2 usage.

- [ ] **Step 1: Failing classifier tests** (operations built by hand, one test or theory row each):
  finding for drop table, drop column, rename table, rename column, `Sql`, nullable -> `NOT NULL`, `NOT NULL` column
  without default, shrinking `varchar`, `text` -> `integer`, unique index / unique, check, foreign key on an existing
  table, an unknown `MigrationOperation` subclass. No finding for: create table (with its constraints), nullable column,
  `NOT NULL` column with a default, longer `varchar`, `varchar` -> `text`, non-unique index, `NOT NULL` -> nullable, drop
  index, drop constraint. "Existing table" = not created by a new migration of this PR.
- [ ] **Step 2:** run them (FAIL), implement, run (PASS).
- [ ] **Step 3: Failing rule tests:** finding without the attribute -> error naming migration, operation and alternative;
  with the attribute -> no error; contract plus another new migration -> error; contract plus a changed file under `src/`
  outside `src/EphemeralEnvs.Data/` -> error (changes under `tests/`, `docs/` are fine); a modified, deleted or renamed
  migration file that exists on base (snapshot excluded) -> error; no new migrations -> no error.
- [ ] **Step 4:** implement; then `Program`: changes from `git diff --name-status <merge-base> HEAD`, new migrations =
  added `Migrations/*.cs` (not `.Designer.cs`), instantiated by `[Migration(id)]` from the referenced Data assembly with
  `ActiveProvider = "Npgsql.EntityFrameworkCore.PostgreSQL"`.
- [ ] **Step 5: Prove it on history:** with base `bd6992f` and `HEAD` at `c33c966` (temporary worktree) the rename fails
  and names `RenameColumn` and expand/contract; with no migrations since base it exits 0.
- [ ] **Step 6: CI job `migration-safety`** (`pull_request`, `fetch-depth: 0`, base = the PR's base sha; on pushes to
  `master` it passes without checking).
- [ ] **Step 7: Docs** (rules, how to run locally, what it cannot see; the user adds the required check to the ruleset),
  STATUS; stop.

### Task 6: Old version against the new schema, `old-version-compat`

**Files:**
- Create: `tools/compat-check.ps1`, `tools/lib/EphemeralEnvs.Compat.psm1`, `tests/deploy/Compat.Tests.ps1`
- Modify: `.github/workflows/ci.yml`, `docs/migrations.md`, `docs/development.md`

**Interfaces:**
- Produces: `pwsh tools/compat-check.ps1 -BaseRef <ref> -ConnectionString <cs of an EMPTY database> [-Port 5136]`,
  exit 0 passed or nothing to check, 1 failed.

- [ ] **Step 1: Failing Pester tests** for the pure part: `Test-HasNewMigration -ChangedFiles <name-status lines>` true
  only for an added migration file (not Designer, snapshot, modified).
- [ ] **Step 2:** implement the helper (PASS), then the script: base ref into a temporary worktree (removed in `finally`)
  -> `dotnet ef database update` from base (`EE_DB`) -> base `DbTool seed` (`App__EnvironmentName=compat`) ->
  `dotnet ef database update` from `HEAD` -> start the **base** API (`--no-launch-profile`, the port,
  `FeatureManagement__ProductStats=true`) -> wait `/health/ready` -> `npm ci` and the **base** Bruno collection with env
  `ide`, `QA_TOKEN=compat`, `--reporter-skip-headers X-QA-Token` -> stop the API. Failure prints which step and the API's
  error log lines.
- [ ] **Step 3: Prove it** locally against an empty database on the platform Postgres: red for the rename
  (`bd6992f` -> `c33c966`, Bruno shows 500), green for `bcda160` -> `4bc5400` (only the paging index
  was added), "nothing to check" without migrations.
- [ ] **Step 4: CI job `old-version-compat`** with a `postgres:17` service, .NET and Node.
- [ ] **Step 5: Docs** (what it covers: only what the base Bruno collection exercises, only the API), STATUS; stop. The
  user adds the required check, then **replays the rename** on a throwaway branch (`demo/rename-again`): the agent
  prepares the change, the user opens the PR, both checks are red, the PR is closed unmerged. Record it in
  `docs/migrations.md`.

### Task 7: Expand — add `title`, write both

**Files:** `Product.cs`, `ProductConfiguration.cs`, migration `AddProductTitle`, domain and DbTool tests, docs

**Interfaces:** Produces: column `products.title varchar(200) NULL`; `Product.Title` written with `Name`; reads use `Name`.

- [ ] **Step 1: Failing tests:** domain `NewProduct_WritesNameAndTitle`; DbTool `Seed_FillsTitle`.
- [ ] **Step 2:** implement (`.IsRequired(false)` on `Title` until Task 11), `dotnet ef migrations add AddProductTitle`.
  Expected `Up`: only `AddColumn` nullable. Tests PASS; both checks green locally.
- [ ] **Step 3: Docs** (which versions work with this schema, rollback: safe), STATUS; stop. User: PR, merge, deploy
  `prod`. Expected afterwards: old rows `title IS NULL`, new rows filled (counts recorded in `docs/migrations.md`).

### Task 8: Backfill (stage 4c)

**Files:**
- Create: `src/EphemeralEnvs.DbTool/Backfills/{IBackfill,BackfillRunner,Backfill0001ProductTitle}.cs`,
  `tests/EphemeralEnvs.DbTool.Tests/BackfillRunnerTests.cs`
- Modify: `DbToolCli.cs`, `DbToolHistoryEntry.cs` (kind `backfill`), `deploy/env/compose.yml`,
  `EphemeralEnvs.Deploy.psm1`, Pester tests, `docs/environments.md`, `docs/development.md`, `docs/migrations.md`

**Interfaces:**
- Produces: `internal interface IBackfill { string Name { get; } Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct); }`,
  `record BackfillBatch(int Updated, Guid? Last)` (`Last == null` = done); CLI `backfill` (all pending) and
  `backfill <name>`; compose service `backfill`; deploy, `db-update` and `db-reset` run it after the apps are up,
  only if the deployed compose file has the service.

- [ ] **Step 1: Failing tests:** copies `name` into empty `title` for 12 rows with batch size 5 (3 batches); leaves a
  filled, different `title` unchanged; second run does nothing and the journal has one row of kind `backfill`; cancelled
  after the first batch -> no journal row, next run completes; `App__EnvironmentName=prod` runs `backfill` while `seed`
  is still refused; unknown name -> usage error.
- [ ] **Step 2:** implement. Walk by primary key (`id > @after`, `ORDER BY id LIMIT @size`), one transaction per batch,
  default size 5000, log progress per batch; the environment guard applies to `seed` only.
- [ ] **Step 3: Failing then passing Pester test:** `Test-ComposeHasService` false for a compose text without `backfill`.
- [ ] **Step 4: Docs**, STATUS; stop. User: PR, merge, deploy under load. Record duration, effect on `load.ps1`, and
  `count(*) WHERE title IS NULL` = 0.

### Task 9: Switch reads to `title`

**Files:** `GetProducts.cs`, `GetProductById.cs`, tests with raw SQL, docs

- [ ] **Step 1: Failing test:** API test where `title` and `name` differ in the database (raw SQL) -> response `name` is
  the title.
- [ ] **Step 2:** project `Title ?? Name` (the name covers a row written by the previous release without a title:
  the roll-out and a rollback both produce them); still write both; no migration (`has-pending-model-changes` clean).
  Tests PASS. The fallback is removed in Task 10, with the property.
- [ ] **Step 3: Docs** (rollback to Task 7/8 code: safe), STATUS; stop. User: PR, merge, deploy.

### Task 10: Stop writing `name`

**Files:** `Product.cs`, `ProductConfiguration.cs`, migration `MakeProductNameNullable`, **delete**
`Backfill0001ProductTitle` and its tests (it reads `name`, and the contract PR may not touch DbTool), docs

- [ ] **Step 1: Failing test:** API test: after `POST`, the row has `title` set and `name IS NULL` (raw SQL).
- [ ] **Step 2:** remove `Name` from the domain and the mapping (rename `NameMaxLength` -> `TitleMaxLength`), add the
  migration. EF scaffolds `DropColumn`: **replace it by hand** with `AlterColumn` `name` to nullable. Tests PASS; the
  checks are green (nothing contract).
- [ ] **Step 3: Docs** (rollback to the switch version: safe, it reads `title`; further back: not safe), STATUS; stop.
  User: PR, merge, deploy.

### Task 11: Contract — drop `name`

**Files:** `ProductConfiguration.cs`, migration `DropProductName`, docs (`deploy/prod-data.sql` already inserts `title`: done in Task 10)

- [ ] **Step 1: Failing test:** migrate a database to the previous migration, insert a row with `title IS NULL`, migrate
  to latest -> fails, column `name` still there, history unchanged.
- [ ] **Step 2:** make `Title` required in the mapping; the scaffold has `AlterColumn title NOT NULL` **with
  `defaultValue: ""` — delete it** (Npgsql would first write '' into empty rows; the check forbids it); add
  `DropColumn name` **after** it by hand and `[ContractMigration("…")]`. Test PASS (one transaction: the failed
  `NOT NULL` keeps the column). `migration-safety` green because of the attribute; remove the attribute once locally and
  see it red.
- [ ] **Step 3:** the PR touches `src/` only inside Data (the check says so). Docs (rollback only to Task 10), STATUS;
  stop. User: PR, merge, deploy under load; record the result.

### Task 12: Squawk and the checklist

**Files:** `.github/workflows/ci.yml` (step in `migration-safety`), `docs/migrations.md`, `docs/decisions.md`, README

- [ ] **Step 1:** script the SQL of the PR's new migrations (`dotnet ef migrations script <last on base> <last>`), lint
  with a pinned `squawk-cli` (`npx`), warnings as annotations, never failing the job.
- [ ] **Step 2: Prove it** on `AddProductsPagingIndex` (index without `CONCURRENTLY` -> warning).
- [ ] **Step 3: The checklist** in `docs/migrations.md`: questions before a schema change; recipes for add, rename, type
  change, `NOT NULL`, drop, index on a big table; what each check catches and misses; what happened to `prod`.
- [ ] **Step 4:** STATUS (stage 4a done), issue checklist text for the user to tick; stop.
