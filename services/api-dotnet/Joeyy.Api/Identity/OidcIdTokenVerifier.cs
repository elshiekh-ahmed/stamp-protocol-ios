using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Protocols;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Identity;

/// <summary>
/// Verifies ID tokens with Microsoft's OpenID Connect library, which checks the signature, issuer, audience and expiry
/// and looks after the provider's public keys. The rules specific to our sign-in (age, nonce, verified email) are here.
/// A singleton: it holds the downloaded keys.
/// </summary>
internal sealed partial class OidcIdTokenVerifier : IIdTokenVerifier
{
    public const string HttpClientName = "identity-provider-keys";

    /// <summary>The app sends the token as soon as it gets it, so an older one is a leftover or stolen.</summary>
    private static readonly TimeSpan MaxTokenAge = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan ClockSkew = TimeSpan.FromSeconds(30);

    /// <summary>At most one extra key download per this interval when a token names a key we haven't seen.</summary>
    private static readonly TimeSpan KeyRefreshInterval = TimeSpan.FromSeconds(30);

    /// <summary>Everything that differs between providers.</summary>
    private sealed record Provider(
        string[] Issuers,
        IReadOnlyList<string> Audiences,
        Func<string, string> ExpectedNonce,
        IConfigurationManager<OpenIdConnectConfiguration> Metadata);

    private readonly Dictionary<IdentityProvider, Provider> providers;
    private readonly JsonWebTokenHandler handler = new();
    private readonly TimeProvider clock;
    private readonly ILogger<OidcIdTokenVerifier> log;

    public OidcIdTokenVerifier(IOptions<IdTokenOptions> options, IHttpClientFactory http, TimeProvider clock, ILogger<OidcIdTokenVerifier> log)
    {
        this.clock = clock;
        this.log = log;

        ConfigurationManager<OpenIdConnectConfiguration> Metadata(string issuer) =>
            new($"{issuer}/.well-known/openid-configuration",
                new OpenIdConnectConfigurationRetriever(),
                new HttpDocumentRetriever(http.CreateClient(HttpClientName)) { RequireHttps = true })
            {
                RefreshInterval = KeyRefreshInterval,
            };

        providers = new()
        {
            // Apple's documented pattern: the app gives Apple SHA-256(nonce) and gives us the nonce itself, so seeing
            // the token is not enough to use it.
            [IdentityProvider.Apple] = new(
                ["https://appleid.apple.com"], options.Value.AppleAudiences,
                nonce => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(nonce))),
                Metadata("https://appleid.apple.com")),
            // Google copies the nonce from the sign-in request into the token unchanged, and documents both issuers.
            [IdentityProvider.Google] = new(
                ["https://accounts.google.com", "accounts.google.com"], options.Value.GoogleClientIds,
                nonce => nonce,
                Metadata("https://accounts.google.com")),
        };
    }

    public bool IsConfigured(IdentityProvider provider) => providers[provider].Audiences.Count > 0;

    public async Task<IdTokenResult> VerifyAsync(IdentityProvider provider, string idToken, string nonce, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(idToken);
        ArgumentNullException.ThrowIfNull(nonce);
        // First, because an empty audience list must never mean "accept any app".
        if (!IsConfigured(provider)) return IdTokenResult.Fail(IdTokenFailure.NotConfigured);
        // Blank input comes from the client, so it is a failed sign-in, not a bug to throw for. A blank nonce must never
        // match: it would be the same for every attempt, so it couldn't tie a token to this one.
        if (string.IsNullOrWhiteSpace(idToken) || string.IsNullOrWhiteSpace(nonce))
        {
            LogRejected(provider, "BlankInput");
            return IdTokenResult.Fail(IdTokenFailure.InvalidToken);
        }

        var rules = providers[provider];
        TokenValidationResult validation;
        try
        {
            var metadata = await rules.Metadata.GetConfigurationAsync(cancellationToken);
            validation = await Validate(rules, metadata, idToken);
            if (validation.Exception is SecurityTokenSignatureKeyNotFoundException)
            {
                // The provider may have changed its keys since we downloaded them.
                rules.Metadata.RequestRefresh();
                metadata = await rules.Metadata.GetConfigurationAsync(cancellationToken);
                validation = await Validate(rules, metadata, idToken);
            }
        }
        catch (Exception error) when (!cancellationToken.IsCancellationRequested)
        {
            LogKeysUnavailable(provider, error.GetType().Name);
            return IdTokenResult.Fail(IdTokenFailure.KeysUnavailable);
        }

        if (!validation.IsValid)
        {
            // The type only: the library's messages can quote parts of the token.
            LogRejected(provider, validation.Exception?.GetType().Name ?? "Unknown");
            return IdTokenResult.Fail(IdTokenFailure.InvalidToken);
        }

        using var claims = JsonDocument.Parse(Base64UrlEncoder.DecodeBytes(((JsonWebToken)validation.SecurityToken).EncodedPayload));
        var (identity, problem) = ReadIdentity(provider, rules, claims.RootElement, nonce);
        if (identity is not null) return IdTokenResult.Success(identity);
        LogRejected(provider, problem!);
        return IdTokenResult.Fail(IdTokenFailure.InvalidToken);
    }

    private Task<TokenValidationResult> Validate(Provider rules, OpenIdConnectConfiguration metadata, string idToken) =>
        handler.ValidateTokenAsync(idToken, new TokenValidationParameters
        {
            ValidIssuers = rules.Issuers,
            ValidAudiences = rules.Audiences,
            IssuerSigningKeys = metadata.SigningKeys,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
            TryAllIssuerSigningKeys = false,
            ClockSkew = ClockSkew,
        });

    /// <summary>Our own rules, on claims whose signature has already been checked.</summary>
    private (VerifiedIdentity? Identity, string? Problem) ReadIdentity(IdentityProvider provider, Provider rules, JsonElement claims, string nonce)
    {
        if (!claims.TryGetProperty("iat", out var iat) || iat.ValueKind != JsonValueKind.Number) return (null, "MissingIssuedAt");
        var age = clock.GetUtcNow().ToUnixTimeSeconds() - iat.GetDouble();
        if (age > (MaxTokenAge + ClockSkew).TotalSeconds) return (null, "TooOld");
        if (age < -ClockSkew.TotalSeconds) return (null, "IssuedInFuture");

        if (Text(claims, "nonce") is not { } actualNonce || actualNonce != rules.ExpectedNonce(nonce)) return (null, "WrongNonce");
        if (Text(claims, "sub") is not { Length: > 0 and <= 200 } userId) return (null, "InvalidSubject");
        return (new VerifiedIdentity(provider, userId, VerifiedEmail(claims), WorkspaceAccount: Text(claims, "hd") is { Length: > 0 }), null);
    }

    private static string? Text(JsonElement claims, string name) =>
        claims.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    /// <summary>An unverified or odd address is left out; it doesn't stop the sign-in.</summary>
    private static string? VerifiedEmail(JsonElement claims)
    {
        // Apple has sent this both as true and as "true".
        var verified = claims.TryGetProperty("email_verified", out var flag) && flag.ValueKind == JsonValueKind.True
            || Text(claims, "email_verified") == "true";
        if (!verified) return null;
        var email = Text(claims, "email")?.Trim().ToLowerInvariant();
        return email is { Length: <= 254 } && EmailShape().IsMatch(email) ? email : null;
    }

    [GeneratedRegex(@"^[^\s@]+@[^\s@]+\z", RegexOptions.CultureInvariant)]
    private static partial Regex EmailShape();

    // Never log the token, nonce, email or user ID.
    [LoggerMessage(Level = LogLevel.Information, Message = "{Provider} ID token rejected: {Reason}.")]
    private partial void LogRejected(IdentityProvider provider, string reason);

    [LoggerMessage(Level = LogLevel.Error, Message = "{Provider} public keys couldn't be loaded: {Reason}.")]
    private partial void LogKeysUnavailable(IdentityProvider provider, string reason);
}
