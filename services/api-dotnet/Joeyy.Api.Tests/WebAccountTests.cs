using System.Text.Json;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.SignIn;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Tests;

/// <summary>Tests: keeps every code in memory instead of sending it. Mirrors MemoryCodeSender in Node.</summary>
public sealed class MemoryCodeSender : ICodeSender
{
    private readonly List<(string To, string Code)> sent = [];
    public bool Failing { get; set; }
    /// <summary>Never answers, like a stalled provider, until it is cancelled.</summary>
    public bool Stalled { get; set; }
    public string Label => "memory";

    public Task SendCode(string to, string code, CancellationToken cancellationToken = default)
    {
        if (Failing) throw new InvalidOperationException($"Provider unavailable for {to}");
        if (Stalled) return Task.Delay(Timeout.InfiniteTimeSpan, cancellationToken);
        lock (sent) sent.Add((to, code));
        return Task.CompletedTask;
    }

    public string? LastCode(string to)
    {
        lock (sent) return sent.LastOrDefault(entry => entry.To == to).Code;
    }

    public int Count(string to)
    {
        lock (sent) return sent.Count(entry => entry.To == to);
    }
}

/// <summary>
/// The website routes with email codes. Each test starts its own app, as the per-IP limits are kept in the app and
/// every test request comes from the same (absent) IP.
/// </summary>
public sealed class SignInFixture : IAsyncLifetime
{
    public WebFixture Web { get; } = new();
    public TestDatabase Db => Web.Db;

    public Task InitializeAsync() => Web.InitializeAsync();

    public async Task<(TestApp App, MemoryCodeSender Email)> Start(Dictionary<string, string?>? settings = null, ILoggerProvider? logs = null)
    {
        var email = new MemoryCodeSender();
        var app = await TestApp.Start(Db.Pool, null, logs: logs,
            web: new WebServices { Tags = new StandTags(true), Origins = [WebFixture.Origin], ClaimUnknownStands = true, TapLimits = WebFixture.Unlimited },
            images: Web.Images, settings: settings, services: services => services.AddSingleton<ICodeSender>(email));
        return (app, email);
    }

    public Task DisposeAsync() => Web.DisposeAsync();
}

/// <summary>/v1/web email sign-in, sign-out, profile and account deletion. Ported from services/api/test/web.test.ts, and more.</summary>
public sealed class WebAccountTests(SignInFixture fixture) : IClassFixture<SignInFixture>
{
    private static string NewAddress() => $"diner-{Guid.NewGuid():N}@example.com";

    private static SignInCodes Codes(TestDatabase db) => new(db.Pool, Options.Create(new SignInOptions { Dev = true, Pepper = SignInOptions.DevPepper }),
        new MemoryCodeSender(), TimeProvider.System, NullLogger<SignInCodes>.Instance);

    private static async Task<Reply> SignIn(TestBrowser browser, MemoryCodeSender email, string address)
    {
        var started = await browser.Post("/email/start", new { email = address });
        Assert.True(started.Code == 200, started.Body);
        var verified = await browser.Post("/email/verify", new { code = email.LastCode(address) });
        Assert.True(verified.Code == 200, verified.Body);
        return verified;
    }

    /// <summary>Lets the next code for this address go out at once, as if the 30-second gap had passed.</summary>
    private Task AllowResend(string address) =>
        fixture.Db.Execute("UPDATE auth_codes SET sent_at = sent_at - interval '1 minute' WHERE target_hash = $1", Codes(fixture.Db).TargetHash("email", address));

    private static string Code(Reply reply) => reply.Json.GetProperty("code").GetString()!;

    [Fact]
    public async Task AGuestSignsInWithAnEmailCodeAndKeepsTheirStamps()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var cafe = await fixture.Web.Cafe(5);
        var browser = new TestBrowser(app);
        await browser.Tap(cafe.Tag, 1);
        await browser.Tap(cafe.Tag, 2);
        var address = NewAddress();

        var started = await browser.Post("/email/start", new { email = $"  {address.ToUpperInvariant()} " });
        Assert.Equal(200, started.Code);
        JsonAssert.Equal(new { maskedEmail = "d•••@example.com" }, started.Json);
        Assert.Equal("no-store", started.Header("Cache-Control"));
        Assert.Matches("^[0-9]{6}$", email.LastCode(address));

        var verified = await browser.Post("/email/verify", new { code = $"{email.LastCode(address)![..3]} {email.LastCode(address)![3..]}" });
        Assert.Equal(200, verified.Code);
        Assert.Equal(["identity", "moved", "restoredCards", "restoredRewards"], JsonAssert.Keys(verified.Json));
        JsonAssert.Equal(new { kind = "account", method = "email", maskedEmail = "d•••@example.com" }, verified.Json.GetProperty("identity"));
        Assert.Equal(0, verified.Json.GetProperty("moved").GetArrayLength());

        // The account is the one the apps reach for this address, and it holds the guest's stamps.
        var subject = $"email:{Codes(fixture.Db).TargetHash("email", address)}";
        Assert.Equal(address, await fixture.Db.Scalar<string>("SELECT email FROM customers WHERE subject = $1", subject));
        Assert.Equal(2, (await browser.Get($"/me/cards/{cafe.Id}")).Json.GetProperty("card").GetProperty("punches").GetInt32());
        // The code is used up.
        Assert.Equal("expired", Code(await browser.Post("/email/verify", new { code = email.LastCode(address) })));
    }

    [Fact]
    public async Task ASecondBrowserBringsItsGuestStampsToTheSameAccount()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var cafe = await fixture.Web.Cafe(5);
        var address = NewAddress();
        var first = new TestBrowser(app);
        await first.Tap(cafe.Tag, 1);
        await SignIn(first, email, address);

        var second = new TestBrowser(app);
        await second.Tap(cafe.Tag, 2);
        await AllowResend(address);
        var verified = await SignIn(second, email, address);
        JsonAssert.Equal(new[] { new { businessId = cafe.Id, stamps = 1 } }, verified.Json.GetProperty("moved"));
        Assert.Equal(1, verified.Json.GetProperty("restoredCards").GetInt32());
        Assert.Equal(2, (await first.Get($"/me/cards/{cafe.Id}")).Json.GetProperty("card").GetProperty("punches").GetInt32());
    }

    [Fact]
    public async Task AWrongCodeIsCountedAndTheRightOneStillWorks()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        await browser.Post("/email/start", new { email = address });
        var right = email.LastCode(address)!;
        var wrong = right == "000000" ? "111111" : "000000";

        var failed = await browser.Post("/email/verify", new { code = wrong });
        Assert.Equal((400, "invalidCode"), (failed.Code, Code(failed)));
        Assert.Equal(1, await fixture.Db.Scalar<int>("SELECT attempts FROM auth_codes WHERE target_hash = $1", Codes(fixture.Db).TargetHash("email", address)));
        Assert.Equal(200, (await browser.Post("/email/verify", new { code = right })).Code);
    }

    [Fact]
    public async Task FiveWrongCodesVoidTheCode()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        await browser.Post("/email/start", new { email = address });
        var right = email.LastCode(address)!;
        var wrong = right == "000000" ? "111111" : "000000";
        for (var i = 0; i < SignInCodes.MaxAttempts; i++) Assert.Equal("invalidCode", Code(await browser.Post("/email/verify", new { code = wrong })));
        Assert.Equal("invalidCode", Code(await browser.Post("/email/verify", new { code = right })));
    }

    [Fact]
    public async Task AnExpiredCodeIsRefused()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        await browser.Post("/email/start", new { email = address });
        await fixture.Db.Execute("UPDATE auth_codes SET expires_at = now() - interval '1 second' WHERE target_hash = $1", Codes(fixture.Db).TargetHash("email", address));
        Assert.Equal("invalidCode", Code(await browser.Post("/email/verify", new { code = email.LastCode(address) })));
    }

    [Fact]
    public async Task CodesForOneAddressAreSpacedAndLimitedPerHour()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        Assert.Equal(200, (await browser.Post("/email/start", new { email = address })).Code);

        var soon = await browser.Post("/email/start", new { email = address });
        Assert.Equal((429, "tooManyRequests"), (soon.Code, Code(soon)));
        Assert.InRange(int.Parse(soon.Header("Retry-After")!), 1, 30);

        for (var sent = 2; sent <= SignInCodes.SendsPerHour; sent++)
        {
            await AllowResend(address);
            Assert.Equal(200, (await browser.Post("/email/start", new { email = address })).Code);
        }
        await AllowResend(address);
        var sixth = await browser.Post("/email/start", new { email = address });
        Assert.Equal(429, sixth.Code);
        Assert.InRange(int.Parse(sixth.Header("Retry-After")!), 31, 3600);
        Assert.Equal(SignInCodes.SendsPerHour, email.Count(address));
    }

    [Fact]
    public async Task OneIpCanAskForTenCodesAnHour()
    {
        var (app, _) = await fixture.Start();
        await using var __ = app;
        var browser = new TestBrowser(app);
        for (var i = 0; i < SignInCodes.CodeStartsPerIpPerHour; i++) Assert.Equal(200, (await browser.Post("/email/start", new { email = NewAddress() })).Code);
        var refused = await browser.Post("/email/start", new { email = NewAddress() });
        Assert.Equal((429, "tooManyRequests"), (refused.Code, Code(refused)));
        Assert.NotNull(refused.Header("Retry-After"));
    }

    [Fact]
    public async Task AFailedSendAnswers503AndCostsNothing()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        email.Failing = true;
        var failed = await browser.Post("/email/start", new { email = address });
        Assert.Equal((503, "emailUnavailable"), (failed.Code, Code(failed)));
        email.Failing = false;
        // No cooldown was used up.
        Assert.Equal(200, (await browser.Post("/email/start", new { email = address })).Code);
    }

    [Fact]
    public async Task BadInputIsRefused()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var browser = new TestBrowser(app);
        foreach (object body in new object[] { new { email = "nope" }, new { email = 5 }, new { }, new { email = $"{new string('a', 65)}@example.com" } })
        {
            var reply = await browser.Call(HttpMethod.Post, "/email/start", body);
            Assert.Equal((400, "invalidEmail"), (reply.Code, Code(reply)));
        }
        // Nothing was started, so no guest was made either.
        Assert.Null(browser.Cookie);

        Assert.Equal("expired", Code(await browser.Post("/email/verify", new { code = "123456" })));
        var address = NewAddress();
        await browser.Post("/email/start", new { email = address });
        foreach (var code in new object[] { "12345", "1234567", "abcdef", 123456, "١٢٣٤٥٦" })
        {
            Assert.Equal("invalidCode", Code(await browser.Call(HttpMethod.Post, "/email/verify", new { code })));
        }
        Assert.Equal("invalidBody", Code(await browser.Call(HttpMethod.Post, "/email/verify", raw: "[]")));
        Assert.Equal(200, (await browser.Post("/email/verify", new { code = email.LastCode(address) })).Code);
    }

    [Fact]
    public async Task StartingWithoutACookieMakesAGuest()
    {
        var (app, _) = await fixture.Start();
        await using var __ = app;
        var browser = new TestBrowser(app);
        await browser.Post("/email/start", new { email = NewAddress() });
        Assert.NotNull(browser.Cookie);
        Assert.Contains("HttpOnly", browser.LastSetCookie);
        JsonAssert.Equal(new { kind = "anonymous" }, (await browser.Get("/me/cards")).Json.GetProperty("identity"));
    }

    [Fact]
    public async Task WithEmailOffEveryCodeRouteIsUnavailable()
    {
        var (app, _) = await fixture.Start(new() { ["SIGN_IN_METHODS"] = "google" });
        await using var __ = app;
        var browser = new TestBrowser(app);
        foreach (var path in new[] { "/email/start", "/email/verify", "/phone/start", "/phone/verify" })
        {
            var reply = await browser.Post(path, new { email = NewAddress(), phone = "2065550100", code = "123456" });
            Assert.Equal((503, "signInUnavailable"), (reply.Code, Code(reply)));
        }
    }

    [Fact]
    public async Task PhoneCodesAreNotPortedYet()
    {
        var (app, _) = await fixture.Start();
        await using var __ = app;
        var reply = await new TestBrowser(app).Post("/phone/start", new { phone = "2065550100" });
        Assert.Equal((503, "signInUnavailable"), (reply.Code, Code(reply)));
    }

    [Fact]
    public async Task AnotherSiteCantSignABrowserInOrOut()
    {
        var (app, _) = await fixture.Start();
        await using var __ = app;
        var browser = new TestBrowser(app);
        var evil = new Dictionary<string, string> { ["Origin"] = "https://evil.example" };
        Assert.Equal("forbiddenOrigin", Code(await browser.Call(HttpMethod.Post, "/email/start", new { email = NewAddress() }, evil)));
        Assert.Equal(403, (await browser.Call(HttpMethod.Post, "/sign-out", headers: evil)).Code);
        Assert.Equal(204, (await browser.Call(HttpMethod.Post, "/sign-out", headers: new() { ["Origin"] = WebFixture.Origin })).Code);
    }

    [Fact]
    public async Task SigningOutEndsOnlyThisBrowser()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var cafe = await fixture.Web.Cafe(5);
        var browser = new TestBrowser(app);
        await browser.Tap(cafe.Tag, 1);
        var address = NewAddress();
        await SignIn(browser, email, address);
        var oldCookie = browser.Cookie;

        var signedOut = await browser.Post("/sign-out", new { });
        Assert.Equal(204, signedOut.Code);
        Assert.Contains("Max-Age=0", browser.LastSetCookie);
        Assert.Equal(0, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM web_sessions s JOIN customers c ON c.id = s.customer_id WHERE c.email = $1", address));
        // The old cookie no longer works, and the account keeps its card.
        var stale = new TestBrowser(app);
        JsonAssert.Equal(new { kind = "anonymous" }, (await stale.Call(HttpMethod.Get, "/me/cards", headers: new() { ["Cookie"] = $"joeyy_web={oldCookie}" })).Json.GetProperty("identity"));
        await AllowResend(address);
        var back = await SignIn(new TestBrowser(app), email, address);
        Assert.Equal(1, back.Json.GetProperty("restoredCards").GetInt32());
    }

    [Fact]
    public async Task AnAccountCanHaveADisplayName()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var guest = new TestBrowser(app);
        Assert.Equal(404, (await guest.Call(HttpMethod.Put, "/me/profile", new { displayName = "Sam" })).Code);

        var browser = new TestBrowser(app);
        await SignIn(browser, email, NewAddress());
        var named = await browser.Call(HttpMethod.Put, "/me/profile", new { displayName = "  Zoë   O’Neil-Smith Jr. 3 " });
        Assert.Equal(200, named.Code);
        Assert.Equal("Zoë O’Neil-Smith Jr. 3", named.Json.GetProperty("displayName").GetString());
        Assert.Equal("Zoë O’Neil-Smith Jr. 3", (await browser.Get("/me/cards")).Json.GetProperty("identity").GetProperty("displayName").GetString());

        foreach (object bad in new object[] { "<script>", new string('x', 41), "Sam 😀", "a\u0000b", 5 })
        {
            var refused = await browser.Call(HttpMethod.Put, "/me/profile", new { displayName = bad });
            Assert.Equal((400, "invalidName"), (refused.Code, Code(refused)));
        }
        Assert.Equal(200, (await browser.Call(HttpMethod.Put, "/me/profile", new { displayName = new string('é', 40) })).Code);
        var cleared = await browser.Call(HttpMethod.Put, "/me/profile", new { displayName = " " });
        Assert.False(cleared.Json.TryGetProperty("displayName", out JsonElement _));
    }

    [Fact]
    public async Task DeletingTheAccountRemovesEverything()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var cafe = await fixture.Web.Cafe(5);
        var browser = new TestBrowser(app);
        Assert.Equal(404, (await browser.Call(HttpMethod.Delete, "/me")).Code);
        await browser.Tap(cafe.Tag, 1);
        var address = NewAddress();
        await SignIn(browser, email, address);
        var subject = $"email:{Codes(fixture.Db).TargetHash("email", address)}";
        var customer = await fixture.Db.Scalar<Guid>("SELECT id FROM customers WHERE subject = $1", subject);

        // An app session, and a phone holding this account's pass and also another account's.
        await fixture.Db.Execute(
            "INSERT INTO auth_refresh_tokens (family_id, token_hash, audience, subject, expires_at) VALUES (gen_random_uuid(), $1, 'customer', $2, now() + interval '1 day')",
            System.Security.Cryptography.RandomNumberGenerator.GetBytes(32), subject);
        var device = $"device-{Guid.NewGuid():N}";
        var shared = $"device-{Guid.NewGuid():N}";
        var other = await fixture.Db.Scalar<Guid>("INSERT INTO customers (subject) VALUES ($1) RETURNING id", $"email:{Guid.NewGuid():N}");
        var mine = await fixture.Db.Scalar<Guid>("INSERT INTO web_wallet_passes (customer_id, business_id, auth_token) VALUES ($1, $2, $3) RETURNING serial", customer, cafe.Id, Convert.ToHexStringLower(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24)));
        var theirs = await fixture.Db.Scalar<Guid>("INSERT INTO web_wallet_passes (customer_id, business_id, auth_token) VALUES ($1, $2, $3) RETURNING serial", other, cafe.Id, Convert.ToHexStringLower(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24)));
        foreach (var id in new[] { device, shared }) await fixture.Db.Execute("INSERT INTO web_wallet_devices (device_id, push_token) VALUES ($1, $2)", id, new string('a', 64));
        await fixture.Db.Execute("INSERT INTO web_wallet_registrations (serial, device_id) VALUES ($1, $2), ($1, $3), ($4, $3)", mine, device, shared, theirs);

        var deleted = await browser.Call(HttpMethod.Delete, "/me");
        Assert.Equal(204, deleted.Code);
        Assert.Contains("Max-Age=0", browser.LastSetCookie);
        Assert.Equal(0, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM customers WHERE id = $1", customer));
        Assert.Equal(0, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM cards WHERE customer_id = $1", customer));
        Assert.Equal(0, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM auth_refresh_tokens WHERE subject = $1 AND revoked_at IS NULL", subject));
        Assert.Equal(0, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM web_wallet_devices WHERE device_id = $1", device));
        Assert.Equal(1, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM web_wallet_devices WHERE device_id = $1", shared));
        Assert.Equal(404, (await browser.Call(HttpMethod.Delete, "/me")).Code);
    }

    [Fact]
    public async Task NoAddressCodeOrCookieIsLogged()
    {
        var logs = new CapturingLogs();
        var (app, email) = await fixture.Start(logs: logs);
        await using var _ = app;
        var browser = new TestBrowser(app);
        var address = NewAddress();
        await SignIn(browser, email, address);
        email.Failing = true;
        await AllowResend(address);
        Assert.Equal(503, (await browser.Post("/email/start", new { email = address })).Code);

        Assert.Contains(logs.Lines, line => line.Contains("not sent", StringComparison.Ordinal));
        foreach (var secret in new[] { address, email.LastCode(address)!, browser.Cookie! })
        {
            Assert.DoesNotContain(logs.Lines, line => line.Contains(secret, StringComparison.OrdinalIgnoreCase));
        }
    }

    /// <summary>The account ID is built from these hashes, so they must equal the Node API's (worked out with Node's crypto).</summary>
    [Fact]
    public void HashesMatchTheNodeApi()
    {
        var codes = Codes(fixture.Db);
        const string key = "4f80bf3a89b5b3f98262875c09ca480be442a2a83b7322ade0f344a9f85f4edb";
        Assert.Equal(key, codes.TargetHash("email", "sample.diner@example.com"));
        Assert.Equal("3fc7d976c7de031159422549e3f41c64dc829e7a8b811654c7573f944e2e4102", Convert.ToHexStringLower(codes.CodeHash(key, "123456")));
    }

    [Theory]
    [InlineData(" Sample.Diner@Example.COM ", "sample.diner@example.com")]
    [InlineData("a@b.co", "a@b.co")]
    [InlineData("nope", null)]
    [InlineData("a@b.c", null)]
    [InlineData("a b@c.com", null)]
    [InlineData("a@b.com\n", "a@b.com")]
    [InlineData("<a>@b.com", null)]
    [InlineData("a@b@c.com", null)]
    public void EmailAddressesAreReadLikeTheNodeApi(string value, string? expected) => Assert.Equal(expected, EmailAddress.Parse(value));

    [Fact]
    public void EmailAddressesHaveLengthLimits()
    {
        Assert.NotNull(EmailAddress.Parse($"{new string('a', 64)}@example.com"));
        Assert.Null(EmailAddress.Parse($"{new string('a', 65)}@example.com"));
        Assert.Null(EmailAddress.Parse($"a@{new string('b', 250)}.com"));
    }

    [Fact]
    public void SettingsAreCheckedAtStartup()
    {
        var validate = new ValidateSignInOptions();
        string Problems(SignInOptions options) => validate.Validate(null, options) is { Failed: true } result ? result.FailureMessage : "";
        const string pepper = "0123456789abcdef0123456789abcdef";
        var acs = new SignInOptions { EmailEndpoint = "https://joeyy.communication.azure.com", EmailFrom = "DoNotReply@joeyy.azurecomm.net" };

        // Live with nothing set up: email is simply off, and nothing else is needed.
        Assert.Equal("", Problems(new SignInOptions()));
        Assert.Equal("", Problems(new SignInOptions { Dev = true }));
        Assert.Equal("", Problems(new SignInOptions { Pepper = pepper, EmailEndpoint = acs.EmailEndpoint, EmailFrom = acs.EmailFrom }));
        Assert.Contains("SIGN_IN_HASH_PEPPER", Problems(new SignInOptions { EmailEndpoint = acs.EmailEndpoint, EmailFrom = acs.EmailFrom }));
        Assert.Contains("SIGN_IN_HASH_PEPPER", Problems(new SignInOptions { Pepper = "short", EmailEndpoint = acs.EmailEndpoint, EmailFrom = acs.EmailFrom }));
        Assert.Contains("EMAIL_FROM", Problems(new SignInOptions { Pepper = pepper, Methods = ["email"] }));
        Assert.Contains("unknown method \"sms\"", Problems(new SignInOptions { Dev = true, Methods = ["sms"] }));
        Assert.Contains("https://", Problems(new SignInOptions { Pepper = pepper, EmailEndpoint = "http://x.example", EmailFrom = acs.EmailFrom }));
        // The pepper's value is never repeated.
        Assert.DoesNotContain("short", Problems(new SignInOptions { Pepper = "short", Methods = ["email"] }));
    }
}
