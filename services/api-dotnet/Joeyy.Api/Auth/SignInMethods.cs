using Joeyy.Api.Identity;
using Joeyy.Api.SignIn;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Auth;

/// <summary>
/// Which provider sign-in methods are switched on for /v1/auth (SIGN_IN_METHODS, the Node API's setting). A method
/// that is off answers 503 signInUnavailable. Code methods ("email", "phone") are accepted here and validated by
/// <see cref="Joeyy.Api.SignIn.ValidateSignInOptions"/>; /v1/auth/phone/* still answers 503 signInUnavailable.
/// </summary>
public sealed class SignInMethods
{
    public const string Setting = "SIGN_IN_METHODS";

    /// <summary>The methods that are on, in the order SIGN_IN_METHODS lists them.</summary>
    public IReadOnlyList<IdentityProvider> Enabled { get; set; } = [];

    /// <summary>Why the setting can't be used, or null. Reported by the validator so the server refuses to start.</summary>
    internal string? Problem { get; set; }

    public bool IsEnabled(IdentityProvider provider) => Enabled.Contains(provider);

    /// <summary>The names for GET /v1/auth/methods: methods that are on and have a client ID, so they can work.</summary>
    public IEnumerable<string> Advertised(IIdTokenVerifier idTokens) =>
        Enabled.Where(idTokens.IsConfigured).Select(Name);

    public static string Name(IdentityProvider provider) => provider switch
    {
        IdentityProvider.Apple => "apple",
        IdentityProvider.Google => "google",
        _ => throw new ArgumentOutOfRangeException(nameof(provider)),
    };
}

/// <summary>
/// Reads SIGN_IN_METHODS for provider sign-in (Apple and Google). Unset turns on every provider that has its client
/// IDs (APPLE_AUDIENCES, GOOGLE_CLIENT_IDS); set but empty turns them all off, like Node. Code entries ("email",
/// "phone") are skipped here because <see cref="Joeyy.Api.SignIn.ValidateSignInOptions"/> validates them for /v1/auth and /v1/web.
/// With AUTH_MODE=live, a listed provider without its client IDs is an error.
/// </summary>
internal sealed class ConfigureSignInMethods(IConfiguration configuration) : IConfigureOptions<SignInMethods>
{
    private static readonly IdentityProvider[] All = [IdentityProvider.Apple, IdentityProvider.Google];

    public void Configure(SignInMethods options)
    {
        bool HasClientIds(IdentityProvider provider) =>
            !string.IsNullOrWhiteSpace((configuration[provider == IdentityProvider.Apple ? IdTokenOptions.AppleSetting : IdTokenOptions.GoogleSetting] ?? "").Replace(",", ""));
        // AuthConfig's rule: Auth:Mode, else AUTH_MODE; unset counts as live.
        var mode = configuration[$"{AuthConfig.SectionName}:Mode"];
        if (string.IsNullOrWhiteSpace(mode)) mode = configuration["AUTH_MODE"];
        var live = string.IsNullOrWhiteSpace(mode) || mode.Trim() == "live";

        var value = configuration[SignInMethods.Setting];
        if (value is null)
        {
            options.Enabled = All.Where(HasClientIds).ToArray();
            return;
        }

        List<IdentityProvider> enabled = [];
        foreach (var name in value.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            if (name is "email" or "phone") continue;
            IdentityProvider? provider = name switch
            {
                "apple" => IdentityProvider.Apple,
                "google" => IdentityProvider.Google,
                _ => null,
            };
            if (provider is not { } method)
            {
                options.Problem = $"{SignInMethods.Setting}: unknown method \"{name}\" (use apple, google, phone, email)";
                return;
            }
            if (live && !HasClientIds(method))
            {
                options.Problem = $"{SignInMethods.Setting} includes {name}, but its settings are missing";
                return;
            }
            if (!enabled.Contains(method)) enabled.Add(method);
        }
        options.Enabled = enabled;
    }
}

internal sealed class ValidateSignInMethods(IOptions<SignInOptions> codes) : IValidateOptions<SignInMethods>
{
    public ValidateOptionsResult Validate(string? name, SignInMethods options) =>
        options.Problem is { } problem ? ValidateOptionsResult.Fail(problem)
        // A Gmail address's account ID is made with the pepper (SignInCodes.AccountFor), even with email codes off.
        : options.IsEnabled(IdentityProvider.Google) && codes.Value.PepperMissing
            ? ValidateOptionsResult.Fail($"Google sign-in needs {SignInOptions.PepperSetting}, at least 32 characters, the same value as the Node API's.")
            : ValidateOptionsResult.Success;
}
