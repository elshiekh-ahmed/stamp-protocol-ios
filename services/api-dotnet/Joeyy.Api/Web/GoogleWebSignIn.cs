using System.Text.RegularExpressions;
using Joeyy.Api.Identity;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Web;

/// <summary>
/// Sign in with Google on the website (apps/web/docs/identity-and-api.md, "Sign in with Apple and Google"). Off unless
/// <see cref="ClientIdSetting"/> is set; then the other settings here are required. Google matches the return URL
/// exactly, so PUBLIC_BASE_URL must be the address listed on the OAuth client.
/// </summary>
public sealed class GoogleWebOptions
{
    public const string ClientIdSetting = "GOOGLE_WEB_CLIENT_ID";
    public const string ClientSecretSetting = "GOOGLE_WEB_CLIENT_SECRET";
    public const string CallbackPath = "/v1/web/auth/google/callback";

    /// <summary>The OAuth client of type "Web application": the audience of the website's ID tokens. Not the iPhone app's.</summary>
    public string? ClientId { get; set; }

    /// <summary>A secret: it proves to Google that a request comes from JOEYY.</summary>
    public string? ClientSecret { get; set; }

    /// <summary>This API's public https origin, with no path.</summary>
    public string? PublicBaseUrl { get; set; }

    public bool Configured => ClientId is not null;

    public string RedirectUri => $"{PublicBaseUrl}{CallbackPath}";
}

internal sealed class ConfigureGoogleWebOptions(IConfiguration configuration) : IConfigureOptions<GoogleWebOptions>
{
    public void Configure(GoogleWebOptions options)
    {
        options.ClientId = Setting(GoogleWebOptions.ClientIdSetting);
        options.ClientSecret = Setting(GoogleWebOptions.ClientSecretSetting);
        options.PublicBaseUrl = Setting(AppleWebOptions.BaseUrlSetting)?.TrimEnd('/');
    }

    private string? Setting(string name) => string.IsNullOrWhiteSpace(configuration[name]) ? null : configuration[name]!.Trim();
}

/// <summary>Runs at startup, so a missing or mistyped setting stops the deploy instead of failing every sign-in.</summary>
internal sealed partial class ValidateGoogleWebOptions : IValidateOptions<GoogleWebOptions>
{
    [GeneratedRegex(@"^[A-Za-z0-9-]+\.apps\.googleusercontent\.com\z", RegexOptions.CultureInvariant)]
    private static partial Regex ClientIdShape();

    public ValidateOptionsResult Validate(string? name, GoogleWebOptions options)
    {
        if (!options.Configured)
        {
            return options.ClientSecret is null
                ? ValidateOptionsResult.Success
                : ValidateOptionsResult.Fail($"{GoogleWebOptions.ClientSecretSetting} is set but {GoogleWebOptions.ClientIdSetting} isn't, so website Google sign-in would stay off.");
        }
        List<string> problems = [];
        if (!ClientIdShape().IsMatch(options.ClientId!)) problems.Add($"{GoogleWebOptions.ClientIdSetting} must be a client ID ending in .apps.googleusercontent.com.");
        if (options.ClientSecret is null) problems.Add($"{GoogleWebOptions.ClientSecretSetting} must be the web client's secret.");
        if (!AppleWebOptions.IsHttpsOrigin(options.PublicBaseUrl)) problems.Add($"Website Google sign-in needs {AppleWebOptions.BaseUrlSetting}, this API's https:// address with no path.");
        return problems.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(problems);
    }
}

/// <summary>The website's ID tokens are for its own client ID, so the verifier accepts that audience too.</summary>
internal sealed class AcceptGoogleWebAudience(IOptions<GoogleWebOptions> google) : IPostConfigureOptions<IdTokenOptions>
{
    public void PostConfigure(string? name, IdTokenOptions options)
    {
        if (google.Value.ClientId is { } id && !options.GoogleClientIds.Contains(id)) options.GoogleClientIds = [.. options.GoogleClientIds, id];
    }
}

/// <summary>Google's half of website sign-in.</summary>
public sealed class GoogleTokenClient(IOptions<GoogleWebOptions> options, IHttpClientFactory http, ILogger<GoogleTokenClient> log) : IWebProvider
{
    public const string AuthorizeEndpoint = "https://accounts.google.com/o/oauth2/v2/auth";
    public const string TokenEndpoint = "https://oauth2.googleapis.com/token";

    public IdentityProvider Provider => IdentityProvider.Google;
    public string Name => "google";
    public string CancelledError => "access_denied";
    public string CallbackMethod => HttpMethods.Get;
    public bool Configured => options.Value.Configured;

    /// <summary>Google copies the nonce into the token as it is. select_account: a shared phone may hold several accounts.</summary>
    public string AuthorizeUrl(string state, string nonce) =>
        $"{AuthorizeEndpoint}?response_type=code&scope=openid%20email&prompt=select_account" +
        $"&client_id={Uri.EscapeDataString(options.Value.ClientId!)}&redirect_uri={Uri.EscapeDataString(options.Value.RedirectUri)}" +
        $"&state={Uri.EscapeDataString(state)}&nonce={Uri.EscapeDataString(nonce)}";

    public Task<string?> ExchangeCode(string code, CancellationToken cancellationToken) =>
        TokenExchange.Send(http, log, "Google", TokenEndpoint, new()
        {
            ["client_id"] = options.Value.ClientId!,
            ["client_secret"] = options.Value.ClientSecret!,
            ["code"] = code,
            ["grant_type"] = "authorization_code",
            ["redirect_uri"] = options.Value.RedirectUri,
        }, cancellationToken);
}
