using System.Net;
using System.Net.Http.Json;
using System.Text.Json;

using EphemeralEnvs.Contracts;

using Npgsql;

namespace EphemeralEnvs.Api.Tests;

public sealed class ProductsTests : IClassFixture<PostgresFixture>, IDisposable
{
    private const string ProblemJson = "application/problem+json";

    private readonly string _connectionString;
    private readonly ApiFactory _factory;
    private readonly HttpClient _client;

    public ProductsTests(PostgresFixture postgres)
    {
        _connectionString = postgres.ConnectionString;
        _factory = new ApiFactory(postgres.ConnectionString);
        _client = _factory.CreateClient();
    }

    public void Dispose()
    {
        _client.Dispose();
        _factory.Dispose();
    }

    [Fact]
    public async Task Post_ValidProduct_Returns201_AndIsRetrievableById_AndInList()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "Pen", Price = 1.50m });

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.NotNull(response.Headers.Location);
        var created = await response.Content.ReadFromJsonAsync<ProductDto>();
        Assert.NotNull(created);

        var byId = await _client.GetFromJsonAsync<ProductDto>(response.Headers.Location);
        Assert.NotNull(byId);
        Assert.Equal(created.Id, byId.Id);
        Assert.Equal("Pen", byId.Name);
        Assert.Equal(1.50m, byId.Price);

        var all = (await _client.GetFromJsonAsync<ProductPageDto>("/products"))?.Items;
        Assert.NotNull(all);
        Assert.Contains(all, p => p.Id == created.Id);
    }

    // Expand step of the rename name -> title: both columns are written, the API still answers with "name".
    [Fact]
    public async Task Post_WritesTheTitleColumnTogetherWithTheName()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "Tea", Price = 3m });
        var created = await response.Content.ReadFromJsonAsync<ProductDto>();
        Assert.NotNull(created);

        await using var connection = new NpgsqlConnection(_connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("SELECT name, title FROM products WHERE id = @id", connection);
        command.Parameters.AddWithValue("id", created.Id);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(("Tea", "Tea"), (reader.GetString(0), reader.GetString(1)));
    }

    // Switch step of the rename name -> title: the API still answers with "name", now taken from the title column.
    [Fact]
    public async Task Get_ReturnsTheTitleColumn_AsName_ById_AndInTheList()
    {
        var id = await InsertAsync(name: "the old name", title: "the new title", createdAt: "2300-01-01");

        var byId = await _client.GetFromJsonAsync<ProductDto>($"/products/{id}");
        var list = await _client.GetFromJsonAsync<ProductPageDto>("/products?limit=1");

        Assert.Equal("the new title", byId?.Name);
        Assert.Equal((id, "the new title"), (list!.Items[0].Id, list.Items[0].Name));
    }

    // Rows the previous release wrote while this one rolled out (or after a rollback) have no title yet.
    [Fact]
    public async Task Get_FallsBackToTheName_WhenTheTitleIsEmpty()
    {
        var id = await InsertAsync(name: "only a name", title: null, createdAt: "2310-01-01");

        var byId = await _client.GetFromJsonAsync<ProductDto>($"/products/{id}");
        var list = await _client.GetFromJsonAsync<ProductPageDto>("/products?limit=1");

        Assert.Equal("only a name", byId?.Name);
        Assert.Equal((id, "only a name"), (list!.Items[0].Id, list.Items[0].Name));
    }

    private async Task<Guid> InsertAsync(string name, string? title, string createdAt)
    {
        var id = Guid.CreateVersion7();
        await using var connection = new NpgsqlConnection(_connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(
            "INSERT INTO products (id, name, title, price, created_at) VALUES (@id, @name, @title, 1.00, @at::timestamptz)", connection);
        command.Parameters.AddWithValue("id", id);
        command.Parameters.AddWithValue("name", name);
        command.Parameters.AddWithValue("title", (object?)title ?? DBNull.Value);
        command.Parameters.AddWithValue("at", createdAt);
        await command.ExecuteNonQueryAsync();
        return id;
    }

    [Fact]
    public async Task Post_EmptyName_Returns400ProblemDetails()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "", Price = 1m });

        await AssertValidationProblemAsync(response, "Name");
    }

    [Fact]
    public async Task Post_WhitespaceName_Returns400()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "   ", Price = 1m });

        await AssertValidationProblemAsync(response, "Name");
    }

    [Fact]
    public async Task Post_NameOf201Chars_Returns400()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = new string('a', 201), Price = 1m });

        await AssertValidationProblemAsync(response, "Name");
    }

    [Fact]
    public async Task Post_ZeroPrice_Returns400()
    {
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "Pen", Price = 0m });

        await AssertValidationProblemAsync(response, "Price");
    }

    [Fact]
    public async Task Post_PriceTooLarge_Returns400()
    {
        // Does not fit numeric(18,2): must be rejected by validation, not fail in the database (500).
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "Pen", Price = 100_000_000_000_000_000m });

        await AssertValidationProblemAsync(response, "Price");
    }

    [Fact]
    public async Task Post_PriceWithThreeDecimals_Returns400()
    {
        // numeric(18,2) would silently store 1.01 instead of 1.005.
        var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = "Pen", Price = 1.005m });

        await AssertValidationProblemAsync(response, "Price");
    }

    [Fact]
    public async Task Get_UnknownId_Returns404ProblemDetails()
    {
        var response = await _client.GetAsync(new Uri($"/products/{Guid.NewGuid()}", UriKind.Relative));

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
        Assert.Equal(ProblemJson, response.Content.Headers.ContentType?.MediaType);
    }

    [Fact]
    public async Task Get_NonGuidId_Returns404()
    {
        var response = await _client.GetAsync(new Uri("/products/not-a-guid", UriKind.Relative));

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    private static async Task AssertValidationProblemAsync(HttpResponseMessage response, string field)
    {
        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal(ProblemJson, response.Content.Headers.ContentType?.MediaType);

        using var body = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        var errors = body.RootElement.GetProperty("errors");
        Assert.True(
            errors.EnumerateObject().Any(e => e.Name.Equals(field, StringComparison.OrdinalIgnoreCase)),
            $"Expected a validation error for '{field}', got: {errors}");
    }
}
