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
