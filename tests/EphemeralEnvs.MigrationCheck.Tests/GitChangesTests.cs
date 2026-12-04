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

    [Fact]
    public void NewMigrationIds_AreTheAddedMigrationFiles_OldestFirst()
    {
        var ids = GitChanges.NewMigrationIds(
        [
            new('A', Migrations + "20260202000000_Second.cs"),
            new('A', Migrations + "20260101000000_First.cs"),
            new('A', Migrations + "20260101000000_First.Designer.cs"),
            new('M', Migrations + "20250101000000_Old.cs"),
            new('M', Migrations + "AppDbContextModelSnapshot.cs"),
            new('A', Migrations + "Helper.cs"),
            new('A', "src/Elsewhere/20260101000000_NotAMigration.cs"),
        ]);

        Assert.Equal(["20260101000000_First", "20260202000000_Second"], ids);
    }
}
