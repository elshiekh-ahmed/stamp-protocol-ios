using System.Security.Claims;
using System.Text.RegularExpressions;
using Joeyy.Api.Auth;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.IdentityModel.JsonWebTokens;

namespace Joeyy.Api.Tests;

public sealed class SignInDatabase : IAsyncLifetime
{
    private TestDatabase? db;
    public TestDatabase Db => db ?? throw new InvalidOperationException("The test database didn't start; see the first error.");
    public async Task InitializeAsync() => db = await TestDatabase.Create();

    // xUnit calls this even when InitializeAsync failed.
    public async Task DisposeAsync()
    {
        if (db is not null) await db.DisposeAsync();
    }
}

/// <summary>
/// /v1/auth against the database: accounts, refresh token families, rotation, reuse, sign-out, expiry and cleanup.
/// Mirrors the non-code cases of services/api/test/signIn.test.ts. Every test uses its own provider user IDs, so
/// they can share one schema.
/// </summary>
public sealed partial class SignInSessionTests(SignInDatabase database) : IClassFixture<SignInDatabase>, IAsyncLifetime
{
    private readonly SignInKit kit = new();
    private readonly CapturingLogs logs = new();
    private readonly MovableTime time = new();
    private TestApp app = null!;
    private TestDatabase Db => database.Db;

    public async Task InitializeAsync() =>
        app = await TestApp.Start(Db.Pool, null, logs, time: time, settings: SignInKit.Settings(), services: kit.UseFakeNetwork, routes: ProtectedRoutes);

    /// <summary>One route per side, guarded the way the real customer and partner routes are.</summary>
    private static void ProtectedRoutes(WebApplication web)
    {
        web.MapGet("/test/customer", (ClaimsPrincipal user) => Json.Send(new { subject = user.GetRequiredSubject() }))
            .RequireAuthorization(AuthPolicies.Customer);
        web.MapGet("/test/partner", (ClaimsPrincipal user) => Json.Send(new { subject = user.GetRequiredSubject() }))
            .RequireAuthorization(AuthPolicies.Partner);
    }

    public async Task DisposeAsync()
    {
        // Null when the database or the app failed to start.
        if (app is not null) await app.DisposeAsync();
        kit.Dispose();
    }

    /// <summary>A clock that starts at the real time (the fake providers sign with it) and can be moved forward.</summary>
    private sealed class MovableTime : TimeProvider
    {
        private TimeSpan offset;
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.UtcNow + offset;
        public void Advance(TimeSpan by) => offset += by;
    }

    [GeneratedRegex(@"^[A-Za-z0-9_-]{43}\z")]
    private static partial Regex RefreshShape();

    private static string NewSub() => $"user-{Guid.NewGuid():N}";

    private async Task<Reply> AppleSignIn(string sub, string role = "customer", Action<Dictionary<string, object?>>? change = null) =>
        await app.Post("/v1/auth/apple", json: SignInKit.AppleBody(kit.AppleToken(sub, change), role));

    private async Task<Reply> GoogleSignIn(string sub, string role = "customer", Action<Dictionary<string, object?>>? change = null) =>
        await app.Post("/v1/auth/google", json: SignInKit.GoogleBody(kit.GoogleToken(sub, change), role));

    private Task<Reply> Refresh(string token) => app.Post("/v1/auth/refresh", json: new { refreshToken = token });

    private static string Field(Reply reply, string name) => reply.Json.GetProperty(name).GetString()!;

    private static void IsSession(Reply reply, string audience, string subject)
    {
        Assert.Equal(200, reply.Code);
        Assert.Equal(["accessToken", "expiresIn", "refreshToken", "tokenType"], JsonAssert.Keys(reply.Json));
        Assert.Equal("Bearer", Field(reply, "tokenType"));
        Assert.Equal(900, reply.Json.GetProperty("expiresIn").GetInt32());
        Assert.Matches(RefreshShape(), Field(reply, "refreshToken"));
        Assert.Equal("no-store", reply.Header("Cache-Control"));

        var access = new JsonWebTokenHandler().ReadJsonWebToken(Field(reply, "accessToken"));
        Assert.Equal("RS256", access.Alg);
        Assert.Equal([audience], access.Audiences);
        Assert.Equal(subject, access.Subject);
        Assert.Equal(900, (access.ValidTo - access.IssuedAt).TotalSeconds);
    }

    [Fact]
    public async Task AppleSignInCreatesTheCustomerAndASixtyDaySession()
    {
        var sub = NewSub();
        var reply = await AppleSignIn(sub);
        IsSession(reply, "joeyy-customer", $"apple:{sub}");

        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM customers WHERE subject = $1 AND last_sign_in_at IS NOT NULL", $"apple:{sub}"));
        Assert.Equal(60.0, await Db.Scalar<double>(
            "SELECT (extract(epoch FROM expires_at - created_at) / 86400)::float8 FROM auth_refresh_tokens WHERE subject = $1 AND audience = 'customer'", $"apple:{sub}"));

        // Signing in again finds the same account and starts a second, separate session.
        IsSession(await AppleSignIn(sub), "joeyy-customer", $"apple:{sub}");
        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM customers WHERE subject = $1", $"apple:{sub}"));
        Assert.Equal(2L, await Db.Scalar<long>("SELECT count(DISTINCT family_id) FROM auth_refresh_tokens WHERE subject = $1", $"apple:{sub}"));
    }

    [Fact]
    public async Task TheSamePersonAsCustomerAndPartnerHasTwoSeparateAccounts()
    {
        var sub = NewSub();
        IsSession(await AppleSignIn(sub, "customer"), "joeyy-customer", $"apple:{sub}");
        IsSession(await AppleSignIn(sub, "partner"), "joeyy-partner", $"apple:{sub}");
        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM customers WHERE subject = $1", $"apple:{sub}"));
        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM business_owners WHERE subject = $1", $"apple:{sub}"));

        // Google's ID for the same text is a different person.
        IsSession(await GoogleSignIn(sub), "joeyy-customer", $"google:{sub}");
    }

    [Theory]
    [InlineData("customer", "customers")]
    [InlineData("partner", "business_owners")]
    public async Task OnlyAVerifiedEmailIsSavedAndItIsKeptWhenALaterSignInHasNone(string role, string table)
    {
        var sub = NewSub();
        var subject = $"google:{sub}";
        var email = $"SELECT email FROM {table} WHERE subject = $1";

        await GoogleSignIn(sub, role, c => { c["email"] = "Diner@Example.COM"; c["email_verified"] = true; });
        Assert.Equal("diner@example.com", await Db.Scalar<string>(email, subject));

        await GoogleSignIn(sub, role);
        Assert.Equal("diner@example.com", await Db.Scalar<string>(email, subject));

        await GoogleSignIn(sub, role, c => { c["email"] = "someone.else@example.com"; c["email_verified"] = false; });
        Assert.Equal("diner@example.com", await Db.Scalar<string>(email, subject));

        await GoogleSignIn(sub, role, c => { c["email"] = "new@example.com"; c["email_verified"] = true; });
        Assert.Equal("new@example.com", await Db.Scalar<string>(email, subject));
    }

    [Fact]
    public async Task SignedInAndRefreshedTokensOpenOnlyTheirOwnSidesRoutes()
    {
        // Signed by /v1/auth, checked by the real bearer middleware (signature, issuer, audience, expiry).
        var customerSub = NewSub();
        var customer = await AppleSignIn(customerSub);
        var partnerSub = NewSub();
        var partner = await GoogleSignIn(partnerSub, "partner");
        var refreshed = await Refresh(Field(customer, "refreshToken"));

        foreach (var (reply, subject) in new[] { (customer, $"apple:{customerSub}"), (refreshed, $"apple:{customerSub}") })
        {
            var ok = await app.Get("/test/customer", Field(reply, "accessToken"));
            Assert.Equal(200, ok.Code);
            Assert.Equal(subject, Field(ok, "subject"));
            Assert.Equal(401, (await app.Get("/test/partner", Field(reply, "accessToken"))).Code);
        }

        var partnerOk = await app.Get("/test/partner", Field(partner, "accessToken"));
        Assert.Equal(200, partnerOk.Code);
        Assert.Equal($"google:{partnerSub}", Field(partnerOk, "subject"));
        Assert.Equal(401, (await app.Get("/test/customer", Field(partner, "accessToken"))).Code);
    }

    [Fact]
    public async Task RefreshRotatesTheTokenWithinItsFamilyAndKeepsTheSide()
    {
        var sub = NewSub();
        var first = await AppleSignIn(sub, "partner");
        var next = await Refresh(Field(first, "refreshToken"));
        IsSession(next, "joeyy-partner", $"apple:{sub}");
        Assert.NotEqual(Field(first, "refreshToken"), Field(next, "refreshToken"));

        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(DISTINCT family_id) FROM auth_refresh_tokens WHERE subject = $1", $"apple:{sub}"));
        Assert.Equal(1L, await Db.Scalar<long>("SELECT count(*) FROM auth_refresh_tokens WHERE subject = $1 AND used_at IS NOT NULL", $"apple:{sub}"));

        // The new one works in turn.
        IsSession(await Refresh(Field(next, "refreshToken")), "joeyy-partner", $"apple:{sub}");
    }

    [Fact]
    public async Task AReusedRefreshTokenSignsOutTheWholeFamilyAndLogsOnlyTheFamily()
    {
        var sub = NewSub();
        var first = await AppleSignIn(sub, change: c => { c["email"] = "private@example.com"; c["email_verified"] = "true"; });
        var stolen = Field(first, "refreshToken");
        var next = await Refresh(stolen);
        Assert.Equal(200, next.Code);

        var replay = await Refresh(stolen);
        Assert.Equal(401, replay.Code);
        Assert.Equal("unauthorized", Field(replay, "error"));
        // The newer token is dead too: one of the two holders stole it.
        Assert.Equal(401, (await Refresh(Field(next, "refreshToken"))).Code);
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM auth_refresh_tokens WHERE subject = $1 AND revoked_at IS NULL", $"apple:{sub}"));

        var family = await Db.Scalar<Guid>("SELECT family_id FROM auth_refresh_tokens WHERE subject = $1 LIMIT 1", $"apple:{sub}");
        var lines = logs.Lines.ToArray();
        Assert.Single(lines, line => line.Contains("Refresh token reused", StringComparison.Ordinal) && line.Contains(family.ToString(), StringComparison.Ordinal));
        foreach (var secret in new[] { stolen, Field(next, "refreshToken"), Field(first, "accessToken"), sub, "private@example.com", SignInKit.Nonce })
        {
            Assert.DoesNotContain(lines, line => line.Contains(secret, StringComparison.Ordinal));
        }
    }

    [Fact]
    public async Task SignOutEndsTheFamily()
    {
        var sub = NewSub();
        var first = await AppleSignIn(sub);
        var next = await Refresh(Field(first, "refreshToken"));

        var signOut = await app.Post("/v1/auth/sign-out", json: new { refreshToken = Field(first, "refreshToken") });
        Assert.Equal(204, signOut.Code);
        Assert.Equal("no-store", signOut.Header("Cache-Control"));
        Assert.Equal(401, (await Refresh(Field(next, "refreshToken"))).Code);
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM auth_refresh_tokens WHERE subject = $1 AND revoked_at IS NULL", $"apple:{sub}"));

        // A well-formed token nobody has still signs out quietly.
        Assert.Equal(204, (await app.Post("/v1/auth/sign-out", json: new { refreshToken = new string('A', 43) })).Code);
    }

    [Fact]
    public async Task UnknownAndExpiredRefreshTokensMeanSignInAgain()
    {
        Assert.Equal(401, (await Refresh(new string('A', 43))).Code);

        var reply = await AppleSignIn(NewSub());
        time.Advance(TimeSpan.FromDays(60) + TimeSpan.FromSeconds(1));
        var expired = await Refresh(Field(reply, "refreshToken"));
        Assert.Equal(401, expired.Code);
        Assert.Equal("unauthorized", Field(expired, "error"));
    }

    [Fact]
    public async Task CleanupDeletesOnlyRowsADayPastExpiry()
    {
        var now = DateTimeOffset.UtcNow;
        var oldToken = Guid.NewGuid();
        var recentToken = Guid.NewGuid();
        var liveToken = Guid.NewGuid();
        foreach (var (id, expires) in new[] { (oldToken, now.AddDays(-2)), (recentToken, now.AddHours(-1)), (liveToken, now.AddDays(1)) })
        {
            await Db.Execute(
                "INSERT INTO auth_refresh_tokens (id, family_id, token_hash, audience, subject, created_at, expires_at) VALUES ($1, $2, $3, 'customer', 'apple:cleanup', $4, $5)",
                id, Guid.NewGuid(), System.Security.Cryptography.RandomNumberGenerator.GetBytes(32), expires.AddDays(-60), expires);
        }

        string Target() => $"{Guid.NewGuid():N}{Guid.NewGuid():N}";
        var staleCode = Target();
        var stillLimitedCode = Target();
        var recentCode = Target();
        foreach (var (target, windowStarted, expires) in new[]
        {
            (staleCode, now.AddDays(-2), now.AddDays(-2)),
            (stillLimitedCode, now.AddDays(-2), now.AddMinutes(5)),
            (recentCode, now.AddHours(-1), now.AddHours(-1)),
        })
        {
            await Db.Execute(
                "INSERT INTO auth_codes (target_hash, channel, expires_at, sent_at, window_started_at, sends_in_window) VALUES ($1, 'email', $2, $3, $3, 1)",
                target, expires, windowStarted);
        }

        var (tokens, codes) = await SignInStore.PruneExpiredRecordsAsync(Db.Pool, now, CancellationToken.None);
        Assert.True(tokens >= 1 && codes >= 1);
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM auth_refresh_tokens WHERE id = $1", oldToken));
        Assert.Equal(2L, await Db.Scalar<long>("SELECT count(*) FROM auth_refresh_tokens WHERE id = ANY($1)", (object)new[] { recentToken, liveToken }));
        Assert.Equal(0L, await Db.Scalar<long>("SELECT count(*) FROM auth_codes WHERE target_hash = $1", staleCode));
        Assert.Equal(2L, await Db.Scalar<long>("SELECT count(*) FROM auth_codes WHERE target_hash = ANY($1)", (object)new[] { stillLimitedCode, recentCode }));
    }
}
