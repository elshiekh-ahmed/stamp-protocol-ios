using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Http;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Tests;

/// <summary>
/// Stands in for Apple's token endpoint. It checks the client secret the way Apple does (signed with our key, for our
/// team and Services ID) and swaps a known code for the token the test chose.
/// </summary>
public sealed class FakeAppleTokenEndpoint(ECDsa publicKey) : HttpMessageHandler
{
    public Dictionary<string, string> Tokens { get; } = [];
    public List<Dictionary<string, string>> Requests { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        if (request.RequestUri!.ToString() != AppleTokenClient.TokenEndpoint) throw new HttpRequestException($"Unexpected address: {request.RequestUri}");
        var form = HttpUtility.ParseQueryString(await request.Content!.ReadAsStringAsync(cancellationToken));
        var fields = form.AllKeys.ToDictionary(key => key!, key => form[key]!);
        Requests.Add(fields);
        var secret = await new JsonWebTokenHandler().ValidateTokenAsync(fields.GetValueOrDefault("client_secret"), new TokenValidationParameters
        {
            ValidIssuer = WebAppleSignInTests.TeamId,
            ValidAudience = "https://appleid.apple.com",
            IssuerSigningKey = new ECDsaSecurityKey(publicKey),
            ValidAlgorithms = [SecurityAlgorithms.EcdsaSha256],
        });
        var clientOk = secret.IsValid
            && ((JsonWebToken)secret.SecurityToken).Kid == WebAppleSignInTests.KeyId
            && ((JsonWebToken)secret.SecurityToken).Subject == WebAppleSignInTests.ServicesId
            && fields.GetValueOrDefault("client_id") == WebAppleSignInTests.ServicesId
            && fields.GetValueOrDefault("redirect_uri") == $"{WebAppleSignInTests.BaseUrl}/v1/web/auth/apple/callback"
            && fields.GetValueOrDefault("grant_type") == "authorization_code";
        if (!clientOk) return Answer(HttpStatusCode.BadRequest, new { error = "invalid_client" });
        return Tokens.Remove(fields.GetValueOrDefault("code") ?? "", out var token)
            ? Answer(HttpStatusCode.OK, new { access_token = "unused", token_type = "Bearer", id_token = token })
            : Answer(HttpStatusCode.BadRequest, new { error = "invalid_grant" });
    }

    private static HttpResponseMessage Answer(HttpStatusCode status, object body) =>
        new(status) { Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json") };
}

/// <summary>A browser with a cookie jar, for flows that leave the site and come back.</summary>
public sealed class CookieBrowser(TestApp app)
{
    public Dictionary<string, string> Cookies { get; } = [];
    public List<string> LastSetCookies { get; private set; } = [];

    public async Task<Reply> Send(HttpMethod method, string path, object? json = null, string? form = null, Dictionary<string, string>? headers = null)
    {
        headers = new(headers ?? []);
        if (Cookies.Count > 0) headers["Cookie"] = string.Join("; ", Cookies.Select(cookie => $"{cookie.Key}={cookie.Value}"));
        var reply = await app.Send(method, path, json: json, headers: headers, rawBody: form,
            contentType: form is null ? "application/json" : "application/x-www-form-urlencoded");
        LastSetCookies = reply.Response.Headers.TryGetValues("Set-Cookie", out var values) ? values.ToList() : [];
        foreach (var line in LastSetCookies)
        {
            var (name, value) = (line.Split('=', 2)[0], line.Split('=', 2)[1].Split(';')[0]);
            if (value.Length == 0 || line.Contains("Max-Age=0", StringComparison.Ordinal)) Cookies.Remove(name);
            else Cookies[name] = value;
        }
        return reply;
    }

    public string? SetCookie(string name) => LastSetCookies.FirstOrDefault(line => line.StartsWith($"{name}=", StringComparison.Ordinal));
}

/// <summary>Website Sign in with Apple: /v1/web/auth/apple/start, /callback and /v1/web/auth/result.</summary>
public sealed class WebAppleSignInTests(WebFixture web) : IClassFixture<WebFixture>, IDisposable
{
    public const string ServicesId = "com.joeyy.web";
    public const string TeamId = "TEAM123456";
    public const string KeyId = "KEY1234567";
    public const string BaseUrl = "https://api.joeyy.test";
    private const string AppleSite = "https://appleid.apple.com";

    private readonly SignInKit kit = new();
    private readonly ECDsa key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    private FakeAppleTokenEndpoint apple = null!;
    private int codes;

    public void Dispose()
    {
        kit.Dispose();
        key.Dispose();
    }

    private Dictionary<string, string?> Settings() => SignInKit.Settings(
        (AppleWebOptions.ServicesIdSetting, ServicesId), (AppleWebOptions.TeamIdSetting, TeamId), (AppleWebOptions.KeyIdSetting, KeyId),
        (AppleWebOptions.KeySetting, key.ExportPkcs8PrivateKeyPem()), (AppleWebOptions.BaseUrlSetting, BaseUrl));

    private Task<TestApp> Start(Dictionary<string, string?>? settings = null, TimeProvider? time = null, CapturingLogs? logs = null)
    {
        var publicKey = ECDsa.Create(key.ExportParameters(false));
        apple = new FakeAppleTokenEndpoint(publicKey);
        return TestApp.Start(web.Db.Pool, null, logs: logs, time: time, images: web.Images, settings: settings ?? Settings(),
            web: new WebServices { Tags = new StandTags(true), Origins = [WebFixture.Origin], ClaimUnknownStands = true, TapLimits = WebFixture.Unlimited },
            services: services =>
            {
                kit.UseFakeNetwork(services);
                services.PostConfigure<HttpClientFactoryOptions>(AppleTokenClient.HttpClientName, options =>
                    options.HttpMessageHandlerBuilderActions.Add(handler => handler.PrimaryHandler = apple));
            });
    }

    private sealed record Started(Reply Reply, string State, string HashedNonce, Dictionary<string, string> Query);

    private static async Task<Started> StartSignIn(CookieBrowser browser, string returnTo = "/c")
    {
        var reply = await browser.Send(HttpMethod.Get, $"/v1/web/auth/apple/start?return_to={Uri.EscapeDataString(returnTo)}",
            headers: new() { ["Referer"] = $"{WebFixture.Origin}/c" });
        Assert.True(reply.Code == 302, reply.Body);
        var location = reply.Response.Headers.Location!;
        Assert.Equal("https://appleid.apple.com/auth/authorize", location.GetLeftPart(UriPartial.Path));
        var query = HttpUtility.ParseQueryString(location.Query);
        var fields = query.AllKeys.ToDictionary(field => field!, field => query[field]!);
        return new Started(reply, fields["state"], fields["nonce"], fields);
    }

    /// <summary>Apple, after the diner agrees: a code the fake will swap for a token with these claims.</summary>
    private string AppleSaysYes(string hashedNonce, string sub, string? email = "diner@privaterelay.appleid.com", Action<Dictionary<string, object?>>? change = null)
    {
        var claims = kit.Apple.Claims(hashedNonce, sub);
        claims["aud"] = ServicesId;
        if (email is not null) (claims["email"], claims["email_verified"]) = (email, "true");
        change?.Invoke(claims);
        var code = $"code-{++codes}";
        apple.Tokens[code] = kit.Apple.Sign(claims);
        return code;
    }

    private static Task<Reply> Callback(CookieBrowser browser, params (string Key, string Value)[] form) =>
        browser.Send(HttpMethod.Post, "/v1/web/auth/apple/callback",
            form: string.Join('&', form.Select(field => $"{field.Key}={Uri.EscapeDataString(field.Value)}")),
            headers: new() { ["Origin"] = AppleSite });

    private static string Location(Reply reply)
    {
        Assert.True(reply.Code == 303, reply.Body);
        return reply.Response.Headers.Location!.ToString();
    }

    private static string NewSub() => $"001234.{Guid.NewGuid():N}.0001";

    [Fact]
    public async Task AGuestSignsInWithAppleAndKeepsTheirStamps()
    {
        await using var app = await Start();
        var cafe = await web.Cafe(5);
        var browser = new CookieBrowser(app);
        var tapped = await browser.Send(HttpMethod.Post, "/v1/web/taps", json: new { picc = $"{cafe.Tag}.1", cmac = "dev" });
        Assert.Equal(200, tapped.Code);

        var started = await StartSignIn(browser, $"/c/{cafe.Id}");
        Assert.Equal(ServicesId, started.Query["client_id"]);
        Assert.Equal($"{BaseUrl}/v1/web/auth/apple/callback", started.Query["redirect_uri"]);
        Assert.Equal("form_post", started.Query["response_mode"]);
        Assert.Equal("code", started.Query["response_type"]);
        Assert.Equal("name email", started.Query["scope"]);
        Assert.Matches("^[0-9a-f]{64}$", started.HashedNonce);
        Assert.Equal("no-store", started.Reply.Header("Cache-Control"));
        // Comes back on Apple's cross-site POST, and only to the sign-in routes.
        Assert.Matches(@"^joeyy_web_signin=[A-Za-z0-9_-]+; Path=/v1/web/auth; HttpOnly; Max-Age=600; SameSite=None; Secure$", browser.SetCookie("joeyy_web_signin"));

        var sub = NewSub();
        var back = await Callback(browser, ("code", AppleSaysYes(started.HashedNonce, sub)), ("state", started.State));
        Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc%2F{cafe.Id}", Location(back));
        Assert.False(browser.Cookies.ContainsKey("joeyy_web_signin"));
        Assert.Single(apple.Requests);

        var result = await browser.Send(HttpMethod.Get, "/v1/web/auth/result");
        Assert.True(result.Code == 200, result.Body);
        JsonAssert.Equal(new { kind = "account", method = "apple", maskedEmail = "d•••@privaterelay.appleid.com" }, result.Json.GetProperty("identity"));
        Assert.Equal(0, result.Json.GetProperty("moved").GetArrayLength());
        // Readable once.
        Assert.Equal(404, (await browser.Send(HttpMethod.Get, "/v1/web/auth/result")).Code);

        // The guest became the account, keeping its card.
        Assert.Equal(1, await web.Db.Scalar<long>("SELECT COUNT(*) FROM cards c JOIN customers u ON u.id = c.customer_id WHERE u.subject = $1", $"apple:{sub}"));
        Assert.Equal("diner@privaterelay.appleid.com", await web.Db.Scalar<string>("SELECT email FROM customers WHERE subject = $1", $"apple:{sub}"));
        var cards = await browser.Send(HttpMethod.Get, "/v1/web/me/cards");
        Assert.Equal("apple", cards.Json.GetProperty("identity").GetProperty("method").GetString());
    }

    [Fact]
    public async Task TheAppsAppleAccountIsTheSameAccount()
    {
        await using var app = await Start();
        var sub = NewSub();
        // Made in the iOS app: /v1/auth/apple stores the same subject.
        var account = await web.Db.Scalar<Guid>("INSERT INTO customers (subject) VALUES ($1) RETURNING id", $"apple:{sub}");
        var cafe = await web.Cafe(5);
        await web.Db.Execute("INSERT INTO cards (customer_id, business_id, program_version_id) SELECT $1, id, current_version_id FROM businesses WHERE id = $2", account, cafe.Id);

        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser);
        Location(await Callback(browser, ("code", AppleSaysYes(started.HashedNonce, sub, email: null)), ("state", started.State)));
        var result = await browser.Send(HttpMethod.Get, "/v1/web/auth/result");
        Assert.Equal(1, result.Json.GetProperty("restoredCards").GetInt32());
        Assert.Equal(account, await web.Db.Scalar<Guid>(
            "SELECT customer_id FROM web_sessions WHERE token_hash = sha256(convert_to($1, 'UTF8'))", browser.Cookies["joeyy_web"]));
    }

    [Fact]
    public async Task ACallbackFromAnotherBrowserSignsNobodyIn()
    {
        await using var app = await Start();
        var started = await StartSignIn(new CookieBrowser(app));
        var sub = NewSub();
        // Someone else's browser gets the code and state, but not the sealed cookie.
        var other = new CookieBrowser(app);
        Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc&error=failed", Location(await Callback(other, ("code", AppleSaysYes(started.HashedNonce, sub)), ("state", started.State))));
        Assert.Empty(apple.Requests);
        Assert.Equal(0, await web.Db.Scalar<long>("SELECT COUNT(*) FROM customers WHERE subject = $1", $"apple:{sub}"));
    }

    [Fact]
    public async Task AWrongStateOrABadTokenIsRefused()
    {
        await using var app = await Start();
        var sub = NewSub();

        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser);
        Assert.EndsWith("error=failed", Location(await Callback(browser, ("code", AppleSaysYes(started.HashedNonce, sub)), ("state", "not-the-state"))));
        // The cookie is used up by the failed try.
        Assert.False(browser.Cookies.ContainsKey("joeyy_web_signin"));

        // A token made for another sign-in attempt.
        started = await StartSignIn(browser);
        Assert.EndsWith("error=failed", Location(await Callback(browser, ("code", AppleSaysYes(new string('0', 64), sub)), ("state", started.State))));
        // A token for another app.
        started = await StartSignIn(browser);
        Assert.EndsWith("error=failed", Location(await Callback(browser,
            ("code", AppleSaysYes(started.HashedNonce, sub, change: claims => claims["aud"] = "com.someone.else")), ("state", started.State))));
        // A code Apple doesn't know.
        started = await StartSignIn(browser);
        Assert.EndsWith("error=failed", Location(await Callback(browser, ("code", "made-up"), ("state", started.State))));

        Assert.Equal(0, await web.Db.Scalar<long>("SELECT COUNT(*) FROM customers WHERE subject = $1", $"apple:{sub}"));
        Assert.Equal(404, (await browser.Send(HttpMethod.Get, "/v1/web/auth/result")).Code);
    }

    [Fact]
    public async Task CancellingAtAppleIsNotAnError()
    {
        await using var app = await Start();
        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser, "/c/abc-123");
        Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc%2Fabc-123&error=cancelled",
            Location(await Callback(browser, ("error", "user_cancelled_authorize"), ("state", started.State))));
        Assert.Empty(apple.Requests);
    }

    [Fact]
    public async Task ASignInLeftOpenTooLongExpires()
    {
        var time = new MovableTime();
        await using var app = await Start(time: time);
        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser);
        var code = AppleSaysYes(started.HashedNonce, NewSub());
        time.Advance(TimeSpan.FromMinutes(11));
        Assert.EndsWith("error=failed", Location(await Callback(browser, ("code", code), ("state", started.State))));
        Assert.Empty(apple.Requests);
    }

    [Fact]
    public async Task OnlyCardPagesAreReturnedTo()
    {
        await using var app = await Start();
        foreach (var asked in new[] { "https://evil.test/c", "//evil.test", "/c/../admin", "/business", "" })
        {
            var browser = new CookieBrowser(app);
            var started = await StartSignIn(browser, asked);
            Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc&error=cancelled",
                Location(await Callback(browser, ("error", "user_cancelled_authorize"), ("state", started.State))));
        }
    }

    [Fact]
    public async Task TheResultIsOnlyForTheBrowserThatSignedIn()
    {
        await using var app = await Start();
        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser);
        Location(await Callback(browser, ("code", AppleSaysYes(started.HashedNonce, NewSub())), ("state", started.State)));

        var other = new CookieBrowser(app);
        await other.Send(HttpMethod.Post, "/v1/web/email/start", json: new { email = "nobody@example.com" });
        other.Cookies["joeyy_web_signed_in"] = browser.Cookies["joeyy_web_signed_in"];
        Assert.Equal(404, (await other.Send(HttpMethod.Get, "/v1/web/auth/result")).Code);
        // Tampered with.
        browser.Cookies["joeyy_web_signed_in"] = browser.Cookies["joeyy_web_signed_in"][..^2] + "AA";
        Assert.Equal(404, (await browser.Send(HttpMethod.Get, "/v1/web/auth/result")).Code);
    }

    [Fact]
    public async Task OffWithoutItsSettings()
    {
        await using var app = await Start(SignInKit.Settings());
        var reply = await new CookieBrowser(app).Send(HttpMethod.Get, "/v1/web/auth/apple/start?return_to=%2Fc", headers: new() { ["Referer"] = $"{WebFixture.Origin}/c" });
        Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc&error=failed", Location(reply));
        // Google's web client isn't set up yet.
        await using var on = await Start();
        Assert.EndsWith("error=failed", Location(await new CookieBrowser(on).Send(HttpMethod.Get, "/v1/web/auth/google/start")));
    }

    [Fact]
    public async Task NothingSecretIsLogged()
    {
        var logs = new CapturingLogs();
        await using var app = await Start(logs: logs);
        var browser = new CookieBrowser(app);
        var started = await StartSignIn(browser);
        Location(await Callback(browser, ("code", "made-up-secret-code"), ("state", started.State)));
        var all = string.Join('\n', logs.Lines);
        Assert.Contains("Apple refused the sign-in code: HTTP 400, invalid_grant.", all);
        Assert.DoesNotContain("made-up-secret-code", all);
        Assert.DoesNotContain(started.State, all);
        Assert.DoesNotContain("BEGIN PRIVATE KEY", all);
    }

    [Theory]
    [InlineData(null, null, null, true)]
    [InlineData("com.joeyy.web", "S23DT2V34P", "WGJYWX629S", true)]
    [InlineData("com.joeyy.web", null, "WGJYWX629S", false)]
    [InlineData("com.joeyy.web", "S23DT2V34P", "short", false)]
    [InlineData("not a services id", "S23DT2V34P", "WGJYWX629S", false)]
    [InlineData(null, null, "WGJYWX629S", false)]
    public void SettingsAreCheckedAtStartup(string? servicesId, string? teamId, string? keyId, bool ok)
    {
        var options = new AppleWebOptions
        {
            ServicesId = servicesId, TeamId = teamId, KeyId = keyId,
            Key = servicesId is null ? null : key.ExportPkcs8PrivateKeyPem(), PublicBaseUrl = BaseUrl,
        };
        Assert.Equal(ok, new ValidateAppleWebOptions().Validate(null, options).Succeeded);
    }

    [Theory]
    [InlineData("-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----", BaseUrl)]
    [InlineData(null, "http://api.joeyy.test")]
    [InlineData(null, "https://api.joeyy.test/path")]
    [InlineData(null, null)]
    public void TheKeyAndAddressAreCheckedAtStartup(string? pem, string? baseUrl)
    {
        var options = new AppleWebOptions { ServicesId = ServicesId, TeamId = TeamId, KeyId = KeyId, Key = pem ?? key.ExportPkcs8PrivateKeyPem(), PublicBaseUrl = baseUrl };
        Assert.False(new ValidateAppleWebOptions().Validate(null, options).Succeeded);
        // An RSA key isn't a Sign in with Apple key.
        using var rsa = RSA.Create(2048);
        Assert.False(new ValidateAppleWebOptions().Validate(null, new AppleWebOptions
        {
            ServicesId = ServicesId, TeamId = TeamId, KeyId = KeyId, Key = rsa.ExportPkcs8PrivateKeyPem(), PublicBaseUrl = BaseUrl,
        }).Succeeded);
    }

    [Fact]
    public async Task TheVerifierAcceptsTheWebsitesServicesId()
    {
        await using var app = await Start();
        var options = app.Services.GetRequiredService<IOptions<Joeyy.Api.Identity.IdTokenOptions>>().Value;
        Assert.Equal([SignInKit.AppleAudience, ServicesId], options.AppleAudiences);
    }
}
