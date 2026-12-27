using Joeyy.Api.Auth;
using Joeyy.Api.Dev;
using Joeyy.Api.Identity;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Joeyy.Api.Partner;
using Joeyy.Api.Places;
using Joeyy.Api.SignIn;
using Joeyy.Api.Web;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;
using Npgsql;

namespace Joeyy.Api;

/// <summary>Builds the web app. Used by Program.cs and by the tests (with an in-memory test server).</summary>
public static class JoeyyApp
{
    public static WebApplication Build(WebApplicationBuilder builder, NpgsqlDataSource pool, NativeServices? native, IImageStore images, bool runWorker = false, string? devKeyPath = null, WebServices? web = null, TimeProvider? time = null, ImageCleanup? imageCleanup = null)
    {
        // Wallet and /api/v1 paths contain device identifiers and push tokens, and verifier URLs contain
        // encrypted chip data, so framework request and HTTP-client logging stay off.
        builder.Logging.AddFilter("Microsoft.AspNetCore", LogLevel.Warning);
        builder.Logging.AddFilter("System.Net.Http", LogLevel.Warning);
        builder.WebHost.ConfigureKestrel(kestrel =>
        {
            kestrel.AddServerHeader = false;
            kestrel.Limits.MaxRequestBodySize = 64 * 1024;
        });
        builder.Services.TryAddSingleton(pool);
        if (time is not null) builder.Services.AddSingleton(time);
        builder.Services.AddIdTokenVerification();
        if (native is not null && runWorker)
        {
            builder.Services.AddSingleton(native);
            builder.Services.AddHostedService<NativeWorkerService>();
        }
        builder.Services.AddJoeyyAuth(devKeyPath);
        builder.Services.AddSignInCodes();
        builder.Services.AddAppleWebSignIn();
        builder.Services.AddJoeyySignIn(runCleanupWorker: runWorker);

        if (web?.Wallet is { } wallet && runWorker)
        {
            builder.Services.AddSingleton(wallet);
            builder.Services.AddHostedService<WebWalletWorker>();
        }

        if (imageCleanup is not null)
        {
            builder.Services.AddSingleton(imageCleanup);
            builder.Services.AddHostedService<ImageCleanupWorker>();
        }

        var app = builder.Build();

        // Every response gets its own ID for support; client-supplied IDs are not trusted.
        app.Use(async (context, next) =>
        {
            context.Response.Headers["x-request-id"] = Guid.NewGuid().ToString();
            await next(context);
        });
        // The real client address first (TRUST_PROXY), so routing, rate limits and logs all see it.
        app.UseProxyForwarding();
        // Explicit, because the rate limiter needs the matched endpoint's RequireRateLimiting policy.
        app.UseRouting();
        // CORS before authentication, authorization and rate limits, so a browser's OPTIONS preflight always gets
        // its 204 (Microsoft's middleware order; Fastify answers it in onRequest, also first).
        // Always on: /v1/places has the website's CORS even when the website routes are off (no origins then).
        app.UseWebCors(web?.Origins ?? []);
        app.UseRateLimiter();
        app.UseAuthentication();
        app.UseAuthorization();

        app.MapGet("/healthz", async () =>
        {
            try
            {
                await using var db = await pool.OpenConnectionAsync();
                await db.Execute("SELECT 1");
                return Json.Send(new
                {
                    status = "ok",
                    nativeNfc = native is null ? (object)new { enabled = false } : new { enabled = true, factoryKeyTest = native.FactoryTest },
                });
            }
            catch
            {
                app.Logger.LogError("Database health check failed.");
                return Json.Send(new { status = "unavailable" }, 503);
            }
        });

        app.MapJoeyyAuth();
        app.MapJoeyySignIn();
        app.MapPartner(pool, images, web?.Wallet);
        // Development only: the routes don't exist unless AUTH_MODE=dev, which production refuses.
        var devMode = IsDevMode(app.Services);
        if (devMode) app.MapDev(pool);
        // The JOEYY Dev app's test businesses: also on the hosted dev server, which signs people in for real but has
        // guest (prototype) mode on. Production refuses that too.
        var testBusinesses = devMode || native is { PrototypeMode: true };
        if (testBusinesses) app.MapTestBusinesses(pool, images);
        app.MapPlaces(pool, images, testBusinesses);
        if (images is LocalImageStore local) local.Map(app);
        if (native is not null) app.MapNative(native);
        if (web is not null)
        {
            app.MapWeb(pool, web, images, time);
            app.MapCustomer(pool, web, images, time);
            if (web.Wallet is not null)
            {
                web.Wallet.Log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.WebWallet");
                web.Wallet.Map(app);
            }
        }

        app.MapFallback(() => Json.Send(new { error = "notFound", message = "No such route." }, 404));
        return app;
    }

    /// <summary>
    /// Whether AUTH_MODE is dev. Settings that fail their checks count as not dev: the server then refuses to start
    /// and lists every bad setting at once, which reading the checked settings here would cut short at the first.
    /// </summary>
    private static bool IsDevMode(IServiceProvider services)
    {
        try { return services.GetRequiredService<IOptions<AuthConfig>>().Value.IsDev; }
        catch (OptionsValidationException) { return false; }
    }
}
