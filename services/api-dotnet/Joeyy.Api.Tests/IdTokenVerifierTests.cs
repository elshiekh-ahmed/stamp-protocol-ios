using System.Security.Cryptography;
using System.Text;
using Joeyy.Api.Identity;
using Joeyy.Api.Tests.Support;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Tests;

/// <summary>Apple and Google ID tokens. The same rules as services/api/src/identity.ts. Needs no database.</summary>
public sealed class IdTokenVerifierTests : IDisposable
{
    private const string AppleAudience = "com.joeyy.customer";
    private const string GoogleAudience = "test-ios.apps.googleusercontent.com";
    private const string Nonce = "a-random-nonce-made-by-the-app";
    private static readonly string HashedNonce = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(Nonce)));

    private readonly FakeIdentityProvider apple = new("https://appleid.apple.com", AppleAudience);
    private readonly FakeIdentityProvider google = new("https://accounts.google.com", GoogleAudience);
    private readonly CapturingLogs logs = new();
    private readonly List<ServiceProvider> containers = [];
    private readonly IIdTokenVerifier verifier;

    public IdTokenVerifierTests() => verifier = Verifier(AppleAudience, GoogleAudience);

    public void Dispose()
    {
        containers.ForEach(container => container.Dispose());
        apple.Dispose();
        google.Dispose();
    }

    /// <summary>Built through the real registration; only the network is replaced.</summary>
    private ServiceProvider Container(string? appleAudiences, string? googleClientIds)
    {
        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["APPLE_AUDIENCES"] = appleAudiences, ["GOOGLE_CLIENT_IDS"] = googleClientIds,
        }).Build());
        services.AddLogging(logging => logging.SetMinimumLevel(LogLevel.Trace).AddProvider(logs));
        services.AddIdTokenVerification();
        services.AddHttpClient(OidcIdTokenVerifier.HttpClientName).ConfigurePrimaryHttpMessageHandler(() => new FakeIdentityNetwork(apple, google));
        var container = services.BuildServiceProvider(validateScopes: true);
        containers.Add(container);
        return container;
    }

    private IIdTokenVerifier Verifier(string? appleAudiences, string? googleClientIds) =>
        Container(appleAudiences, googleClientIds).GetRequiredService<IIdTokenVerifier>();

    private Task<IdTokenResult> Apple(string token, string nonce = Nonce) => verifier.VerifyAsync(IdentityProvider.Apple, token, nonce);
    private Task<IdTokenResult> Google(string token, string nonce = Nonce) => verifier.VerifyAsync(IdentityProvider.Google, token, nonce);

    private static void Rejected(IdTokenResult result, IdTokenFailure failure = IdTokenFailure.InvalidToken)
    {
        Assert.False(result.Succeeded);
        Assert.Null(result.Identity);
        Assert.Equal(failure, result.Failure);
    }

    [Fact]
    public async Task AcceptsBothProvidersAndBuildsTheSubjectsExistingAccountsUse()
    {
        var fromApple = await Apple(apple.Sign(apple.Claims(HashedNonce, "001234.abcDEF.0001")));
        Assert.True(fromApple.Succeeded);
        Assert.Null(fromApple.Failure);
        Assert.Equal(new VerifiedIdentity(IdentityProvider.Apple, "001234.abcDEF.0001", null), fromApple.Identity);
        Assert.Equal("apple:001234.abcDEF.0001", fromApple.Identity.Subject);

        var fromGoogle = await Google(google.Sign(google.Claims(Nonce, "1099")));
        Assert.Equal("google:1099", fromGoogle.Identity?.Subject);
    }

    [Fact]
    public async Task TheNonceMustBelongToThisSignIn()
    {
        Rejected(await Apple(apple.Sign(apple.Claims(Nonce)))); // Apple's must be the hash
        Rejected(await Apple(apple.Sign(apple.Claims(HashedNonce.ToUpperInvariant()))));
        Rejected(await Apple(apple.Sign(apple.Claims(HashedNonce)), "another-sign-in-attempt"));
        Rejected(await Google(google.Sign(google.Claims(HashedNonce)))); // Google's must be the nonce itself
        Rejected(await Google(google.Sign(google.Claims(Nonce)), "another-sign-in-attempt"));
    }

    [Theory]
    [InlineData("")]
    [InlineData(" ")]
    public async Task ABlankNonceNeverMatchesEvenATokenMadeWithTheSameBlankNonce(string blank)
    {
        var hashed = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(blank)));
        Rejected(await Google(google.Sign(google.Claims(blank)), blank));
        Rejected(await Apple(apple.Sign(apple.Claims(hashed)), blank));
    }

    public static TheoryData<string, object?> BadClaims => new()
    {
        { "aud", "com.someone.else" }, { "aud", GoogleAudience }, { "aud", "" }, { "aud", null },
        { "iss", "https://evil.example" }, { "iss", "https://accounts.google.com" }, { "iss", "https://appleid.apple.com/" }, { "iss", null },
        { "sub", "" }, { "sub", new string('x', 201) }, { "sub", 12345 }, { "sub", null },
        { "nonce", "" }, { "nonce", 12345 }, { "nonce", null },
        { "iat", "yesterday" }, { "iat", null },
        { "exp", null },
    };

    [Theory, MemberData(nameof(BadClaims))]
    public async Task RejectsAWrongOrMissingClaim(string claim, object? value)
    {
        var claims = apple.Claims(HashedNonce);
        if (value is null) claims.Remove(claim);
        else claims[claim] = value;
        Rejected(await Apple(apple.Sign(claims)));
    }

    [Theory]
    [InlineData(-9 * 60, 3600, true)]
    [InlineData(-10 * 60 - 20, 3600, true)] // inside the 30 seconds allowed for clock differences
    [InlineData(-10 * 60 - 45, 3600, false)]
    [InlineData(-20 * 60, 3600, false)]
    [InlineData(20, 3600, true)]
    [InlineData(60, 3600, false)] // made in the future
    [InlineData(-120, -15, true)]
    [InlineData(-120, -60, false)] // expired
    public async Task TokensMustBeFresh(int issuedSecondsFromNow, int expiresSecondsFromNow, bool accepted)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var claims = apple.Claims(HashedNonce);
        claims["iat"] = now + issuedSecondsFromNow;
        claims["exp"] = now + expiresSecondsFromNow;
        Assert.Equal(accepted, (await Apple(apple.Sign(claims))).Succeeded);
    }

    [Fact]
    public async Task RejectsForgedTokens()
    {
        var claims = apple.Claims(HashedNonce);
        var genuine = apple.Sign(claims);
        Assert.True((await Apple(genuine)).Succeeded);

        Rejected(await Apple(google.Sign(claims))); // the right claims and key name, signed by someone else
        Rejected(await Apple(apple.SignWithNothing(claims)));
        Rejected(await Apple(apple.SignWithPublicKeyAsSecret(claims)));
        var parts = genuine.Split('.');
        var changed = apple.Sign(apple.Claims(HashedNonce, "someone-else")).Split('.')[1];
        Rejected(await Apple($"{parts[0]}.{changed}.{parts[2]}"));
        Rejected(await Apple($"{parts[0]}.{parts[1]}."));
        foreach (var garbage in new[] { "", " ", "not-a-token", "a.b.c", "..", new string('x', 8192) }) Rejected(await Apple(garbage));
    }

    [Fact]
    public async Task AProvidersTokenOnlyWorksForThatProvider()
    {
        Rejected(await Google(apple.Sign(apple.Claims(HashedNonce))));
        Rejected(await Apple(google.Sign(google.Claims(HashedNonce))));
    }

    [Fact]
    public async Task AcceptsBothGoogleIssuersAndEveryConfiguredClient()
    {
        var claims = google.Claims(Nonce);
        claims["iss"] = "accounts.google.com";
        Assert.True((await Google(google.Sign(claims))).Succeeded);

        var two = Verifier(null, $" {GoogleAudience} , web.apps.googleusercontent.com,");
        foreach (var (audience, accepted) in new[] { (GoogleAudience, true), ("web.apps.googleusercontent.com", true), ("other.apps.googleusercontent.com", false) })
        {
            claims["aud"] = audience;
            Assert.Equal(accepted, (await two.VerifyAsync(IdentityProvider.Google, google.Sign(claims), Nonce)).Succeeded);
        }
    }

    [Theory]
    [InlineData(" Pat@Gmail.com ", true, "pat@gmail.com")]
    [InlineData("pat@privaterelay.appleid.com", "true", "pat@privaterelay.appleid.com")] // Apple sends text
    [InlineData("pat@gmail.com", false, null)]
    [InlineData("pat@gmail.com", "false", null)]
    [InlineData("pat@gmail.com", 1, null)]
    [InlineData("pat@gmail.com", null, null)]
    [InlineData("not an address", true, null)]
    [InlineData(42, true, null)]
    [InlineData(null, true, null)]
    public async Task KeepsOnlyAVerifiedEmailAndNeverFailsBecauseOfIt(object? email, object? verified, string? expected)
    {
        var claims = google.Claims(Nonce);
        if (email is not null) claims["email"] = email;
        if (verified is not null) claims["email_verified"] = verified;
        var result = await Google(google.Sign(claims));
        Assert.True(result.Succeeded);
        Assert.Equal(expected, result.Identity.Email);
    }

    [Fact]
    public async Task DropsAnEmailLongerThanTheDatabaseAllows()
    {
        var claims = google.Claims(Nonce);
        claims["email_verified"] = true;
        claims["email"] = new string('a', 248) + "@b.com"; // 254
        Assert.NotNull((await Google(google.Sign(claims))).Identity?.Email);
        claims["email"] = new string('a', 249) + "@b.com";
        var result = await Google(google.Sign(claims));
        Assert.True(result.Succeeded);
        Assert.Null(result.Identity.Email);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData(" , ")]
    public async Task AProviderWithNoClientIdsIsOffAndDownloadsNothing(string? setting)
    {
        var off = Verifier(setting, GoogleAudience);
        Assert.False(off.IsConfigured(IdentityProvider.Apple));
        Assert.True(off.IsConfigured(IdentityProvider.Google));
        Rejected(await off.VerifyAsync(IdentityProvider.Apple, apple.Sign(apple.Claims(HashedNonce)), Nonce), IdTokenFailure.NotConfigured);
        Assert.Equal(0, apple.KeyDownloads);
    }

    [Fact]
    public async Task DownloadsTheKeysOnceForManySignIns()
    {
        var token = apple.Sign(apple.Claims(HashedNonce));
        var results = await Task.WhenAll(Enumerable.Range(0, 25).Select(_ => Task.Run(() => Apple(token))));
        Assert.All(results, result => Assert.True(result.Succeeded));
        Assert.Equal(1, apple.KeyDownloads);
    }

    /// <summary>Nothing in our code sets it, so this checks it comes from runtimeconfig.json (Directory.Build.props),
    /// before any token handler could make the library cache it as off.</summary>
    [Fact]
    public void TheSwitchThatMakesKeyRefreshesWaitIsOnFromStartup() =>
        Assert.True(AppContext.TryGetSwitch("Switch.Microsoft.IdentityModel.UpdateConfigAsBlocking", out var on) && on);

    [Fact]
    public async Task PicksUpARotatedKeyOnTheFirstSignInThatUsesIt()
    {
        Assert.True((await Apple(apple.Sign(apple.Claims(HashedNonce)))).Succeeded);
        apple.RotateKey();
        Assert.True((await Apple(apple.Sign(apple.Claims(HashedNonce)))).Succeeded);
        Assert.Equal(2, apple.KeyDownloads);
    }

    [Fact]
    public async Task MadeUpKeyNamesCannotMakeUsFloodTheProvider()
    {
        Assert.True((await Apple(apple.Sign(apple.Claims(HashedNonce)))).Succeeded);
        for (var i = 0; i < 20; i++) Rejected(await Apple(apple.Sign(apple.Claims(HashedNonce), keyId: $"made-up-{i}")));
        Assert.InRange(apple.KeyDownloads, 1, 2);
        Assert.True((await Apple(apple.Sign(apple.Claims(HashedNonce)))).Succeeded);
    }

    [Fact]
    public async Task AnOutageIsNotABadTokenAndRecovers()
    {
        var token = apple.Sign(apple.Claims(HashedNonce));
        apple.Down = true;
        Rejected(await Apple(token), IdTokenFailure.KeysUnavailable);
        Assert.True((await Google(google.Sign(google.Claims(Nonce)))).Succeeded);
        apple.Down = false;
        Assert.True((await Apple(token)).Succeeded);
        // Keys we already have keep working through an outage, even after a token made us try to refresh them.
        apple.Down = true;
        Assert.True((await Apple(token)).Succeeded);
        var before = apple.Requests;
        for (var i = 0; i < 20; i++) Rejected(await Apple(apple.Sign(apple.Claims(HashedNonce), keyId: $"made-up-{i}")));
        Assert.True((await Apple(token)).Succeeded);
        Assert.InRange(apple.Requests - before, 1, 5);
    }

    [Fact]
    public async Task CancellingIsNotReportedAsABadToken()
    {
        using var cancelled = new CancellationTokenSource();
        await cancelled.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            verifier.VerifyAsync(IdentityProvider.Apple, apple.Sign(apple.Claims(HashedNonce)), Nonce, cancelled.Token));
    }

    [Fact]
    public async Task LogsNeverContainTheTokenOrThePerson()
    {
        var claims = apple.Claims(HashedNonce, "private-user-id");
        claims["email"] = "private@example.com";
        claims["email_verified"] = true;
        var good = apple.Sign(claims);
        var identity = (await Apple(good)).Identity!;
        await Apple(good, "wrong-private-nonce");
        claims["aud"] = "com.private.audience";
        var bad = apple.Sign(claims);
        await Apple(bad);
        await Apple(apple.Sign(claims, keyId: "unknown"));

        var written = string.Join('\n', logs.Lines) + identity;
        Assert.Contains("Apple ID token rejected: WrongNonce.", written);
        Assert.Contains("Apple ID token rejected: SecurityTokenInvalidAudienceException.", written);
        foreach (var secret in new[] { good, good.Split('.')[1], bad.Split('.')[1], "private", Nonce, HashedNonce }) Assert.DoesNotContain(secret, written);
    }

    [Theory]
    [InlineData("com.joeyy.customer;com.joeyy.web", null, "APPLE_AUDIENCES")]
    [InlineData("joeyy", null, "APPLE_AUDIENCES")]
    [InlineData(null, "461007702405-abc", "GOOGLE_CLIENT_IDS")]
    [InlineData(null, "https://x.apps.googleusercontent.com", "GOOGLE_CLIENT_IDS")]
    public void MistypedSettingsFailTheStartupCheck(string? appleAudiences, string? googleClientIds, string setting)
    {
        var container = Container(appleAudiences, googleClientIds);
        var error = Assert.Throws<OptionsValidationException>(() => container.GetRequiredService<IStartupValidator>().Validate());
        Assert.Contains(setting, error.Message);
    }
}
