using System.ComponentModel.DataAnnotations;

namespace EphemeralEnvs.Contracts;

/// <remarks>
/// Properties, not a positional record: attributes on constructor parameters are validated by MVC but ignored by
/// the OpenAPI generator, so the schema would lose maxLength/minimum/maximum.
/// </remarks>
public sealed record CreateProductRequest
{
    /// <summary>Required, not whitespace-only, at most 200 characters (column <c>varchar(200)</c>).</summary>
    // [Required] puts the field in the contract's "required" list, so the check sees it renamed or removed. Empty strings
    // are left to [ProductName], which already rejects them: otherwise the same message comes twice.
    [Required(AllowEmptyStrings = true)]
    [ProductName]
    public string Name { get; init; } = string.Empty;

    /// <summary>From 0.01 up to the largest value that fits the column <c>numeric(18,2)</c>, at most 2 decimal places.</summary>
    [Required]
    [Price]
    public decimal Price { get; init; }
}
