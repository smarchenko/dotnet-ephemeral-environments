using System.Reflection;

using EphemeralEnvs.Data.History;

namespace EphemeralEnvs.DbTool.Backfills;

/// <summary>Finds the backfills of an assembly (every non-abstract <see cref="IBackfill"/>) and orders them by name.</summary>
internal static class BackfillCatalog
{
    public static IReadOnlyList<IBackfill> Discover(Assembly assembly)
    {
        ArgumentNullException.ThrowIfNull(assembly);

        var backfills = assembly.GetTypes()
            .Where(type => type is { IsAbstract: false, IsInterface: false } && typeof(IBackfill).IsAssignableFrom(type))
            .Select(type => (IBackfill)Activator.CreateInstance(type, nonPublic: true)!);

        return Order(backfills);
    }

    /// <summary>Validates names (non-blank, fit the journal, unique) and sorts them ordinally.</summary>
    public static IReadOnlyList<IBackfill> Order(IEnumerable<IBackfill> backfills)
    {
        var ordered = backfills.OrderBy(b => b.Name, StringComparer.Ordinal).ToList();

        foreach (var backfill in ordered)
        {
            if (string.IsNullOrWhiteSpace(backfill.Name) || backfill.Name.Length > DbToolHistoryEntry.NameMaxLength)
            {
                throw new InvalidOperationException(
                    $"Backfill {backfill.GetType().Name} has an invalid name '{backfill.Name}' (required, at most {DbToolHistoryEntry.NameMaxLength} characters).");
            }
        }

        var duplicate = ordered.GroupBy(b => b.Name, StringComparer.Ordinal).FirstOrDefault(group => group.Count() > 1);
        if (duplicate is not null)
        {
            throw new InvalidOperationException($"Backfill name '{duplicate.Key}' is used more than once.");
        }

        return ordered;
    }
}
