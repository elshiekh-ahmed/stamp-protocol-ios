using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>What the website's diner routes need. The same settings as the Node API, plus WEB_ROUTES to switch them on.</summary>
public sealed record WebServices
{
    public required StandTags Tags { get; init; }
    /// <summary>Origins allowed to call with credentials (WEB_ORIGINS). Also checked on writes, against cross-site forms.</summary>
    public string[] Origins { get; init; } = [];
    /// <summary>Off only with AUTH_MODE=dev, where the API runs on plain http://localhost.</summary>
    public bool SecureCookie { get; init; } = true;
    /// <summary>
    /// AUTH_MODE=dev only: a correctly signed tap from a tag no business has, while exactly one business is
    /// linking a stand, claims that tag for it. Real stands are allocated when they're packed instead.
    /// </summary>
    public bool ClaimUnknownStands { get; init; }
    /// <summary>Null when Apple Wallet isn't set up: "Add to Apple Wallet" then answers with no link.</summary>
    public WebWallet? Wallet { get; init; }
    /// <summary>Rate limits on taps and redeem windows, shared by /v1/web and /v1/customer.</summary>
    public TapLimits TapLimits { get; init; } = new();

    /// <summary>
    /// Null unless WEB_ROUTES=1. Email sign-in is ported, phone codes aren't: before serving the website from here,
    /// keep phone sign-in off on the website and copy the Node API's SIGN_IN_HASH_PEPPER and email settings.
    /// </summary>
    public static WebServices? FromEnvironment(IReadOnlyDictionary<string, string?> env)
    {
        if (env.GetValueOrDefault("WEB_ROUTES") != "1") return null;
        var dev = env.GetValueOrDefault("AUTH_MODE") == "dev";
        if (dev && env.GetValueOrDefault("NODE_ENV") == "production") throw new ConfigurationException("AUTH_MODE=dev is not allowed when NODE_ENV=production.");
        return new WebServices
        {
            Tags = StandTags.FromEnvironment(env),
            Origins = (env.GetValueOrDefault("WEB_ORIGINS") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries),
            SecureCookie = !dev,
            ClaimUnknownStands = dev,
        };
    }

    /// <summary>Migrations never run at startup, so a missing one is reported here instead of on a diner's tap.</summary>
    /// <param name="appleSignIn">Website Sign in with Apple is on (APPLE_WEB_SERVICES_ID), which needs 0009.</param>
    public static async Task AssertReady(NpgsqlDataSource pool, bool appleSignIn = false)
    {
        await using var db = await pool.OpenConnectionAsync();
        string[] needed = ["0007_web", "0008_web_wallet", "0013_owner_setup", .. appleSignIn ? new[] { "0009_web_provider_sign_in" } : []];
        foreach (var version in needed)
        {
            if (!await db.QueryFirst("SELECT 1 FROM schema_migrations WHERE version = $1", _ => true, version))
            {
                throw new InvalidOperationException($"WEB_ROUTES=1 requires migration {version}; run the migrate command as the schema owner.");
            }
        }
    }
}
