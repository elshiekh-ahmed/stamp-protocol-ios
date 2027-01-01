using System.Web;
using Joeyy.Api.Auth;
using Joeyy.Api.Identity;
using Joeyy.Api.SignIn;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Http;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;

namespace Joeyy.Api.Tests;

/// <summary>Swaps a known code for the token the test chose, if the request carries our client ID and secret.</summary>
public sealed class FakeGoogleTokenEndpoint : HttpMessageHandler
{
    public Dictionary<string, string> Tokens { get; } = [];
    public int Requests { get; private set; }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Requests++;
        Assert.Equal(GoogleTokenClient.TokenEndpoint, request.RequestUri!.ToString());
        var form = HttpUtility.ParseQueryString(await request.Content!.ReadAsStringAsync(cancellationToken));
        var ok = form["client_id"] == GoogleSignInTests.WebClientId && form["client_secret"] == GoogleSignInTests.Secret
            && form["redirect_uri"] == $"{GoogleSignInTests.BaseUrl}/v1/web/auth/google/callback" && form["grant_type"] == "authorization_code";
        return ok && Tokens.Remove(form["code"] ?? "", out var token)
            ? new(System.Net.HttpStatusCode.OK) { Content = System.Net.Http.Json.JsonContent.Create(new { id_token = token }) }
            : new(System.Net.HttpStatusCode.BadRequest) { Content = System.Net.Http.Json.JsonContent.Create(new { error = "invalid_grant" }) };
    }
}

/// <summary>Google and an emailed code for one Gmail address open one account, in the app and on the website.</summary>
public sealed class GoogleSignInTests(WebFixture web) : IClassFixture<WebFixture>, IAsyncLifetime
{
    public const string WebClientId = "test-web.apps.googleusercontent.com";
    public const string Secret = "google-client-secret-value";
    public const string BaseUrl = "https://api.joeyy.test";

    private readonly SignInKit kit = new();
    private readonly MemoryCodeSender email = new();
    private readonly FakeGoogleTokenEndpoint google = new();
    private readonly CapturingLogs logs = new();
    private TestApp app = null!;

    public async Task InitializeAsync() => app = await TestApp.Start(web.Db.Pool, null, logs, images: web.Images,
        settings: SignInKit.Settings((GoogleWebOptions.ClientIdSetting, WebClientId), (GoogleWebOptions.ClientSecretSetting, Secret), (AppleWebOptions.BaseUrlSetting, BaseUrl)),
        web: new WebServices { Tags = new StandTags(true), Origins = [WebFixture.Origin], ClaimUnknownStands = true },
        services: services =>
        {
            kit.UseFakeNetwork(services);
            services.AddSingleton<ICodeSender>(email);
            services.PostConfigure<HttpClientFactoryOptions>(TokenExchange.HttpClientName, options =>
                options.HttpMessageHandlerBuilderActions.Add(handler => handler.PrimaryHandler = google));
        });

    public async Task DisposeAsync()
    {
        if (app is not null) await app.DisposeAsync();
        kit.Dispose();
    }

    private static string NewSub() => $"g-{Guid.NewGuid():N}";
    private static string NewGmail() => $"diner{Guid.NewGuid():N}@gmail.com";

    private async Task<Reply> AppGoogle(string sub, string address, string role = "customer", string? workspace = null)
    {
        var reply = await app.Post("/v1/auth/google", json: SignInKit.GoogleBody(kit.GoogleToken(sub, claims =>
        {
            (claims["email"], claims["email_verified"]) = (address, true);
            if (workspace is not null) claims["hd"] = workspace;
        }), role));
        Assert.True(reply.Code == 200, reply.Body);
        return reply;
    }

    private async Task<Reply> AppEmail(string address, string role = "customer")
    {
        // As if any earlier code for this address was sent a minute ago, past the 30-second wait.
        await web.Db.Execute("UPDATE auth_codes SET sent_at = sent_at - interval '1 minute'");
        Assert.Equal(202, (await app.Post("/v1/auth/email/start", json: new { email = address })).Code);
        var reply = await app.Post("/v1/auth/email/verify", json: new { role, email = address, code = email.LastCode(address) });
        Assert.True(reply.Code == 200, reply.Body);
        return reply;
    }

    private static string Subject(Reply reply) => new JsonWebTokenHandler().ReadJsonWebToken(reply.Json.GetProperty("accessToken").GetString()!).Subject;

    private static async Task Tap(CookieBrowser browser, TestCafe cafe, int from, int count)
    {
        for (var i = 0; i < count; i++)
        {
            Assert.Equal(200, (await browser.Send(HttpMethod.Post, "/v1/web/taps", json: new { picc = $"{cafe.Tag}.{from + i}", cmac = "dev" })).Code);
        }
    }

    private async Task WebEmail(CookieBrowser browser, string address)
    {
        Assert.Equal(200, (await browser.Send(HttpMethod.Post, "/v1/web/email/start", json: new { email = address })).Code);
        var reply = await browser.Send(HttpMethod.Post, "/v1/web/email/verify", json: new { code = email.LastCode(address) });
        Assert.True(reply.Code == 200, reply.Body);
    }

    private static async Task<(string State, string Nonce, System.Collections.Specialized.NameValueCollection Query)> StartGoogle(CookieBrowser browser)
    {
        var start = await browser.Send(HttpMethod.Get, "/v1/web/auth/google/start?return_to=%2Fc", headers: new() { ["Referer"] = $"{WebFixture.Origin}/c" });
        Assert.True(start.Code == 302, start.Body);
        Assert.Equal(GoogleTokenClient.AuthorizeEndpoint, start.Response.Headers.Location!.GetLeftPart(UriPartial.Path));
        var query = HttpUtility.ParseQueryString(start.Response.Headers.Location.Query);
        return (query["state"]!, query["nonce"]!, query);
    }

    private async Task<string> WebGoogle(CookieBrowser browser, string sub, string address)
    {
        var (state, nonce, _) = await StartGoogle(browser);
        var claims = kit.Google.Claims(nonce, sub);
        (claims["aud"], claims["email"], claims["email_verified"]) = (WebClientId, address, true);
        var code = $"4/{Guid.NewGuid():N}";
        google.Tokens[code] = kit.Google.Sign(claims);
        var back = await browser.Send(HttpMethod.Get, $"/v1/web/auth/google/callback?state={state}&code={Uri.EscapeDataString(code)}");
        Assert.True(back.Code == 303, back.Body);
        return back.Response.Headers.Location!.ToString();
    }

    private static async Task<int> Stamps(CookieBrowser browser, TestCafe cafe) =>
        (await browser.Send(HttpMethod.Get, $"/v1/web/me/cards/{cafe.Id}")).Json.GetProperty("card").GetProperty("punches").GetInt32();

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task GoogleAndEmailOpenTheSameAccountWhicheverComesFirst(bool googleFirst)
    {
        var (sub, address) = (NewSub(), NewGmail());
        var first = googleFirst ? await AppGoogle(sub, address) : await AppEmail(address);
        var second = googleFirst ? await AppEmail(address) : await AppGoogle(sub, address);
        Assert.StartsWith("email:", Subject(first));
        Assert.Equal(Subject(first), Subject(second));
        Assert.Equal(1, await web.Db.Scalar<long>("SELECT COUNT(*) FROM customers WHERE email = $1", address));
    }

    [Fact]
    public async Task OnlyGmailAddressesShareAnAccount()
    {
        // Run by someone else, a Google Workspace company included: the address can pass to a new person.
        var (sub, address) = (NewSub(), $"pat{Guid.NewGuid():N}@cafe.example");
        Assert.Equal($"google:{sub}", Subject(await AppGoogle(sub, address, workspace: "cafe.example")));
        Assert.StartsWith("email:", Subject(await AppEmail(address)));
        Assert.Equal(2, await web.Db.Scalar<long>("SELECT COUNT(*) FROM customers WHERE email = $1", address));
        // A new address is still the same Google account.
        Assert.Equal($"google:{sub}", Subject(await AppGoogle(sub, $"new-{address}", workspace: "cafe.example")));
        // Looks like Gmail, isn't.
        var fake = NewSub();
        Assert.Equal($"google:{fake}", Subject(await AppGoogle(fake, $"x{Guid.NewGuid():N}@notgmail.com")));
    }

    [Fact]
    public async Task TurningEmailCodesOffKeepsTheAccount()
    {
        var (sub, address) = (NewSub(), NewGmail());
        var account = Subject(await AppEmail(address));
        await using var googleOnly = await TestApp.Start(web.Db.Pool, null, settings: SignInKit.Settings((SignInMethods.Setting, "google")), services: kit.UseFakeNetwork);
        var token = kit.GoogleToken(sub, claims => (claims["email"], claims["email_verified"]) = (address, true));
        var reply = await googleOnly.Post("/v1/auth/google", json: SignInKit.GoogleBody(token));
        Assert.True(reply.Code == 200, reply.Body);
        Assert.Equal(account, Subject(reply));
    }

    [Theory]
    [InlineData(false, "", false)]
    [InlineData(false, "0123456789abcdef0123456789abcdef", true)]
    [InlineData(true, "", true)]
    public void GoogleNeedsThePepperEvenWithoutEmailCodes(bool dev, string pepper, bool ok) =>
        Assert.Equal(ok, new ValidateSignInMethods(Options.Create(new SignInOptions { Dev = dev, Pepper = pepper, Methods = ["google"] }))
            .Validate(null, new SignInMethods { Enabled = [IdentityProvider.Google] }).Succeeded);

    [Fact]
    public async Task TheWebsiteSignsInWithGoogleToTheSameAccount()
    {
        var cafe = await web.Cafe(10);
        var (sub, address) = (NewSub(), NewGmail());
        var phone = new CookieBrowser(app);
        await Tap(phone, cafe, 1, 2);
        await WebEmail(phone, address);

        var laptop = new CookieBrowser(app);
        await Tap(laptop, cafe, 20, 1);
        Assert.Equal($"{WebFixture.Origin}/signed-in?next=%2Fc", await WebGoogle(laptop, sub, address));
        var result = await laptop.Send(HttpMethod.Get, "/v1/web/auth/result");
        Assert.Equal("google", result.Json.GetProperty("identity").GetProperty("method").GetString());
        Assert.Equal(1, result.Json.GetProperty("moved").GetArrayLength());
        Assert.Equal((3, 3), (await Stamps(laptop, cafe), await Stamps(phone, cafe)));
    }

    [Fact]
    public async Task GoogleCallbacksAreCheckedLikeApples()
    {
        var browser = new CookieBrowser(app);
        var (state, nonce, query) = await StartGoogle(browser);
        Assert.Equal((WebClientId, $"{BaseUrl}/v1/web/auth/google/callback", "openid email"), (query["client_id"], query["redirect_uri"], query["scope"]));
        async Task<string> Back(CookieBrowser from, string path) => (await from.Send(HttpMethod.Get, path)).Response.Headers.Location!.ToString();
        const string Callback = "/v1/web/auth/google/callback";

        // Another browser, without the sealed cookie.
        Assert.EndsWith("error=failed", await Back(new CookieBrowser(app), $"{Callback}?state={state}&code=x"));
        Assert.EndsWith("error=failed", await Back(browser, $"{Callback}?state=wrong&code=x"));
        // Used once: even the right state is too late now.
        Assert.EndsWith("error=failed", await Back(browser, $"{Callback}?state={state}&code=x"));
        Assert.Equal(0, google.Requests);

        (state, _, _) = await StartGoogle(browser);
        Assert.EndsWith("error=cancelled", await Back(browser, $"{Callback}?state={state}&error=access_denied"));
        // Started with Google, finished as Apple.
        (state, _, _) = await StartGoogle(browser);
        Assert.EndsWith("error=failed", await Back(browser, $"/v1/web/auth/apple/callback?state={state}&code=x"));
        // A token made for another attempt.
        (state, _, _) = await StartGoogle(browser);
        var claims = kit.Google.Claims(nonce, NewSub());
        claims["aud"] = WebClientId;
        google.Tokens["replayed"] = kit.Google.Sign(claims);
        Assert.EndsWith("error=failed", await Back(browser, $"{Callback}?state={state}&code=replayed"));
        // A code Google doesn't know. Neither it nor the secret is logged.
        (state, _, _) = await StartGoogle(browser);
        Assert.EndsWith("error=failed", await Back(browser, $"{Callback}?state={state}&code=made-up-code"));
        var all = string.Join('\n', logs.Lines);
        Assert.Contains("Google refused the sign-in code: HTTP 400, invalid_grant.", all);
        Assert.DoesNotContain("made-up-code", all);
        Assert.DoesNotContain(Secret, all);
    }

    [Theory]
    [InlineData(null, null, BaseUrl, true)]
    [InlineData(WebClientId, Secret, BaseUrl, true)]
    [InlineData(WebClientId, null, BaseUrl, false)]
    [InlineData(null, Secret, BaseUrl, false)]
    [InlineData("not-a-client-id", Secret, BaseUrl, false)]
    [InlineData(WebClientId, Secret, "http://api.joeyy.test", false)]
    [InlineData(WebClientId, Secret, null, false)]
    public void GoogleSettingsAreCheckedAtStartup(string? id, string? secret, string? baseUrl, bool ok) =>
        Assert.Equal(ok, new ValidateGoogleWebOptions().Validate(null, new GoogleWebOptions { ClientId = id, ClientSecret = secret, PublicBaseUrl = baseUrl }).Succeeded);
}
