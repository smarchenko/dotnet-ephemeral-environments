using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

using Npgsql;

namespace EphemeralEnvs.DbTool.Tests;

/// <summary>
/// The contract step of the rename name -> title: `title` becomes required, `name` is dropped. A row that still has no title
/// must fail it with nothing dropped: PostgreSQL runs the migration as one transaction (the order of its two operations does
/// not matter, see docs/migrations.md). Pinned to its migration by id: a migration added later must not move these tests.
/// </summary>
[Collection(PostgresGroup.Name)]
public sealed class ContractMigrationTests(PostgresDatabaseFixture postgres)
{
    private const string BeforeTheContract = "20261207131439_MakeProductNameNullable";
    private const string TheContract = "20261207135027_DropProductName";

    [Fact]
    public async Task ARowWithoutATitle_FailsTheMigration_AndNothingIsDropped()
    {
        var (cs, before, last) = await DatabaseBeforeTheContractAsync();
        await ExecuteAsync(cs, "INSERT INTO products (id, name, price, created_at) VALUES (gen_random_uuid(), 'only a name', 1.00, now())");

        await Assert.ThrowsAnyAsync<Exception>(() => MigrateToAsync(cs, last));

        Assert.True(await ColumnExistsAsync(cs, "name"), "the column name was dropped although a row had no title");
        Assert.True(await IsNullableAsync(cs, "title"));
        Assert.Equal(before, await AppliedAsync(cs));
    }

    [Fact]
    public async Task WhenEveryRowHasATitle_TitleIsRequired_AndNameIsGone()
    {
        var (cs, _, last) = await DatabaseBeforeTheContractAsync();
        await ExecuteAsync(cs, "INSERT INTO products (id, title, price, created_at) VALUES (gen_random_uuid(), 'has a title', 1.00, now())");

        await MigrateToAsync(cs, last);

        Assert.False(await ColumnExistsAsync(cs, "name"));
        Assert.False(await IsNullableAsync(cs, "title"));
        Assert.Contains(last, await AppliedAsync(cs));
        await Assert.ThrowsAnyAsync<PostgresException>(() =>
            ExecuteAsync(cs, "INSERT INTO products (id, price, created_at) VALUES (gen_random_uuid(), 1.00, now())"));
    }

    // EF scaffolds `defaultValue: ""` for a required column and the database then fills empty rows with it. A default left
    // on the column would also hide a writer that forgot the title.
    [Fact]
    public async Task TheTitleColumnHasNoDefault()
    {
        var (cs, _, last) = await DatabaseBeforeTheContractAsync();

        await MigrateToAsync(cs, last);

        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        var defaults = await db.Database.SqlQuery<string?>(
            $"SELECT column_default AS \"Value\" FROM information_schema.columns WHERE table_name = 'products' AND column_name = 'title'")
            .ToListAsync();
        Assert.Null(Assert.Single(defaults));
    }

    /// <summary>A database migrated up to the migration before the contract: both columns exist.</summary>
    private async Task<(string Cs, IReadOnlyList<string> Applied, string Last)> DatabaseBeforeTheContractAsync()
    {
        var cs = await postgres.CreateDatabaseAsync(migrate: false);
        await MigrateToAsync(cs, BeforeTheContract);
        return (cs, await AppliedAsync(cs), TheContract);
    }

    private static async Task MigrateToAsync(string cs, string target)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        await db.GetService<IMigrator>().MigrateAsync(target);
    }

    private static async Task<IReadOnlyList<string>> AppliedAsync(string cs)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        return (await db.Database.GetAppliedMigrationsAsync()).ToList();
    }

    private static async Task ExecuteAsync(string cs, string sql)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        await db.Database.ExecuteSqlRawAsync(sql);
    }

    private static async Task<bool> ColumnExistsAsync(string cs, string column)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        return (await db.Database.SqlQuery<int>(
            $"SELECT count(*)::int AS \"Value\" FROM information_schema.columns WHERE table_name = 'products' AND column_name = {column}")
            .ToListAsync()).Single() > 0;
    }

    private static async Task<bool> IsNullableAsync(string cs, string column)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        return (await db.Database.SqlQuery<string>(
            $"SELECT is_nullable AS \"Value\" FROM information_schema.columns WHERE table_name = 'products' AND column_name = {column}")
            .ToListAsync()).Single() == "YES";
    }
}
