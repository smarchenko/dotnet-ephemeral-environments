using System.Globalization;

using Microsoft.Extensions.Configuration;

namespace EphemeralEnvs.Application;

/// <summary>EF Core retries of transient DB errors, section <c>Resilience:Db</c>; 0 retries = off.</summary>
public sealed class DbRetryOptions
{
    public const string SectionName = "Resilience:Db";

    public int MaxRetryCount { get; set; } = 3;

    public TimeSpan MaxRetryDelay { get; set; } = TimeSpan.FromSeconds(1);

    /// <summary>Parses by hand (no Configuration.Binder here); an invalid value throws with the key in the message.</summary>
    internal void Bind(IConfigurationSection section)
    {
        MaxRetryCount = Parse(section, nameof(MaxRetryCount), MaxRetryCount, (string v, out int r) => int.TryParse(v, CultureInfo.InvariantCulture, out r) && r >= 0);
        MaxRetryDelay = Parse(section, nameof(MaxRetryDelay), MaxRetryDelay, (string v, out TimeSpan r) => TimeSpan.TryParse(v, CultureInfo.InvariantCulture, out r) && r >= TimeSpan.Zero);
    }

    private static T Parse<T>(IConfigurationSection section, string key, T fallback, TryParse<T> tryParse)
    {
        var raw = section[key];
        if (string.IsNullOrWhiteSpace(raw))
        {
            return fallback;
        }

        return tryParse(raw, out var value)
            ? value
            : throw new InvalidOperationException($"Configuration '{section.Path}:{key}' has an invalid value '{raw}'.");
    }

    private delegate bool TryParse<T>(string value, out T result);
}
