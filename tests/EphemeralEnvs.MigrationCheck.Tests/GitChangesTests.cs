namespace EphemeralEnvs.MigrationCheck.Tests;

public sealed class GitChangesTests
{
    private const string Migrations = "src/EphemeralEnvs.Data/Migrations/";

    [Fact]
    public void Parse_ReadsStatusAndPath_AndUntrackedFilesAsAdded()
    {
        var changes = GitChanges.Parse(
            nameStatus: "M\tdocs/migrations.md\nD\tsrc/Old.cs\n",
            untracked: "src/New.cs\n");

        Assert.Equal([new('M', "docs/migrations.md"), new('D', "src/Old.cs"), new('A', "src/New.cs")], changes);
    }

    // Ids, not file names: a migration may sit in a subfolder or in a file named anything.
    [Fact]
    public void MigrationIds_AreReadFromTheAttribute_WhereverTheFileIs()
    {
        var ids = GitChanges.MigrationIds(
            """
            abc123:src/EphemeralEnvs.Data/Migrations/20260101000000_First.Designer.cs:    [Migration("20260101000000_First")]
            src/EphemeralEnvs.Data/Migrations/Products/Odd.cs:[MigrationAttribute("20260202000000_Second"), DbContext(typeof(X))]
            """);

        Assert.Equal(["20260101000000_First", "20260202000000_Second"], ids.Order(StringComparer.Ordinal));
    }

    [Fact]
    public void NewMigrationIds_AreTheCompiledOnesTheBaseDoesNotHave_OldestFirst()
    {
        var ids = GitChanges.NewMigrationIds(
            compiled: ["20260303000000_Third", "20260101000000_First", "20260202000000_Second"],
            onBase: new HashSet<string>(["20260101000000_First"], StringComparer.Ordinal));

        Assert.Equal(["20260202000000_Second", "20260303000000_Third"], ids);
    }
}
