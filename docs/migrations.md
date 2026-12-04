# Schema changes and the production env (stage 4a)

The env `prod` plays production so that schema changes can be felt before they are automated. How to run it:
[environments.md](environments.md#the-production-env-prod). Design:
[stage 4a spec](superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md). The checklist of questions to ask
before a schema change comes at the end of the stage.

## What happened to `prod`

### Baseline: what a deploy does by itself (2026-12-04)

`load.ps1` running (create, read back, first page, every 500 ms), 1,000,000 products, redeploy **without** a schema
change, two runs:

| Run | Failed calls | Window | What failed |
|---|---|---|---|
| 1 | 6 of ~820 | about 2 s | `502`, `503` (list and create) |
| 2 | 2 of ~810 | instant | `404` (list and read) |

These come from **Traefik** while the containers are recreated (compose has no rolling update): no `500` from the
application, and nothing from the password rotation. A migration problem looks different: `500` from the API, with the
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
