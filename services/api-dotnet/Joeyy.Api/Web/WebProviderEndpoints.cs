using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Auth;
using Joeyy.Api.Identity;
using Joeyy.Api.Infrastructure;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.Extensions.Options;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>
/// Sign in with Apple or Google on the website, run by the backend (apps/web/docs/identity-and-api.md):
/// <list type="number">
/// <item>GET /v1/web/auth/{provider}/start: the page hands over; this sends the diner to Apple or Google.</item>
/// <item>/v1/web/auth/{provider}/callback: Apple posts the code back, Google sends it in a link; this checks it, signs
/// the browser in and merges its guest cards, then sends the diner to the page's /signed-in.</item>
/// <item>GET /v1/web/auth/result: the page reads what moved, once.</item>
/// </list>
/// Apple's POST comes from Apple's site, so the Lax session cookie isn't sent with it. The browser is tied to the
/// sign-in instead by a sealed cookie set at start (SameSite=None), holding the state, the nonce and this browser's
/// session. A callback without it is refused, so nobody can finish a sign-in they started in someone else's browser.
/// </summary>
public static partial class WebEndpoints
{
    private const string PendingCookie = "joeyy_web_signin";
    private const string ResultCookie = "joeyy_web_signed_in";
    private const string AuthPath = "/v1/web/auth";
    private static readonly TimeSpan PendingLifetime = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan ResultLifetime = TimeSpan.FromMinutes(2);

    /// <summary>What start leaves in the browser for the callback.</summary>
    private sealed record PendingSignIn(string Provider, string State, string Nonce, Guid SessionId, string Next, string Page, DateTimeOffset Expires);

    /// <summary>What the callback leaves for /auth/result: the sign-in's result as JSON, for this browser's session.</summary>
    private sealed record FinishedSignIn(Guid SessionId, string Result, DateTimeOffset Expires);

    [GeneratedRegex(@"^/c(/[A-Za-z0-9_-]+)?\z", RegexOptions.CultureInvariant)]
    private static partial Regex CardPath();

    private static void MapProviders(WebApplication app, RouteGroupBuilder web, NpgsqlDataSource pool, WebSessions sessions, WebServices services, TimeProvider clock, ILogger log)
    {
        var idTokens = app.Services.GetRequiredService<IIdTokenVerifier>();
        var methods = app.Services.GetRequiredService<IOptions<SignInMethods>>().Value;
        var protector = app.Services.GetRequiredService<IDataProtectionProvider>().CreateProtector("Joeyy.Web.ProviderSignIn.v1");
        var accounts = app.Services.GetRequiredService<LinkedAccounts>();
        var signIn = new WebSignIn(sessions, services.Wallet, clock);
        var perIp = new RateLimiter(60, TimeSpan.FromHours(1), clock);
        // The ones that are switched on.
        var providers = app.Services.GetServices<IWebProvider>().Where(one => one.Configured && methods.IsEnabled(one.Provider)).ToDictionary(one => one.Name);
        var fallbackPage = services.Origins.FirstOrDefault() ?? "";

        string Seal<T>(T value) => protector.Protect(JsonSerializer.Serialize(value));

        T? Open<T>(HttpRequest request, string cookie) where T : class
        {
            if (!request.Cookies.TryGetValue(cookie, out var sealedValue) || sealedValue.Length is 0 or > 4096) return null;
            try { return JsonSerializer.Deserialize<T>(protector.Unprotect(sealedValue)); }
            catch (Exception error) when (error is CryptographicException or JsonException or FormatException) { return null; }
        }

        // SameSite=None so the cookie comes back on Apple's cross-site POST. Browsers only accept that with Secure,
        // which local http testing (AUTH_MODE=dev) can't use; Apple can't return to http anyway.
        void SetCookie(HttpResponse response, string name, string value, TimeSpan lifetime) =>
            response.Headers.Append("Set-Cookie",
                $"{name}={value}; Path={AuthPath}; HttpOnly; Max-Age={(long)lifetime.TotalSeconds}{(services.SecureCookie ? "; SameSite=None; Secure" : "; SameSite=Lax")}");

        void ClearCookie(HttpResponse response, string name) => SetCookie(response, name, "", TimeSpan.Zero);

        // Back to the page. A failure never says why: the page shows one message.
        IResult Back(HttpContext context, string page, string next, string? error = null)
        {
            context.Response.Headers.CacheControl = "no-store";
            context.Response.Headers.Location = $"{page}/signed-in?next={Uri.EscapeDataString(next)}{(error is null ? "" : $"&error={error}")}";
            return Results.StatusCode(303);
        }

        // The page this browser came from, if it's one of the website's, so the diner returns to the same site.
        string PageOf(HttpRequest request) =>
            Uri.TryCreate(request.Headers.Referer.ToString(), UriKind.Absolute, out var referer) && services.Origins.Contains(referer.GetLeftPart(UriPartial.Authority))
                ? referer.GetLeftPart(UriPartial.Authority)
                : fallbackPage;

        var auth = app.MapGroup(AuthPath);

        auth.MapGet("/{provider}/start", async (HttpContext context, string provider) =>
        {
            var asked = context.Request.Query["return_to"].ToString();
            var next = CardPath().IsMatch(asked) ? asked : "/c";
            var page = PageOf(context.Request);
            if (!providers.TryGetValue(provider, out var chosen)) return Back(context, page, next, "failed");
            if (perIp.TryHit(context.Connection.RemoteIpAddress?.ToString() ?? "unknown") is not null) return Back(context, page, next, "failed");
            try
            {
                var session = await sessions.Load(context.Request);
                if (session is null)
                {
                    (session, var token) = await pool.Transaction(sessions.Create);
                    sessions.SetCookie(context.Response, token);
                }
                var state = Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
                var nonce = Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
                SetCookie(context.Response, PendingCookie,
                    Seal(new PendingSignIn(chosen.Name, state, nonce, session.Id, next, page, clock.GetUtcNow() + PendingLifetime)), PendingLifetime);
                context.Response.Headers.CacheControl = "no-store";
                return Results.Redirect(chosen.AuthorizeUrl(state, nonce));
            }
            catch (Exception error)
            {
                log.LogError(error, "Website {Provider} sign-in couldn't start.", chosen.Name);
                return Back(context, page, next, "failed");
            }
        });

        auth.MapMethods("/{provider}/callback", [HttpMethods.Get, HttpMethods.Post], async (HttpContext context, string provider) =>
        {
            var pending = Open<PendingSignIn>(context.Request, PendingCookie);
            // Used once, whatever happens next.
            ClearCookie(context.Response, PendingCookie);
            if (pending is null || pending.Expires <= clock.GetUtcNow()) return Back(context, fallbackPage, "/c", "failed");
            var (page, next) = (pending.Page, pending.Next);
            var posted = HttpMethods.IsPost(context.Request.Method);
            if (pending.Provider != provider || !providers.TryGetValue(provider, out var chosen) || context.Request.Method != chosen.CallbackMethod
                || (posted && !context.Request.HasFormContentType)) return Back(context, page, next, "failed");
            if (perIp.TryHit(context.Connection.RemoteIpAddress?.ToString() ?? "unknown") is not null) return Back(context, page, next, "failed");
            try
            {
                var form = posted ? await context.Request.ReadFormAsync(context.RequestAborted) : null;
                string Field(string name) => (form is null ? context.Request.Query[name] : form[name]).ToString();
                if (!CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(Field("state")), Encoding.UTF8.GetBytes(pending.State)))
                {
                    return Back(context, page, next, "failed");
                }
                if (Field("error") is { Length: > 0 } refused) return Back(context, page, next, refused == chosen.CancelledError ? "cancelled" : "failed");
                if (Field("code") is not { Length: > 0 and <= 1024 } code) return Back(context, page, next, "failed");

                // Outside any transaction: these wait on the provider.
                var idToken = await chosen.ExchangeCode(code, context.RequestAborted);
                var verified = idToken is null ? null : await idTokens.VerifyAsync(chosen.Provider, idToken, pending.Nonce, context.RequestAborted);
                if (verified is not { Succeeded: true }) return Back(context, page, next, "failed");

                var result = await pool.Transaction(async db =>
                    await sessions.Find(db, pending.SessionId) is { } session
                        ? await signIn.Complete(db, session, new ProvenAccount(await accounts.For(db, AuthAudience.Customer, verified.Identity), chosen.Name, verified.Identity.Email))
                        : null);
                // Signed out in another tab meanwhile.
                if (result is null) return Back(context, page, next, "failed");
                _ = services.Wallet?.Kick();

                var json = JsonSerializer.Serialize(result, WebJson.Options);
                var sealedResult = Seal(new FinishedSignIn(pending.SessionId, json, clock.GetUtcNow() + ResultLifetime));
                // A cookie holds about 4 KB. Past that, the page just says "Signed in".
                if (sealedResult.Length > 3800) sealedResult = Seal(new FinishedSignIn(pending.SessionId, JsonSerializer.Serialize(result with { Moved = [] }, WebJson.Options), clock.GetUtcNow() + ResultLifetime));
                SetCookie(context.Response, ResultCookie, sealedResult, ResultLifetime);
                return Back(context, page, next);
            }
            catch (Exception error) when (!context.RequestAborted.IsCancellationRequested)
            {
                log.LogError(error, "Website {Provider} sign-in failed.", chosen.Name);
                return Back(context, page, next, "failed");
            }
        });

        web.MapGet("/auth/result", async (HttpContext context) =>
        {
            var finished = Open<FinishedSignIn>(context.Request, ResultCookie);
            ClearCookie(context.Response, ResultCookie);
            var session = finished is null ? null : await sessions.Load(context.Request);
            if (finished is null || finished.Expires <= clock.GetUtcNow() || session?.Id != finished.SessionId) throw ApiError.NotFound("No sign-in to show.");
            return Results.Content(finished.Result, "application/json");
        });
    }
}
