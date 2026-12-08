using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>What the website's diner routes need. The same settings as the Node API, plus WEB_ROUTES to switch them on.</summary>
public sealed record WebServices
{
    public required StandTags Tags { get; init; }
    public required IImageLinks Images { get; init; }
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

    /// <summary>
    /// Null unless WEB_ROUTES=1. Keep it off outside development until sign-in is ported: these routes don't do
    /// that yet, and the Node API does.
    /// </summary>
    public static WebServices? FromEnvironment(IReadOnlyDictionary<string, string?> env)
    {
        if (env.GetValueOrDefault("WEB_ROUTES") != "1") return null;
        var dev = env.GetValueOrDefault("AUTH_MODE") == "dev";
        if (dev && env.GetValueOrDefault("NODE_ENV") == "production") throw new ConfigurationException("AUTH_MODE=dev is not allowed when NODE_ENV=production.");
        return new WebServices
        {
            Tags = StandTags.FromEnvironment(env),
            Images = ImageLinks.FromEnvironment(env),
            Origins = (env.GetValueOrDefault("WEB_ORIGINS") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries),
            SecureCookie = !dev,
            ClaimUnknownStands = dev,
        };
    }

    /// <summary>Migrations never run at startup, so a missing one is reported here instead of on a diner's tap.</summary>
    public static async Task AssertReady(NpgsqlDataSource pool)
    {
        await using var db = await pool.OpenConnectionAsync();
        foreach (var version in new[] { "0007_web", "0009_web_reliability" })
        {
            if (!await db.QueryFirst("SELECT 1 FROM schema_migrations WHERE version = $1", _ => true, version))
            {
                throw new InvalidOperationException($"WEB_ROUTES=1 requires migration {version}; run the migrate command as the schema owner.");
            }
        }
    }
}

/// <summary>An error the website reads as { error, code, message }. Mirrors ApiError on the Node API's /v1/web routes.</summary>
public sealed class WebError(int status, string code, string message) : Exception(message)
{
    public int Status { get; } = status;
    public string Code { get; } = code;

    public static WebError Invalid(string code, string message) => new(400, code, message);
    public static WebError NotFound(string message) => new(404, "notFound", message);
}
