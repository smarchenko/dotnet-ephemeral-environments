namespace EphemeralEnvs.MigrationCheck.Tests;

public sealed class PullRequestRulesTests
{
    private const string Migrations = "src/EphemeralEnvs.Data/Migrations/";

    private static readonly Finding Rename = new("RenameColumn products.name -> title", "breaks running code", "expand/contract");

    private static NewMigration Plain(string id = "20260101000000_Add", params Finding[] findings) => new(id, false, findings);

    private static NewMigration Contract(string id = "20260101000000_Drop", params Finding[] findings) => new(id, true, findings);

    [Fact]
    public void NoNewMigrations_NoErrors()
    {
        Assert.Empty(PullRequestRules.Check([], [new('M', "src/EphemeralEnvs.Api/Program.cs")]));
    }

    [Fact]
    public void FindingWithoutTheAttribute_NamesMigrationOperationAndAlternative()
    {
        var error = Assert.Single(PullRequestRules.Check([Plain("20260101000000_RenameX", Rename)], []));

        Assert.Contains("20260101000000_RenameX", error, StringComparison.Ordinal);
        Assert.Contains(Rename.Operation, error, StringComparison.Ordinal);
        Assert.Contains(Rename.SafeAlternative, error, StringComparison.Ordinal);
        Assert.Contains("[ContractMigration", error, StringComparison.Ordinal);
    }

    [Fact]
    public void ContractMigrationAlone_WithTestsAndDocs_IsAccepted()
    {
        var errors = PullRequestRules.Check(
            [Contract(findings: Rename)],
            [
                new('A', Migrations + "20260101000000_Drop.cs"),
                new('M', Migrations + "AppDbContextModelSnapshot.cs"),
                new('M', "src/EphemeralEnvs.Data/Configurations/ProductConfiguration.cs"),
                new('M', "tests/EphemeralEnvs.Api.Tests/ProductsTests.cs"),
                new('M', "docs/migrations.md"),
                new('M', "deploy/prod-data.sql"),
            ]);

        Assert.Empty(errors);
    }

    // A promise cannot make this safe: the migration itself destroys data.
    [Fact]
    public void ForbiddenFinding_IsAnError_EvenWithTheAttribute()
    {
        var fill = Rename with { Forbidden = true };

        var error = Assert.Single(PullRequestRules.Check([Contract("20260101000000_Tighten", fill)], []));

        Assert.Contains("20260101000000_Tighten", error, StringComparison.Ordinal);
        Assert.DoesNotContain("[ContractMigration", error, StringComparison.Ordinal);
    }

    [Fact]
    public void ContractMigration_WithAnotherMigration_IsRefused()
    {
        var error = Assert.Single(PullRequestRules.Check([Plain(), Contract()], []));

        Assert.Contains("only migration", error, StringComparison.Ordinal);
    }

    [Fact]
    public void ContractMigration_WithApplicationCode_IsRefused()
    {
        var error = Assert.Single(PullRequestRules.Check([Contract()], [new('M', "src/EphemeralEnvs.Domain/Product.cs")]));

        Assert.Contains("src/EphemeralEnvs.Domain/Product.cs", error, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData('M', "20250101000000_Old.cs")]
    [InlineData('D', "20250101000000_Old.cs")]
    [InlineData('D', "20250101000000_Old.Designer.cs")]
    [InlineData('R', "20250101000000_Old.cs")]
    public void ChangingAMergedMigration_IsRefused(char status, string file)
    {
        var error = Assert.Single(PullRequestRules.Check([], [new(status, Migrations + file)]));

        Assert.Contains(file, error, StringComparison.Ordinal);
    }
}
