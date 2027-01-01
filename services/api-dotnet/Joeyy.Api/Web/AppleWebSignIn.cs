using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text.Json;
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
        if (!(Uri.TryCreate(options.PublicBaseUrl, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps && uri.GetLeftPart(UriPartial.Authority) == options.PublicBaseUrl))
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
/// Talks to Apple's token endpoint: swaps the one-time code from the callback for the ID token. Apple wants a
/// "client secret" with each request, a short JWT signed with the Sign in with Apple key.
/// </summary>
public sealed partial class AppleTokenClient(IOptions<AppleWebOptions> options, IHttpClientFactory http, TimeProvider clock, ILogger<AppleTokenClient> log) : IDisposable
{
    public const string HttpClientName = "apple-sign-in";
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

    public bool Configured => options.Value.Configured;

    /// <summary>Where to send the diner. Apple returns them with a form POST to the callback.</summary>
    public string AuthorizeUrl(string state, string hashedNonce) =>
        $"{AuthorizeEndpoint}?response_type=code&response_mode=form_post&scope=name%20email" +
        $"&client_id={Uri.EscapeDataString(options.Value.ServicesId!)}&redirect_uri={Uri.EscapeDataString(options.Value.RedirectUri)}" +
        $"&state={Uri.EscapeDataString(state)}&nonce={Uri.EscapeDataString(hashedNonce)}";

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

    /// <summary>The ID token for this code, or null if Apple refused it or couldn't be reached. The caller still verifies it.</summary>
    public async Task<string?> ExchangeCode(string code, CancellationToken cancellationToken)
    {
        var settings = options.Value;
        using var request = new HttpRequestMessage(HttpMethod.Post, TokenEndpoint)
        {
            Content = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                ["client_id"] = settings.ServicesId!,
                ["client_secret"] = ClientSecret(),
                ["code"] = code,
                ["grant_type"] = "authorization_code",
                ["redirect_uri"] = settings.RedirectUri,
            }),
        };
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        try
        {
            using var response = await http.CreateClient(HttpClientName).SendAsync(request, cancellationToken);
            var body = await response.Content.ReadAsStringAsync(cancellationToken);
            using var json = JsonDocument.Parse(body.Length == 0 ? "{}" : body);
            var root = json.RootElement;
            if (response.IsSuccessStatusCode && root.ValueKind == JsonValueKind.Object
                && root.TryGetProperty("id_token", out var token) && token.ValueKind == JsonValueKind.String)
            {
                return token.GetString();
            }
            // Apple's error is a fixed word such as invalid_grant; anything else isn't logged.
            var reason = root.ValueKind == JsonValueKind.Object && root.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.String
                && ErrorWord().IsMatch(error.GetString()!) ? error.GetString()! : "none";
            LogRefused((int)response.StatusCode, reason);
            return null;
        }
        catch (Exception error) when (!cancellationToken.IsCancellationRequested && error is HttpRequestException or TaskCanceledException or JsonException)
        {
            LogUnreachable(error.GetType().Name);
            return null;
        }
    }

    [GeneratedRegex(@"^[a-z_]{1,40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ErrorWord();

    // Never log the code, the client secret or the token.
    [LoggerMessage(Level = LogLevel.Warning, Message = "Apple refused the sign-in code: HTTP {Status}, {Reason}.")]
    private partial void LogRefused(int status, string reason);

    [LoggerMessage(Level = LogLevel.Error, Message = "Apple's token endpoint couldn't be reached: {Reason}.")]
    private partial void LogUnreachable(string reason);

    public void Dispose()
    {
        if (key.IsValueCreated) key.Value.Dispose();
    }
}

public static class AppleWebSignInServiceCollectionExtensions
{
    /// <summary>Adds website Sign in with Apple. Its settings are checked at startup only when it's switched on.</summary>
    public static IServiceCollection AddAppleWebSignIn(this IServiceCollection services)
    {
        services.AddSingleton<IConfigureOptions<AppleWebOptions>, ConfigureAppleWebOptions>();
        services.AddSingleton<IValidateOptions<AppleWebOptions>, ValidateAppleWebOptions>();
        services.AddOptions<AppleWebOptions>().ValidateOnStart();
        services.AddSingleton<IPostConfigureOptions<IdTokenOptions>, AcceptAppleWebAudience>();
        services.AddHttpClient(AppleTokenClient.HttpClientName, client =>
            {
                client.Timeout = TimeSpan.FromSeconds(10);
                client.MaxResponseContentBufferSize = 64 * 1024;
            })
            .ConfigurePrimaryHttpMessageHandler(() => new SocketsHttpHandler { AllowAutoRedirect = false });
        services.AddSingleton<AppleTokenClient>();
        // Seals the short-lived sign-in cookies. Keys live in the container, so a restart only fails sign-ins that
        // were halfway through at that moment.
        services.AddDataProtection();
        return services;
    }
}
