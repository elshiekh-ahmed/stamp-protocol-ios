using System.Net;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Joeyy.Api.Auth;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Tests;

public sealed class AuthTests
{
    private sealed class FakeTimeProvider(DateTimeOffset utcNow) : TimeProvider
    {
        public DateTimeOffset UtcNow { get; set; } = utcNow;
        public override DateTimeOffset GetUtcNow() => UtcNow;
    }

    private static readonly DateTimeOffset BaseTime = new(2026, 12, 2, 12, 0, 0, TimeSpan.Zero);

    private static async Task<WebApplication> StartAuthAppAsync(
        Dictionary<string, string?> settings,
        TimeProvider? clock = null,
        string? devKeyPath = null)
    {
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions { EnvironmentName = "Testing" });
        builder.Configuration.Sources.Clear();
        builder.Configuration.AddInMemoryCollection(settings);
        builder.WebHost.UseTestServer();
        builder.Logging.ClearProviders();

        if (clock is not null)
        {
            builder.Services.AddSingleton(clock);
        }

        builder.Services.AddJoeyyAuth(devKeyPath);

        var app = builder.Build();
        app.Use(async (context, next) =>
        {
            context.Response.Headers["x-request-id"] = Guid.NewGuid().ToString();
            await next(context);
        });
        app.UseAuthentication();
        app.UseAuthorization();
        app.MapJoeyyAuth();

        app.MapGet("/test/partner", (ClaimsPrincipal user) => Json.Send(new { subject = user.GetRequiredSubject() }))
            .RequireAuthorization(AuthPolicies.Partner);
        app.MapGet("/test/customer", (ClaimsPrincipal user) => Json.Send(new { subject = user.GetRequiredSubject() }))
            .RequireAuthorization(AuthPolicies.Customer);

        await app.StartAsync();
        return app;
    }

    private static Task<WebApplication> StartDevAppAsync(TimeProvider? clock = null, string? devKeyPath = null) =>
        StartAuthAppAsync(new() { ["Auth:Mode"] = "dev" }, clock, devKeyPath);

    private static async Task<Reply> SendAsync(HttpClient client, string path, string? authorizationHeader = null)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, path);
        if (authorizationHeader is not null)
        {
            request.Headers.TryAddWithoutValidation("Authorization", authorizationHeader);
        }

        var response = await client.SendAsync(request);
        return new Reply(response.StatusCode, await response.Content.ReadAsStringAsync(), response);
    }

    private static void AssertUnauthorized(Reply reply)
    {
        Assert.Equal(HttpStatusCode.Unauthorized, reply.Status);
        Assert.False(string.IsNullOrWhiteSpace(reply.Header("x-request-id")));
        JsonAssert.Equal(new { error = "unauthorized", message = "Sign in again." }, reply.Json);
    }

    private static string CreateCustomToken(
        TokenSigner signer,
        DateTimeOffset now,
        string? audience = AuthConfig.PartnerAudience,
        string? subject = "owner-auth",
        bool includeSubject = true,
        DateTime? expires = null,
        bool includeExpires = true,
        string? issuer = null,
        SigningCredentials? signingCredentials = null)
    {
        var handler = new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false };
        var claims = new Dictionary<string, object>();
        if (includeSubject)
        {
            claims[JwtRegisteredClaimNames.Sub] = subject!;
        }

        var descriptor = new SecurityTokenDescriptor
        {
            TokenType = "at+jwt",
            Issuer = issuer ?? signer.Issuer,
            Audience = audience,
            Claims = claims,
            IssuedAt = now.UtcDateTime,
            Expires = includeExpires ? (expires ?? now.UtcDateTime.AddMinutes(15)) : null,
            SigningCredentials = signingCredentials ?? signer.SigningCredentials,
        };
        return handler.CreateToken(descriptor);
    }

    [Fact]
    public async Task SignProducesValidPartnerAndCustomerTokensVerifiedByBearerMiddleware()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartDevAppAsync(clock);
        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        var partnerToken = signer.Sign(AuthAudience.Partner, "google:owner-1");
        var partnerToken2 = signer.Sign(AuthAudience.Partner, "google:owner-1");
        var customerToken = signer.Sign(AuthAudience.Customer, "email:cust-1", TimeSpan.FromHours(1));

        var reader = new JsonWebTokenHandler();
        var parsedPartner = reader.ReadJsonWebToken(partnerToken);
        Assert.Equal("at+jwt", parsedPartner.Typ);
        Assert.NotEqual(parsedPartner.Id, reader.ReadJsonWebToken(partnerToken2).Id);

        var partnerOk = await SendAsync(client, "/test/partner", $"Bearer {partnerToken}");
        Assert.Equal(HttpStatusCode.OK, partnerOk.Status);
        Assert.False(string.IsNullOrWhiteSpace(partnerOk.Header("x-request-id")));
        JsonAssert.Equal(new { subject = "google:owner-1" }, partnerOk.Json);

        var customerOk = await SendAsync(client, "/test/customer", $"Bearer {customerToken}");
        Assert.Equal(HttpStatusCode.OK, customerOk.Status);
        JsonAssert.Equal(new { subject = "email:cust-1" }, customerOk.Json);

        await app.StopAsync();
    }

    [Fact]
    public async Task JwksEndpointPublishesOnlyPublicKeyWithCacheControlAndVerifiesSignedTokens()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartAuthAppAsync(
            new()
            {
                ["Auth:Mode"] = "live",
                ["Auth:Issuer"] = "https://api.joeyy.example",
                ["Auth:SigningKey"] = TokenSigner.GeneratePrivateRsaJwkJson("jwks-test-kid"),
            },
            clock);

        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        var jwksReply = await SendAsync(client, "/.well-known/jwks.json");
        Assert.Equal(HttpStatusCode.OK, jwksReply.Status);
        Assert.False(string.IsNullOrWhiteSpace(jwksReply.Header("x-request-id")));
        Assert.Equal("public, max-age=3600", jwksReply.Header("Cache-Control"));

        var keys = jwksReply.Json.GetProperty("keys");
        Assert.Equal(1, keys.GetArrayLength());
        var key = keys[0];

        Assert.Equal(["alg", "e", "kid", "kty", "n", "use"], JsonAssert.Keys(key));
        Assert.Equal("RSA", key.GetProperty("kty").GetString());
        Assert.Equal("RS256", key.GetProperty("alg").GetString());
        Assert.Equal("sig", key.GetProperty("use").GetString());
        Assert.Equal("jwks-test-kid", key.GetProperty("kid").GetString());
        Assert.False(string.IsNullOrWhiteSpace(key.GetProperty("n").GetString()));
        Assert.False(string.IsNullOrWhiteSpace(key.GetProperty("e").GetString()));

        var token = signer.Sign(AuthAudience.Partner, "owner-jwks");
        var jwks = new JsonWebKeySet(jwksReply.Body);
        var validation = await new JsonWebTokenHandler().ValidateTokenAsync(token, new TokenValidationParameters
        {
            ValidateIssuerSigningKey = true,
            IssuerSigningKeys = jwks.GetSigningKeys(),
            ValidateIssuer = true,
            ValidIssuer = "https://api.joeyy.example",
            ValidateAudience = true,
            ValidAudience = AuthConfig.PartnerAudience,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
            ValidateLifetime = false, // ClockSkew and expiry are verified by ClockSkewAllowsUpTo30SecondsPastExpiryAndRejectsAt31Seconds.
        });
        Assert.True(validation.IsValid, validation.Exception?.Message);

        await app.StopAsync();
    }

    [Fact]
    public async Task DevKeyPersistenceCreatesAndReusesSigningKeyAcrossRestarts()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"joeyy-dev-key-{Guid.NewGuid():N}");
        var keyPath = Path.Combine(tempDir, "signing-key.json");
        var clock = new FakeTimeProvider(BaseTime);

        try
        {
            string firstKid;
            string firstJwksBody;
            string tokenFromFirstRun;

            await using (var firstApp = await StartDevAppAsync(clock, keyPath))
            {
                var firstSigner = firstApp.Services.GetRequiredService<TokenSigner>();
                firstKid = firstSigner.KeyId;
                tokenFromFirstRun = firstSigner.Sign(AuthAudience.Partner, "persisted-owner");

                using var firstClient = firstApp.GetTestClient();
                firstJwksBody = (await SendAsync(firstClient, "/.well-known/jwks.json")).Body;
                await firstApp.StopAsync();
            }

            Assert.True(File.Exists(keyPath));
            if (!OperatingSystem.IsWindows())
            {
                Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(keyPath));
            }

            await using (var secondApp = await StartDevAppAsync(clock, keyPath))
            {
                Assert.Equal(firstKid, secondApp.Services.GetRequiredService<TokenSigner>().KeyId);

                using var secondClient = secondApp.GetTestClient();
                var secondJwks = await SendAsync(secondClient, "/.well-known/jwks.json");
                JsonAssert.Equal(JsonDocument.Parse(firstJwksBody).RootElement, secondJwks.Json);

                var reply = await SendAsync(secondClient, "/test/partner", $"Bearer {tokenFromFirstRun}");
                Assert.Equal(HttpStatusCode.OK, reply.Status);
                JsonAssert.Equal(new { subject = "persisted-owner" }, reply.Json);

                await secondApp.StopAsync();
            }
        }
        finally
        {
            if (Directory.Exists(tempDir))
            {
                Directory.Delete(tempDir, recursive: true);
            }
        }
    }

    [Fact]
    public async Task DualAudienceIsolationRejectsCrossSideTokensWith401()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartDevAppAsync(clock);
        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        var customerToken = signer.Sign(AuthAudience.Customer, "user-1");
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {customerToken}"));

        var partnerToken = signer.Sign(AuthAudience.Partner, "user-1");
        AssertUnauthorized(await SendAsync(client, "/test/customer", $"Bearer {partnerToken}"));

        await app.StopAsync();
    }

    [Fact]
    public async Task MissingMalformedAndWrongSchemeAuthorizationHeadersReturn401Json()
    {
        await using var app = await StartDevAppAsync();
        using var client = app.GetTestClient();

        AssertUnauthorized(await SendAsync(client, "/test/partner"));
        AssertUnauthorized(await SendAsync(client, "/test/partner", "Basic abc"));
        AssertUnauthorized(await SendAsync(client, "/test/partner", "Bearer not-a-jwt"));

        var emptyBearer = await app.GetTestServer().SendAsync(context =>
        {
            context.Request.Method = "GET";
            context.Request.Path = "/test/partner";
            context.Request.Headers.Authorization = "Bearer ";
        });
        var body = await new StreamReader(emptyBearer.Response.Body).ReadToEndAsync();
        Assert.Equal(401, emptyBearer.Response.StatusCode);
        JsonAssert.Equal(new { error = "unauthorized", message = "Sign in again." }, JsonDocument.Parse(body).RootElement);

        await app.StopAsync();
    }

    [Fact]
    public async Task ForgedKeyWrongIssuerAndSymmetricHs256TokensAreRejected()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartDevAppAsync(clock);
        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        using var strangerRsa = RSA.Create(2048);
        var forgedCreds = new SigningCredentials(new RsaSecurityKey(strangerRsa) { KeyId = "stranger" }, SecurityAlgorithms.RsaSha256);
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, signingCredentials: forgedCreds)}"));

        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, issuer: "https://evil.example")}"));

        var hmacKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(new string('s', 64)));
        var hs256Creds = new SigningCredentials(hmacKey, SecurityAlgorithms.HmacSha256);
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, signingCredentials: hs256Creds)}"));

        await app.StopAsync();
    }

    [Fact]
    public async Task MissingInvalidAndOversizedSubjectOrMissingExpAreRejected()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartDevAppAsync(clock);
        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, includeExpires: false)}"));
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, includeSubject: false)}"));
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, subject: "")}"));
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, subject: new string('a', 256))}"));

        var maxSub = new string('a', 255);
        var maxReply = await SendAsync(client, "/test/partner", $"Bearer {CreateCustomToken(signer, BaseTime, subject: maxSub)}");
        Assert.Equal(HttpStatusCode.OK, maxReply.Status);
        JsonAssert.Equal(new { subject = maxSub }, maxReply.Json);

        await app.StopAsync();
    }

    [Fact]
    public async Task ClockSkewAllowsUpTo30SecondsPastExpiryAndRejectsAt31Seconds()
    {
        var clock = new FakeTimeProvider(BaseTime);
        await using var app = await StartDevAppAsync(clock);
        var signer = app.Services.GetRequiredService<TokenSigner>();
        using var client = app.GetTestClient();

        var token = signer.Sign(AuthAudience.Partner, "owner-auth");

        clock.UtcNow = BaseTime.AddMinutes(15).AddSeconds(20);
        var withinSkew = await SendAsync(client, "/test/partner", $"Bearer {token}");
        Assert.Equal(HttpStatusCode.OK, withinSkew.Status);

        clock.UtcNow = BaseTime.AddMinutes(15).AddSeconds(31);
        AssertUnauthorized(await SendAsync(client, "/test/partner", $"Bearer {token}"));

        await app.StopAsync();
    }
}
