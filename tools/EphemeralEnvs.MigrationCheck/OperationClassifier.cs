using System.Globalization;
using System.Text.RegularExpressions;

using Microsoft.EntityFrameworkCore.Migrations.Operations;

namespace EphemeralEnvs.MigrationCheck;

/// <summary>An operation that can break code running while the migration is applied, or the previous version after a rollback.</summary>
internal sealed record Finding(string Operation, string Problem, string SafeAlternative)
{
    /// <summary>The migration itself does damage: [ContractMigration] cannot excuse it.</summary>
    public bool Forbidden { get; init; }
}

internal static partial class OperationClassifier
{
    private const string Expand = "expand/contract: add the new one, write both, backfill, switch reads, stop writing the old one, drop it in a later release";

    /// <summary>
    /// The findings of one migration's operations, in order. <paramref name="createdTables"/> collects the tables created
    /// so far by the new migrations: nothing running knows them, so later operations on them are safe. Pass the same set
    /// for the next migration. An operation this method does not know is a finding: unknown is not safe.
    /// </summary>
    public static IReadOnlyList<Finding> Classify(IReadOnlyList<MigrationOperation> operations, ISet<string>? createdTables = null)
    {
        var created = createdTables ?? new HashSet<string>(StringComparer.Ordinal);
        var findings = new List<Finding>();

        foreach (var operation in operations)
        {
            if (operation is CreateTableOperation table)
            {
                created.Add(Key(table.Schema, table.Name));
            }
            else if (Examine(operation, created) is { } finding)
            {
                findings.Add(finding);
            }
        }

        return findings;
    }

    private static Finding? Examine(MigrationOperation operation, ISet<string> created) => operation switch
    {
        // Raw SQL can touch anything: nothing about it can be derived.
        SqlOperation sql => new(
            $"Sql: {Shorten(sql.Sql)}",
            "raw SQL cannot be analysed",
            "use EF operations where possible; otherwise mark the migration and say why the SQL is safe for the running version"),

        ITableMigrationOperation onTable when created.Contains(Key(onTable.Schema, onTable.Table)) => null,

        // Nothing here can stop running code: it only relaxes, or adds what no code refers to.
        EnsureSchemaOperation or CreateSequenceOperation or DropIndexOperation or RenameIndexOperation or DropForeignKeyOperation
            or DropUniqueConstraintOperation or DropCheckConstraintOperation or DropPrimaryKeyOperation => null,
        CreateIndexOperation { IsUnique: false } => null,

        DropTableOperation drop => new(
            $"DropTable {drop.Name}",
            "the running version still reads or writes the table",
            "stop using it in one release, drop it in a later one"),
        DropColumnOperation drop => new(
            $"DropColumn {drop.Table}.{drop.Name}",
            "the running version still reads or writes the column",
            "stop using it in one release, drop it in a later one"),
        RenameTableOperation rename => new(
            $"RenameTable {rename.Name} -> {rename.NewName}", "the running version still uses the old name", Expand),
        RenameColumnOperation rename => new(
            $"RenameColumn {rename.Table}.{rename.Name} -> {rename.NewName}", "the running version still uses the old name", Expand),

        AlterColumnOperation alter => ExamineAlter(alter),

        AddColumnOperation { IsNullable: false, DefaultValue: null, DefaultValueSql: null, ComputedColumnSql: null } add => new(
            $"AddColumn {add.Table}.{add.Name} NOT NULL without default",
            "inserts of the running version do not know the column and fail",
            "make it nullable or give it a default; tighten it after every writer fills it"),
        AddColumnOperation => null,

        CreateIndexOperation index => new(
            $"CreateIndex {index.Name} (unique) on {index.Table}",
            "writes of the running version that repeat a value now fail",
            "first make the code write unique values and clean the data, add the index in a later release"),
        AddUniqueConstraintOperation or AddCheckConstraintOperation or AddForeignKeyOperation or AddPrimaryKeyOperation => new(
            $"{operation.GetType().Name.Replace("Operation", string.Empty, StringComparison.Ordinal)} on {((ITableMigrationOperation)operation).Table}",
            "writes of the running version that break the new rule now fail",
            "first make the code respect the rule and clean the data, add the constraint in a later release"),

        _ => new(
            operation.GetType().Name,
            "the check does not know this operation",
            "decide by hand whether the running version survives it, and mark the migration with the reason"),
    };

    private static Finding? ExamineAlter(AlterColumnOperation alter)
    {
        var old = alter.OldColumn;
        var column = $"{alter.Table}.{alter.Name}";

        if (old.IsNullable && !alter.IsNullable && (alter.DefaultValue is not null || alter.DefaultValueSql is not null))
        {
            return new(
                $"AlterColumn {column} to NOT NULL with a default",
                "the database first writes the default into every empty row, so a missed backfill is silent data loss, not an error",
                "remove defaultValue/defaultValueSql from the migration (EF adds it by itself): then an empty row makes it fail")
            {
                Forbidden = true,
            };
        }

        if (old.IsNullable && !alter.IsNullable)
        {
            return new(
                $"AlterColumn {column} to NOT NULL",
                "writes of the running version that leave it empty now fail",
                "first make every writer fill it and backfill the old rows, tighten it in a later release");
        }

        // Safe only if nothing changed but what is allowed to: a longer type, or NOT NULL relaxed. Whatever else differs
        // (a removed default breaks inserts of the running version, for one) is not assumed to be harmless.
        return SameExceptTypeAndNullability(old, alter) && KeepsEveryValue(old, alter)
            ? null
            : new(
                $"AlterColumn {column}: {Describe(old)} -> {Describe(alter)}",
                "the running version may not fit the changed column: its values, its inserts or what it reads",
                Expand);
    }

    private static bool SameExceptTypeAndNullability(ColumnOperation old, ColumnOperation changed) =>
        Equals(old.DefaultValue, changed.DefaultValue)
        && string.Equals(old.DefaultValueSql, changed.DefaultValueSql, StringComparison.Ordinal)
        && string.Equals(old.ComputedColumnSql, changed.ComputedColumnSql, StringComparison.Ordinal)
        && old.IsStored == changed.IsStored
        && old.IsRowVersion == changed.IsRowVersion
        && old.IsUnicode == changed.IsUnicode
        && old.IsFixedLength == changed.IsFixedLength
        && string.Equals(old.Collation, changed.Collation, StringComparison.Ordinal)
        && old.Precision == changed.Precision
        && old.Scale == changed.Scale
        // Provider settings, e.g. Npgsql's identity strategy.
        && Annotations(old).SequenceEqual(Annotations(changed));

    private static IEnumerable<(string, object?)> Annotations(ColumnOperation column) =>
        column.GetAnnotations().Select(a => (a.Name, a.Value)).OrderBy(a => a.Name, StringComparer.Ordinal);

    /// <summary>The same type, a longer varchar, or varchar to text. Everything else is not assumed to be safe.</summary>
    private static bool KeepsEveryValue(ColumnOperation old, ColumnOperation changed)
    {
        if (old.ColumnType is { } from && changed.ColumnType is { } to)
        {
            if (string.Equals(from, to, StringComparison.Ordinal))
            {
                return true;
            }

            return VarcharLength(from) is { } length
                && (to is "text" or "character varying" || VarcharLength(to) >= length);
        }

        return old.ClrType == changed.ClrType && (changed.MaxLength is null || changed.MaxLength >= old.MaxLength);
    }

    private static int? VarcharLength(string type) =>
        VarcharType().Match(type) is { Success: true } match
            ? int.Parse(match.Groups["length"].Value, CultureInfo.InvariantCulture)
            : null;

    private static string Describe(ColumnOperation column) => column.ColumnType ?? column.ClrType?.Name ?? "?";

    private static string Key(string? schema, string table) => $"{schema}.{table}";

    private static string Shorten(string sql)
    {
        var line = string.Join(' ', sql.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return line.Length <= 80 ? line : line[..77] + "...";
    }

    [GeneratedRegex(@"^character varying\((?<length>\d+)\)$", RegexOptions.None, matchTimeoutMilliseconds: 1000)]
    private static partial Regex VarcharType();
}
