using System.Text.RegularExpressions;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Identity;

/// <summary>
/// Which apps' ID tokens we accept. A token made for any other app is refused, and a provider with no IDs is off.
/// These are public identifiers, not secrets. The setting names are shared with the Node API.
/// </summary>
public sealed class IdTokenOptions
{
    public const string AppleSetting = "APPLE_AUDIENCES";
    public const string GoogleSetting = "GOOGLE_CLIENT_IDS";

    /// <summary>The app's bundle ID, and later the website's Services ID.</summary>
    public IReadOnlyList<string> AppleAudiences { get; set; } = [];

    /// <summary>The Google client ID of the iPhone app, and later the website's.</summary>
    public IReadOnlyList<string> GoogleClientIds { get; set; } = [];
}

/// <summary>Reads the comma-separated settings from configuration (environment variables when deployed).</summary>
internal sealed class ConfigureIdTokenOptions(IConfiguration configuration) : IConfigureOptions<IdTokenOptions>
{
    public void Configure(IdTokenOptions options)
    {
        options.AppleAudiences = List(configuration[IdTokenOptions.AppleSetting]);
        options.GoogleClientIds = List(configuration[IdTokenOptions.GoogleSetting]);
    }

    private static string[] List(string? value) =>
        (value ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
}

/// <summary>Runs at startup, so a mistyped ID stops the deploy instead of failing every sign-in later.</summary>
internal sealed partial class ValidateIdTokenOptions : IValidateOptions<IdTokenOptions>
{
    [GeneratedRegex(@"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z", RegexOptions.CultureInvariant)]
    private static partial Regex AppleId();

    [GeneratedRegex(@"^[A-Za-z0-9-]+\.apps\.googleusercontent\.com\z", RegexOptions.CultureInvariant)]
    private static partial Regex GoogleId();

    public ValidateOptionsResult Validate(string? name, IdTokenOptions options)
    {
        List<string> problems = [];
        if (!options.AppleAudiences.All(id => AppleId().IsMatch(id)))
            problems.Add($"{IdTokenOptions.AppleSetting} must be comma-separated bundle or Services IDs, such as com.example.app.");
        if (!options.GoogleClientIds.All(id => GoogleId().IsMatch(id)))
            problems.Add($"{IdTokenOptions.GoogleSetting} must be comma-separated client IDs ending in .apps.googleusercontent.com.");
        return problems.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(problems);
    }
}
