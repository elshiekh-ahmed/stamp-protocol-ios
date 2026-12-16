using System.Net;
using System.Text.Json;
using Joeyy.Api.Auth;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Microsoft.Extensions.Logging;
using Npgsql;

namespace Joeyy.Api.Tests;

/// <summary>
/// /v1/auth answers that never touch the database: settings, validation, failed sign-ins, the per-IP limit and
/// TRUST_PROXY. The database cases are in SignInSessionTests. Mirrors the matching cases of services/api/test/signIn.test.ts.
/// </summary>
public sealed class SignInRoutesTests : IAsyncLifetime
{
    private readonly SignInKit kit = new();
    private readonly NpgsqlDataSource pool = SignInKit.NoDatabase();
    private readonly List<TestApp> apps = [];

    public Task InitializeAsync() => Task.CompletedTask;

    public async Task DisposeAsync()
    {
        foreach (var app in apps) await app.DisposeAsync();
        await pool.DisposeAsync();
        kit.Dispose();
    }

    private async Task<TestApp> Start(Dictionary<string, string?>? settings = null)
    {
        var app = await TestApp.Start(pool, null, settings: settings ?? SignInKit.Settings(), services: kit.UseFakeNetwork);
        apps.Add(app);
        return app;
    }

    private static void ApiError(Reply reply, int status, string code, string? message = null)
    {
        Assert.Equal(status, reply.Code);
        Assert.Equal(code, reply.Json.GetProperty("error").GetString());
        if (message is not null) Assert.Equal(message, reply.Json.GetProperty("message").GetString());
        Assert.Equal("no-store", reply.Header("Cache-Control"));
    }

    private static Task<Exception> StartupError(Func<Task> start) => Assert.ThrowsAnyAsync<Exception>(start);

    private static string Messages(Exception error) => error is AggregateException many
        ? string.Join("\n", many.Flatten().InnerExceptions.Select(inner => inner.Message))
        : error.Message;

    // Methods and SIGN_IN_METHODS ---------------------------------------------------------------

    [Fact]
    public async Task MethodsListsConfiguredProvidersAndIsNeverCached()
    {
        var app = await Start();
        var reply = await app.Get("/v1/auth/methods");
        Assert.Equal(200, reply.Code);
        // Dev mode turns email on when SIGN_IN_METHODS is unset, as in Node.
        JsonAssert.Equal(new { methods = new[] { "apple", "google", "email" } }, reply.Json);
        Assert.Equal("no-store", reply.Header("Cache-Control"));
        Assert.NotNull(reply.Header("x-request-id"));
    }

    [Theory]
    [InlineData(null, null, null, new[] { "email" })]
    [InlineData(null, SignInKit.AppleAudience, null, new[] { "apple", "email" })]
    [InlineData("google,apple,google", SignInKit.AppleAudience, SignInKit.GoogleAudience, new[] { "google", "apple" })]
    [InlineData("email,google", SignInKit.AppleAudience, SignInKit.GoogleAudience, new[] { "email", "google" })]
    [InlineData("", SignInKit.AppleAudience, SignInKit.GoogleAudience, new string[0])]
    [InlineData("apple", null, SignInKit.GoogleAudience, new string[0])]
    public async Task SignInMethodsPicksAndOrdersTheButtons(string? methods, string? apple, string? google, string[] expected)
    {
        var app = await Start(new()
        {
            [SignInMethods.Setting] = methods,
            ["APPLE_AUDIENCES"] = apple,
            ["GOOGLE_CLIENT_IDS"] = google,
        });
        JsonAssert.Equal(new { methods = expected }, (await app.Get("/v1/auth/methods")).Json);
    }

    [Fact]
    public async Task AMethodThatIsOffAnswers503WhateverWasSent()
    {
        var app = await Start(SignInKit.Settings((SignInMethods.Setting, "apple")));
        ApiError(await app.Post("/v1/auth/google", json: new { role = "nobody" }), 503, "signInUnavailable", "This sign-in option isn't available yet.");
        // Apple is on, so the same bad body is checked.
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "nobody" }), 400, "invalidRole");
    }

    [Fact]
    public async Task AMethodThatIsOnButHasNoClientIdAnswers503AfterTheBodyIsChecked()
    {
        // Allowed in dev mode only; live refuses to start (below).
        var app = await Start(new() { [SignInMethods.Setting] = "apple" });
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "nobody" }), 400, "invalidRole");
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody("a.b.c")), 503, "signInUnavailable");
    }

    [Fact]
    public async Task UnknownMethodStopsTheServerFromStarting()
    {
        var error = await StartupError(() => Start(SignInKit.Settings((SignInMethods.Setting, "facebook"))));
        Assert.Contains("unknown method \"facebook\"", Messages(error));
    }

    [Fact]
    public async Task EmailIsAdvertisedButPhoneIsNotBecauseItIsNotPorted()
    {
        var app = await Start(SignInKit.Settings((SignInMethods.Setting, "apple,email,phone")));
        JsonAssert.Equal(new { methods = new[] { "apple", "email" } }, (await app.Get("/v1/auth/methods")).Json);
        ApiError(await app.Post("/v1/auth/phone/start", json: new { phoneNumber = "+14155550100" }), 503, "signInUnavailable");
    }

    [Fact]
    public async Task WithEmailOffItsRoutesAnswer503WhateverWasSent()
    {
        var app = await Start(SignInKit.Settings((SignInMethods.Setting, "google")));
        JsonAssert.Equal(new { methods = new[] { "google" } }, (await app.Get("/v1/auth/methods")).Json);
        ApiError(await app.Post("/v1/auth/email/start", json: new { }), 503, "signInUnavailable");
        ApiError(await app.Post("/v1/auth/email/verify", json: new { role = "admin" }), 503, "signInUnavailable");
    }

    [Fact]
    public async Task EmailFieldsAreCheckedInNodesOrderBeforeTheDatabase()
    {
        // The pool here can't connect, so each of these must answer before reaching the database.
        var app = await Start();
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/email/start"), 400, "invalidBody");
        ApiError(await app.Post("/v1/auth/email/start", json: new { email = "not-an-address" }), 400, "invalidEmail", "Enter a valid email address.");
        ApiError(await app.Post("/v1/auth/email/start", json: new { email = 42 }), 400, "invalidEmail");

        const string address = "diner@example.com";
        ApiError(await app.Post("/v1/auth/email/verify", json: new { role = "admin", email = "nope", code = "x" }),
            400, "invalidRole", "role must be \"customer\" or \"partner\".");
        ApiError(await app.Post("/v1/auth/email/verify", json: new { role = "customer", email = "nope", code = "x" }), 400, "invalidEmail");
        foreach (var code in new object?[] { null, "12345", "1234567", "12 345", "12345a", "١٢٣٤٥٦", 123456, "123456\n" })
        {
            ApiError(await app.Post("/v1/auth/email/verify", json: new { role = "partner", email = address, code }),
                400, "invalidCode", "That code is wrong or has expired. Ask for a new one.");
        }
    }

    [Fact]
    public async Task ABadAddressDoesNotUseUpTheHoursCodeRequests()
    {
        var app = await Start();
        for (var i = 0; i < 20; i++)
        {
            Assert.Equal(400, (await app.From("203.0.113.9", "POST", "/v1/auth/email/start", """{"email":"typo"}""")).Status);
        }
        // The eleventh well-formed request would be refused if typos counted; this one reaches the (absent) database.
        var wellFormed = await app.From("203.0.113.9", "POST", "/v1/auth/email/start", """{"email":"diner@example.com"}""");
        Assert.Equal(500, wellFormed.Status);
        Assert.Equal("internal", JsonDocument.Parse(wellFormed.Body).RootElement.GetProperty("error").GetString());
    }

    [Fact]
    public async Task LiveModeRefusesAListedMethodWithoutItsClientIds()
    {
        var error = await StartupError(() => Start(new()
        {
            ["Auth:Mode"] = "live",
            ["Auth:Issuer"] = "https://auth.example.test",
            ["Auth:SigningKey"] = TokenSigner.GeneratePrivateRsaJwkJson(),
            [SignInMethods.Setting] = "google",
        }));
        Assert.Contains("SIGN_IN_METHODS includes google, but its settings are missing", Messages(error));
    }

    // Body and field checks -----------------------------------------------------------------------

    [Fact]
    public async Task BadBodiesAreInvalidBodyWithFastifysStatusCodes()
    {
        var app = await Start();
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple"), 400, "invalidBody", "The request body couldn't be read.");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: "[]"), 400, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: "{nope"), 400, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: "hello", contentType: "text/plain"), 400, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: "<a/>", contentType: "application/xml"), 415, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: $"{{\"pad\":\"{new string('x', 17_000)}\"}}"), 413, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/refresh"), 400, "invalidBody");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/sign-out"), 400, "invalidBody");
    }

    [Fact]
    public async Task HalfASurrogatePairIsABadValueNotACrash()
    {
        // Valid JSON, but not valid text: System.Text.Json throws on reading it as a string.
        var app = await Start();
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: """{"role":"\uD800"}"""), 400, "invalidRole");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/apple", rawBody: $$"""{"role":"customer","identityToken":"\uDC00","nonce":"{{SignInKit.Nonce}}"}"""),
            400, "invalidIdentityToken");
        ApiError(await app.Send(HttpMethod.Post, "/v1/auth/refresh", rawBody: """{"refreshToken":"\uD800"}"""), 401, "unauthorized");
        Assert.Equal(204, (await app.Send(HttpMethod.Post, "/v1/auth/sign-out", rawBody: """{"refreshToken":"\uD800"}""")).Code);
    }

    [Fact]
    public async Task FieldsAreCheckedInNodesOrderWithNodesCodes()
    {
        var app = await Start();
        var token = kit.AppleToken();
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "admin", identityToken = token, nonce = SignInKit.Nonce }),
            400, "invalidRole", "role must be \"customer\" or \"partner\".");
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "customer", nonce = SignInKit.Nonce }),
            400, "invalidIdentityToken", "identityToken is missing or invalid.");
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "customer", identityToken = new string('x', 8193), nonce = SignInKit.Nonce }),
            400, "invalidIdentityToken");
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "customer", identityToken = token, nonce = "too-short" }),
            400, "invalidNonce", "nonce is missing or invalid.");
        ApiError(await app.Post("/v1/auth/apple", json: new { role = "customer", identityToken = token, nonce = 12345678901234567 }),
            400, "invalidNonce");
        ApiError(await app.Post("/v1/auth/google", json: new { role = "partner", nonce = SignInKit.Nonce }),
            400, "invalidIdToken", "idToken is missing or invalid.");
    }

    [Fact]
    public async Task TokensThatDontCheckOutAreSignInFailed()
    {
        var app = await Start();
        const string failed = "Sign-in didn't work. Try again.";
        // Wrong nonce, the raw nonce where Apple hashes it, another app's token, an expired one, a forged one.
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken(), nonce: "another-nonce-for-another-try")), 401, "signInFailed", failed);
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken(change: c => c["nonce"] = SignInKit.Nonce))), 401, "signInFailed");
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken(change: c => c["aud"] = "com.someone.else"))), 401, "signInFailed");
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken(change: c => c["exp"] = DateTimeOffset.UtcNow.AddMinutes(-5).ToUnixTimeSeconds()))), 401, "signInFailed");
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.Apple.SignWithNothing(kit.Apple.Claims(SignInKit.HashedNonce)))), 401, "signInFailed");
        // A Google token sent to the Apple route.
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.GoogleToken())), 401, "signInFailed");
    }

    [Fact]
    public async Task KeysThatCantBeDownloadedAreAFailedSignInLikeNode()
    {
        var app = await Start();
        kit.Apple.Down = true;
        ApiError(await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken())), 401, "signInFailed");
    }

    [Fact]
    public async Task RefreshAndSignOutAnswerWithoutTheDatabaseWhenTheTokenIsMalformed()
    {
        var app = await Start();
        ApiError(await app.Post("/v1/auth/refresh", json: new { }), 401, "unauthorized", "Sign in again.");
        ApiError(await app.Post("/v1/auth/refresh", json: new { refreshToken = "nonsense" }), 401, "unauthorized");
        ApiError(await app.Post("/v1/auth/refresh", json: new { refreshToken = 42 }), 401, "unauthorized");

        var signOut = await app.Post("/v1/auth/sign-out", json: new { refreshToken = "nonsense" });
        Assert.Equal(204, signOut.Code);
        Assert.Equal("no-store", signOut.Header("Cache-Control"));
        Assert.Equal(204, (await app.Post("/v1/auth/sign-out", json: new { })).Code);
    }

    [Fact]
    public async Task UnportedCodeRoutesAnswer503SignInUnavailable()
    {
        var app = await Start();
        foreach (var path in new[] { "/v1/auth/phone/start", "/v1/auth/phone/verify" })
        {
            ApiError(await app.Post(path, json: new { }), 503, "signInUnavailable", "This sign-in option isn't available yet.");
        }
    }

    [Fact]
    public async Task UnknownAuthRoutesAreNotFound()
    {
        var app = await Start();
        var reply = await app.Post("/v1/auth/nope", json: new { });
        Assert.Equal(404, reply.Code);
        Assert.Equal("notFound", reply.Json.GetProperty("error").GetString());
    }

    [Fact]
    public async Task ACleanupThatCantReachTheDatabaseIsLoggedAndTheServiceCarriesOn()
    {
        var logs = new CapturingLogs();
        using var factory = LoggerFactory.Create(builder => builder.AddProvider(logs));
        var cleanup = new AuthCleanupService(pool, TimeProvider.System, factory.CreateLogger<AuthCleanupService>());
        await cleanup.RunOnce(CancellationToken.None);
        var line = Assert.Single(logs.Lines, line => line.Contains("Sign-in cleanup failed", StringComparison.Ordinal));
        Assert.Contains("Trying again in an hour", line);
    }

    // Per-IP limit ------------------------------------------------------------------------------

    private const string SignOut = "/v1/auth/sign-out";

    /// <summary>Uses up one client's hour: 60 POSTs that each answer 204.</summary>
    private static async Task UseUpTheHour(TestApp app, string peer, string? forwardedFor = null)
    {
        for (var i = 0; i < SignInEndpoints.PostsPerIpPerHour; i++)
        {
            Assert.Equal(204, (await app.From(peer, "POST", SignOut, "{}", forwardedFor)).Status);
        }
    }

    [Fact]
    public async Task SixtyPostsAnHourPerIpThenTooManyRequests()
    {
        var app = await Start();
        await UseUpTheHour(app, "203.0.113.7");

        var limited = await app.From("203.0.113.7", "POST", "/v1/auth/refresh", "{}");
        Assert.Equal(429, limited.Status);
        JsonAssert.Equal(new { error = "tooManyRequests", message = "Too many tries. Wait a bit and try again." }, JsonDocument.Parse(limited.Body).RootElement);
        Assert.Equal("no-store", limited.Headers.CacheControl.ToString());
        Assert.InRange(int.Parse(limited.Headers.RetryAfter.ToString(), System.Globalization.CultureInfo.InvariantCulture), 1, 3600);
        Assert.False(string.IsNullOrEmpty(limited.Headers["x-request-id"].ToString()));

        // GETs aren't limited, and other phones have their own hour.
        Assert.Equal(200, (await app.From("203.0.113.7", "GET", "/v1/auth/methods")).Status);
        Assert.Equal(200, (await app.From("203.0.113.7", "GET", "/.well-known/jwks.json")).Status);
        Assert.Equal(204, (await app.From("203.0.113.8", "POST", SignOut, "{}")).Status);
        // ::ffff:203.0.113.7 is the same phone.
        Assert.Equal(429, (await app.From("::ffff:203.0.113.7", "POST", SignOut, "{}")).Status);
    }

    [Fact]
    public async Task EmailCodesShareTheSixtyWithTheOtherSignInRoutes()
    {
        var app = await Start();
        string[] paths = ["/v1/auth/email/start", "/v1/auth/email/verify", "/v1/auth/google", "/v1/auth/refresh"];
        // Each is refused for its body, so none reaches the database, but each counts.
        for (var i = 0; i < SignInEndpoints.PostsPerIpPerHour; i++)
        {
            Assert.Equal(400, (await app.From("203.0.113.10", "POST", paths[i % paths.Length], "[]")).Status);
        }
        foreach (var path in paths) Assert.Equal(429, (await app.From("203.0.113.10", "POST", path, "[]")).Status);
    }

    // TRUST_PROXY -------------------------------------------------------------------------------

    [Fact]
    public async Task WithoutTrustProxyForwardedForIsIgnored()
    {
        var app = await Start();
        await UseUpTheHour(app, "10.0.0.5", forwardedFor: "198.51.100.1");
        // A different header from the same peer doesn't buy a new hour.
        Assert.Equal(429, (await app.From("10.0.0.5", "POST", SignOut, "{}", "198.51.100.2")).Status);
    }

    [Theory]
    [InlineData("true")]
    [InlineData("1")]
    public async Task TrustProxyUsesTheAddressTheProxyAdded(string trustProxy)
    {
        var app = await Start(SignInKit.Settings((ProxyForwarding.Setting, trustProxy)));
        await UseUpTheHour(app, "10.0.0.5", forwardedFor: "198.51.100.1");
        // Another phone behind the same proxy has its own hour.
        Assert.Equal(204, (await app.From("10.0.0.5", "POST", SignOut, "{}", "198.51.100.2")).Status);
        // A client can't escape by adding its own entry: the proxy's (rightmost) entry is the one used.
        Assert.Equal(429, (await app.From("10.0.0.5", "POST", SignOut, "{}", "1.1.1.1, 198.51.100.1")).Status);
    }

    [Fact]
    public async Task TrustProxyWithANetworkTrustsOnlyPeersInIt()
    {
        var app = await Start(SignInKit.Settings((ProxyForwarding.Setting, "10.0.0.0/8")));
        await UseUpTheHour(app, "10.0.0.5", forwardedFor: "198.51.100.1");
        Assert.Equal(204, (await app.From("10.0.0.5", "POST", SignOut, "{}", "198.51.100.2")).Status);

        // From outside the network, the header is ignored and the peer itself is the client.
        await UseUpTheHour(app, "198.51.100.9", forwardedFor: "192.0.2.1");
        Assert.Equal(429, (await app.From("198.51.100.9", "POST", SignOut, "{}", "192.0.2.2")).Status);
    }

    [Theory]
    [InlineData(null, false, null)]
    [InlineData("", false, null)]
    [InlineData("false", false, null)]
    [InlineData("0", false, null)]
    [InlineData("00", false, null)]
    [InlineData("true", true, 1)]
    [InlineData("3", true, 3)]
    [InlineData("10.0.0.1, 10.1.0.0/16", true, 10)]
    public void TrustProxyValues(string? value, bool enabled, int? forwardLimit)
    {
        var options = ProxyForwarding.Parse(value);
        Assert.Equal(enabled, options is not null);
        if (options is null) return;
        Assert.Equal(forwardLimit, options.ForwardLimit);
        if (value == "10.0.0.1, 10.1.0.0/16")
        {
            Assert.Equal([IPAddress.Parse("10.0.0.1")], options.KnownProxies);
            Assert.Equal([System.Net.IPNetwork.Parse("10.1.0.0/16")], options.KnownIPNetworks);
        }
        else
        {
            Assert.Empty(options.KnownProxies);
            Assert.Empty(options.KnownIPNetworks);
        }
    }

    [Theory]
    [InlineData("yes")]
    [InlineData("11")]
    [InlineData("10.0.0.300")]
    [InlineData("10.0.0.0/99")]
    [InlineData(",")]
    public async Task ATrustProxyTypoStopsTheServerFromStarting(string value)
    {
        var error = Assert.Throws<ConfigurationException>(() => ProxyForwarding.Parse(value));
        Assert.StartsWith("TRUST_PROXY must be", error.Message);
        Assert.IsType<ConfigurationException>(await StartupError(() => Start(SignInKit.Settings((ProxyForwarding.Setting, value)))));
    }
}
