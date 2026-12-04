-- Production-sized data for env prod (stage 4a). Run ONCE by hand after the first deploy; no deploy runs it.
-- It is not a seed set: no journal, no domain code. Running it again inserts nothing.
--
--   $env:DOCKER_CONTEXT = 'desktop-linux'
--   Get-Content -Raw deploy/prod-data.sql |
--       docker compose -p ee-platform -f deploy/platform/compose.yml exec -T postgres psql -U postgres -d ee_prod -v ON_ERROR_STOP=1
--
-- Fewer rows: add  -v count=100000
\if :{?count}
\else
    \set count 1000000
\endif
\timing on

-- The column names here are those before the stage 4a rename demo (name): this script runs once, before it.
-- Spread back over time, 30 s apart (a million = about a year), prices between 1 and 1000.
INSERT INTO products (id, name, price, created_at)
SELECT gen_random_uuid(), 'Prod item ' || n, round((random() * 999 + 1)::numeric, 2), now() - n * interval '30 seconds'
FROM generate_series(1, :count) AS n
WHERE NOT EXISTS (SELECT 1 FROM products WHERE name LIKE 'Prod item %');

-- Fresh statistics, so the planner knows how big the table is now.
ANALYZE products;

SELECT count(*) AS products, pg_size_pretty(pg_total_relation_size('products')) AS size_with_indexes FROM products;
