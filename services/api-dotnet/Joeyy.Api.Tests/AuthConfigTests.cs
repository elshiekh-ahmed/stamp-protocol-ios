using System.Text.Json.Nodes;
using Joeyy.Api.Auth;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Tests;

public sealed class AuthConfigTests
{
    private static async Task<WebApplication> StartWithConfigAsync(Dictionary<string, string?> settings)
    {
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions { EnvironmentName = "Testing" });
        builder.Configuration.Sources.Clear();
        builder.Configuration.AddInMemoryCollection(settings);
        builder.WebHost.UseTestServer();
        builder.Logging.ClearProviders();
        builder.Services.AddJoeyyAuth();

        var app = builder.Build();
        try
        {
            await app.StartAsync();
            return app;
        }
        catch
        {
            await app.DisposeAsync();
            throw;
        }
    }

    private static async Task<string> AssertStartupFailsAsync(Dictionary<string, string?> settings)
    {
        var exception = await Assert.ThrowsAsync<OptionsValidationException>(() => StartWithConfigAsync(settings));
        return exception.Message;
    }

    [Fact]
    public async Task MissingModeDefaultsToLiveAndFailsFastWithoutLiveSecrets()
    {
        var message = await AssertStartupFailsAsync([]);
        Assert.Contains("AUTH_MODE=live needs", message);
        Assert.Contains("AUTH_ISSUER", message);
        Assert.Contains("AUTH_SIGNING_KEY", message);
    }

    [Fact]
    public async Task RemovedOidcAndUnknownModesAreRejected()
    {
        var oidcMessage = await AssertStartupFailsAsync(new() { ["AUTH_MODE"] = "oidc" });
        Assert.Contains("removed", oidcMessage);

        var unknownMessage = await AssertStartupFailsAsync(new() { ["AUTH_MODE"] = "magic" });
        Assert.Contains("\"live\" or \"dev\"", unknownMessage);
    }

    [Fact]
    public async Task DevModeIsRefusedWhenNodeEnvIsProduction()
    {
        var message = await AssertStartupFailsAsync(new()
        {
            ["AUTH_MODE"] = "dev",
            ["NODE_ENV"] = "production",
        });
        Assert.Contains("not allowed when NODE_ENV=production", message);
    }

    [Fact]
    public async Task DevModeStartsWithoutSecretsAndUsesDevIssuer()
    {
        foreach (var nodeEnv in new string?[] { null, "development", "test" })
        {
            var settings = new Dictionary<string, string?> { ["AUTH_MODE"] = "dev" };
            if (nodeEnv is not null) settings["NODE_ENV"] = nodeEnv;

            await using var app = await StartWithConfigAsync(settings);
            var signer = app.Services.GetRequiredService<TokenSigner>();
            Assert.Equal(AuthConfig.DevIssuer, signer.Issuer);
            Assert.NotNull(signer.VerificationKey);
            await app.StopAsync();
        }
    }

    [Fact]
    public async Task LiveModeValidatesIssuerAndSigningKeyWithoutLeakingSecretValues()
    {
        var privateJwk = TokenSigner.GeneratePrivateRsaJwkJson();
        var parsed = JsonNode.Parse(privateJwk)!.AsObject();
        var secretD = parsed["d"]!.GetValue<string>();
        var publicOnly = parsed.DeepClone().AsObject();
        foreach (var secretField in new[] { "d", "p", "q", "dp", "dq", "qi" })
        {
            publicOnly.Remove(secretField);
        }

        var httpIssuerMessage = await AssertStartupFailsAsync(new()
        {
            ["AUTH_MODE"] = "live",
            ["AUTH_ISSUER"] = "http://api.joeyy.example",
            ["AUTH_SIGNING_KEY"] = privateJwk,
        });
        Assert.Contains("https://", httpIssuerMessage);
        Assert.DoesNotContain(secretD, httpIssuerMessage);

        foreach (var badKey in new[] { "not-json", publicOnly.ToJsonString() })
        {
            var badKeyMessage = await AssertStartupFailsAsync(new()
            {
                ["AUTH_MODE"] = "live",
                ["AUTH_ISSUER"] = "https://api.joeyy.example",
                ["AUTH_SIGNING_KEY"] = badKey,
            });
            Assert.Contains("private RSA JWK", badKeyMessage);
            Assert.DoesNotContain(secretD, badKeyMessage);
        }
    }

    [Fact]
    public async Task LiveModeSucceedsWithAuthSectionAndEnvVariableBindings()
    {
        var privateJwk = TokenSigner.GeneratePrivateRsaJwkJson("live-key-1");

        await using (var fromEnv = await StartWithConfigAsync(new()
        {
            ["AUTH_MODE"] = "live",
            ["AUTH_ISSUER"] = "https://api.joeyy.example",
            ["AUTH_SIGNING_KEY"] = privateJwk,
        }))
        {
            var signer = fromEnv.Services.GetRequiredService<TokenSigner>();
            Assert.Equal("https://api.joeyy.example", signer.Issuer);
            Assert.Equal("live-key-1", signer.KeyId);
            await fromEnv.StopAsync();
        }

        await using (var fromSection = await StartWithConfigAsync(new()
        {
            ["Auth:Mode"] = "live",
            ["Auth:Issuer"] = "https://section.joeyy.example",
            ["Auth:SigningKey"] = privateJwk,
        }))
        {
            var signer = fromSection.Services.GetRequiredService<TokenSigner>();
            Assert.Equal("https://section.joeyy.example", signer.Issuer);
            Assert.Equal("live-key-1", signer.KeyId);
            await fromSection.StopAsync();
        }
    }
}
