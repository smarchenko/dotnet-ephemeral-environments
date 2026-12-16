using System.ComponentModel.DataAnnotations;
using System.Diagnostics.CodeAnalysis;

using EphemeralEnvs.Application.Abstractions;
using EphemeralEnvs.Application.Products;
using EphemeralEnvs.Contracts;

using Microsoft.AspNetCore.Mvc;
using Microsoft.FeatureManagement.Mvc;

namespace EphemeralEnvs.Api.Controllers;

/// <summary>HTTP only: maps requests to commands/queries and results to status codes.</summary>
[ApiController]
[Route("products")]
public sealed class ProductsController : ControllerBase
{
    /// <summary>
    /// One page, newest first. Start with <paramref name="limit"/> (or nothing), then send back only a
    /// <paramref name="cursor"/> from the answer: <c>olderCursor</c> or <c>newerCursor</c>; null = nothing there.
    /// </summary>
    [HttpGet]
    public async Task<ActionResult<ProductPageDto>> GetAll(
        [FromServices] IQueryHandler<GetProductsQuery, ProductPageDto> getProducts,
        CancellationToken cancellationToken,
        [FromQuery, Range(1, ProductPaging.MaxLimit)] int? limit = null,
        [FromQuery] string? cursor = null)
    {
        if (limit is not null && cursor is not null)
        {
            ModelState.AddModelError(nameof(limit), "The cursor already carries the page size: send only the cursor.");
            return ValidationProblem(ModelState);
        }

        return await getProducts.HandleAsync(new GetProductsQuery(limit, cursor), cancellationToken);
    }

    /// <summary>Behind the ProductStats flag: when it is off the endpoint does not exist (404).</summary>
    [HttpGet("stats")]
    [FeatureGate(FeatureFlags.ProductStats)]
    public Task<ProductStatsDto> GetStats(
        [FromServices] IQueryHandler<GetProductStatsQuery, ProductStatsDto> getStats,
        CancellationToken cancellationToken) =>
        getStats.HandleAsync(new GetProductStatsQuery(), cancellationToken);

    [HttpGet("{id:guid}")]
    [SuppressMessage("Roslynator", "RCS1084", Justification = "NotFound() and ProductDto have no common type, so `??` does not compile without a cast that reads worse.")]
    public async Task<ActionResult<ProductDto>> GetById(
        Guid id,
        [FromServices] IQueryHandler<GetProductByIdQuery, ProductDto?> getProductById,
        CancellationToken cancellationToken)
    {
        var product = await getProductById.HandleAsync(new GetProductByIdQuery(id), cancellationToken);
        return product is null ? NotFound() : product;
    }

    [HttpPost]
    public async Task<ActionResult<ProductDto>> Create(
        CreateProductRequest request,
        [FromServices] ICommandHandler<CreateProductCommand, Guid> createProduct,
        [FromServices] IQueryHandler<GetProductByIdQuery, ProductDto?> getProductById,
        CancellationToken cancellationToken)
    {
        var id = await createProduct.HandleAsync(new CreateProductCommand(request.Name, request.Price), cancellationToken);

        // The command returns only the id; the response body comes from the read side.
        var product = await getProductById.HandleAsync(new GetProductByIdQuery(id), cancellationToken)
            ?? throw new InvalidOperationException($"Product {id} was created but cannot be read back.");

        return CreatedAtAction(nameof(GetById), new { id }, product);
    }
}
