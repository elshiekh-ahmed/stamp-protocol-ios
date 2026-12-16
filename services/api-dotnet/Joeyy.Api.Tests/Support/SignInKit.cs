using System.Security.Cryptography;
using System.Text;
using Joeyy.Api.Identity;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Http;
using Npgsql;

namespace Joeyy.Api.Tests.Support;

/// <summary>
/// Fake Apple and Google for /v1/auth tests: real verifier, real keys and downloads, no internet. Apple puts the
/// nonce's SHA-256 (hex) in its tokens; Google puts the raw nonce.
/// </summary>
public sealed class SignInKit : IDisposable
{
    public const string AppleAudience = "com.joeyy.customer";
    public const string GoogleAudience = "test-ios.apps.googleusercontent.com";
    public const string Nonce = "a-random-nonce-made-by-the-app";
    public static readonly string HashedNonce = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(Nonce)));

    public FakeIdentityProvider Apple { get; } = new("https://appleid.apple.com", AppleAudience);
    public FakeIdentityProvider Google { get; } = new("https://accounts.google.com", GoogleAudience);

    /// <summary>Both providers configured and on (dev mode, from TestApp), plus any extra settings.</summary>
    public static Dictionary<string, string?> Settings(params (string Key, string? Value)[] extra)
    {
        var settings = new Dictionary<string, string?>
        {
            [IdTokenOptions.AppleSetting] = AppleAudience,
            [IdTokenOptions.GoogleSetting] = GoogleAudience,
        };
        foreach (var (key, value) in extra) settings[key] = value;
        return settings;
    }

    /// <summary>Replaces the verifier's network with the fake providers. PostConfigure runs after the app's own setup.</summary>
    public void UseFakeNetwork(IServiceCollection services) =>
        services.PostConfigure<HttpClientFactoryOptions>(OidcIdTokenVerifier.HttpClientName, options =>
            options.HttpMessageHandlerBuilderActions.Add(handler => handler.PrimaryHandler = new FakeIdentityNetwork(Apple, Google)));

    public string AppleToken(string sub = "apple-user-1", Action<Dictionary<string, object?>>? change = null)
    {
        var claims = Apple.Claims(HashedNonce, sub);
        change?.Invoke(claims);
        return Apple.Sign(claims);
    }

    public string GoogleToken(string sub = "google-user-1", Action<Dictionary<string, object?>>? change = null)
    {
        var claims = Google.Claims(Nonce, sub);
        change?.Invoke(claims);
        return Google.Sign(claims);
    }

    public static object AppleBody(string token, string role = "customer", string nonce = Nonce) => new { role, identityToken = token, nonce };
    public static object GoogleBody(string token, string role = "customer", string nonce = Nonce) => new { role, idToken = token, nonce };

    /// <summary>
    /// A pool that is never opened, for routes that must answer without the database (validation, rate limits,
    /// malformed refresh tokens). A test that reaches the database by mistake fails to connect.
    /// </summary>
    public static NpgsqlDataSource NoDatabase() =>
        NpgsqlDataSource.Create("Host=127.0.0.1;Port=1;Username=none;Database=none;Timeout=1");

    public void Dispose()
    {
        Apple.Dispose();
        Google.Dispose();
    }
}
