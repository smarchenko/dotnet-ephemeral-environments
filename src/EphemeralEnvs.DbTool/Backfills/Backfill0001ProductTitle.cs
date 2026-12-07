using EphemeralEnvs.Data;

using Microsoft.EntityFrameworkCore;

namespace EphemeralEnvs.DbTool.Backfills;

/// <summary>
/// Release 2 of the rename products.name -> title: copies the name into the title of rows the previous release wrote.
/// Rows that already have a title are left alone. Delete this class in the release that drops the column
/// <c>name</c> (it reads it): a fresh database has no old rows to fill.
/// </summary>
internal sealed class Backfill0001ProductTitle : IBackfill
{
    public string Name => "0001-product-title";

    public Task<long> CountPendingAsync(AppDbContext db, CancellationToken ct) =>
        db.Products.LongCountAsync(p => p.Title == null, ct);

    public async Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct)
    {
        // The batch is read by key, so every batch is an index range, however many rows are already done. The update
        // sits in a CTE, which PostgreSQL only allows at the top of a statement: this query must not be composed further.
        var rows = await db.Database.SqlQuery<BatchRow>($"""
            WITH batch AS (SELECT id FROM products WHERE id > {after} ORDER BY id LIMIT {size}),
                 changed AS (UPDATE products p SET title = p.name FROM batch WHERE p.id = batch.id AND p.title IS NULL RETURNING p.id)
            SELECT (SELECT count(*) FROM changed)::int AS "Updated", (SELECT id FROM batch ORDER BY id DESC LIMIT 1) AS "Last"
            """).ToListAsync(ct);

        var row = rows.Single();
        return new BackfillBatch(row.Updated, row.Last);
    }

    private sealed class BatchRow
    {
        public int Updated { get; set; }

        public Guid? Last { get; set; }
    }
}
