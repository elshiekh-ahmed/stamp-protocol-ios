using Microsoft.Extensions.Options;

namespace Joeyy.Api.Auth;

/// <summary>
/// Configuration for JOEYY token verification and signing mode.
/// Binds from the "Auth" configuration section with fallbacks to AUTH_* and NODE_ENV environment variables.
/// </summary>
public sealed class AuthConfig
{
    public const string SectionName = "Auth";
    public const string DevIssuer = "https://joeyy.dev.invalid";
    public const string PartnerAudience = "joeyy-partner";
    public const string CustomerAudience = "joeyy-customer";

    public string? Mode { get; set; }
    public string? Issuer { get; set; }
    public string? SigningKey { get; set; }
    public string? NodeEnv { get; set; }

    /// <summary>
    /// Defaults to "live" when unset so a missing setting never falls back to development mode.
    /// </summary>
    public string EffectiveMode => string.IsNullOrWhiteSpace(Mode) ? "live" : Mode.Trim();

    public bool IsLive => string.Equals(EffectiveMode, "live", StringComparison.Ordinal);

    public bool IsDev => string.Equals(EffectiveMode, "dev", StringComparison.Ordinal);

    public string EffectiveIssuer =>
        string.IsNullOrWhiteSpace(Issuer) ? DevIssuer : Issuer.Trim();
}

/// <summary>
/// Fails fast at startup if authentication settings are invalid, incomplete, or unsafe for production.
/// </summary>
public sealed class AuthConfigValidator : IValidateOptions<AuthConfig>
{
    public ValidateOptionsResult Validate(string? name, AuthConfig options)
    {
        var mode = options.EffectiveMode;
        if (string.Equals(mode, "oidc", StringComparison.Ordinal))
        {
            return ValidateOptionsResult.Fail(
                "AUTH_MODE=oidc was removed; the API now issues its own tokens. Use \"live\" or \"dev\".");
        }

        if (!options.IsLive && !options.IsDev)
        {
            return ValidateOptionsResult.Fail($"AUTH_MODE must be \"live\" or \"dev\", not \"{mode}\".");
        }

        // Match NativeConfig.IsProduction: Azure dev runs ASPNETCORE_ENVIRONMENT=Production,
        // so NODE_ENV=production is the deployment safety signal.
        var isProduction = string.Equals(options.NodeEnv?.Trim(), "production", StringComparison.Ordinal);
        if (options.IsDev && isProduction)
        {
            return ValidateOptionsResult.Fail("AUTH_MODE=dev is not allowed when NODE_ENV=production.");
        }

        if (options.IsLive)
        {
            List<string> missing = [];
            if (string.IsNullOrWhiteSpace(options.Issuer)) missing.Add("AUTH_ISSUER");
            if (string.IsNullOrWhiteSpace(options.SigningKey)) missing.Add("AUTH_SIGNING_KEY");
            if (missing.Count > 0)
            {
                return ValidateOptionsResult.Fail($"AUTH_MODE=live needs {string.Join(" and ", missing)}.");
            }

            if (!IsHttpsUri(options.Issuer!))
            {
                return ValidateOptionsResult.Fail("AUTH_ISSUER must be an https:// URL.");
            }

            if (!TokenSigner.TryParsePrivateRsaJwk(options.SigningKey!, out _, out _, out var keyError))
            {
                return ValidateOptionsResult.Fail(keyError!);
            }

            return ValidateOptionsResult.Success;
        }

        if (!string.IsNullOrWhiteSpace(options.Issuer) && !IsHttpsUri(options.Issuer))
        {
            return ValidateOptionsResult.Fail("AUTH_ISSUER must be an https:// URL.");
        }

        if (!string.IsNullOrWhiteSpace(options.SigningKey) &&
            !TokenSigner.TryParsePrivateRsaJwk(options.SigningKey, out _, out _, out var devKeyError))
        {
            return ValidateOptionsResult.Fail(devKeyError!);
        }

        return ValidateOptionsResult.Success;
    }

    private static bool IsHttpsUri(string value) =>
        Uri.TryCreate(value.Trim(), UriKind.Absolute, out var uri) &&
        string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase);
}
