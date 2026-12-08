namespace EphemeralEnvs.Contracts;

public sealed record ProductDto(Guid Id, [property: System.Text.Json.Serialization.JsonPropertyName("title")] string Name, decimal Price, DateTimeOffset CreatedAt);
