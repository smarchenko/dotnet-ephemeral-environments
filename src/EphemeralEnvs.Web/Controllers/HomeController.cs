using System.Diagnostics;
using System.Text.Json;

using EphemeralEnvs.Contracts;
using EphemeralEnvs.Web.Infrastructure;
using EphemeralEnvs.Web.Models;
using EphemeralEnvs.Web.Services;

using Microsoft.AspNetCore.Mvc;
using Microsoft.FeatureManagement;

namespace EphemeralEnvs.Web.Controllers;

public sealed partial class HomeController(ProductsApiClient api, IFeatureManager features, ILogger<HomeController> logger) : Controller
{
    public const string ApiUnavailableMessage = "API is unavailable right now.";
    public const string StatsNotAvailableMessage = "Statistics are not available (feature off in the API).";
    public const string StatsUnavailableMessage = "Statistics are unavailable right now.";

    /// <summary>
    /// Product list fetched server-side. If the API fails, the page still renders with a friendly message.
    /// With the Web's ProductStats flag on, stats are fetched in parallel; their failure never hides the products.
    /// </summary>
    public async Task<IActionResult> Index(string? cursor = null)
    {
        var aborted = HttpContext.RequestAborted;
        var statsTask = await features.IsEnabledAsync(FeatureFlags.ProductStats) ? LoadStatsAsync(aborted) : null;
        try
        {
            var result = await api.GetProductsAsync(cursor, aborted);
            var (stats, statsMessage) = statsTask is null ? (null, null) : await statsTask;
            return result switch
            {
                GetProductsResult.Success { Page: var page } => View(
                    new HomeIndexModel(page.Items, statsTask is not null, stats, statsMessage)
                    {
                        // Nothing newer = already the newest page. An empty page behind a cursor still needs a way out.
                        ShowNewest = cursor is not null && (page.NewerCursor is not null || page.Items.Length == 0),
                        NewerCursor = page.NewerCursor,
                        OlderCursor = page.OlderCursor,
                    }),
                // A broken or outdated link: start again from the newest.
                GetProductsResult.CursorRejected => RedirectToAction(nameof(Index)),
                _ => throw new UnreachableException($"Unknown result {result.GetType().Name}."),
            };
        }
        catch (Exception ex) when (ApiFailures.IsApiFailure(ex, aborted))
        {
            // Includes the resilience pipeline's timeouts and an open circuit breaker (see ApiFailures).
            LogApiUnavailable(ex);
            ViewData["Error"] = TraceText.WithTraceId(ApiUnavailableMessage, Activity.Current);
            return View(new HomeIndexModel([], false, null, null));
        }
    }

    /// <summary>404 = the API's flag is off (situation E); any other failure = unavailable. An aborted request propagates.</summary>
    private async Task<(ProductStatsDto? Stats, string? Message)> LoadStatsAsync(CancellationToken aborted)
    {
        try
        {
            var stats = await api.GetStatsAsync(aborted);
            return stats is null ? (null, StatsNotAvailableMessage) : (stats, null);
        }
        catch (Exception ex) when (ApiFailures.IsApiFailure(ex, aborted) || (ex is JsonException && !aborted.IsCancellationRequested))
        {
            LogStatsUnavailable(ex);
            return (null, TraceText.WithTraceId(StatsUnavailableMessage, Activity.Current));
        }
    }

    /// <summary>The same list plus a form, rendered by wwwroot/js/widget.js from the browser.</summary>
    public IActionResult Widget() => View();

    /// <summary>
    /// Server-side form with an antiforgery token (validated globally). Unlike the widget, it depends on the
    /// Data Protection keys: with several Web replicas they must be shared (DataProtection__KeysPath).
    /// </summary>
    [HttpGet]
    public IActionResult Create() => View(new CreateProductRequest());

    [HttpPost]
    public async Task<IActionResult> Create(CreateProductRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        if (!ModelState.IsValid)
        {
            return View(request);
        }

        var aborted = HttpContext.RequestAborted;
        try
        {
            var result = await api.CreateProductAsync(request, aborted);
            if (result.Created)
            {
                return RedirectToAction(nameof(Index));
            }

            foreach (var (field, messages) in result.Errors)
            {
                foreach (var message in messages)
                {
                    ModelState.AddModelError(field, message);
                }
            }
        }
        catch (Exception ex) when (ApiFailures.IsApiFailure(ex, aborted))
        {
            LogApiUnavailable(ex);
            ViewData["Error"] = TraceText.WithTraceId(ApiUnavailableMessage, Activity.Current);
        }

        return View(request);
    }

    [ResponseCache(Duration = 0, Location = ResponseCacheLocation.None, NoStore = true)]
    public IActionResult Error()
    {
        return View(new ErrorViewModel { RequestId = Activity.Current?.Id ?? HttpContext.TraceIdentifier });
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "API call failed; showing the page without products")]
    private partial void LogApiUnavailable(Exception exception);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Stats call failed; showing the products without stats")]
    private partial void LogStatsUnavailable(Exception exception);
}
