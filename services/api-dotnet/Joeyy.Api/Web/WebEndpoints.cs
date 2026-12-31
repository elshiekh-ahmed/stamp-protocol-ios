using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.SignIn;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>
/// The website's diner routes: taps, cards, Wallet passes and redeem windows. Same paths, status codes and bodies as
/// services/api/src/routes/web.ts; the contract is apps/web/docs/identity-and-api.md.
/// </summary>
public static partial class WebEndpoints
{
    private const int BodyLimit = 64 * 1024;
    private const string Prefix = "/v1/web";
    private static readonly string[] CorsPrefixes = [Prefix, "/v1/places", "/v1/auth", "/v1/partner"];

    [GeneratedRegex(@"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z", RegexOptions.CultureInvariant)]
    private static partial Regex UuidPattern();

    internal static Guid? Uuid(string? value) => value is not null && UuidPattern().IsMatch(value) ? Guid.Parse(value) : null;

    /// <summary>A JSON string's text. Null for any other value, or for text that isn't valid Unicode.</summary>
    private static string? Text(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String) return null;
        try { return value.GetString(); }
        catch (InvalidOperationException) { return null; }
    }

    internal static string? Text(JsonElement body, string name) => body.TryGetProperty(name, out var value) ? Text(value) : null;

    private static async Task<JsonElement> ObjectBody(HttpRequest request)
    {
        var body = await Json.ReadBody(request, BodyLimit);
        if (body is null && request.HasJsonContentType()) throw new BodyError(400);
        return body is { ValueKind: JsonValueKind.Object } value ? value : throw ApiError.Invalid("invalidBody", "The request body couldn't be read.");
    }

    /// <summary>
    /// CORS (docs/web-connect.md, decision 3) for the routes the website calls: only the listed origins, with credentials.
    /// The diner's pages use /v1/web and /v1/places, the business pages /v1/auth and /v1/partner (with a bearer token).
    /// Other origins get no CORS headers, so browsers refuse to show them the response.
    /// Preflights are answered here. With the website's routes off, no origin is listed.
    /// </summary>
    public static void UseWebCors(this WebApplication app, string[] origins) => app.Use(async (context, next) =>
    {
        if (CorsPrefixes.Any(prefix => context.Request.Path.StartsWithSegments(prefix, StringComparison.Ordinal)))
        {
            var headers = context.Response.Headers;
            headers.Vary = "Origin";
            var origin = context.Request.Headers.Origin.ToString();
            if (origins.Contains(origin))
            {
                headers.AccessControlAllowOrigin = origin;
                headers.AccessControlAllowCredentials = "true";
                if (HttpMethods.IsOptions(context.Request.Method))
                {
                    headers.AccessControlAllowMethods = "GET, POST, PUT, DELETE";
                    headers.AccessControlAllowHeaders = "authorization, content-type";
                    headers.AccessControlMaxAge = "600";
                    context.Response.StatusCode = 204;
                    return;
                }
            }
        }
        await next(context);
    });

    public static void MapWeb(this WebApplication app, NpgsqlDataSource pool, WebServices services, IImageStore images, TimeProvider? time = null)
    {
        var clock = time ?? TimeProvider.System;
        var sessions = new WebSessions(pool, services.SecureCookie, clock);
        var taps = new WebTaps(pool, sessions, services.ClaimUnknownStands, services.Wallet, clock);
        var redeem = new WebRedeem(pool, clock);
        var wallet = services.Wallet;
        var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Web");
        var covers = new CoverLinks(images, log);

        async ValueTask<object?> Guard(EndpointFilterInvocationContext invocation, EndpointFilterDelegate next)
        {
            var context = invocation.HttpContext;
            context.Response.Headers.CacheControl = "no-store";
            try
            {
                CheckOrigin(context.Request, services.Origins);
                return await next(invocation);
            }
            catch (ApiError error) { return WebJson.Send(new { error = error.Code, code = error.Code, message = error.Message }, error.Status); }
            catch (BodyError error) { return WebJson.Send(new { error = "invalidBody", message = error.Message }, error.Status); }
            catch (Exception error)
            {
                log.LogError(error, "Website request failed.");
                return WebJson.Send(new { error = "internal", message = "Something went wrong. Try again." }, 500);
            }
        }

        var web = app.MapGroup(Prefix).AddEndpointFilter(Guard);

        var limits = services.TapLimits;

        web.MapPost("/taps", async (HttpContext context) =>
        {
            limits.Address(context);
            var body = await ObjectBody(context.Request);
            var (picc, cmac, enc) = (Text(body, "picc"), Text(body, "cmac"), Text(body, "enc"));
            var tap = body.TryGetProperty("enc", out _) && enc is null ? null : services.Tags.Verify(picc, cmac, enc);
            if (tap is null) return WebJson.Send(new WebTapResult("invalidTag"));
            var session = await sessions.Load(context.Request);
            if (session is not null) limits.Diner(context, session.CustomerId);
            var (answer, token, stamped) = await taps.Tap(tap, session);
            if (token is not null) sessions.SetCookie(context.Response, token);
            // Not awaited: the worker works out the pushes, and Apple's answer mustn't slow the diner's.
            if (stamped is not null) _ = wallet?.Kick();
            // Signed after the stamp is saved, so a storage problem never costs a stamp.
            await covers.Sign(answer.State?.Program.Theme);
            return WebJson.Send(answer);
        });

        web.MapGet("/me/cards", async (HttpContext context) =>
        {
            if (await sessions.Load(context.Request) is not { } session) return WebJson.Send(new { identity = new WebIdentity("anonymous"), cards = Array.Empty<object>() });
            // The connection goes back to the pool before covers are signed.
            var cards = await pool.With(null, async db =>
            {
                var states = await WebCards.Ordered(db, session.CustomerId);
                if (wallet is not null) await wallet.Status(db, session.CustomerId, states);
                return states;
            });
            await covers.Sign(cards);
            return WebJson.Send(new { identity = session.Identity(), cards });
        });

        web.MapGet("/me/cards/{businessId}", async (HttpContext context, string businessId) =>
        {
            if (await sessions.Load(context.Request) is { } session && Uuid(businessId) is { } id)
            {
                var state = await pool.With(null, async db =>
                {
                    var found = await WebCards.State(db, session.CustomerId, id);
                    if (wallet is not null && found is not null) await wallet.Status(db, session.CustomerId, [found]);
                    return found;
                });
                if (state is not null)
                {
                    await covers.Sign([state]);
                    return WebJson.Send(state);
                }
            }
            throw ApiError.NotFound("No card here yet.");
        });

        web.MapPut("/me/cards/order", async (HttpContext context) =>
        {
            var body = await ObjectBody(context.Request);
            if (!body.TryGetProperty("businessIds", out var list) || list.ValueKind != JsonValueKind.Array) throw ApiError.Invalid("invalidBody", "businessIds must be a list.");
            if (await sessions.Load(context.Request) is { } session)
            {
                // Malformed IDs are dropped; cards the list leaves out fall back to most recent visit.
                var ids = list.EnumerateArray().Select(item => Uuid(Text(item))).OfType<Guid>().Distinct().Take(200).ToArray();
                await using var db = await pool.OpenConnectionAsync();
                await WebCards.SetOrder(db, session.CustomerId, ids);
            }
            return Results.StatusCode(204);
        });

        // { url } to open for the pass; an empty url means this kind of Wallet isn't available here.
        web.MapPost("/cards/{cardId}/wallet", async (HttpContext context, string cardId) =>
        {
            var platform = Text(await ObjectBody(context.Request), "platform");
            if (platform is not ("apple" or "google")) throw ApiError.Invalid("invalidPlatform", "platform must be apple or google.");
            var session = await sessions.Load(context.Request) ?? throw ApiError.NotFound("No card here yet.");
            // Google Wallet needs a Google Cloud issuer account, which JOEYY doesn't have yet.
            if (platform == "google" || wallet is null) return WebJson.Send(new { url = "" });
            var serial = (Uuid(cardId) is { } id ? await wallet.PassFor(session.CustomerId, id) : null) ?? throw ApiError.NotFound("No card here yet.");
            return WebJson.Send(new { url = $"{Prefix}/wallet/{serial}.pkpass" });
        });

        // The pass itself. Safari opens it straight from the page, so the session cookie is what proves it's yours.
        web.MapGet("/wallet/{file}", async (HttpContext context, string file) =>
        {
            var serial = wallet is not null && file.EndsWith(".pkpass", StringComparison.OrdinalIgnoreCase) ? Uuid(file[..^7]) : null;
            var bytes = serial is { } id && await sessions.Load(context.Request) is { } session ? await wallet!.Render(id, session.CustomerId) : null;
            if (bytes is null) throw ApiError.NotFound("No Wallet card here.");
            context.Response.Headers.ContentDisposition = "attachment; filename=\"joeyy.pkpass\"";
            return Results.Bytes(bytes, WebWallet.MediaType);
        });

        web.MapPost("/redeem-intents", async (HttpContext context) =>
        {
            limits.Address(context);
            var body = await ObjectBody(context.Request);
            var session = await sessions.Load(context.Request);
            if (session is not null) limits.Diner(context, session.CustomerId);
            var intent = session is not null && Uuid(Text(body, "rewardId")) is { } rewardId
                ? await redeem.Open(session.CustomerId, rewardId)
                : null;
            return WebJson.Send(intent ?? throw ApiError.NotFound("This reward is already used."));
        });

        web.MapGet("/redeem-intents/{intentId}", async (HttpContext context, string intentId) =>
        {
            var found = await sessions.Load(context.Request) is { } session && Uuid(intentId) is { } id ? await redeem.Read(session.CustomerId, id) : null;
            var (intent, redemption) = found ?? throw ApiError.NotFound("This window has closed.");
            return WebJson.Send(new { intent, redemption });
        });

        web.MapDelete("/redeem-intents/{intentId}", async (HttpContext context, string intentId) =>
        {
            if (await sessions.Load(context.Request) is { } session && Uuid(intentId) is { } id) await redeem.Cancel(session.CustomerId, id);
            return Results.StatusCode(204);
        });

        MapAccount(web, pool, sessions, wallet, app.Services.GetRequiredService<SignInCodes>(), clock);
        MapProviders(app, web, pool, sessions, services, clock, log);
    }

    /// <summary>
    /// SameSite=Lax keeps the cookie off cross-site POSTs; this also turns away a form posted from another origin on
    /// the same site. Requests with no Origin (curl, same-origin GETs) pass.
    /// </summary>
    private static void CheckOrigin(HttpRequest request, string[] allowed)
    {
        var origin = request.Headers.Origin.ToString();
        if (origin.Length == 0 || HttpMethods.IsGet(request.Method) || allowed.Contains(origin)) return;
        if (Uri.TryCreate(origin, UriKind.Absolute, out var uri) && uri.Authority == request.Headers.Host.ToString()) return;
        throw new ApiError(403, "forbiddenOrigin", "This site can't do that.");
    }
}
