using System.Diagnostics.CodeAnalysis;

namespace EphemeralEnvs.Domain;

[SuppressMessage("Roslynator", "RCS1170", Justification = "EF Core sets these properties; the private setters say so and keep the mapping as it was.")]
public sealed class Product
{
    /// <summary>Maximum length of <see cref="Title"/> (column <c>varchar(200)</c>).</summary>
    public const int TitleMaxLength = 200;

    /// <summary>Total digits of <see cref="Price"/> (column <c>numeric(18,2)</c>).</summary>
    public const int PricePrecision = 18;

    /// <summary>Digits after the decimal point of <see cref="Price"/>.</summary>
    public const int PriceScale = 2;

    /// <summary>Smallest allowed <see cref="Price"/>.</summary>
    public const decimal MinPrice = 0.01m;

    /// <summary>Largest value that fits <c>numeric(18,2)</c>.</summary>
    public const decimal MaxPrice = 9_999_999_999_999_999.99m;

    public Product(string title, decimal price, DateTimeOffset createdAt)
        : this(Guid.CreateVersion7(), title, price, createdAt)
    {
    }

    private Product(Guid id, string title, decimal price, DateTimeOffset createdAt)
    {
        if (id == Guid.Empty)
        {
            throw new DomainValidationException(nameof(Id), "Id is required.");
        }

        EnsureValidTitle(title);
        EnsureValidPrice(price);

        Id = id;
        Title = title;
        Price = price;
        CreatedAt = createdAt;
    }

    /// <summary>
    /// Creates a product with a known id, for seed data that must have the same ids in every environment.
    /// Same rules as the constructor; normal code (the API) uses the constructor.
    /// Internal: visible only to EphemeralEnvs.DbTool and the domain tests (see the csproj).
    /// </summary>
    internal static Product CreateSeeded(Guid id, string title, decimal price, DateTimeOffset createdAt) =>
        new(id, title, price, createdAt);

    // Used by EF Core when materializing entities.
    private Product()
    {
        Title = string.Empty;
    }

    public Guid Id { get; private set; }

    /// <summary>
    /// What the API calls the product's <c>name</c>: the column <c>name</c> became <c>title</c> (stage 4a, see
    /// docs/migrations.md). The column still allows empty values until the release that makes it required.
    /// </summary>
    public string Title { get; private set; }

    public decimal Price { get; private set; }

    public DateTimeOffset CreatedAt { get; private set; }

    // The errors keep saying "Name": that is the field of the API contract, which the rename does not change.
    private static void EnsureValidTitle(string title)
    {
        if (string.IsNullOrWhiteSpace(title))
        {
            throw new DomainValidationException("Name", "Name is required.");
        }

        if (title.Length > TitleMaxLength)
        {
            throw new DomainValidationException("Name", $"Name must be at most {TitleMaxLength} characters.");
        }
    }

    private static void EnsureValidPrice(decimal price)
    {
        if (price is < MinPrice or > MaxPrice)
        {
            throw new DomainValidationException(nameof(Price), $"Price must be between {MinPrice} and {MaxPrice}.");
        }

        // numeric(18,2) would silently round extra decimals (1.005 → 1.01). Trailing zeros (1.500) are fine.
        if (decimal.Round(price, PriceScale) != price)
        {
            throw new DomainValidationException(nameof(Price), $"Price must have at most {PriceScale} decimal places.");
        }
    }
}
