using EphemeralEnvs.Data;
using EphemeralEnvs.DbTool.Backfills;

using Microsoft.EntityFrameworkCore;

namespace EphemeralEnvs.DbTool.Tests;

/// <summary>
/// A backfill of the tests' own: rows with the price 1.00 get 2.00. The shipped ones are deleted once the column they read
/// is gone, but the runner and the CLI still need one to run; this one reads nothing that is ever renamed.
/// </summary>
internal sealed class PriceBackfill : IBackfill
{
    public const string JournalName = "0001-test-price";

    public string Name => JournalName;

    public Task<long> CountPendingAsync(AppDbContext db, CancellationToken ct) =>
        db.Products.LongCountAsync(p => p.Price == 1.00m, ct);

    public async Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct)
    {
        var rows = await db.Database.SqlQuery<BatchRow>($"""
            WITH batch AS (SELECT id FROM products WHERE id > {after} ORDER BY id LIMIT {size}),
                 changed AS (UPDATE products p SET price = 2.00 FROM batch WHERE p.id = batch.id AND p.price = 1.00 RETURNING p.id)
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
