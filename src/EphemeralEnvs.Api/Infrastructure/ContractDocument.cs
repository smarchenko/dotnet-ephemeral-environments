using System.Reflection;

using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Api.Infrastructure;

/// <summary>
/// The build writes the OpenAPI document to docs/api/openapi.json (Microsoft.Extensions.ApiDescription.Server): its tool
/// runs Program.cs to ask for the document. The document depends on configuration, so for that run the inputs are fixed:
/// the same file on every machine, with every operation a client can meet.
/// </summary>
internal static class ContractDocument
{
    public static bool IsBeingGenerated => string.Equals(Assembly.GetEntryAssembly()?.GetName().Name, "GetDocument.Insider", StringComparison.Ordinal);

    public static IEnumerable<KeyValuePair<string, string?>> Settings()
    {
        yield return new("App:EnvironmentName", "contract-snapshot");
        // An experiment switch, not a part of the contract.
        yield return new("Chaos:Enabled", "false");

        // Every flag on (found by reflection, so a new one needs nothing here): a gated endpoint is a contract too.
        foreach (var flag in typeof(FeatureFlags).GetFields(BindingFlags.Public | BindingFlags.Static))
        {
            yield return new($"FeatureManagement:{(string)flag.GetRawConstantValue()!}", "true");
        }
    }
}
