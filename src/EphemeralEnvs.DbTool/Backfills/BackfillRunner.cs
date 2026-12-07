using EphemeralEnvs.Data;
using EphemeralEnvs.Data.History;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;

namespace EphemeralEnvs.DbTool.Backfills;

/// <summary>
/// Runs backfills after the release that writes a new column is out: each walks the table by primary key in batches
/// (one transaction per batch, so locks are short and a stop keeps the finished batches), and is journaled in
/// <c>__db_tool_history</c> (kind <c>backfill</c>) only when it has finished. A backfill must be idempotent: a run that
/// was stopped starts again from the beginning and skips what is already done.
/// </summary>
internal sealed partial class BackfillRunner(AppDbContext db, TimeProvider time, ILogger<BackfillRunner> logger)
{
    // Key of the Postgres advisory lock that keeps two runs (two deploys) off each other; not the seed's key.
    private const long BackfillLockKey = 0x45_45_42_46_49_4C; // "EEBFIL"

    /// <param name="backfills">In the order to run.</param>
    /// <param name="batchSize">Rows per batch.</param>
    /// <param name="batchDelay">A pause after every batch that had rows, to leave room for the traffic of the env (zero = none).</param>
    /// <param name="ct">A stop is honoured between batches.</param>
    public async Task<IReadOnlyList<BackfillResult>> RunAsync(
        IReadOnlyList<IBackfill> backfills, int batchSize, TimeSpan batchDelay, CancellationToken ct)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(batchSize, 1);
        ArgumentOutOfRangeException.ThrowIfLessThan(batchDelay, TimeSpan.Zero);

        if (backfills.Count == 0)
        {
            LogNone(logger);
            return [];
        }

        var results = new List<BackfillResult>(backfills.Count);
        foreach (var backfill in backfills)
        {
            results.Add(await ApplyAsync(backfill, batchSize, batchDelay, ct));
        }

        return results;
    }

    private async Task<BackfillResult> ApplyAsync(IBackfill backfill, int batchSize, TimeSpan batchDelay, CancellationToken ct)
    {
        // One connection for the whole run: the advisory lock belongs to the session.
        await db.Database.OpenConnectionAsync(ct);
        try
        {
            await db.Database.ExecuteSqlAsync($"SELECT pg_advisory_lock({BackfillLockKey})", ct);
            try
            {
                return await WalkAsync(backfill, batchSize, batchDelay, ct);
            }
            finally
            {
                await db.Database.ExecuteSqlAsync($"SELECT pg_advisory_unlock({BackfillLockKey})", CancellationToken.None);
            }
        }
        finally
        {
            await db.Database.CloseConnectionAsync();
        }
    }

    private async Task<BackfillResult> WalkAsync(IBackfill backfill, int batchSize, TimeSpan batchDelay, CancellationToken ct)
    {
        if (await db.DbToolHistory.AnyAsync(e => e.Name == backfill.Name, ct))
        {
            LogSkipped(logger, backfill.Name);
            return new BackfillResult(backfill.Name, SkippedAsApplied: true, Updated: 0, Batches: 0);
        }

        var total = await backfill.CountPendingAsync(db, ct);
        LogStart(logger, backfill.Name, total, batchSize, (int)batchDelay.TotalMilliseconds);

        var clock = time.GetTimestamp();
        var after = Guid.Empty;
        var updated = 0;
        var batches = 0;
        while (true)
        {
            await using var transaction = await db.Database.BeginTransactionAsync(ct);
            var batch = await backfill.RunBatchAsync(db, after, batchSize, ct);

            // A batch that has run is kept even if a stop was requested meanwhile: the stop is honoured between batches.
            await transaction.CommitAsync(CancellationToken.None);
            ct.ThrowIfCancellationRequested();

            if (batch.Last is not { } last)
            {
                break;
            }

            updated += batch.Updated;
            batches++;
            after = last;
            var seconds = time.GetElapsedTime(clock).TotalSeconds;
            LogBatch(logger, backfill.Name, batches, updated, total, seconds > 0 ? (int)(updated / seconds) : 0);

            if (batchDelay > TimeSpan.Zero)
            {
                await Task.Delay(batchDelay, time, ct);
            }
        }

        db.DbToolHistory.Add(new DbToolHistoryEntry(backfill.Name, DbToolHistoryKinds.Backfill, time.GetUtcNow()));
        await db.SaveChangesAsync(ct);
        db.ChangeTracker.Clear();

        LogDone(logger, backfill.Name, updated, batches);
        return new BackfillResult(backfill.Name, SkippedAsApplied: false, Updated: updated, Batches: batches);
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "No backfills to run")]
    private static partial void LogNone(ILogger logger);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backfill {Name} is already applied: skipped")]
    private static partial void LogSkipped(ILogger logger, string name);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backfill {Name} starts: {Total} rows to do, batches of {BatchSize}, {DelayMs} ms between them")]
    private static partial void LogStart(ILogger logger, string name, long total, int batchSize, int delayMs);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backfill {Name}: batch {Batch}, {Done} of {Total} rows done, {Rate} rows/s")]
    private static partial void LogBatch(ILogger logger, string name, int batch, int done, long total, int rate);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backfill {Name} finished: {Updated} rows in {Batches} batches")]
    private static partial void LogDone(ILogger logger, string name, int updated, int batches);
}
