using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.RateLimiting;
using Joeyy.Api.Identity;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.SignIn;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;
using Npgsql;

namespace Joeyy.Api.Auth;

/// <summary>
/// /v1/auth: Apple and Google sign-in, email codes, refresh, sign-out, and the list of methods. Same paths, bodies,
/// status codes and error codes as services/api/src/signIn.ts. Text codes (/phone/*) answer 503 signInUnavailable
/// here until ported from Node.
/// </summary>
public static partial class SignInEndpoints
{
    /// <summary>Per client IP, per hour, across every POST here. SIGN_INS_PER_IP_PER_HOUR in signIn.ts.</summary>
    public const int PostsPerIpPerHour = 60;
    public const string RateLimitPolicy = "sign-in";

    private static ApiError InvalidBody() => new(400, "invalidBody", "The request body couldn't be read.");
    private static ApiError Unauthorized() => new(401, "unauthorized", "Sign in again.");
    private static ApiError SignInFailed() => new(401, "signInFailed", "Sign-in didn't work. Try again.");
    private static ApiError SignInUnavailable() => new(503, "signInUnavailable", "This sign-in option isn't available yet.");
    private static ApiError InvalidEmail() => new(400, "invalidEmail", "Enter a valid email address.");
    private static ApiError InvalidCode() => new(400, "invalidCode", "That code is wrong or has expired. Ask for a new one.");

    /// <summary>Node's /^\d{6}$/: six ASCII digits, nothing after them.</summary>
    [GeneratedRegex(@"^[0-9]{6}\z", RegexOptions.CultureInvariant)]
    private static partial Regex SixDigits();

    /// <summary>
    /// Adds sign-in: the SIGN_IN_METHODS check, the account and session store, the per-IP limit, and (when
    /// <paramref name="runCleanupWorker"/>) the hourly cleanup. Needs <see cref="Npgsql.NpgsqlDataSource"/>,
    /// <see cref="BearerAuth.AddJoeyyAuth"/> and <see cref="IdentityServiceCollectionExtensions.AddIdTokenVerification"/>.
    /// </summary>
    public static IServiceCollection AddJoeyySignIn(this IServiceCollection services, bool runCleanupWorker)
    {
        services.TryAddSingleton(TimeProvider.System);
        services.AddSingleton<IConfigureOptions<SignInMethods>, ConfigureSignInMethods>();
        services.TryAddEnumerable(ServiceDescriptor.Singleton<IValidateOptions<SignInMethods>, ValidateSignInMethods>());
        services.AddOptions<SignInMethods>().ValidateOnStart();
        services.AddSingleton<LinkedAccounts>();
        services.AddSingleton<SignInStore>();
        if (runCleanupWorker) services.AddHostedService<AuthCleanupService>();

        services.AddRateLimiter(options =>
        {
            options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
            options.AddPolicy(RateLimitPolicy, context => RateLimitPartition.GetFixedWindowLimiter(ClientKey(context), _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = PostsPerIpPerHour,
                Window = TimeSpan.FromHours(1),
                QueueLimit = 0,
                AutoReplenishment = true,
            }));
            options.OnRejected = async (rejected, cancellationToken) =>
            {
                var response = rejected.HttpContext.Response;
                if (response.HasStarted) return;
                response.StatusCode = StatusCodes.Status429TooManyRequests;
                response.Headers.CacheControl = "no-store";
                if (rejected.Lease.TryGetMetadata(MetadataName.RetryAfter, out var retryAfter))
                {
                    var seconds = Math.Max(1, (long)Math.Ceiling(retryAfter.TotalSeconds));
                    response.Headers.RetryAfter = seconds.ToString(CultureInfo.InvariantCulture);
                }
                await response.WriteAsJsonAsync(
                    new { error = "tooManyRequests", message = "Too many tries. Wait a bit and try again." }, Json.Options, cancellationToken);
            };
        });
        return services;
    }

    /// <summary>
    /// The client's address, already rewritten by the forwarded-headers middleware when TRUST_PROXY is on.
    /// An IPv4 address seen as IPv6 (::ffff:1.2.3.4) counts as the same client.
    /// </summary>
    internal static string ClientKey(HttpContext context) =>
        context.Connection.RemoteIpAddress is { } address
            ? (address.IsIPv4MappedToIPv6 ? address.MapToIPv4() : address).ToString()
            : "unknown";

    public static IEndpointRouteBuilder MapJoeyySignIn(this IEndpointRouteBuilder endpoints)
    {
        var auth = endpoints.MapGroup("/v1/auth").AllowAnonymous().AddEndpointFilter(Guard);
        // CODE_STARTS_PER_IP_PER_HOUR in signIn.ts, on top of the 60 above. Checked inside the handler, after the
        // address, as Node does, so a typo doesn't use up one of the hour's code requests. Per replica, in memory.
        var codeStartsPerIp = new Infrastructure.RateLimiter(
            SignInCodes.CodeStartsPerIpPerHour, TimeSpan.FromHours(1), endpoints.ServiceProvider.GetRequiredService<TimeProvider>());

        // Which sign-in buttons the apps and website should show.
        auth.MapGet("/methods", ([FromServices] IOptions<SignInMethods> methods, [FromServices] IOptions<SignInOptions> codes, [FromServices] IIdTokenVerifier idTokens) =>
            Json.Send(new { methods = Advertised(methods.Value, codes.Value, idTokens).ToArray() }));

        auth.MapPost("/apple", (HttpContext context, [FromServices] IOptions<SignInMethods> methods, [FromServices] IIdTokenVerifier idTokens, [FromServices] SignInStore store) =>
            ProviderSignIn(context, IdentityProvider.Apple, "identityToken", methods.Value, idTokens, store))
            .RequireRateLimiting(RateLimitPolicy);

        auth.MapPost("/google", (HttpContext context, [FromServices] IOptions<SignInMethods> methods, [FromServices] IIdTokenVerifier idTokens, [FromServices] SignInStore store) =>
            ProviderSignIn(context, IdentityProvider.Google, "idToken", methods.Value, idTokens, store))
            .RequireRateLimiting(RateLimitPolicy);

        auth.MapPost("/refresh", async (HttpContext context, [FromServices] SignInStore store) =>
        {
            var body = ObjectBody(await ReadBody(context));
            var session = await store.RefreshAsync(body.StringProperty("refreshToken"), context.RequestAborted);
            return session is null ? throw Unauthorized() : Json.Send(session);
        }).RequireRateLimiting(RateLimitPolicy);

        auth.MapPost("/sign-out", async (HttpContext context, [FromServices] SignInStore store) =>
        {
            var body = ObjectBody(await ReadBody(context));
            await store.SignOutAsync(body.StringProperty("refreshToken"), context.RequestAborted);
            return Results.StatusCode(StatusCodes.Status204NoContent);
        }).RequireRateLimiting(RateLimitPolicy);

        // One-time codes by email. The same code table, hashes and account IDs as Node, so a code sent by one backend
        // can be checked by the other, and an address reaches the same account on both.
        auth.MapPost("/email/start", async (HttpContext context, [FromServices] SignInCodes codes) =>
        {
            if (!codes.EmailEnabled) throw SignInUnavailable();
            var address = ParseEmail(ObjectBody(await ReadBody(context)));
            if (codeStartsPerIp.TryHit(ClientKey(context)) is { } limited)
            {
                context.Response.Headers.RetryAfter = limited.ToString(CultureInfo.InvariantCulture);
                throw new ApiError(429, "tooManyRequests", "Too many tries. Wait a bit and try again.");
            }
            // Not cancelled if the app hangs up: once the email is on its way, its code must be saved.
            var sent = await codes.SendEmail(address);
            if (sent.WaitSeconds is { } wait)
            {
                context.Response.Headers.RetryAfter = wait.ToString(CultureInfo.InvariantCulture);
                throw new ApiError(429, "tooManyRequests", "A code was sent recently. Wait a bit before asking for another.");
            }
            return Json.Send(
                new { expiresIn = (int)SignInCodes.CodeLifetime.TotalSeconds, resendAfter = (int)SignInCodes.ResendAfter.TotalSeconds },
                StatusCodes.Status202Accepted);
        }).RequireRateLimiting(RateLimitPolicy);

        auth.MapPost("/email/verify", async (HttpContext context, [FromServices] SignInCodes codes, [FromServices] SignInStore store, [FromServices] LinkedAccounts accounts, [FromServices] NpgsqlDataSource pool) =>
        {
            if (!codes.EmailEnabled) throw SignInUnavailable();
            var body = ObjectBody(await ReadBody(context));
            var audience = ParseRole(body);
            var address = ParseEmail(body);
            var code = body.StringProperty("code");
            if (code is null || !SixDigits().IsMatch(code)) throw InvalidCode();
            var key = codes.TargetHash("email", address);

            // One transaction that commits even when the code is wrong, so every guess is counted. The address is
            // proven by the code, so it is saved on the account. codes.Use takes no cancellation token on purpose: hanging
            // up must not stop a wrong guess from being counted.
            var session = await pool.Transaction<AuthSession?>(async (db, ct) =>
            {
                if (!await codes.Use(db, key, code)) return null;
                await accounts.JoinOlder(db, audience, $"email:{key}", address);
                return await store.SignInAsync(db, audience, $"email:{key}", address, ct);
            }, context.RequestAborted);
            return session is null ? throw InvalidCode() : Json.Send(session);
        }).RequireRateLimiting(RateLimitPolicy);

        Func<IResult> unavailable = () => throw SignInUnavailable();
        foreach (var path in new[] { "/phone/start", "/phone/verify" })
        {
            auth.MapPost(path, unavailable).RequireRateLimiting(RateLimitPolicy);
        }

        return endpoints;
    }

    /// <summary>
    /// GET /methods, in Node's order: SIGN_IN_METHODS as written, or apple, google, email when it is unset. Apple and
    /// Google need their client IDs. Phone is never listed, because its routes aren't ported.
    /// </summary>
    private static IEnumerable<string> Advertised(SignInMethods methods, SignInOptions codes, IIdTokenVerifier idTokens)
    {
        var providers = methods.Advertised(idTokens).ToHashSet();
        foreach (var name in (codes.Methods ?? SignInOptions.KnownMethods).Distinct())
        {
            if (providers.Contains(name) || (name == "email" && codes.EmailEnabled)) yield return name;
        }
    }

    /// <summary>parseEmail() in signIn.ts: trimmed and lowercased, else invalidEmail.</summary>
    private static string ParseEmail(JsonElement body) => EmailAddress.Parse(body.StringProperty("email")) ?? throw InvalidEmail();

    /// <summary>
    /// The checks run in Node's order: method on, then the body, then client IDs set, then the token. A method that
    /// is off always answers 503, whatever was sent.
    /// </summary>
    private static async Task<IResult> ProviderSignIn(
        HttpContext context, IdentityProvider provider, string tokenField, SignInMethods methods, IIdTokenVerifier idTokens, SignInStore store)
    {
        if (!methods.IsEnabled(provider)) throw SignInUnavailable();
        var body = ObjectBody(await ReadBody(context));
        var audience = ParseRole(body);
        var token = ParseString(body, tokenField, 1, 8192);
        var nonce = ParseString(body, "nonce", 16, 128);
        if (!idTokens.IsConfigured(provider)) throw SignInUnavailable();

        // Outside any database transaction: this may wait on Apple's or Google's key download.
        var result = await idTokens.VerifyAsync(provider, token, nonce, context.RequestAborted);
        if (!result.Succeeded)
        {
            // Like Node, a key download failure is a failed sign-in too; the reason stays in our logs.
            throw result.Failure == IdTokenFailure.NotConfigured ? SignInUnavailable() : SignInFailed();
        }
        return Json.Send(await store.SignInAsync(audience, result.Identity, context.RequestAborted));
    }

    private static Task<JsonElement?> ReadBody(HttpContext context) =>
        Json.ReadBody(context.Request, cancellationToken: context.RequestAborted);

    /// <summary>objectBody() in signIn.ts: no body, or anything but a JSON object, is invalidBody.</summary>
    private static JsonElement ObjectBody(JsonElement? body) =>
        body is { ValueKind: JsonValueKind.Object } value ? value : throw InvalidBody();

    private static AuthAudience ParseRole(JsonElement body) => body.StringProperty("role") switch
    {
        "customer" => AuthAudience.Customer,
        "partner" => AuthAudience.Partner,
        _ => throw new ApiError(400, "invalidRole", "role must be \"customer\" or \"partner\"."),
    };

    /// <summary>parseString() in signIn.ts: a JSON string of min..max UTF-16 units, else invalid&lt;Field&gt;.</summary>
    private static string ParseString(JsonElement body, string field, int min, int max)
    {
        var value = body.StringProperty(field);
        if (value is null || value.Length < min || value.Length > max)
        {
            throw new ApiError(400, $"invalid{char.ToUpperInvariant(field[0])}{field[1..]}", $"{field} is missing or invalid.");
        }
        return value;
    }

    /// <summary>
    /// Every /v1/auth answer is no-store (tokens must never be cached), and errors use the { error, message } shape.
    /// Rate-limit rejections never reach here; OnRejected writes those.
    /// Endpoint filters run after parameter binding, so handlers read the body with ReadBody inside the filter. A
    /// [FromBody] parameter would fail binding first and answer with ASP.NET's own 400, not ours.
    /// </summary>
    private static async ValueTask<object?> Guard(EndpointFilterInvocationContext invocation, EndpointFilterDelegate next)
    {
        var context = invocation.HttpContext;
        context.Response.Headers.CacheControl = "no-store";
        try
        {
            return await next(invocation);
        }
        catch (ApiError error) { return Json.ApiError(error.Status, error.Code, error.Message); }
        catch (BodyError error) { return Json.ApiError(error.Status, "invalidBody", "The request body couldn't be read."); }
        catch (OperationCanceledException) when (context.RequestAborted.IsCancellationRequested)
        {
            // The app hung up; there is no one to answer.
            throw;
        }
        catch (Exception error)
        {
            // The type only: never the body, headers, tokens or database messages.
            LogFailed(context.RequestServices.GetRequiredService<ILoggerFactory>().CreateLogger(typeof(SignInEndpoints)), error.GetType().Name);
            return Json.ApiError(500, "internal", "Something went wrong. Try again.");
        }
    }

    [LoggerMessage(Level = LogLevel.Error, Message = "Sign-in request failed: {Reason}.")]
    private static partial void LogFailed(ILogger logger, string reason);
}
