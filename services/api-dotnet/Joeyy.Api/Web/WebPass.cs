using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Passes;

namespace Joeyy.Api.Web;

/// <summary>Apple Wallet settings for the website's passes: the WALLET_* variables of the Node API.</summary>
public sealed partial record WebWalletConfig(string PassType, string TeamId, string BaseUrl, string SiteUrl, SigningIdentity Identity)
{
    private static readonly string[] Names = ["WALLET_PASS_TYPE_ID", "WALLET_TEAM_ID", "WALLET_SIGNER_CERT", "WALLET_SIGNER_KEY", "WALLET_WWDR_CERT", "PUBLIC_BASE_URL"];

    [GeneratedRegex(@"^pass\.[A-Za-z0-9.-]+\z", RegexOptions.CultureInvariant)]
    private static partial Regex PassTypePattern();

    [GeneratedRegex(@"^[A-Z0-9]{10}\z", RegexOptions.CultureInvariant)]
    private static partial Regex TeamPattern();

    [GeneratedRegex(@"^https://[^/]+\z", RegexOptions.CultureInvariant)]
    private static partial Regex OriginPattern();

    /// <summary>Null when WALLET_PASS_TYPE_ID isn't set: "Add to Apple Wallet" then answers with no link.</summary>
    public static WebWalletConfig? FromEnvironment(IReadOnlyDictionary<string, string?> env)
    {
        string Get(string name) => env.GetValueOrDefault(name) ?? "";
        if (Get(Names[0]).Length == 0) return null;
        if (Names.Where(name => Get(name).Length == 0).ToArray() is { Length: > 0 } missing) throw new ConfigurationException($"Apple Wallet needs {string.Join(", ", missing)}.");
        if (!PassTypePattern().IsMatch(Get("WALLET_PASS_TYPE_ID"))) throw new ConfigurationException("WALLET_PASS_TYPE_ID must look like pass.com.example.card.");
        if (!TeamPattern().IsMatch(Get("WALLET_TEAM_ID"))) throw new ConfigurationException("WALLET_TEAM_ID must be the 10-character Apple team ID.");
        var baseUrl = Get("PUBLIC_BASE_URL") is var url && url.EndsWith('/') ? url[..^1] : url;
        if (!OriginPattern().IsMatch(baseUrl)) throw new ConfigurationException("PUBLIC_BASE_URL must be an https:// origin (Wallet only calls HTTPS).");
        try
        {
            var identity = SigningIdentity.Load(Pem(Get("WALLET_SIGNER_CERT")), Pem(Get("WALLET_SIGNER_KEY")), Get("WALLET_SIGNER_KEY_PASSPHRASE"), Pem(Get("WALLET_WWDR_CERT")));
            // The pass updates itself from this API, but its links open the website, which can have its own address.
            var site = Get("WEB_ORIGINS").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault();
            return new WebWalletConfig(Get("WALLET_PASS_TYPE_ID"), Get("WALLET_TEAM_ID"), baseUrl, site ?? baseUrl, identity);
        }
        catch
        {
            throw new ConfigurationException("The Wallet certificate, key and passphrase don't match, or one isn't readable or has expired.");
        }
    }

    /// <summary>A PEM, or the PEM in base64 (easier to keep in one environment variable).</summary>
    private static byte[] Pem(string value) => value.Contains("-----BEGIN", StringComparison.Ordinal) ? Encoding.UTF8.GetBytes(value) : Convert.FromBase64String(value);
}

/// <summary>What a pass shows. Dates are the stamps on the open card, oldest first.</summary>
public sealed record WebPassCard(
    Guid BusinessId, string Name, string Location, string TimeZone, string Reward, int Punches, int Required, int RewardsReady, string Paper, string Ink,
    List<DateTimeOffset> Dates)
{
    /// <summary>
    /// Everything on the pass as one string, to tell whether it changed. Byte for byte what the Node API stores
    /// (JSON.stringify), or each API would see the other's passes as changed and push again.
    /// </summary>
    public string Snapshot()
    {
        var dates = string.Join(',', Dates.Select(date => Quote(WebJson.Iso(date))));
        return $"{{\"businessId\":{Quote(BusinessId.ToString())},\"name\":{Quote(Name)},\"location\":{Quote(Location)},\"timeZone\":{Quote(TimeZone)}," +
            $"\"reward\":{Quote(Reward)},\"punches\":{Punches},\"required\":{Required},\"rewardsReady\":{RewardsReady}," +
            $"\"paper\":{Quote(Paper)},\"ink\":{Quote(Ink)},\"dates\":[{dates}]}}";
    }

    private static string Quote(string text)
    {
        var json = new StringBuilder("\"");
        foreach (var letter in text)
        {
            json.Append(letter switch
            {
                '"' => "\\\"", '\\' => @"\\", '\b' => "\\b", '\f' => "\\f", '\n' => "\\n", '\r' => "\\r", '\t' => "\\t",
                < ' ' => $"\\u{(int)letter:x4}",
                _ => letter.ToString(),
            });
        }
        return json.Append('"').ToString();
    }
}

/// <summary>The website's .pkpass, in the business's paper and ink. Mirrors buildApplePass in services/api/src/wallet/pass.ts.</summary>
public static class WebPass
{
    public static byte[] Build(WebWalletConfig config, WebPassCard card, Guid serial, string token)
    {
        var files = new List<(string, byte[])> { ("pass.json", JsonSerializer.SerializeToUtf8Bytes(Json(config, card, serial, token), WebJson.Options)) };
        var initials = WebPassArt.Initials(card.Name);
        foreach (var (suffix, scale) in new[] { ("", 1), ("@2x", 2), ("@3x", 3) })
        {
            files.Add(($"icon{suffix}.png", WebPassArt.Icon(scale)));
            files.Add(($"logo{suffix}.png", WebPassArt.Monogram(initials, card.Ink, scale)));
            files.Add(($"strip{suffix}.png", WebPassArt.Strip(card, scale)));
        }
        return PassPackage.Sign(files, config.Identity);
    }

    private sealed record Field(string Key, string Label, string Value)
    {
        public string? TextAlignment { get; init; }
        public string? AttributedValue { get; init; }
        public string? ChangeMessage { get; init; }
    }

    private static object Json(WebWalletConfig config, WebPassCard card, Guid serial, string token)
    {
        var left = card.Required - card.Punches;
        var visits = $"{card.Punches}/{card.Required}";
        var ready = card.RewardsReady > 0;
        var link = $"{config.SiteUrl}/c?open={card.BusinessId}";
        var count = !ready ? new Field("count", "To go", $"{left}")
            : card.RewardsReady > 1 ? new Field("count", "Rewards", $"{card.RewardsReady}")
            : new Field("count", "Visits", visits);
        var back = new List<Field> { new("open", "Your card", link) { AttributedValue = $"<a href=\"{link}\">Open my JOEYY card</a>" } };
        if (card.Dates.Count > 0) back.Add(new("last", "Last visit", WebPassArt.Local(card.Dates[^1], card.TimeZone).ToString("MMM d", CultureInfo.InvariantCulture)));
        if (card.Location.Length > 0) back.Add(new("place", "Where", card.Location));
        // When the pass updates, Wallet shows changeMessage as a notification. It's only set while a reward is
        // ready, and the value stays the same until it's used, so later stamps stay quiet.
        back.Add(ready
            ? new("news", "Reward", $"{card.Reward} is ready at {card.Name}. Use it at the counter.") { ChangeMessage = "%@" }
            : new("news", "Progress", $"{left} {(left == 1 ? "stamp" : "stamps")} to your next reward."));
        back.Add(new("how", "How it works", "Tap the JOEYY stand at the counter after you pay. Each visit adds a stamp."));
        back.Add(new("honoured", "Rewards", $"Set and honoured by {card.Name}."));
        return new
        {
            formatVersion = 1,
            passTypeIdentifier = config.PassType,
            teamIdentifier = config.TeamId,
            organizationName = "JOEYY",
            serialNumber = serial,
            webServiceURL = $"{config.BaseUrl}{WebWallet.ServicePath}",
            authenticationToken = token,
            description = $"{card.Name} stamp card",
            logoText = card.Name,
            backgroundColor = Rgb(card.Paper),
            foregroundColor = Rgb(card.Ink),
            // Labels a step quieter than values: the ink, faded toward the paper.
            labelColor = Rgb(card.Ink, 0.62, card.Paper),
            sharingProhibited = true,
            storeCard = new
            {
                // The header is all that shows while the pass sits in the Wallet stack, so a ready reward takes it
                // over from the visit count.
                headerFields = new[] { ready ? new Field("status", "Reward", "Ready") : new Field("status", "Visits", visits) },
                secondaryFields = new[] { new Field("reward", ready ? "Ready to use" : "Next reward", card.Reward), count with { TextAlignment = "PKTextAlignmentRight" } },
                backFields = back,
            },
        };
    }

    private static string Rgb(string front, double alpha = 1, string over = "#FFFFFF")
    {
        static int[] Channels(string hex) => [.. Convert.FromHexString(hex.AsSpan(1)).Select(value => (int)value)];
        var mixed = Channels(front).Zip(Channels(over), (top, under) => (int)Math.Floor(top * alpha + under * (1 - alpha) + 0.5));
        return $"rgb({string.Join(", ", mixed)})";
    }
}
