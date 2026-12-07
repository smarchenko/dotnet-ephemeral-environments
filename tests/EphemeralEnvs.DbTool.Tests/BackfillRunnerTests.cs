using System.Linq.Expressions;

using EphemeralEnvs.Data;
using EphemeralEnvs.Data.History;
using EphemeralEnvs.DbTool.Backfills;
using EphemeralEnvs.Domain;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;

namespace EphemeralEnvs.DbTool.Tests;

/// <summary>Backfills fill new columns of old rows after the release that writes them is out (stage 4a, expand/contract).</summary>
[Collection(PostgresGroup.Name)]
public sealed class BackfillRunnerTests(PostgresDatabaseFixture postgres)
{
    private const string JournalName = "0001-product-title";

    [Fact]
    public async Task ProductTitle_CopiesTheNameIntoEmptyTitles_InBatches()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 12);

        var results = await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5);

        // 5 + 5 + 2; the batch after them is empty and ends the walk.
        Assert.Equal([new BackfillResult(JournalName, false, 12, 3)], results);
        Assert.Equal(0, await CountAsync(cs, p => p.Title == null));
        Assert.Equal(0, await CountAsync(cs, p => p.Title != p.Name));
    }

    [Fact]
    public async Task ProductTitle_LeavesAFilledTitleAlone()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 3);
        await ExecuteAsync(cs, "UPDATE products SET title = 'edited by hand' WHERE name = 'Product 1'");

        var results = await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5);

        Assert.Equal(2, Assert.Single(results).Updated);
        Assert.Equal(1, await CountAsync(cs, p => p.Title == "edited by hand"));
    }

    [Fact]
    public async Task SecondRun_DoesNothing_AndTheJournalHasOneBackfillRow()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 4);
        await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5);

        var second = await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5);

        Assert.Equal([new BackfillResult(JournalName, true, 0, 0)], second);
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        var entry = Assert.Single(await db.DbToolHistory.ToListAsync());
        Assert.Equal((JournalName, DbToolHistoryKinds.Backfill), (entry.Name, entry.Kind));
    }

    [Fact]
    public async Task Interrupted_WritesNoJournalRow_AndTheNextRunFinishesTheWork()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 12);
        using var cancel = new CancellationTokenSource();
        var interrupted = new CancelAfterFirstBatch(new Backfill0001ProductTitle(), cancel);

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => RunAsync(cs, interrupted, batchSize: 5, ct: cancel.Token));

        await using (var db = PostgresDatabaseFixture.CreateContext(cs))
        {
            Assert.Empty(await db.DbToolHistory.ToListAsync());
        }

        Assert.Equal(7, await CountAsync(cs, p => p.Title == null));

        var results = await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5);

        Assert.Equal(7, Assert.Single(results).Updated);
        Assert.Equal(0, await CountAsync(cs, p => p.Title == null));
        await using var after = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Single(await after.DbToolHistory.ToListAsync());
    }

    // Under load a backfill is slowed down on purpose: a pause after every batch that had rows.
    [Fact]
    public async Task BatchDelay_IsWaitedAfterEveryBatchWithRows()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 12);
        var delay = TimeSpan.FromMilliseconds(150);

        var clock = System.Diagnostics.Stopwatch.StartNew();
        var results = await RunAsync(cs, new Backfill0001ProductTitle(), batchSize: 5, delay: delay);
        clock.Stop();

        Assert.Equal(3, Assert.Single(results).Batches);
        // Three batches had rows: three pauses (less a little for the timer's resolution).
        Assert.True(clock.Elapsed >= 3 * delay - TimeSpan.FromMilliseconds(60), $"took only {clock.Elapsed}");
    }

    [Fact]
    public async Task ProductTitle_CountsTheRowsStillToDo()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertProductsAsync(cs, 7);
        await ExecuteAsync(cs, "UPDATE products SET title = name WHERE name IN ('Product 1', 'Product 2')");
        await using var db = PostgresDatabaseFixture.CreateContext(cs);

        Assert.Equal(5, await new Backfill0001ProductTitle().CountPendingAsync(db, CancellationToken.None));
    }

    [Fact]
    public async Task Catalog_FindsTheShippedBackfill()
    {
        var found = BackfillCatalog.Discover(typeof(DbToolCli).Assembly);

        Assert.Contains(found, b => b.Name == JournalName);
    }

    [Fact]
    public void Catalog_RefusesDuplicateAndInvalidNames()
    {
        Assert.Throws<InvalidOperationException>(() => BackfillCatalog.Order([new Named("a"), new Named("a")]));
        Assert.Throws<InvalidOperationException>(() => BackfillCatalog.Order([new Named(" ")]));
        Assert.Throws<InvalidOperationException>(() => BackfillCatalog.Order([new Named(new string('x', DbToolHistoryEntry.NameMaxLength + 1))]));
    }

    private static async Task<IReadOnlyList<BackfillResult>> RunAsync(
        string cs, IBackfill backfill, int batchSize, TimeSpan delay = default, CancellationToken ct = default)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        var runner = new BackfillRunner(db, TimeProvider.System, NullLogger<BackfillRunner>.Instance);
        return await runner.RunAsync([backfill], batchSize, delay, ct);
    }

    /// <summary>Rows as the previous release left them: a name, no title.</summary>
    private static async Task InsertProductsAsync(string cs, int count)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        await db.Database.ExecuteSqlAsync($"""
            INSERT INTO products (id, name, price, created_at)
            SELECT gen_random_uuid(), 'Product ' || n, 1.00, now() FROM generate_series(1, {count}) AS n
            """);
    }

    private static async Task ExecuteAsync(string cs, string sql)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        await db.Database.ExecuteSqlRawAsync(sql);
    }

    private static async Task<int> CountAsync(string cs, Expression<Func<Product, bool>> where)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        return await db.Products.CountAsync(where);
    }

    private sealed class Named(string name) : IBackfill
    {
        public string Name => name;

        public Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct) =>
            Task.FromResult(new BackfillBatch(0, null));

        public Task<long> CountPendingAsync(AppDbContext db, CancellationToken ct) => Task.FromResult(0L);
    }

    /// <summary>Does the first batch for real, then cancels the run (a deploy that is stopped half-way).</summary>
    private sealed class CancelAfterFirstBatch(IBackfill inner, CancellationTokenSource cancel) : IBackfill
    {
        public string Name => inner.Name;

        public Task<long> CountPendingAsync(AppDbContext db, CancellationToken ct) => inner.CountPendingAsync(db, ct);

        public async Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct)
        {
            var batch = await inner.RunBatchAsync(db, after, size, ct);
            await cancel.CancelAsync();
            return batch;
        }
    }
}
