using Joeyy.Api.Auth;
using Joeyy.Api.Identity;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Joeyy.Api.Partner;
using Joeyy.Api.Places;
using Joeyy.Api.Web;
using Microsoft.AspNetCore.HttpOverrides;
using Npgsql;

namespace Joeyy.Api;

/// <summary>Builds the web app. Used by Program.cs and by the tests (with an in-memory test server).</summary>
public static class JoeyyApp
{
    /// <param name="trustProxy">Behind a load balancer (Azure Container Apps), take the client's address from the
    /// last X-Forwarded-For entry the proxy added, so rate limits count phones rather than the proxy.</param>
    public static WebApplication Build(WebApplicationBuilder builder, NpgsqlDataSource pool, NativeServices? native, IImageStore images, bool runWorker = false, string? devKeyPath = null, WebServices? web = null, TimeProvider? time = null, ImageCleanup? imageCleanup = null, bool trustProxy = false)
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
        builder.Services.AddIdTokenVerification();
        if (native is not null && runWorker)
        {
            builder.Services.AddSingleton(native);
            builder.Services.AddHostedService<NativeWorkerService>();
        }
        builder.Services.AddJoeyyAuth(devKeyPath);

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

        if (trustProxy)
        {
            var forwarded = new ForwardedHeadersOptions { ForwardedHeaders = ForwardedHeaders.XForwardedFor, ForwardLimit = 1 };
            // The proxy's own address is not fixed, so trust whichever hop connects (the app is not reachable directly).
            forwarded.KnownIPNetworks.Clear();
            forwarded.KnownProxies.Clear();
            app.UseForwardedHeaders(forwarded);
        }

        // Every response gets its own ID for support; client-supplied IDs are not trusted.
        app.Use(async (context, next) =>
        {
            context.Response.Headers["x-request-id"] = Guid.NewGuid().ToString();
            await next(context);
        });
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

        app.UseWebCors(web?.Origins ?? []);
        app.MapJoeyyAuth();
        app.MapPartner(pool, images, web?.Wallet);
        app.MapPlaces(pool, images);
        if (images is LocalImageStore local) local.Map(app);
        if (native is not null) app.MapNative(native);
        if (web is not null)
        {
            app.MapWeb(pool, web, images, time);
            if (web.Wallet is not null)
            {
                web.Wallet.Log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.WebWallet");
                web.Wallet.Map(app);
            }
        }

        app.MapFallback(() => Json.Send(new { error = "notFound", message = "No such route." }, 404));
        return app;
    }
}
