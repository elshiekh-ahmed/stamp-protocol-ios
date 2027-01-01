using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Identity;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Web;

/// <summary>What differs between Apple and Google when the website signs someone in. WebProviderEndpoints runs the flow.</summary>
public interface IWebProvider
{
    IdentityProvider Provider { get; }

    /// <summary>"apple" or "google": the name in the routes, and how the browser signed in.</summary>
    string Name { get; }

    /// <summary>What the provider calls it when the person backs out.</summary>
    string CancelledError { get; }

    /// <summary>How the provider sends the browser back: Apple posts a form, Google uses a plain link.</summary>
    string CallbackMethod { get; }

    bool Configured { get; }

    /// <summary>Where to send the diner.</summary>
    string AuthorizeUrl(string state, string nonce);

    /// <summary>The ID token for this code, or null if the provider refused it or couldn't be reached. The caller still verifies it.</summary>
    Task<string?> ExchangeCode(string code, CancellationToken cancellationToken);
}

/// <summary>Swaps a one-time code for an ID token at a provider's token endpoint.</summary>
internal static partial class TokenExchange
{
    public const string HttpClientName = "web-sign-in";

    public static async Task<string?> Send(
        IHttpClientFactory http, ILogger log, string provider, string endpoint, Dictionary<string, string> fields, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint) { Content = new FormUrlEncodedContent(fields) };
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
            // The error is a fixed word such as invalid_grant; anything else isn't logged.
            var reason = root.ValueKind == JsonValueKind.Object && root.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.String
                && ErrorWord().IsMatch(error.GetString()!) ? error.GetString()! : "none";
            LogRefused(log, provider, (int)response.StatusCode, reason);
            return null;
        }
        catch (Exception error) when (!cancellationToken.IsCancellationRequested && error is HttpRequestException or TaskCanceledException or JsonException)
        {
            LogUnreachable(log, provider, error.GetType().Name);
            return null;
        }
    }

    [GeneratedRegex(@"^[a-z_]{1,40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ErrorWord();

    // Never log the code, the client secret or the token.
    [LoggerMessage(Level = LogLevel.Warning, Message = "{Provider} refused the sign-in code: HTTP {Status}, {Reason}.")]
    private static partial void LogRefused(ILogger log, string provider, int status, string reason);

    [LoggerMessage(Level = LogLevel.Error, Message = "{Provider}'s token endpoint couldn't be reached: {Reason}.")]
    private static partial void LogUnreachable(ILogger log, string provider, string reason);
}

public static class WebProviderServiceCollectionExtensions
{
    /// <summary>Adds website sign-in with Apple and Google. Each one's settings are checked at startup only when it's switched on.</summary>
    public static IServiceCollection AddWebProviders(this IServiceCollection services)
    {
        services.AddSingleton<IConfigureOptions<AppleWebOptions>, ConfigureAppleWebOptions>();
        services.AddSingleton<IValidateOptions<AppleWebOptions>, ValidateAppleWebOptions>();
        services.AddOptions<AppleWebOptions>().ValidateOnStart();
        services.AddSingleton<IPostConfigureOptions<IdTokenOptions>, AcceptAppleWebAudience>();
        services.AddSingleton<IWebProvider, AppleTokenClient>();

        services.AddSingleton<IConfigureOptions<GoogleWebOptions>, ConfigureGoogleWebOptions>();
        services.AddSingleton<IValidateOptions<GoogleWebOptions>, ValidateGoogleWebOptions>();
        services.AddOptions<GoogleWebOptions>().ValidateOnStart();
        services.AddSingleton<IPostConfigureOptions<IdTokenOptions>, AcceptGoogleWebAudience>();
        services.AddSingleton<IWebProvider, GoogleTokenClient>();

        services.AddHttpClient(TokenExchange.HttpClientName, client =>
            {
                client.Timeout = TimeSpan.FromSeconds(10);
                client.MaxResponseContentBufferSize = 64 * 1024;
            })
            .ConfigurePrimaryHttpMessageHandler(() => new SocketsHttpHandler { AllowAutoRedirect = false });
        // Seals the short-lived sign-in cookies. Keys live in the container, so a restart only fails sign-ins that
        // were halfway through at that moment.
        services.AddDataProtection();
        return services;
    }
}
