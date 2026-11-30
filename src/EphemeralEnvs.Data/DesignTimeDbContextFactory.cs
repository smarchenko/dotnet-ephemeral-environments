using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Design;

namespace EphemeralEnvs.Data;

/// <summary>
/// Used only by the <c>dotnet ef</c> tooling (migrations add / database update).
/// Connection string: env var <c>EE_DB</c>, or by default the database of env <c>dev</c> (<c>./deploy/deploy.ps1 -Env dev</c>)
/// on the platform Postgres, as superuser acting as the env's role, so new objects belong to <c>ee_dev</c>.
/// </summary>
internal sealed class DesignTimeDbContextFactory : IDesignTimeDbContextFactory<AppDbContext>
{
    private const string DefaultConnectionString =
        "Host=localhost;Port=5442;Database=ee_dev;Username=postgres;Password=postgres;Options=-c role=ee_dev";

    public AppDbContext CreateDbContext(string[] args)
    {
        var connectionString = Environment.GetEnvironmentVariable("EE_DB") ?? DefaultConnectionString;
        var options = new DbContextOptionsBuilder<AppDbContext>().UseNpgsql(connectionString).Options;
        return new AppDbContext(options);
    }
}
