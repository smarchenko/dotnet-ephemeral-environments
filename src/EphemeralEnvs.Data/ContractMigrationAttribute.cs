namespace EphemeralEnvs.Data;

/// <summary>
/// Declares a migration as a contract step: it can break code that is running while it is applied or after a rollback
/// (drop, rename, tightening, raw SQL). The reason says why that is safe now. The `migration-safety` check refuses such
/// operations without it, and requires the migration to be alone in its pull request. A promise by the author, not a
/// proof.
/// </summary>
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class ContractMigrationAttribute : Attribute
{
    public ContractMigrationAttribute(string reason)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(reason);
        Reason = reason;
    }

    public string Reason { get; }
}
