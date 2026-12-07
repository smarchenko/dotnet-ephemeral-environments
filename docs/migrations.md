# Schema changes and the production env (stage 4a)

The env `prod` plays production so that schema changes can be felt before they are automated. How to run it:
[environments.md](environments.md#the-production-env-prod). Design:
[stage 4a spec](superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md). The checklist of questions to ask
before a schema change is [the checklist](#the-checklist).

## The checks

### `migration-safety` (static)

A console tool (`tools/EphemeralEnvs.MigrationCheck`) reads the EF operations of the migrations a branch adds and asks
of each: can it break the version that is running while it is applied, or the previous one after a rollback?

```powershell
dotnet run --project tools/EphemeralEnvs.MigrationCheck -- --base master    # before the commit works too
```

In CI it is the job `migration-safety` on every pull request. Exit 0 = safe or nothing to check, 1 = violation.

| Allowed | Needs `[ContractMigration("reason")]` |
|---|---|
| create table; anything on a table created by this branch | drop or rename a table or column |
| nullable column; `NOT NULL` column with a default | `NOT NULL` column without a default; nullable -> `NOT NULL` |
| longer `varchar`, `varchar` -> `text`, `NOT NULL` -> nullable, nothing else changing | any other column change: type, precision, collation, default, computed, identity |
| non-unique index; dropping an index or constraint | unique index; unique, check, foreign or primary key constraint |
| | `migrationBuilder.Sql`, and any operation the tool does not know |

**Forbidden even with the attribute:** nullable -> `NOT NULL` **with a default**. This is what EF scaffolds when a
property becomes required, and the database then first writes the default into every empty row: a missed backfill is not
an error but silently lost data. Delete `defaultValue` from the migration.

More rules:

- A migration with the attribute is a **contract step**: it must be the only new migration, and the branch must not
  change anything under `src/` outside `EphemeralEnvs.Data`.
- A migration that is already on the target branch must not be edited, renamed or deleted.

- "New" means a migration id (`[Migration("...")]`) the target branch does not have, wherever its file is.
- `HasData`, table comments, extensions and sequences changes are unknown to the check, so they count as unsafe.

**What it cannot see:** whether the attribute's reason is true (it is a promise); anything that is not in the
migration (a changed query, a renamed enum value in a column, data written differently); locks and table rewrites
([Squawk](#squawk-on-the-sql-warnings), below).

Run on the rename that broke `prod`, it says: `RenameColumn products.name -> title: the running version still uses the
old name. Instead: expand/contract...`.

### `old-version-compat` (the previous version, for real)

`tools/compat-check.ps1` does not reason about the migration: it **runs the previous version on the new schema**.

1. The merge base with the target branch, checked out into a temporary worktree.
2. Its migrations and demo data into an empty database.
3. This branch's migrations on top.
4. The **previous** API started against it, checked by the **previous** Bruno collection (flags on).

No new migration = nothing to check. In CI: job `old-version-compat`, with its own throwaway Postgres. Locally, with
the platform running:

```powershell
./tools/compat-check.ps1 -BaseRef master -ConnectionString 'Host=localhost;Port=5442;Database=ee_compat;Username=postgres;Password=postgres'
```

The script **drops** the database and creates it again, so its name must contain `compat`. Node and the
.NET SDK are needed; port 5136 must be free (`-Port` otherwise).

On the rename that broke `prod`: 6 of 13 requests fail with `42703: column p.name does not exist`. On the paging index:
12 of 12 pass.

**What it cannot see:** anything the previous Bruno collection does not call; the Web, DbTool and background work;
behaviour that needs a lot of data (locks, timeouts); the version before the previous one; **data written by the new
version** that the old one reads after a rollback (the check only has rows the old version wrote).

### What is the base?

Both checks compare with the **target branch** of the pull request (`--base` / `-BaseRef`), as a stand-in for what is
running. That holds while every merge is deployed before the next one, and while a pull request is **up to date with
its target** when it merges: the checks do not run again when the target moves, so two green pull requests can break
each other (one starts using a column the other drops). The ruleset's "Require branches to be up to date before
merging" closes that. If releases are batched, compare with what is
deployed (the release tag) instead: two migrations that are each safe can be unsafe when shipped together.

### Squawk on the SQL (warnings)

`tools/squawk-check.ps1` generates the SQL EF makes for the **new** migrations (from the last one before them to the last new
one: what the deploy runs) and gives it to [Squawk](https://github.com/sbdchd/squawk), pinned in `tools/squawk` (2.74.0, with a
lockfile). It asks what the migration does to the database **while it runs**: locks that block reads or writes, a missing
`lock_timeout`, an index not created `CONCURRENTLY`. In CI it is a step of `migration-safety`; the warnings show on the pull
request and **never fail it**.

```powershell
./tools/squawk-check.ps1 -BaseRef master
```

It says, for example, of the contract migration: `adding-not-nullable-field` (setting a column `not null` blocks reads while
the table is scanned), `ban-drop-column`, and a missing `lock_timeout` / `statement_timeout` (EF sets neither).

## The checklist

### Before a schema change

1. **What does the version that is running now do with this?** And the one I may roll back to? Two versions share one
   database while a release rolls out and after a rollback. "All tests pass" says nothing about that.
2. **Is it only an addition?** If not, split it: each step is a release that works with the one before it.
3. **How big is the table?** Statements that take a lock hold it for as long as they run (a scan, a rewrite). Time it on a
   copy of the size you have. 3 million rows: `SET NOT NULL` 116 ms under an `ACCESS EXCLUSIVE` lock.
4. **Can it wait for a lock?** `ACCESS EXCLUSIVE` queues behind any long transaction, and every later query queues behind it.
   Fail instead of waiting: `SET lock_timeout = '5s'` before the DDL, and retry.
5. **Who else reads the column?** Reports, other services, jobs. The checks here see only this repository's API.
6. **When does the old thing go?** After every code that uses it is gone and you accept losing the rollback. Look at the
   traces the old code leaves (rows written the old way stop appearing) instead of trusting a deploy log.

### Recipes

| Change | How | Watch out |
|---|---|---|
| Add a column | nullable, or `NOT NULL` with a default | an EF default for a required column fills old rows silently |
| Rename a column or table | expand, write both, backfill, switch reads, stop writing, drop: five releases | never `RenameColumn` in one |
| Make a column required | backfill first; then `CHECK (c IS NOT NULL) NOT VALID`, `VALIDATE CONSTRAINT`, `SET NOT NULL` (PostgreSQL 12+ skips the scan), drop the check. Measured on 3 million rows: 2 ms, 153 ms (writes continue), 2 ms, 2 ms | plain `SET NOT NULL` scans under a full lock; raw SQL in EF needs `[ContractMigration]` |
| Drop a column | stop using it in one release, drop in a later one | metadata only (2 ms), but the old code breaks; the rollback ends |
| Change a type | new column, copy, switch, drop the old; only a longer `varchar` or `varchar` to `text` is safe in place | a rewrite holds a full lock |
| Add an index to a big table | `CREATE INDEX CONCURRENTLY` (it cannot run in a transaction) | a plain one blocks writes while it builds |
| Add a unique or check constraint, a foreign key | clean the data and make the code respect it first; `NOT VALID` then `VALIDATE` | the running version's writes start to fail |

### What each check catches and what it misses

| | Catches | Misses |
|---|---|---|
| `build-test` | the new code against the new schema | the old code against it |
| `migration-safety` | operations that break the running version; contract steps without a reason or not alone; edited merged migrations; a default filling empty rows | whether the reason is true; anything outside the migration (a changed query) |
| `old-version-compat` | the previous API on the new schema, for real | what the previous Bruno collection does not call; other consumers; the version before the previous one; data written by the new version |
| Squawk (warnings) | locks, a missing `lock_timeout`, a non-concurrent index, a `NOT NULL` scan | the running version; noise: for any migration it warns (once per file) about the missing timeouts, and it also cries wolf on safe steps: `ban-drop-not-null` on the stop-writing step, `prefer-text-field` on the expand step |
| a person | whether "nobody reads it any more" is true | being tired |

Run on the five migrations compared (the paging index, the rename, expand, stop writing, contract), `migration-safety` and Squawk agree on the dangerous ones (the rename, the drop) and answer
different questions otherwise: the paging index is "safe" for the running version but Squawk rightly says it blocks writes;
the safe stop-writing step and the expand step are false alarms for Squawk (`ban-drop-not-null`, `prefer-text-field`). Squawk cannot replace the tool: it knows
nothing about the process rules (contract alone, an attribute with a reason, no edits to merged migrations). Which is why
it stays a warning.

### What went wrong on the way, and what it taught

- **CI was green on the rename that broke `prod`.** The tests build both sides from one commit. The previous version
  against the new schema is what had to be tested.
- **Two safeguards that were not.** Finding migrations by file name missed one in a subfolder; ordering `NOT NULL` before
  the drop was not what protected the data (the transaction is: swap them and the test still passes).
- **A default is not a fix.** EF's `defaultValue: ""` turns a missed backfill into silent data loss; the check forbids it.
- **A fallback needs an exit condition.** `Title ?? Name` was a belt for rows from the previous release, removed when
  the name stopped being written.
- **A backfill is a job, not a deploy step.** A million rows cost the traffic p95 20 -> 152 ms. Batch size and a pause
  between batches are the knobs; progress has to be visible.
- **A deploy has noise of its own** (`502/503/404` while containers are recreated): measure it first, or you blame the
  migration for it.
- **A secret is also something the running version depends on.** Rotating the database password before the old
  containers were gone cut their new connections.
- **A short window is still a window.** Seconds are enough for real requests to hit it.

### Releases in order

A release of this chain assumes the one before it **ran** on that database, backfill included. An env that skipped some
(deployed before the expand, or with `-SkipBackfill` and no `backfill.ps1` after) cannot take the contract: it fails on
`23502: column "title" ... contains null values`, the whole migration rolls back, nothing is lost, and the old version keeps
serving. The backfill class is gone from `master` by then, so:

- a **non-production** env: `./deploy/db-reset.ps1 -Env <env>` (or `destroy` and deploy again);
- **production**: first fill the rows by hand, `UPDATE products SET title = name WHERE title IS NULL` (on a big table, in
  batches), or deploy the releases in order (`0216be5` has the backfill) and run `backfill.ps1`.

The same check belongs before **release 4**, which stopped using the name: `count(*) WHERE title IS NULL` must be 0, or a
row without a title is answered with a null name.

## What happened to `prod`

### Baseline: what a deploy does by itself (2026-12-04)

`load.ps1` running (create, read back, first page, every 500 ms), 1,000,000 products, redeploy **without** a schema
change, two runs:

| Run | Failed calls | Window | What failed |
|---|---|---|---|
| 1 | 6 of ~820 | about 2 s | `502`, `503` (list and create) |
| 2 | 2 of ~810 | instant | `404` (list and read) |

These come from **Traefik** while the containers are recreated (compose has no rolling update): no `500` from the
application, and nothing from the password rotation (the deploy still rotated it then). A migration problem looks different: `500` from the API, with the
database error in its logs and in the telemetry dashboard.

### Keyset paging on a million rows (2026-12-04)

`EXPLAIN (ANALYZE)` of a page 900,000 rows deep, index `ix_products_created_at_id`:

| Query | Time | Work |
|---|---|---|
| row comparison `(created_at, id) < (…)`, what the API runs | 0.06 ms | jumps to the spot in the index, reads 51 rows (8 buffers) |
| the same written `a < x OR (a = x AND b < y)` | 102 ms | walks the index from the top, discards 900,001 rows |
| `OFFSET 900000` | 92 ms | reads 900,051 rows |

Loading the million rows took 4.3 s; the table with its indexes is 180 MB.

### The rename that passed CI and broke `prod` (2026-12-04, PR #5)

**The change:** `products.name` -> `title`, the domain property with it; the API contract unchanged. The migration is one
`RenameColumn`: fast, no data touched.

**What every check said:** CI green, 247 tests. The only thing that noticed the old column name was a test with raw SQL,
updated in passing. Tests build the database and the code from the **same** commit, so they cannot see the problem.

**What `prod` did** (`deploy.ps1 -Env prod -PauseAfterMigrate` under `load.ps1`), while paused, old code on the new
schema:

- 300+ failed calls, and they would not stop until the new version was rolled out;
- the Web showed that the API has problems;
- **`/health/ready` stayed green**: it only checks that the database answers, so the proxy kept sending traffic.

**Why rolling the code back would not help** (reasoned, not tried): deploying the previous commit runs the *previous*
migration bundle, which does not know the rename and so never runs its `Down`. The old code would meet the new column
again. `Down` can only be run by the new bundle, by hand
(`efbundle <the migration to go back to> --connection ...`): lossless for a rename, destructive for many other changes,
and it opens the same window in reverse. Production rolls **forward**.

**The repair** is a new migration, `RenameProductTitleToName`, with the code back to `Name`. The applied migration stays:
removing its files (what `git revert` of the whole commit would do) would leave `prod`'s history table naming a
migration the code no longer has. The repair is itself a breaking change for the version running at that moment.

**The lesson:** while a release is rolling out (and after a rollback) two versions of the code share one schema. Every
schema change has to leave the **previous** version working; "all tests pass" says nothing about that.

### The repair deploy (2026-12-04, PR #6): a short window is still a window

Seen while rolling out the repair: `500`, `42703: column p.title does not exist` on `GET /products`, from the version that
was still running (column already renamed back). Seconds are enough for real requests to hit it; "our deploy is quick" is
not a protection, a repair is as breaking as the change it repairs, and the window lasts as long as the roll-out does
(or until someone steps in, if the new version never gets healthy).

The same deploy also showed `28P01: password authentication failed` from the old version's readiness check: the deploy
changes the database password **before** it recreates the containers. A secret is also something the running version
depends on. Fixed the same day: a re-deploy keeps the password.

### The same rename, with the checks (2026-12-07, demo PR #11, closed unmerged)

The rename of PR #5 was proposed again on a throwaway branch.

| Job | Result |
|---|---|
| `build-test` | **green**: 299 tests, as the first time |
| `migration-safety` | **red**: `RenameColumn products.name -> title ... expand/contract` |
| `old-version-compat` | **red**, on the Linux runner: 6 of 13 requests of the previous collection fail, `42703: column p.name does not exist` |

The second one is the proof that the previous version cannot live with the change. The job's annotation only says
"Process completed with exit code 1": the reason is in the log.

## The rename in five releases

`products.name` becomes `title` without a failed request caused by the schema (stage 4a, issue #1). Each release must work
with the version before it. Rollback below means "deploy the previous release's code, schema stays".

| # | Release | Schema | Code | Safe to roll back to the previous one? |
|---|---|---|---|---|
| 1 | **Expand** (PR of Task 7) | `name`, new `title` (nullable) | writes both, reads `name` | yes: it ignores `title` |
| 2 | **Backfill** (Task 8) | the same | the same, plus DbTool `backfill` after roll-out | yes: nothing it reads changed |
| 3 | **Switch** (Task 9) | the same | reads `title` (the name if a row has none), still writes both | yes: `name` is still written, so the previous release reads correct rows |
| 4 | **Stop writing** (Task 10) | `name` nullable, `title` | reads and writes only `title`; the backfill is deleted | **only to release 3**: it reads `title`. Release 2 and earlier read `name`, which new rows no longer have |
| 5 | **Contract** (Task 11) | `title` NOT NULL, `name` dropped | the same code | **to nothing before it**: release 4 is the oldest that works |

**Release 4, on `prod`** (2026-12-07, `-PauseAfterMigrate` under load): no error from the schema while the previous version
(release 3) served on the column made nullable. Afterwards the share of rows without a `name` grows with the load: the new
version does not write it. This is also how to tell that no old writer is left: `max(created_at) FILTER (WHERE name IS NOT
NULL)` stops moving while `max(created_at)` keeps growing.

Measured right after the deploy: last row with a name 13:46:29, last row 13:47:07, rows without a title 0. Only a minute
had passed, so it is repeated after a few minutes of load before the next release.

**Why the column cannot be dropped in the same release.** The deploy migrates first and replaces the containers after, so the
previous version is still serving when the migration runs: a drop there is the failure of the plain rename again. It also
ends the rollback: after the drop, releases 3 and earlier cannot run.

**Release 3, on `prod`** (deployed by the user): the API answers with `title`. The fallback `Title ?? Name` is a belt for
rows the previous release wrote without a title (a roll-out, a rollback). It is **temporary and has an exit condition**: it
goes when no row can lack a title: `count(*) WHERE title IS NULL` is 0 and no version that does not write it is left.
A made-up default in the column is not an alternative: it looks like real data and hides the gap.

**Release 2, on `prod`** (2026-12-07): deployed with `-SkipBackfill`, then `backfill.ps1` (batch 5000, no pause) beside
`load.ps1`. No failed request. What the load saw, one 10 s window each:

| | no backfill | during the backfill | |
|---|---|---|---|
| calls | 55 | 51 | |
| average | 10 ms | 28 ms | x2.8 |
| p95 | 20 ms | 152 ms | x7.6 |
| maximum | 60 ms | 359 ms | x6 |

Nothing broke, but the traffic felt it: a million rows at full speed is not free even in short transactions. The knobs
for a real system are a smaller `-BatchSize` and a `-BatchDelayMs`.

**Release 1, on `prod`** (2026-12-07, `-PauseAfterMigrate` under `load.ps1`): no failed request while the previous version
served on the new schema; only the usual recreate noise after Enter. Afterwards `title IS NULL` in 1,001,911 of
1,002,003 rows: the 92 filled ones are what the load wrote with the new version. The rest wait for the backfill.

**Release 5, the contract** (its own PR, `[ContractMigration]`): `title` NOT NULL, then `DropColumn name`.

- EF scaffolded `AlterColumn title ... defaultValue: ""`. The check **forbids** this even with the attribute (the database
  would first write `''` into every row without a title). It was removed by hand; `DropColumn` was added by hand (the EF
  snapshot lost the column in release 4, so EF has nothing to drop).
- Without the attribute `migration-safety` is red on both operations; with it both are listed as "(allowed)". The PR may
  touch `src/` only inside `EphemeralEnvs.Data` (the check enforces it); tests and docs may change.
- **What protects the data is atomicity, not order.** A row without a title makes `NOT NULL` fail, and PostgreSQL runs the
  migration as one transaction, so the drop is rolled back with it. This was tested by putting `DropColumn` first: the test
  still passes. (It would not hold for a non-transactional operation such as `CREATE INDEX CONCURRENTLY`, or if the two
  were separate migrations.) `ContractMigrationTests` covers: a row without a title fails it and nothing is dropped;
  with titles everywhere it applies; no default is left on `title`.
- Mutations seen red: the attribute removed (static check); EF's `defaultValue` put back (all three tests).
