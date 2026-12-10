using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Auth;

/// <summary>The two sides of the app. A token issued for one side is never accepted by the other.</summary>
public enum AuthAudience
{
    Partner,
    Customer,
}

/// <summary>Public-only RSA JWK fields published at /.well-known/jwks.json (never private key material).</summary>
public sealed record PublicJwk(
    [property: JsonPropertyName("kty")] string Kty,
    [property: JsonPropertyName("n")] string N,
    [property: JsonPropertyName("e")] string E,
    [property: JsonPropertyName("kid")] string Kid,
    [property: JsonPropertyName("alg")] string Alg,
    [property: JsonPropertyName("use")] string Use);

/// <summary>JSON Web Key Set payload returned by /.well-known/jwks.json.</summary>
public sealed record JwksDocument(
    [property: JsonPropertyName("keys")] IReadOnlyList<PublicJwk> Keys);

/// <summary>
/// Manages the server's RSA signing key, signs short-lived RS256 access tokens, and exposes the
/// public-only verification key and JWKS document.
/// </summary>
public sealed class TokenSigner : IDisposable
{
    public static readonly TimeSpan DefaultAccessTokenLifetime = TimeSpan.FromMinutes(15);
    private const string InvalidJwkMessage = "AUTH_SIGNING_KEY must be a private RSA JWK in JSON with a kid.";

    private readonly RSA signingRsa;
    private readonly RSA verificationRsa;
    private readonly TimeProvider timeProvider;
    private readonly JsonWebTokenHandler tokenHandler = new() { SetDefaultTimesOnTokenCreation = false };

    public string Issuer { get; }
    public string KeyId { get; }
    public RsaSecurityKey VerificationKey { get; }
    public JwksDocument Jwks { get; }
    internal SigningCredentials SigningCredentials { get; }

    public TokenSigner(IOptions<AuthConfig> options, TimeProvider timeProvider, string? devKeyPath = null)
    {
        this.timeProvider = timeProvider;
        var auth = options.Value;
        Issuer = auth.EffectiveIssuer;

        (signingRsa, KeyId) = !string.IsNullOrWhiteSpace(auth.SigningKey)
            ? ImportValidatedKey(auth.SigningKey)
            : LoadOrCreateDevKey(devKeyPath);

        // JwtBearer verification holds only public parameters (never private key material).
        var publicParameters = signingRsa.ExportParameters(includePrivateParameters: false);
        verificationRsa = RSA.Create();
        verificationRsa.ImportParameters(publicParameters);

        VerificationKey = new RsaSecurityKey(verificationRsa) { KeyId = KeyId };
        SigningCredentials = new SigningCredentials(
            new RsaSecurityKey(signingRsa) { KeyId = KeyId },
            SecurityAlgorithms.RsaSha256);

        Jwks = new JwksDocument([new PublicJwk(
            Kty: JsonWebAlgorithmsKeyTypes.RSA,
            N: Base64UrlEncoder.Encode(publicParameters.Modulus!),
            E: Base64UrlEncoder.Encode(publicParameters.Exponent!),
            Kid: KeyId,
            Alg: SecurityAlgorithms.RsaSha256,
            Use: "sig")]);
    }

    /// <summary>Generates a fresh 2048-bit private RSA JWK JSON string with a random kid.</summary>
    public static string GeneratePrivateRsaJwkJson(string? keyId = null)
    {
        using var rsa = RSA.Create(2048);
        return SerializePrivateRsaJwk(rsa, keyId ?? Guid.NewGuid().ToString());
    }

    public static bool TryParsePrivateRsaJwk(
        string? json,
        out RSAParameters parameters,
        out string? keyId,
        out string? error)
    {
        parameters = default;
        keyId = null;

        if (string.IsNullOrWhiteSpace(json))
        {
            error = InvalidJwkMessage;
            return false;
        }

        try
        {
            var jwk = new JsonWebKey(json);
            if (!string.Equals(jwk.Kty, JsonWebAlgorithmsKeyTypes.RSA, StringComparison.Ordinal) ||
                string.IsNullOrWhiteSpace(jwk.Kid) ||
                (!string.IsNullOrWhiteSpace(jwk.Alg) && !string.Equals(jwk.Alg, SecurityAlgorithms.RsaSha256, StringComparison.Ordinal)))
            {
                error = InvalidJwkMessage;
                return false;
            }

            static byte[] Decode(string? value) =>
                !string.IsNullOrWhiteSpace(value) ? Base64UrlEncoder.DecodeBytes(value) : throw new FormatException();

            var candidate = new RSAParameters
            {
                Modulus = Decode(jwk.N),
                Exponent = Decode(jwk.E),
                D = Decode(jwk.D),
                P = Decode(jwk.P),
                Q = Decode(jwk.Q),
                DP = Decode(jwk.DP),
                DQ = Decode(jwk.DQ),
                InverseQ = Decode(jwk.QI),
            };

            using var probe = RSA.Create();
            probe.ImportParameters(candidate);

            parameters = candidate;
            keyId = jwk.Kid;
            error = null;
            return true;
        }
        catch
        {
            error = InvalidJwkMessage;
            return false;
        }
    }

    public string Sign(AuthAudience audience, string subject, TimeSpan? lifetime = null)
    {
        ArgumentException.ThrowIfNullOrEmpty(subject);
        if (subject.Length > 255)
        {
            throw new ArgumentOutOfRangeException(nameof(subject), "Subject must be between 1 and 255 characters.");
        }

        var ttl = lifetime ?? DefaultAccessTokenLifetime;
        if (ttl <= TimeSpan.Zero)
        {
            throw new ArgumentOutOfRangeException(nameof(lifetime), "Token lifetime must be positive.");
        }

        var audienceClaim = audience switch
        {
            AuthAudience.Partner => AuthConfig.PartnerAudience,
            AuthAudience.Customer => AuthConfig.CustomerAudience,
            _ => throw new ArgumentOutOfRangeException(nameof(audience), "Unknown auth audience."),
        };

        var now = timeProvider.GetUtcNow().UtcDateTime;
        var descriptor = new SecurityTokenDescriptor
        {
            TokenType = "at+jwt",
            Issuer = Issuer,
            Audience = audienceClaim,
            Claims = new Dictionary<string, object>
            {
                [JwtRegisteredClaimNames.Sub] = subject,
                [JwtRegisteredClaimNames.Jti] = Guid.NewGuid().ToString(),
            },
            IssuedAt = now,
            Expires = now + ttl,
            SigningCredentials = SigningCredentials,
        };

        return tokenHandler.CreateToken(descriptor);
    }

    private static (RSA Rsa, string KeyId) ImportValidatedKey(string json)
    {
        if (!TryParsePrivateRsaJwk(json, out var parameters, out var keyId, out var error))
        {
            throw new InvalidOperationException(error);
        }

        var rsa = RSA.Create();
        rsa.ImportParameters(parameters);
        return (rsa, keyId!);
    }

    private static (RSA Rsa, string KeyId) LoadOrCreateDevKey(string? devKeyPath)
    {
        if (!string.IsNullOrWhiteSpace(devKeyPath))
        {
            try
            {
                if (File.Exists(devKeyPath) &&
                    TryParsePrivateRsaJwk(File.ReadAllText(devKeyPath), out var existingParams, out var existingKid, out _))
                {
                    var rsa = RSA.Create();
                    rsa.ImportParameters(existingParams);
                    return (rsa, existingKid!);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Fall back to generating a new dev key below.
            }
        }

        var generated = RSA.Create(2048);
        var generatedKid = Guid.NewGuid().ToString();

        if (!string.IsNullOrWhiteSpace(devKeyPath))
        {
            TryPersistDevKey(devKeyPath, SerializePrivateRsaJwk(generated, generatedKid));
        }

        return (generated, generatedKid);
    }

    private static void TryPersistDevKey(string path, string jwkJson)
    {
        try
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows())
            {
                options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            }

            using var writer = new StreamWriter(path, options);
            writer.Write(jwkJson);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Read-only container or unwritable path: keep using the in-memory dev key.
        }
    }

    private static string SerializePrivateRsaJwk(RSA rsa, string keyId)
    {
        var parameters = rsa.ExportParameters(includePrivateParameters: true);
        return JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["kty"] = JsonWebAlgorithmsKeyTypes.RSA,
            ["alg"] = SecurityAlgorithms.RsaSha256,
            ["use"] = "sig",
            ["kid"] = keyId,
            ["n"] = Base64UrlEncoder.Encode(parameters.Modulus!),
            ["e"] = Base64UrlEncoder.Encode(parameters.Exponent!),
            ["d"] = Base64UrlEncoder.Encode(parameters.D!),
            ["p"] = Base64UrlEncoder.Encode(parameters.P!),
            ["q"] = Base64UrlEncoder.Encode(parameters.Q!),
            ["dp"] = Base64UrlEncoder.Encode(parameters.DP!),
            ["dq"] = Base64UrlEncoder.Encode(parameters.DQ!),
            ["qi"] = Base64UrlEncoder.Encode(parameters.InverseQ!),
        });
    }

    public void Dispose()
    {
        signingRsa.Dispose();
        verificationRsa.Dispose();
    }
}
