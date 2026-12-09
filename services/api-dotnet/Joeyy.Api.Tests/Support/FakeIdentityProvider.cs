using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Tests.Support;

/// <summary>
/// Stands in for Apple or Google: signs ID tokens with its own key and publishes that key at the provider's real
/// addresses, so the verifier's own download and caching code runs without the internet.
/// </summary>
public sealed class FakeIdentityProvider(string issuer, string audience) : IDisposable
{
    private RSA key = RSA.Create(2048);
    private int generation = 1;
    private string KeyId => $"key-{generation}";

    public string Issuer { get; } = issuer;
    public bool Down { get; set; }
    public int Requests { get; private set; }
    public int KeyDownloads { get; private set; }

    /// <summary>Starts signing with a new key and stops publishing the old one.</summary>
    public void RotateKey()
    {
        key.Dispose();
        key = RSA.Create(2048);
        generation++;
    }

    /// <summary>Valid claims for right now. Tests change or remove what they are about.</summary>
    public Dictionary<string, object?> Claims(string nonce, string sub = "user-1")
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        return new() { ["iss"] = Issuer, ["aud"] = audience, ["sub"] = sub, ["nonce"] = nonce, ["iat"] = now, ["exp"] = now + 3600 };
    }

    public string Sign(Dictionary<string, object?> claims, string? keyId = null)
    {
        var unsigned = Unsigned(new { alg = "RS256", kid = keyId ?? KeyId }, claims);
        return $"{unsigned}.{Base64UrlEncoder.Encode(key.SignData(Encoding.ASCII.GetBytes(unsigned), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))}";
    }

    /// <summary>A forgery: the header says there is no signature.</summary>
    public string SignWithNothing(Dictionary<string, object?> claims) => $"{Unsigned(new { alg = "none", kid = KeyId }, claims)}.";

    /// <summary>A classic forgery: HS256, using the provider's public key (which anyone has) as the shared secret.</summary>
    public string SignWithPublicKeyAsSecret(Dictionary<string, object?> claims)
    {
        var unsigned = Unsigned(new { alg = "HS256", kid = KeyId }, claims);
        var secret = Encoding.ASCII.GetBytes(key.ExportSubjectPublicKeyInfoPem());
        return $"{unsigned}.{Base64UrlEncoder.Encode(HMACSHA256.HashData(secret, Encoding.ASCII.GetBytes(unsigned)))}";
    }

    private static string Unsigned(object header, object claims) =>
        $"{Base64UrlEncoder.Encode(JsonSerializer.Serialize(header))}.{Base64UrlEncoder.Encode(JsonSerializer.Serialize(claims))}";

    internal HttpResponseMessage Answer(Uri address)
    {
        Requests++;
        if (Down) return new(HttpStatusCode.ServiceUnavailable) { Content = new StringContent("") };
        object? body = null;
        if (address.AbsolutePath == "/.well-known/openid-configuration") body = new { issuer = Issuer, jwks_uri = $"{Issuer}/keys" };
        if (address.AbsolutePath == "/keys")
        {
            KeyDownloads++;
            var parameters = key.ExportParameters(false);
            body = new
            {
                keys = new[]
                {
                    new { kty = "RSA", use = "sig", alg = "RS256", kid = KeyId, n = Base64UrlEncoder.Encode(parameters.Modulus!), e = Base64UrlEncoder.Encode(parameters.Exponent!) },
                },
            };
        }
        return body is null
            ? new(HttpStatusCode.NotFound) { Content = new StringContent("") }
            : new(HttpStatusCode.OK) { Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json") };
    }

    public void Dispose() => key.Dispose();
}

/// <summary>The "internet" for these tests: only the given providers exist.</summary>
public sealed class FakeIdentityNetwork(params FakeIdentityProvider[] providers) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var address = request.RequestUri!;
        var provider = providers.SingleOrDefault(item => item.Issuer == address.GetLeftPart(UriPartial.Authority))
            ?? throw new HttpRequestException($"Unexpected address: {address}");
        return Task.FromResult(provider.Answer(address));
    }
}
