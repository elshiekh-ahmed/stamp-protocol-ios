using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Joeyy.Api.Identity;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Web;

/// <summary>
/// Sign in with Apple on the website (apps/web/docs/identity-and-api.md, "Sign in with Apple and Google"). Off unless
/// <see cref="ServicesIdSetting"/> is set; then every other setting here is required. Apple matches the return URL
/// exactly, so PUBLIC_BASE_URL must be the address the Services ID lists, for example https://api-dev.thejoeyy.site.
/// </summary>
public sealed class AppleWebOptions
{
    public const string ServicesIdSetting = "APPLE_WEB_SERVICES_ID";
    public const string TeamIdSetting = "APPLE_TEAM_ID";
    public const string KeyIdSetting = "APPLE_SIGN_IN_KEY_ID";
    public const string KeySetting = "APPLE_SIGN_IN_KEY";
    public const string BaseUrlSetting = "PUBLIC_BASE_URL";
    public const string CallbackPath = "/v1/web/auth/apple/callback";

    /// <summary>The website's Services ID (com.joeyy.web): the client_id, and the audience of its ID tokens.</summary>
    public string? ServicesId { get; set; }

    /// <summary>The Apple developer team that owns the Services ID and the key.</summary>
    public string? TeamId { get; set; }

    /// <summary>The 10-character ID Apple shows next to the Sign in with Apple key.</summary>
    public string? KeyId { get; set; }

    /// <summary>The key's .p8 file, as PEM text. A secret: it proves to Apple that a request comes from JOEYY.</summary>
    public string? Key { get; set; }

    /// <summary>This API's public https origin, with no path.</summary>
    public string? PublicBaseUrl { get; set; }

    public bool Configured => ServicesId is not null;

    public string RedirectUri => $"{PublicBaseUrl}{CallbackPath}";

    internal static bool IsHttpsOrigin(string? address) =>
        Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps && uri.GetLeftPart(UriPartial.Authority) == address;
}

internal sealed class ConfigureAppleWebOptions(IConfiguration configuration) : IConfigureOptions<AppleWebOptions>
{
    public void Configure(AppleWebOptions options)
    {
        options.ServicesId = Setting(AppleWebOptions.ServicesIdSetting);
        options.TeamId = Setting(AppleWebOptions.TeamIdSetting);
        options.KeyId = Setting(AppleWebOptions.KeyIdSetting);
        // A key pasted onto one line keeps its line breaks as "\n".
        options.Key = Setting(AppleWebOptions.KeySetting)?.Replace("\\n", "\n", StringComparison.Ordinal);
        options.PublicBaseUrl = Setting(AppleWebOptions.BaseUrlSetting)?.TrimEnd('/');
    }

    private string? Setting(string name) => string.IsNullOrWhiteSpace(configuration[name]) ? null : configuration[name]!.Trim();
}

/// <summary>Runs at startup, so a missing or mistyped setting stops the deploy instead of failing every sign-in.</summary>
internal sealed partial class ValidateAppleWebOptions : IValidateOptions<AppleWebOptions>
{
    [GeneratedRegex(@"^[A-Z0-9]{10}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AppleCode();

    [GeneratedRegex(@"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z", RegexOptions.CultureInvariant)]
    private static partial Regex ServicesIdShape();

    public ValidateOptionsResult Validate(string? name, AppleWebOptions options)
    {
        if (!options.Configured)
        {
            return options.KeyId is null && options.Key is null
                ? ValidateOptionsResult.Success
                : ValidateOptionsResult.Fail($"The Sign in with Apple key is set but {AppleWebOptions.ServicesIdSetting} isn't, so website Apple sign-in would stay off.");
        }
        List<string> problems = [];
        if (!ServicesIdShape().IsMatch(options.ServicesId!)) problems.Add($"{AppleWebOptions.ServicesIdSetting} must be a Services ID such as com.joeyy.web.");
        if (options.TeamId is null || !AppleCode().IsMatch(options.TeamId)) problems.Add($"{AppleWebOptions.TeamIdSetting} must be the 10-character Apple team ID.");
        if (options.KeyId is null || !AppleCode().IsMatch(options.KeyId)) problems.Add($"{AppleWebOptions.KeyIdSetting} must be the 10-character key ID Apple shows for the key.");
        if (!IsP256Key(options.Key)) problems.Add($"{AppleWebOptions.KeySetting} must be the Sign in with Apple key (.p8 file contents).");
        if (!AppleWebOptions.IsHttpsOrigin(options.PublicBaseUrl))
        {
            problems.Add($"Website Apple sign-in needs {AppleWebOptions.BaseUrlSetting}, this API's https:// address with no path (Apple only returns to https).");
        }
        return problems.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(problems);
    }

    private static bool IsP256Key(string? pem)
    {
        if (pem is null) return false;
        try
        {
            using var key = ECDsa.Create();
            key.ImportFromPem(pem);
            return key.KeySize == 256;
        }
        catch (Exception error) when (error is ArgumentException or CryptographicException)
        {
            return false;
        }
    }
}

/// <summary>The website's ID tokens are for its Services ID, so the verifier accepts that audience too.</summary>
internal sealed class AcceptAppleWebAudience(IOptions<AppleWebOptions> apple) : IPostConfigureOptions<IdTokenOptions>
{
    public void PostConfigure(string? name, IdTokenOptions options)
    {
        if (apple.Value.ServicesId is { } id && !options.AppleAudiences.Contains(id)) options.AppleAudiences = [.. options.AppleAudiences, id];
    }
}

/// <summary>
/// Apple's half of website sign-in. Apple wants a "client secret" with each token request, a short JWT signed with the
/// Sign in with Apple key.
/// </summary>
public sealed class AppleTokenClient(IOptions<AppleWebOptions> options, IHttpClientFactory http, TimeProvider clock, ILogger<AppleTokenClient> log) : IWebProvider, IDisposable
{
    public const string AuthorizeEndpoint = "https://appleid.apple.com/auth/authorize";
    public const string TokenEndpoint = "https://appleid.apple.com/auth/token";
    private const string Audience = "https://appleid.apple.com";

    private readonly Lazy<ECDsa> key = new(() =>
    {
        var created = ECDsa.Create();
        created.ImportFromPem(options.Value.Key);
        return created;
    });
    private readonly JsonWebTokenHandler handler = new() { SetDefaultTimesOnTokenCreation = false };

    public IdentityProvider Provider => IdentityProvider.Apple;
    public string Name => "apple";
    public string CancelledError => "user_cancelled_authorize";
    public string CallbackMethod => HttpMethods.Post;
    public bool Configured => options.Value.Configured;

    /// <summary>Apple puts the nonce it's given in the token; the verifier expects SHA-256(nonce), as from the app.</summary>
    public string AuthorizeUrl(string state, string nonce) =>
        $"{AuthorizeEndpoint}?response_type=code&response_mode=form_post&scope=name%20email" +
        $"&client_id={Uri.EscapeDataString(options.Value.ServicesId!)}&redirect_uri={Uri.EscapeDataString(options.Value.RedirectUri)}" +
        $"&state={Uri.EscapeDataString(state)}&nonce={Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(nonce)))}";

    /// <summary>Valid for 5 minutes: it's used once, straight away. Apple allows up to 6 months.</summary>
    internal string ClientSecret()
    {
        var now = clock.GetUtcNow().UtcDateTime;
        var settings = options.Value;
        return handler.CreateToken(new SecurityTokenDescriptor
        {
            Issuer = settings.TeamId,
            Audience = Audience,
            IssuedAt = now,
            Expires = now.AddMinutes(5),
            Claims = new Dictionary<string, object> { ["sub"] = settings.ServicesId! },
            SigningCredentials = new SigningCredentials(new ECDsaSecurityKey(key.Value) { KeyId = settings.KeyId }, SecurityAlgorithms.EcdsaSha256),
        });
    }

    public Task<string?> ExchangeCode(string code, CancellationToken cancellationToken) =>
        TokenExchange.Send(http, log, "Apple", TokenEndpoint, new()
        {
            ["client_id"] = options.Value.ServicesId!,
            ["client_secret"] = ClientSecret(),
            ["code"] = code,
            ["grant_type"] = "authorization_code",
            ["redirect_uri"] = options.Value.RedirectUri,
        }, cancellationToken);

    public void Dispose()
    {
        if (key.IsValueCreated) key.Value.Dispose();
    }
}
