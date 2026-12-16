using System.Reflection;

using EphemeralEnvs.Data;
using EphemeralEnvs.MigrationCheck;

using Microsoft.EntityFrameworkCore.Migrations;

// PR check `migration-safety`. Usage: --base <git ref the branch goes into, e.g. master>.
// Exit codes: 0 safe (or nothing to check), 1 violation, 2 usage or git error.
if (args is not ["--base", var baseRef])
{
    Console.Error.WriteLine("Usage: EphemeralEnvs.MigrationCheck --base <git ref, e.g. master>");
    return 2;
}

IReadOnlyList<ChangedFile> changes;
IReadOnlySet<string> onBase;
try
{
    var root = GitChanges.RepositoryRoot();
    var mergeBase = GitChanges.MergeBase(root, baseRef);
    changes = GitChanges.Since(root, mergeBase);
    onBase = GitChanges.MigrationIdsAt(root, mergeBase);
}
catch (InvalidOperationException ex)
{
    Console.Error.WriteLine(ex.Message);
    return 2;
}

var assembly = typeof(AppDbContext).Assembly;
var compiled = assembly.GetTypes()
    .Select(type => (type, id: type.GetCustomAttribute<MigrationAttribute>()?.Id))
    .Where(x => x.id is not null)
    .ToDictionary(x => x.id!, x => x.type, StringComparer.Ordinal);

var createdTables = new HashSet<string>(StringComparer.Ordinal);
var migrations = new List<NewMigration>();
var errors = new List<string>();

foreach (var id in GitChanges.NewMigrationIds(compiled.Keys, onBase))
{
    var type = compiled[id];
    var migration = (Migration)Activator.CreateInstance(type)!;
    migration.ActiveProvider = "Npgsql.EntityFrameworkCore.PostgreSQL";
    var findings = OperationClassifier.Classify(migration.UpOperations, createdTables);
    var contract = type.GetCustomAttribute<ContractMigrationAttribute>();
    migrations.Add(new NewMigration(id, contract is not null, findings));

    Console.WriteLine($"{id}: {migration.UpOperations.Count} operation(s)"
        + (contract is null ? string.Empty : $", contract: {contract.Reason}"));
    foreach (var finding in findings)
    {
        Console.WriteLine($"  {(contract is null ? "!" : "(allowed)")} {finding.Operation}");
    }
}

errors.AddRange(PullRequestRules.Check(migrations, changes));

if (errors.Count == 0)
{
    Console.WriteLine(migrations.Count == 0
        ? $"No new migrations compared with {baseRef}: nothing to check."
        : $"{migrations.Count} new migration(s): safe for the running version, as far as the operations tell.");
    return 0;
}

Console.WriteLine();
foreach (var error in errors)
{
    // The ::error:: prefix makes GitHub Actions show the line on the pull request.
    Console.WriteLine((string.Equals(Environment.GetEnvironmentVariable("GITHUB_ACTIONS"), "true", StringComparison.Ordinal) ? "::error::" : "ERROR: ") + error);
}

return 1;
