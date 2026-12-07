using EphemeralEnvs.Data;

namespace EphemeralEnvs.DbTool.Backfills;

/// <summary>
/// A named piece of data migration that fills a new column of old rows, run after the release that writes the column is
/// rolled out (stage 4a, expand/contract). Lives in <c>Backfills</c>, found by <see cref="BackfillCatalog"/>.
/// Rules: idempotent (a stopped run starts again), one short batch at a time, delete the class in the release that drops
/// the column it reads. Names share the journal with the seed sets: do not reuse one.
/// </summary>
internal interface IBackfill
{
    /// <summary>Journal key: <c>NNNN-description</c>, backfills run in ordinal name order.</summary>
    public string Name { get; }

    /// <summary>How many rows are still to do: counted once at the start, to report progress (not on every batch).</summary>
    public Task<long> CountPendingAsync(AppDbContext db, CancellationToken ct);

    /// <summary>
    /// Handles the next <paramref name="size"/> rows after the key <paramref name="after"/> (ordered by key), inside the
    /// transaction the runner has opened. <c>Last</c> is the last key looked at, or <c>null</c> when there were none left.
    /// </summary>
    public Task<BackfillBatch> RunBatchAsync(AppDbContext db, Guid after, int size, CancellationToken ct);
}

/// <summary>One batch: rows changed, and the last key looked at (<c>null</c> = nothing left, the walk is over).</summary>
internal sealed record BackfillBatch(int Updated, Guid? Last);

/// <summary>What happened to one backfill: <c>Batches</c> counts the batches that had rows.</summary>
internal sealed record BackfillResult(string Name, bool SkippedAsApplied, int Updated, int Batches);
