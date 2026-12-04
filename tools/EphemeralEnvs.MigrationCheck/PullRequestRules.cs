namespace EphemeralEnvs.MigrationCheck;

/// <summary>One line of <c>git diff --name-status</c>: the status letter and the path from the repository root.</summary>
internal sealed record ChangedFile(char Status, string Path);

/// <summary>A migration the pull request adds. <paramref name="IsContract"/> = it carries [ContractMigration].</summary>
internal sealed record NewMigration(string Id, bool IsContract, IReadOnlyList<Finding> Findings);

internal static class PullRequestRules
{
    public const string DataProject = "src/EphemeralEnvs.Data/";
    public const string MigrationsFolder = DataProject + "Migrations/";

    public static IReadOnlyList<string> Check(IReadOnlyList<NewMigration> migrations, IReadOnlyList<ChangedFile> changes)
    {
        var errors = new List<string>();

        foreach (var change in changes.Where(c => c.Status != 'A' && IsMigrationFile(c.Path)))
        {
            errors.Add($"{change.Path}: a merged migration was changed or removed. Databases already recorded it as applied: "
                + "leave it as it is and add a new migration.");
        }

        foreach (var migration in migrations)
        {
            errors.AddRange(migration.Findings.Where(f => f.Forbidden)
                .Select(f => $"{migration.Id}: {f.Operation}: {f.Problem}. Instead: {f.SafeAlternative}."));
        }

        foreach (var migration in migrations.Where(m => !m.IsContract))
        {
            errors.AddRange(migration.Findings.Where(f => !f.Forbidden).Select(finding =>
                $"{migration.Id}: {finding.Operation}: {finding.Problem}. Instead: {finding.SafeAlternative}. "
                + "If this really is the contract step, mark the migration [ContractMigration(\"why it is safe now\")]."));
        }

        foreach (var contract in migrations.Where(m => m.IsContract))
        {
            if (migrations.Count > 1)
            {
                errors.Add($"{contract.Id}: a contract migration must be the only migration of its pull request.");
            }

            var code = changes.Select(c => c.Path)
                .Where(p => p.StartsWith("src/", StringComparison.Ordinal) && !p.StartsWith(DataProject, StringComparison.Ordinal))
                .ToList();
            if (code.Count > 0)
            {
                errors.Add($"{contract.Id}: a contract migration goes out without application code (release the code first). "
                    + $"Changed: {string.Join(", ", code)}");
            }
        }

        return errors;
    }

    /// <summary>A migration or its designer file; the model snapshot changes with every migration.</summary>
    private static bool IsMigrationFile(string path) =>
        path.StartsWith(MigrationsFolder, StringComparison.Ordinal)
        && path.EndsWith(".cs", StringComparison.Ordinal)
        && !path.EndsWith("ModelSnapshot.cs", StringComparison.Ordinal);
}
