# Stage 4a: migration safety, lived through (design)

Status: approved (2026-12-03). Parent: [overall design](2026-11-11-branch-deployment-design.md) (rows 4a, 4c, 5a).

## Intent

The user wants to **live through expand/contract**, not only to own a tool: break a long-running production-like env with an
ordinary schema change that passed CI, understand why, redo the same change safely, and watch the checks catch the bad
version before it is released. The outcome that matters is the **habit**: before every schema change, ask what the version that is
running now (and the one we may roll back to) will do with the new schema.

## Goals / non-goals / anti-goals

- Goals: page the product list so the app stays usable with a million rows; see a rename break the running version on a
  database with a realistic amount of data; rename a column with no failed request caused by the schema; checks in CI
  that turn the bad PR red; each release of the cycle is its own PR; a short written checklist of the mindset.
- Non-goals: automatic deploy from GitHub (6b), a server (6a), `oasdiff` / API contract (4b), format check, coverage,
  PR template, CODEOWNERS (rest of 5a), zero-downtime rolling update of our compose deploy.
- Anti-goals: a green run that proves nothing (every check is first seen red); doing the whole rename in one PR; checks
  that only we understand (each failure says what is wrong and what to do instead).

## Pulled into this stage

- Paging of the product list (not in the roadmap before): needed to run with a realistic amount of data.
- From 5a: a **minimal** GitHub Actions workflow and branch protection.
- All of 4c: the backfill command (the cycle is not complete without it).

## Approaches considered

| | Order | Trade-off |
|---|---|---|
| A | pain first, checks later, CI at the end | each check answers a seen problem; but "CI green, prod broken" is never lived |
| B | tool and CI first, then the demo | looks like a team process at once; checks built against a problem not yet seen |
| C | every step through PR and CI from day one, checks not distinguished from the demo | closest to work; long start (CI on Linux is untested) |
| **A + CI first (picked)** | minimal CI, then pain, then checks, then the safe cycle | CI exists when `prod` breaks, so the lesson "green CI is not safe" is real; one more step up front |

## Design

### The playing field

- **`prod`** is a long-running local env playing production: `deploy.ps1 -Env prod` from an up-to-date `master` checkout.
  It behaves like production (the same names `SeedGuard` already protects, `prod` and `production`):
  - no seed: `deploy.ps1` and `db-update.ps1` **skip** the seed step instead of failing on it;
  - `db-reset.ps1` **refuses**: a production database is not recreated, so what we break is repaired forward;
  - `destroy.ps1` needs `-Force`;
  - the Bruno collection is never run against it (it writes).
- **Production data:** `deploy/prod-data.sql`, run once by hand after the first deploy, inserts 1,000,000 products (a
  parameter lowers it); running it again does nothing. Not a seed set: no journal, no domain code, no deploy runs it.
- **Load script** (`deploy/load.ps1 -Env prod`): about twice a second creates a product, reads it back and reads the
  first page of the list; prints a status line per failure and running totals of ok/failed. It is how "broken" becomes
  visible, together with the Aspire Dashboard.
- **Pause switch** (`deploy.ps1 -PauseAfterMigrate`): after migrate and seed, before the database password is rotated and
  the apps are recreated, wait for Enter. This holds open the window that in real production is the rolling update: old
  code on the new schema. Off by default.
- **Baseline first:** one deploy with no schema change under load, to know the noise our deploy makes by itself
  (containers recreated, password rotated). Only failures above that count as caused by a migration.
- **Rollback** has no new tooling: check out the previous commit and deploy it. The schema stays new; that is the point.

### Paging the product list

`GET /products` returns every row, which no real application survives at this size.

- A cursor (keyset) iterator, not numbered pages. `GET /products?limit=50` (1..200, default 50) returns the newest as
  `{ "items": [...], "newerCursor": null, "olderCursor": "..." }`; every further request sends only `?cursor=...`.
- A cursor is an opaque string carrying all it needs: direction, position (`created_at`, `id`) and page size. `null` =
  nothing in that direction. An unreadable cursor, a bad limit, or `limit` together with `cursor` -> 400.
- Going newer with less than a page above the cursor returns the full newest page (some rows repeat) instead of the
  short rest.
- All paging logic is in the API: it reads one row more than the page (no `COUNT`), clients only pass cursors back.
- This **changes the response** from an array to an object: a breaking change, made now, while there is no `prod` and all
  clients (Web, widget, Bruno, tests) are in this repo. (Changed 2026-12-04 from "plain product id, array response".)
- Order and seek by (`created_at`, `id`), with a matching index added by a migration in the same PR: a page costs the
  same however deep it is, and new rows arriving do not shift or repeat what was already shown.
- Rejected: offset (`page=N`) repeats rows while products are being added and slows down with depth; streaming the whole
  list (`IAsyncEnumerable`) still reads a million rows.
- Web product list and the JS widget show one page with "Newer" / "Older".
- The Bruno `list` check no longer expects the seeded products on the first page (they are the oldest; `get seeded`
  still reads one by id): it checks the limit, the order and that following `olderCursor` continues without overlap.

### Process: one release = one branch and PR

One GitHub issue for the stage with a checklist of the steps; each PR says `Part of #N` (not `Closes`). The issue text is
shown to the user before it is created. Commits, pushes, merges and deploys are the user's; the agent leaves changes in
the working tree. Merge, then pull `master`, then deploy `prod`.

### Steps (stop after each)

1. **Minimal CI** (`.github/workflows`): on PR and push to `master`: `dotnet build`, `dotnet test` on `ubuntu-latest`
   (Testcontainers uses the runner's Docker). Branch protection on `master` requiring it (the user sets it, steps in the
   docs). Then create the issue.
2. **Paging** (a normal feature PR, before `prod` exists): see "Paging the product list" below.
3. **Playing field:** `prod` and its rules, its data, load script, pause switch, baseline measurement.
4. **The bad PR:** rename column `products.name` -> `title` in one migration (domain property `Title`; the API contract
   stays `name`, so only the schema changes). CI is green; merge; deploy `prod` with the pause: the old version fails.
   Then try the rollback. Repair by a new PR that reverts (itself a migration: there is no undo on a production database).
5. **The checks** (below), added to CI. Re-open the same rename as a PR: it goes red; close it unmerged.
6. **Expand:** add nullable `title`; the code writes both columns, reads `name`.
7. **Backfill:** copy `name` into `title` for rows where it is empty. Only after step 6 is fully deployed: rows written
   by the previous version have no `title`.
8. **Switch:** read `title`, still write both.
9. **Stop writing `name`:** the property leaves the model; the migration only makes `name` nullable (otherwise inserts
   fail). EF scaffolds a `DropColumn` here: remove it by hand, the drop belongs to the next release. The finished
   backfill class is deleted here too: it reads `name`, so it would break a fresh database after the drop, and the
   contract PR may not touch DbTool.
10. **Contract:** drop `name`, set `title` `NOT NULL`; a hand-written migration with `[ContractMigration("reason")]`.
    (EF scaffolds only the `NOT NULL` change: its snapshot lost the column in step 9, so the drop is added by hand,
    after it, and the `defaultValue` EF adds is removed: with it the database fills empty rows silently; without it a
    missed backfill fails the migration. Nothing is dropped then because PostgreSQL runs the migration as one
    transaction, not because of the order of the operations: tested by swapping them, the test still passes.)
11. **Squawk** warnings in CI, and the checklist document.

For each of 6-10 the docs say which neighbouring versions work with the schema and where rollback stops being safe.

### The checks

**Static: `migration-safety`** (a .NET console project, runs locally and in CI):
- New migrations = those added compared with the merge base with `master`. It loads the migrations assembly and reads
  their `UpOperations`.
- Contract (needs `[ContractMigration("reason")]`): drop table/column, rename table/column, type change that is not a
  widening, nullable -> `NOT NULL`, new `NOT NULL` column without a default, new unique index / unique, check or foreign
  key constraint on an existing table.
- Raw `migrationBuilder.Sql` cannot be analysed: it needs the same attribute, and the reason says why it is safe.
- A PR with a contract migration contains no other new migration and no change under `src/` outside
  `EphemeralEnvs.Data`.
- Changing or deleting an already merged migration is an error.
- Exit code non-zero on a violation; the message names the migration, the operation and the safe alternative.
- The attribute is a promise by the author, not a proof: that is what the next check is for.

**Dynamic: old version on the new schema** (the strongest one): build the base commit, apply its migrations and seed to
an empty Postgres, then apply the PR's migrations, then start the **base** API and run the **base** Bruno collection
against it (env `ide`, a fake `QA_TOKEN`, feature flags on for coverage). Runs only when the PR adds a migration. It
needs no deploy scripts. It sees only what the collection exercises, and only the API: say so in the docs.

**Squawk:** lints the SQL of the new migrations (locks, long rewrites). Warnings only.

### Backfill (4c)

DbTool `backfill <name>` in the `migrator` image: idempotent, in batches, recorded in `__db_tool_history` with
`kind` = `backfill`. `deploy.ps1` runs pending backfills after the apps are rolled out.

### Learning output

`docs/migrations.md`: the questions to ask before a schema change, the expand/contract recipe for the common cases (add,
rename, type change, `NOT NULL`, drop, index), what each check catches and what it cannot, and what happened to `prod`.

## Constraints

- Never commit (CLAUDE.md). Stop after each step; STATUS and docs updated per step.
- The repository is public: no secrets in the workflow, no deploy from CI in this stage.
- The tool and DbTool changes are test-driven; scripts have Pester tests like the existing ones.

## Left to the builder

Names and layout of the new project and workflow files, the load script's output, how the base version is checked out in
CI, how the migration SQL for Squawk is produced, batch size.

## Open risks

- Tests have never run on a Linux runner; step 1 may need small fixes.
- A million rows will make other things slow too (the stats query reads the whole table; a backfill takes minutes).
  That is the point; each is measured and decided when it shows.
- The failure window with our compose deploy is short without the pause switch; the pause is the honest substitute for a
  rolling update.
- After step 10 `master` keeps the demo history and the column is called `title`.
