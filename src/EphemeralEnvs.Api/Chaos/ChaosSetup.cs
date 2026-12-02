namespace EphemeralEnvs.Api.Chaos;

/// <summary>
/// The chaos switch is part of the app only when <c>Chaos:Enabled</c> is true (default false in appsettings.json, true in
/// Development and in the deploy compose file). Like <c>Swagger:Enabled</c>, a flag and not the ASP.NET Core environment.
/// </summary>
public static class ChaosSetup
{
    public const string EnabledKey = "Chaos:Enabled";

    public static bool IsEnabled(IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(configuration);
        return configuration.GetValue<bool>(EnabledKey);
    }
}
