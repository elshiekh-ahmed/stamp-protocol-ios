using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Joeyy.Api.SignIn;
using Joeyy.Api.Tests.Support;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.IdentityModel.JsonWebTokens;

namespace Joeyy.Api.Tests;

/// <summary>
/// /v1/auth/email against the database: codes, accounts that match Node's, guesses, expiry and limits. Mirrors the
/// email cases of services/api/test/signIn.test.ts. Each test starts its own app, because the per-IP limits live in
/// the app, and uses its own addresses, so they can share one schema.
/// </summary>
public sealed class SignInEmailTests(SignInDatabase database) : IClassFixture<SignInDatabase>, IAsyncLifetime
{
    private readonly MemoryCodeSender email = new();
    private readonly CapturingLogs logs = new();
    private readonly MovableTime time = new();
    private TestApp app = null!;
    private TestDatabase Db => database.Db;

    public async Task InitializeAsync() =>
        app = await TestApp.Start(Db.Pool, null, logs, time: time, services: services => services.AddSingleton<ICodeSender>(email));

    public async Task DisposeAsync()
    {
        if (app is not null) await app.DisposeAsync();
    }

    private static string NewAddress() => $"diner-{Guid.NewGuid():N}@example.com";

    /// <summary>Node's targetHash(pepper, "email", address), worked out here independently of the api.</summary>
    private static string NodeSubject(string address) =>
        "email:" + Convert.ToHexStringLower(HMACSHA256.HashData(Encoding.UTF8.GetBytes(SignInOptions.DevPepper), Encoding.UTF8.GetBytes($"email:{address}")));

    private Task<Reply> StartCode(string address) => app.Post("/v1/auth/email/start", json: new { email = address });

    private Task<Reply> Verify(string address, string? code, string role = "customer") =>
        app.Post("/v1/auth/email/verify", json: new { role, email = address, code });

    private static string Error(Reply reply) => reply.Json.GetProperty("error").GetString()!;

    private static string Subject(Reply reply) =>
        new JsonWebTokenHandler().ReadJsonWebToken(reply.Json.GetProperty("accessToken").GetString()!).Subject;

    [Fact]
    public async Task AnEmailCodeSignsInToTheAccountNodeWouldUse()
    {
        var address = NewAddress();
        var started = await StartCode($"  {address.ToUpperInvariant()} ");
        Assert.Equal(202, started.Code);
        JsonAssert.Equal(new { expiresIn = 600, resendAfter = 30 }, started.Json);
        Assert.Equal("no-store", started.Header("Cache-Control"));
        Assert.Matches("^[0-9]{6}$", email.LastCode(address));

        var verified = await Verify(address, email.LastCode(address));
        Assert.Equal(200, verified.Code);
        Assert.Equal(["accessToken", "expiresIn", "refreshToken", "tokenType"], JsonAssert.Keys(verified.Json));
        Assert.Equal(NodeSubject(address), Subject(verified));
        Assert.Equal(address, await Db.Scalar<string>("SELECT email FROM customers WHERE subject = $1", NodeSubject(address)));

        // The refresh token works like any other.
        var refreshed = await app.Post("/v1/auth/refresh", json: new { refreshToken = verified.Json.GetProperty("refreshToken").GetString() });
        Assert.Equal(NodeSubject(address), Subject(refreshed));
    }

    [Fact]
    public async Task AnAccountNodeMadeIsFoundNotDuplicated()
    {
        var address = NewAddress();
        var subject = NodeSubject(address);
        await Db.Execute("INSERT INTO business_owners (subject, email) VALUES ($1, $2)", subject, address);

        await StartCode(address);
        var verified = await Verify(address, email.LastCode(address), role: "partner");
        Assert.Equal(200, verified.Code);
        Assert.Equal(subject, Subject(verified));
        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM business_owners WHERE subject = $1 AND last_sign_in_at IS NOT NULL", subject));
        // The partner side doesn't open a customer account.
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM customers WHERE subject = $1", subject));
    }

    [Fact]
    public async Task ACodeWorksOnceAndAWrongGuessDoesNotStopTheRightOne()
    {
        var address = NewAddress();
        await StartCode(address);
        var right = email.LastCode(address)!;
        var wrong = right == "000000" ? "111111" : "000000";

        var guessed = await Verify(address, wrong);
        Assert.Equal((400, "invalidCode"), (guessed.Code, Error(guessed)));
        // A wrong code opens no account.
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM customers WHERE subject = $1", NodeSubject(address)));
        // The guess was saved although the request failed.
        Assert.Equal(1, await Db.Scalar<int>("SELECT attempts FROM auth_codes WHERE target_hash = $1", NodeSubject(address)["email:".Length..]));
        Assert.Equal(200, (await Verify(address, right)).Code);
        Assert.Equal("invalidCode", Error(await Verify(address, right)));
    }

    [Fact]
    public async Task FiveWrongGuessesVoidTheCode()
    {
        var address = NewAddress();
        await StartCode(address);
        var right = email.LastCode(address)!;
        var wrong = right == "000000" ? "111111" : "000000";
        for (var i = 0; i < SignInCodes.MaxAttempts; i++) Assert.Equal("invalidCode", Error(await Verify(address, wrong)));
        Assert.Equal("invalidCode", Error(await Verify(address, right)));
    }

    [Fact]
    public async Task AnExpiredCodeIsRefused()
    {
        var address = NewAddress();
        await StartCode(address);
        time.Advance(SignInCodes.CodeLifetime + TimeSpan.FromSeconds(1));
        Assert.Equal("invalidCode", Error(await Verify(address, email.LastCode(address))));
    }

    [Fact]
    public async Task CodesForOneAddressAreSpacedOut()
    {
        var address = NewAddress();
        Assert.Equal(202, (await StartCode(address)).Code);
        var again = await StartCode(address);
        Assert.Equal((429, "tooManyRequests"), (again.Code, Error(again)));
        Assert.Equal("A code was sent recently. Wait a bit before asking for another.", again.Json.GetProperty("message").GetString());
        Assert.InRange(int.Parse(again.Header("Retry-After")!, System.Globalization.CultureInfo.InvariantCulture), 1, 30);
        Assert.Equal(1, email.Count(address));

        time.Advance(SignInCodes.ResendAfter);
        Assert.Equal(202, (await StartCode(address)).Code);
    }

    [Fact]
    public async Task OneAddressGetsFiveCodesAnHour()
    {
        var address = NewAddress();
        for (var i = 0; i < SignInCodes.SendsPerHour; i++)
        {
            Assert.Equal(202, (await StartCode(address)).Code);
            time.Advance(SignInCodes.ResendAfter);
        }
        var sixth = await StartCode(address);
        Assert.Equal((429, "tooManyRequests"), (sixth.Code, Error(sixth)));
        // Longer than the resend gap: this is the hourly limit.
        Assert.InRange(int.Parse(sixth.Header("Retry-After")!, System.Globalization.CultureInfo.InvariantCulture), 31, 3600);
        Assert.Equal(SignInCodes.SendsPerHour, email.Count(address));

        time.Advance(TimeSpan.FromHours(1));
        Assert.Equal(202, (await StartCode(address)).Code);
    }

    [Fact]
    public async Task OnePhoneCanAskForTenCodesAnHour()
    {
        for (var i = 0; i < SignInCodes.CodeStartsPerIpPerHour; i++)
        {
            Assert.Equal(202, (await app.From("198.51.100.4", "POST", "/v1/auth/email/start", JsonSerializer.Serialize(new { email = NewAddress() }))).Status);
        }
        var refused = await app.From("198.51.100.4", "POST", "/v1/auth/email/start", JsonSerializer.Serialize(new { email = NewAddress() }));
        Assert.Equal(429, refused.Status);
        JsonAssert.Equal(new { error = "tooManyRequests", message = "Too many tries. Wait a bit and try again." }, JsonDocument.Parse(refused.Body).RootElement);
        Assert.InRange(int.Parse(refused.Headers.RetryAfter.ToString(), System.Globalization.CultureInfo.InvariantCulture), 1, 3600);

        // Another phone has its own hour, and checking a code isn't limited by it.
        Assert.Equal(202, (await app.From("198.51.100.5", "POST", "/v1/auth/email/start", JsonSerializer.Serialize(new { email = NewAddress() }))).Status);
        Assert.Equal(400, (await app.From("198.51.100.4", "POST", "/v1/auth/email/verify",
            JsonSerializer.Serialize(new { role = "customer", email = NewAddress(), code = "123456" }))).Status);
    }

    [Fact]
    public async Task AFailedSendAnswers503AndUsesUpNothing()
    {
        var address = NewAddress();
        email.Failing = true;
        var failed = await StartCode(address);
        Assert.Equal((503, "emailUnavailable"), (failed.Code, Error(failed)));
        email.Failing = false;
        Assert.Equal(202, (await StartCode(address)).Code);
    }

    [Fact]
    public async Task AStalledSendIsGivenUpAndUsesUpNothing()
    {
        await using var impatient = await TestApp.Start(Db.Pool, null, services: services =>
        {
            services.AddSingleton<ICodeSender>(email);
            services.PostConfigure<SignInOptions>(options => options.SendTimeout = TimeSpan.FromMilliseconds(200));
        });
        var address = NewAddress();
        email.Stalled = true;
        var stalled = await impatient.Post("/v1/auth/email/start", json: new { email = address }).WaitAsync(TimeSpan.FromSeconds(30));
        Assert.Equal((503, "emailUnavailable"), (stalled.Code, Error(stalled)));
        email.Stalled = false;
        Assert.Equal(202, (await impatient.Post("/v1/auth/email/start", json: new { email = address })).Code);
    }

    [Fact]
    public async Task NoAddressOrCodeIsLogged()
    {
        var address = NewAddress();
        email.Failing = true;
        await StartCode(address);
        email.Failing = false;
        time.Advance(SignInCodes.ResendAfter);
        await StartCode(address);
        var code = email.LastCode(address)!;
        await Verify(address, code == "000000" ? "111111" : "000000");
        await Verify(address, code);

        var lines = string.Join("\n", logs.Lines);
        Assert.Contains("Sign-in code not sent", lines);
        Assert.DoesNotContain(address, lines, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(code, lines);
    }
}
