using Joeyy.Api.Auth;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.SignIn;

/// <summary>
/// One-time code sign-in. The same settings as the Node API's authFromEnv (services/api/src/auth.ts), so both
/// backends can run from one set of environment variables.
/// </summary>
public sealed class SignInOptions
{
    public const string PepperSetting = "SIGN_IN_HASH_PEPPER";
    public const string MethodsSetting = "SIGN_IN_METHODS";
    public const string EmailEndpointSetting = "ACS_EMAIL_ENDPOINT";
    public const string SharedEndpointSetting = "ACS_ENDPOINT";
    public const string EmailFromSetting = "EMAIL_FROM";

    /// <summary>Not secret: dev only, and the same as the Node API's, so codes and accounts match in local testing.</summary>
    public const string DevPepper = "joeyy-dev-sign-in-pepper-not-secret-0";

    internal static readonly string[] KnownMethods = ["apple", "google", "phone", "email"];

    public bool Dev { get; set; }

    /// <summary>
    /// The secret key for the hashes of email addresses and codes. The hash is also the account's ID
    /// (customers.subject = "email:&lt;hash&gt;"), so it must be the same value as the Node API's, or the same
    /// address reaches a different, empty account.
    /// </summary>
    public string Pepper { get; set; } = "";

    /// <summary>Outside dev, a pepper of at least 32 characters is needed once email or Google sign-in is on.</summary>
    public bool PepperMissing => !Dev && Pepper.Length < 32;

    /// <summary>SIGN_IN_METHODS as written, or null when unset.</summary>
    public IReadOnlyList<string>? Methods { get; set; }

    /// <summary>The Azure Communication Services endpoint for email, for example https://x.communication.azure.com.</summary>
    public string? EmailEndpoint { get; set; }

    /// <summary>A sender address on the resource's connected domain, for example DoNotReply@….azurecomm.net.</summary>
    public string? EmailFrom { get; set; }

    /// <summary>
    /// The longest a code may take to send, retries included. The send holds a database connection, and the Azure
    /// client alone would wait 100 seconds per try, so a stalled provider could use up the pool that taps share.
    /// Not a setting; tests shorten it.
    /// </summary>
    public TimeSpan SendTimeout { get; set; } = TimeSpan.FromSeconds(10);

    public bool EmailSenderConfigured => !string.IsNullOrWhiteSpace(EmailEndpoint) && !string.IsNullOrWhiteSpace(EmailFrom);

    /// <summary>
    /// Like the Node API: when SIGN_IN_METHODS is unset, email is on in dev, and in live when its settings are
    /// present. When it is set, email is on only if listed.
    /// </summary>
    public bool EmailEnabled => Methods is null ? Dev || EmailSenderConfigured : Methods.Contains("email");
}

/// <summary>Reads the settings from configuration (environment variables when deployed).</summary>
internal sealed class ConfigureSignInOptions(IConfiguration configuration, IOptions<AuthConfig> auth) : IConfigureOptions<SignInOptions>
{
    public void Configure(SignInOptions options)
    {
        options.Dev = auth.Value.IsDev;
        var pepper = configuration[SignInOptions.PepperSetting];
        options.Pepper = string.IsNullOrEmpty(pepper) && options.Dev ? SignInOptions.DevPepper : pepper ?? "";
        var methods = configuration[SignInOptions.MethodsSetting];
        options.Methods = methods is null ? null : methods.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        options.EmailEndpoint = NullIfBlank(configuration[SignInOptions.EmailEndpointSetting]) ?? NullIfBlank(configuration[SignInOptions.SharedEndpointSetting]);
        options.EmailFrom = NullIfBlank(configuration[SignInOptions.EmailFromSetting]);
    }

    private static string? NullIfBlank(string? value) => string.IsNullOrWhiteSpace(value) ? null : value.Trim();
}

/// <summary>Runs at startup, so a missing or unsafe setting stops the deploy instead of failing sign-ins later.</summary>
internal sealed class ValidateSignInOptions : IValidateOptions<SignInOptions>
{
    public ValidateOptionsResult Validate(string? name, SignInOptions options)
    {
        List<string> problems = [];
        if (options.Methods?.FirstOrDefault(method => !SignInOptions.KnownMethods.Contains(method)) is { } unknown)
        {
            problems.Add($"{SignInOptions.MethodsSetting}: unknown method \"{unknown}\" (use {string.Join(", ", SignInOptions.KnownMethods)}).");
        }
        // Only needed once a code method is on, so turning this part on never stops an API that doesn't use it.
        if (options.EmailEnabled && options.PepperMissing)
        {
            problems.Add($"Email sign-in needs {SignInOptions.PepperSetting}, at least 32 characters, the same value as the Node API's.");
        }
        if (!options.Dev && options.EmailEnabled && !options.EmailSenderConfigured)
        {
            problems.Add($"{SignInOptions.MethodsSetting} includes email, but {SignInOptions.EmailEndpointSetting} (or {SignInOptions.SharedEndpointSetting}) and {SignInOptions.EmailFromSetting} are missing.");
        }
        if (options.EmailEndpoint is { } endpoint && !(Uri.TryCreate(endpoint, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps))
        {
            problems.Add($"{SignInOptions.EmailEndpointSetting} must be an https:// URL.");
        }
        return problems.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(problems);
    }
}
