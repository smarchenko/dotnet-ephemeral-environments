using Microsoft.EntityFrameworkCore.Migrations.Operations;

namespace EphemeralEnvs.MigrationCheck.Tests;

/// <summary>
/// "Finding" = the operation can break the version that is running while the migration is applied, or the previous one
/// after a rollback.
/// </summary>
public sealed class OperationClassifierTests
{
    private sealed class UnknownOperation : MigrationOperation;

    public static TheoryData<string, MigrationOperation> Breaking => new()
    {
        { "drop table", new DropTableOperation { Name = "products" } },
        { "drop column", new DropColumnOperation { Table = "products", Name = "name" } },
        { "rename table", new RenameTableOperation { Name = "products", NewName = "goods" } },
        { "rename column", new RenameColumnOperation { Table = "products", Name = "name", NewName = "title" } },
        { "raw SQL", new SqlOperation { Sql = "UPDATE products SET price = 0" } },
        { "nullable -> NOT NULL", Alter("character varying(200)", "character varying(200)", wasNullable: true, nullable: false) },
        { "NOT NULL column without default", new AddColumnOperation { Table = "products", Name = "sku", ClrType = typeof(string), IsNullable = false } },
        { "shorter varchar", Alter("character varying(200)", "character varying(100)") },
        { "text -> integer", Alter("text", "integer") },
        { "default removed", Changed(old => old.DefaultValue = "none", now => { }) },
        { "SQL default removed", Changed(old => old.DefaultValueSql = "now()", now => { }) },
        { "became computed", Changed(old => { }, now => now.ComputedColumnSql = "upper(code)") },
        { "identity removed", Changed(old => old.AddAnnotation("Npgsql:ValueGenerationStrategy", "IdentityByDefaultColumn"), now => { }) },
        { "type changed together with a relaxation", Alter("integer", "text", wasNullable: false, nullable: true) },
        { "unique index", new CreateIndexOperation { Table = "products", Name = "ix", Columns = ["name"], IsUnique = true } },
        { "unique constraint", new AddUniqueConstraintOperation { Table = "products", Name = "ak", Columns = ["name"] } },
        { "check constraint", new AddCheckConstraintOperation { Table = "products", Name = "ck", Sql = "price > 0" } },
        { "foreign key", new AddForeignKeyOperation { Table = "products", Name = "fk", Columns = ["category_id"], PrincipalTable = "categories" } },
        { "primary key", new AddPrimaryKeyOperation { Table = "products", Name = "pk", Columns = ["id"] } },
        { "unknown operation", new UnknownOperation() },
    };

    public static TheoryData<string, MigrationOperation> Compatible => new()
    {
        { "create table", new CreateTableOperation { Name = "categories" } },
        { "nullable column", new AddColumnOperation { Table = "products", Name = "title", ClrType = typeof(string), IsNullable = true } },
        { "NOT NULL column with default", new AddColumnOperation { Table = "products", Name = "stock", ClrType = typeof(int), IsNullable = false, DefaultValue = 0 } },
        { "NOT NULL column with SQL default", new AddColumnOperation { Table = "products", Name = "at", ClrType = typeof(DateTime), IsNullable = false, DefaultValueSql = "now()" } },
        { "longer varchar", Alter("character varying(200)", "character varying(400)") },
        { "varchar -> text", Alter("character varying(200)", "text") },
        { "NOT NULL -> nullable", Alter("character varying(200)", "character varying(200)", wasNullable: false, nullable: true) },
        { "non-unique index", new CreateIndexOperation { Table = "products", Name = "ix", Columns = ["name"] } },
        { "drop index", new DropIndexOperation { Table = "products", Name = "ix" } },
        { "drop foreign key", new DropForeignKeyOperation { Table = "products", Name = "fk" } },
        { "drop unique constraint", new DropUniqueConstraintOperation { Table = "products", Name = "ak" } },
        { "drop check constraint", new DropCheckConstraintOperation { Table = "products", Name = "ck" } },
    };

    [Theory]
    [MemberData(nameof(Breaking))]
    public void BreakingOperation_IsAFinding_WithASafeAlternative(string name, MigrationOperation operation)
    {
        var finding = Assert.Single(OperationClassifier.Classify([operation]));

        Assert.False(string.IsNullOrWhiteSpace(finding.Operation), name);
        Assert.False(string.IsNullOrWhiteSpace(finding.Problem), name);
        Assert.False(string.IsNullOrWhiteSpace(finding.SafeAlternative), name);
    }

    [Theory]
    [MemberData(nameof(Compatible))]
    public void CompatibleOperation_IsNoFinding(string name, MigrationOperation operation)
    {
        Assert.True(OperationClassifier.Classify([operation]).Count == 0, name);
    }

    [Fact]
    public void Finding_NamesTheTableAndColumn()
    {
        var finding = Assert.Single(OperationClassifier.Classify(
            [new RenameColumnOperation { Table = "products", Name = "name", NewName = "title" }]));

        Assert.Equal("RenameColumn products.name -> title", finding.Operation);
        Assert.Contains("expand", finding.SafeAlternative, StringComparison.OrdinalIgnoreCase);
    }

    // Nothing runs against a table that did not exist before: no old code reads or writes it.
    [Fact]
    public void OperationsOnATableCreatedHere_AreNoFinding()
    {
        var created = new HashSet<string>(StringComparer.Ordinal);
        OperationClassifier.Classify([new CreateTableOperation { Name = "categories" }], created);

        var findings = OperationClassifier.Classify(
            [new CreateIndexOperation { Table = "categories", Name = "ix", Columns = ["code"], IsUnique = true }], created);

        Assert.Empty(findings);
    }

    [Fact]
    public void DroppingATableAndCreatingItAgain_IsStillADrop()
    {
        var finding = Assert.Single(OperationClassifier.Classify(
            [new DropTableOperation { Name = "products" }, new CreateTableOperation { Name = "products" }]));

        Assert.StartsWith("DropTable", finding.Operation, StringComparison.Ordinal);
    }

    // What EF scaffolds for "make it required": Npgsql first runs UPDATE ... SET title = '' WHERE title IS NULL, so a missed
    // backfill is not an error but silent loss.
    [Theory]
    [InlineData("", null)]
    [InlineData(null, "'x'")]
    public void TighteningToNotNullWithADefault_IsForbidden(string? value, string? sql)
    {
        var operation = Alter("character varying(200)", "character varying(200)", wasNullable: true, nullable: false);
        operation.DefaultValue = value;
        operation.DefaultValueSql = sql;

        var finding = Assert.Single(OperationClassifier.Classify([operation]));

        Assert.True(finding.Forbidden);
        Assert.Contains("defaultValue", finding.SafeAlternative, StringComparison.Ordinal);
    }

    [Fact]
    public void TighteningToNotNullWithoutADefault_IsAnOrdinaryFinding()
    {
        var finding = Assert.Single(OperationClassifier.Classify(
            [Alter("character varying(200)", "character varying(200)", wasNullable: true, nullable: false)]));

        Assert.False(finding.Forbidden);
    }

    // Raw SQL can touch any table, so a table created here does not excuse it.
    [Fact]
    public void RawSql_IsAFinding_EvenNextToANewTable()
    {
        Assert.Single(OperationClassifier.Classify([new CreateTableOperation { Name = "t" }, new SqlOperation { Sql = "SELECT 1" }]));
    }

    /// <summary>The same column type before and after, except for what the two actions set.</summary>
    private static AlterColumnOperation Changed(Action<ColumnOperation> before, Action<AlterColumnOperation> after)
    {
        var operation = Alter("character varying(200)", "character varying(200)");
        before(operation.OldColumn);
        after(operation);
        return operation;
    }

    private static AlterColumnOperation Alter(string from, string to, bool wasNullable = false, bool nullable = false) => new()
    {
        Table = "products",
        Name = "name",
        ClrType = typeof(string),
        ColumnType = to,
        IsNullable = nullable,
        OldColumn = new AddColumnOperation { ClrType = typeof(string), ColumnType = from, IsNullable = wasNullable },
    };
}
