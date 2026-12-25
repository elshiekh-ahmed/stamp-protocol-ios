using System.Text.RegularExpressions;

namespace Joeyy.Api.Infrastructure;

/// <summary>
/// Keeps test and prod apart: the server refuses to start in prod (NODE_ENV=production) with anything of test's, or
/// anywhere else with anything of prod's. So a copied setting stops a deploy instead of mixing test and customer data.
/// Not checked for `migrate`, which runs from a workflow that already names one environment.
/// </summary>
public static partial class EnvironmentGuard
{
    /// <summary>The settings that say whose data, address, sign-in or Wallet passes this server uses.</summary>
    private static readonly string[] Settings =
    [
        "PGHOST", "PGUSER", "AZURE_STORAGE_ACCOUNT", "PUBLIC_BASE_URL", "AUTH_ISSUER", "WEB_ORIGINS",
        "PASS_TYPE_ID", "WALLET_PASS_TYPE_ID", "GOOGLE_CLIENT_IDS", "ACS_EMAIL_ENDPOINT", "ACS_ENDPOINT",
    ];

    /// <summary>joeyy-dev-* resources and their Azure addresses, the test site and API, the test passes, and the test Google client.</summary>
    [GeneratedRegex(@"joeyy-?dev|happycoast-32e2d60b|(?<![\w.-])(try|api-dev)\.thejoeyy\.site|pass\.com\.cafewallet\.prototype|pass\.com\.joeyy\.card\b|461007702405-", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Test();

    /// <summary>joeyy-prod-* resources and their Azure addresses, every other thejoeyy.site name, and the prod passes.</summary>
    [GeneratedRegex(@"joeyy-?prod|happycliff-ae4137c0|(?<![\w.-])(?!(try|api-dev)\.thejoeyy)([\w-]+\.)*thejoeyy\.site|pass\.com\.joeyy\.customer\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Prod();

    public static void Check(IReadOnlyDictionary<string, string?> env)
    {
        var production = env.GetValueOrDefault("NODE_ENV") == "production";
        var (own, other, wrong) = production ? ("prod", "test", Test()) : ("test", "prod", Prod());
        var mixed = Settings
            .Select(name => (Name: name, Found: wrong.Match(env.GetValueOrDefault(name) ?? "")))
            .Where(setting => setting.Found.Success)
            .Select(setting => $"{setting.Name} ({setting.Found.Value})").ToArray();
        if (mixed.Length > 0)
        {
            throw new ConfigurationException(
                $"This server is {own} (NODE_ENV is {(production ? "" : "not ")}production) but these settings belong to {other}: {string.Join(", ", mixed)}.");
        }
        // Test can keep a copy of the tables in a schema of its own; prod has one schema, so this is a copied setting.
        if (production && env.GetValueOrDefault("PGOPTIONS")?.Contains("search_path", StringComparison.OrdinalIgnoreCase) == true)
        {
            throw new ConfigurationException("PGOPTIONS must not change search_path when NODE_ENV=production.");
        }
    }
}
