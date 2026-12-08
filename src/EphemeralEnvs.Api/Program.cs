using EphemeralEnvs.Api.Chaos;
using EphemeralEnvs.Api.ErrorHandling;
using EphemeralEnvs.Api.Infrastructure;
using EphemeralEnvs.Application;
using EphemeralEnvs.ServiceDefaults;

using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.Mvc.Formatters;
using Microsoft.Extensions.Options;
using Microsoft.FeatureManagement;

const string readyTag = "ready";

var builder = WebApplication.CreateBuilder(args);

// The build runs this file to write docs/api/openapi.json: fixed settings, the same document on every machine.
if (ContractDocument.IsBeingGenerated)
{
    builder.Configuration.AddInMemoryCollection(ContractDocument.Settings());
}

// JSON logs with TraceId/SpanId (shared with the Web; OpenTelemetry joins in stage O1).
builder.AddServiceDefaults();

builder.Services.Configure<AppOptions>(builder.Configuration.GetSection(AppOptions.SectionName));

// JSON in and out, nothing else in the contract: each extra media type is one more line per change in the contract check.
// The formatters and not [Produces], which would also relabel error responses (application/problem+json).
builder.Services.AddControllers(options =>
{
    options.OutputFormatters.RemoveType<StringOutputFormatter>();
    options.OutputFormatters.OfType<SystemTextJsonOutputFormatter>().Single().SupportedMediaTypes.Remove("text/json");

    var input = options.InputFormatters.OfType<SystemTextJsonInputFormatter>().Single().SupportedMediaTypes;
    input.Remove("text/json");
    input.Remove("application/*+json");
});
// Flags from configuration section FeatureManagement (env: FeatureManagement__<Name>=true). Disabled [FeatureGate] -> 404.
builder.Services.AddFeatureManagement();
// Errors (4xx/5xx, validation) are returned as RFC 9457 ProblemDetails (application/problem+json).
builder.Services.AddProblemDetails();
builder.Services.AddExceptionHandler<DomainValidationExceptionHandler>();

builder.Services.AddOpenApi(options =>
{
    options.AddDocumentTransformer((document, context, _) =>
    {
        var appOptions = context.ApplicationServices.GetRequiredService<IOptions<AppOptions>>().Value;
        document.Info.Description = $"Environment: {appOptions.EnvironmentName}";
        return Task.CompletedTask;
    });
    // Endpoints behind a disabled [FeatureGate] answer 404, so Swagger does not list them.
    options.AddDocumentTransformer<FeatureGateDocumentTransformer>();
});

builder.Services.AddCors(options => options.AddPolicy(CorsSetup.PolicyName, policy => policy
    .WithOrigins(CorsSetup.ParseOrigins(builder.Configuration[CorsSetup.ConfigKey]))
    .AllowAnyHeader()
    .WithMethods("GET", "POST", "OPTIONS")));

// Controlled failures and delays for experiments (stage R1), only where Chaos:Enabled is true.
var chaosEnabled = ChaosSetup.IsEnabled(builder.Configuration);
if (chaosEnabled)
{
    builder.Services.AddSingleton<ChaosState>();
}

// live: the process answers (no dependencies). ready: it can also reach the database.
builder.Services.AddHealthChecks().AddDatabaseCheck(readyTag);

// CQRS handlers + DbContexts. The API itself never sees a DbContext.
builder.Services.AddApplication();

var app = builder.Build();

app.UseExceptionHandler();
app.UseStatusCodePages();

app.UseCors(CorsSetup.PolicyName);

// After CORS: an injected failure still has the CORS headers.
if (chaosEnabled)
{
    app.UseMiddleware<ChaosMiddleware>();
}

// A flag, not the ASP.NET Core environment: preview environments run as Production but may show Swagger.
if (app.Configuration.GetValue<bool>("Swagger:Enabled"))
{
    app.MapOpenApi();
    app.UseSwaggerUI(o => o.SwaggerEndpoint("/openapi/v1.json", "v1"));
}

app.UseAuthorization();

app.MapHealthChecks("/health/live", new HealthCheckOptions { Predicate = _ => false });
app.MapHealthChecks("/health/ready", new HealthCheckOptions { Predicate = check => check.Tags.Contains(readyTag) });
app.MapControllers();
if (chaosEnabled)
{
    app.MapChaos();
}

app.Run();

// Makes the entry point visible to WebApplicationFactory<Program> in the tests.
public partial class Program;
