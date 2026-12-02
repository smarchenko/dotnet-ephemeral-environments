using Microsoft.AspNetCore.Mvc;

namespace EphemeralEnvs.Api.Chaos;

/// <summary>
/// <c>GET /chaos</c> the current settings, <c>PUT /chaos</c> replace them (400 with field errors if invalid, nothing
/// changes), <c>DELETE /chaos</c> off. No authentication: it exists only where <c>Chaos:Enabled</c> is true, and
/// the platform's local-only parts are secured in 6a.
/// </summary>
public static class ChaosEndpoints
{
    public static IEndpointRouteBuilder MapChaos(this IEndpointRouteBuilder app)
    {
        ArgumentNullException.ThrowIfNull(app);

        var group = app.MapGroup("/chaos").WithTags("Chaos");
        group.MapGet(string.Empty, ([FromServices] ChaosState state) => state.Current);
        group.MapPut(string.Empty, ([FromBody] ChaosSettings settings, [FromServices] ChaosState state) =>
        {
            var errors = settings.Validate();
            if (errors.Count > 0)
            {
                return Results.ValidationProblem(errors);
            }

            state.Set(settings);
            return Results.Ok(settings);
        });
        group.MapDelete(string.Empty, ([FromServices] ChaosState state) =>
        {
            state.Reset();
            return Results.NoContent();
        });
        return app;
    }
}
