using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;

namespace Joeyy.Api.Partner;

/// <summary>A business as PUT /business saves it. A picture's Has… is false when its key was left out, which keeps it.</summary>
public sealed record BusinessInput(string Name, string Location, string TimeZone, bool HasLogoKey = false, string? LogoKey = null,
    bool HasStorePhotoKey = false, string? StorePhotoKey = null);

/// <summary>
/// Punch is null for a bean, like every card published before businesses could choose. Look is null for a card drawn
/// by its artwork alone, and Mood is null for a dark one. Products is null for a paper card.
/// </summary>
public sealed record Theme(string LightPaper, string LightInk, string DarkPaper, string DarkInk, string Typeface, string Artwork, bool AllowsMotion, string? Punch = null, string? Look = null, string? Mood = null, ProductList? Products = null);

/// <summary>
/// The products a card shows as its stamps, in the order they fill it. Equal when the contents and order are, so that two
/// themes compare by what they look like (a plain list compares by reference).
/// </summary>
public sealed class ProductList : List<string>, IEquatable<ProductList>
{
    public ProductList() { }
    public ProductList(IEnumerable<string> products) : base(products) { }

    public bool Equals(ProductList? other) => other is not null && this.SequenceEqual(other, StringComparer.Ordinal);
    public override bool Equals(object? other) => Equals(other as ProductList);
    public override int GetHashCode() => this.Aggregate(0, (hash, product) => HashCode.Combine(hash, product));
}

/// <summary>A card's rules and look. Two that are equal would look and behave identically (Node's sameProgram).</summary>
public sealed record ProgramInput(int RequiredPunches, string RewardDescription, Theme Theme, string? CoverKey, int? MinMinutesBetweenStamps);

/// <summary>
/// Server-side copies of the apps' rules, ported from services/api/src/validation.ts with the same codes and messages.
/// Text is trimmed and counted the way JavaScript and Swift do it, so the limits match the Node API and the apps.
/// </summary>
public static partial class PartnerValidation
{
    public const int NameLimit = 40;
    public const int LocationLimit = 120;
    public const int RewardLimit = 60;
    public const int AddressLimit = 200;
    // These lists are copies of shared/card-options.json; .github/scripts/shared-lists.mjs checks that they match.
    private static readonly string[] Typefaces = ["standard", "rounded", "serif", "monospaced"];
    private static readonly string[] Artworks = ["rail", "cloud", "stone"];
    /// <summary>The same lists as CardLook and CardMood in the app and validation.ts. Only ever add to them.</summary>
    internal static readonly string[] Looks = ["slopes", "waves", "cutOut", "bigStamp", "print", "stripes", "checks", "bigName"];
    internal static readonly string[] Moods = ["dark", "light", "bright"];
    /// <summary>The products a card can show as its stamps: CardProduct in the app. Only ever add to them.</summary>
    internal static readonly string[] Products =
    [
        "latteHeart", "latteRosetta", "latteTulip", "americano",
        "icedLatte", "coldBrew", "icedCaramel", "icedMocha",
        "togoRed", "togoPink", "togoGreen", "togoBlue",
        "bobaMilk", "bobaStrawberry", "bobaMatcha", "bobaThai",
        "doughnutPink", "doughnutChocolate", "doughnutVanilla", "doughnutCherry",
        "croissantPlain", "croissantChocolate", "cookieChip", "cookieCocoa",
        "tokenStar", "tokenHeart", "tokenCheck", "tokenSmile", "tokenLogo",
    ];
    public const int ProductLimit = 4;

    /// <summary>
    /// Every IANA zone and alias, exact case: services/api/src/time-zones.txt, the Node API's list (how to refresh it
    /// is in validation.ts). TimeZoneInfo alone won't do: it also takes Windows names such as "Pacific Standard Time".
    /// </summary>
    internal static readonly HashSet<string> TimeZones = LoadTimeZones();

    private static HashSet<string> LoadTimeZones()
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("TimeZones")!;
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.Ordinal);
    }

    /// <summary>JavaScript's String.prototype.trim() removes these, which isn't quite .NET's list.</summary>
    private static readonly char[] JsWhitespace =
        ['\t', '\n', '\v', '\f', '\r', ' ', '\u00A0', '\u1680', '\u2000', '\u2001', '\u2002', '\u2003', '\u2004', '\u2005', '\u2006',
         '\u2007', '\u2008', '\u2009', '\u200A', '\u2028', '\u2029', '\u202F', '\u205F', '\u3000', '\uFEFF'];

    public static string JsTrim(string text) => text.Trim(JsWhitespace);

    /// <summary>Character count as Swift's String.count sees it (grapheme clusters), so limits match the apps.</summary>
    public static int CharacterCount(string text) => new StringInfo(text).LengthInTextElements;

    public static ApiError UnknownImage() => ApiError.Invalid("unknownImage", "Upload the image again, then save.");

    private static ApiError InvalidTheme() =>
        ApiError.Invalid("invalidTheme", "Card colors must provide at least 4.5:1 text contrast in light and dark mode.");

    /// <summary>The property's value, or null when it's absent (JavaScript's undefined). JSON null is a value.</summary>
    private static JsonElement? Get(JsonElement body, string name) => body.TryGetProperty(name, out var value) ? value : null;

    /// <summary>A JSON string's text. Null for any other value, or for text the database can't store (a lone surrogate or U+0000).</summary>
    private static string? Text(JsonElement? value)
    {
        if (value is not { ValueKind: JsonValueKind.String } text) return null;
        try { return text.GetString() is { } read && !read.Contains('\0') ? read : null; }
        catch (InvalidOperationException) { return null; }
    }

    private static bool IsNullOrAbsent(JsonElement? value) => value is null or { ValueKind: JsonValueKind.Null };

    /// <summary>A whole number, as JavaScript's Number.isInteger sees it (10.0 counts).</summary>
    private static int? Integer(JsonElement? value, int min, int max) =>
        value is { ValueKind: JsonValueKind.Number } number && number.TryGetDouble(out var n) && Math.Floor(n) == n && n >= min && n <= max ? (int)n : null;

    /// <summary>Accepts an issued image key or null. Ownership and kind are checked against the database.</summary>
    private static string? ImageKey(JsonElement? value)
    {
        if (value is { ValueKind: JsonValueKind.Null }) return null;
        return Text(value) is { } key && ImageStore.IsKey(key) ? key : throw UnknownImage();
    }

    public static BusinessInput ParseBusiness(JsonElement? body)
    {
        if (body is not { ValueKind: JsonValueKind.Object } value) throw ApiError.Invalid("invalidBody", "Send a JSON object.");
        var name = Text(Get(value, "name")) is { } raw ? JsTrim(raw) : "";
        if (name.Length == 0) throw ApiError.Invalid("missingName", "Enter your business name.");
        if (CharacterCount(name) > NameLimit) throw ApiError.Invalid("nameTooLong", $"Use {NameLimit} characters or fewer for the business name.");
        var location = Get(value, "location");
        if (location is not null && Text(location) is null) throw ApiError.Invalid("invalidLocation", "Location must be text.");
        var place = JsTrim(Text(location) ?? "");
        if (CharacterCount(place) > LocationLimit) throw ApiError.Invalid("locationTooLong", $"Use {LocationLimit} characters or fewer for the location.");
        var zone = Get(value, "timeZone");
        var timeZone = IsNullOrAbsent(zone) ? "UTC" : Text(zone);
        if (timeZone is null || !TimeZones.Contains(timeZone)) throw ApiError.Invalid("invalidTimeZone", "Use an IANA time zone, such as America/Los_Angeles.");
        var logo = Get(value, "logoKey");
        var store = Get(value, "storePhotoKey");
        return new BusinessInput(name, place, timeZone,
            logo is not null, logo is null ? null : ImageKey(logo), store is not null, store is null ? null : ImageKey(store));
    }

    /// <summary>Accepts "#RRGGBB" (any case) and returns it uppercased, or null if malformed.</summary>
    private static string? Hex(JsonElement? value) => Text(value) is { } text && HexPattern().IsMatch(text) ? text.ToUpperInvariant() : null;

    [GeneratedRegex(@"^#[0-9a-fA-F]{6}\z", RegexOptions.CultureInvariant)]
    private static partial Regex HexPattern();

    /// <summary>WCAG contrast ratio, identical to MerchantTheme.contrast.</summary>
    public static double Contrast(string first, string second)
    {
        static double Luminance(string hex)
        {
            var value = int.Parse(hex.AsSpan(1), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            double Component(int shift)
            {
                var component = ((value >> shift) & 255) / 255.0;
                return component <= 0.04045 ? component / 12.92 : Math.Pow((component + 0.055) / 1.055, 2.4);
            }
            return Component(16) * 0.2126 + Component(8) * 0.7152 + Component(0) * 0.0722;
        }
        var (a, b) = (Luminance(first), Luminance(second));
        return (Math.Max(a, b) + 0.05) / (Math.Min(a, b) + 0.05);
    }

    /// <summary>An optional setting that must be one of <paramref name="allowed"/>. Null when it's absent or null.</summary>
    private static string? Choice(JsonElement theme, string name, string[] allowed)
    {
        var value = Get(theme, name);
        if (IsNullOrAbsent(value)) return null;
        return Text(value) is { } text && allowed.Contains(text) ? text
            : throw ApiError.Invalid("invalidTheme", $"{name} must be one of {string.Join(", ", allowed)}.");
    }

    private static ProductList? ParseProducts(JsonElement? value)
    {
        if (IsNullOrAbsent(value)) return null;
        var products = value is { ValueKind: JsonValueKind.Array } list ? list.EnumerateArray().Select(item => Text(item)).ToList() : [];
        if (products.Count is < 1 or > ProductLimit || products.Distinct().Count() != products.Count || !products.All(Products.Contains))
        {
            throw ApiError.Invalid("invalidTheme", $"products must be 1 to {ProductLimit} different values from {string.Join(", ", Products)}.");
        }
        return new ProductList(products!);
    }

    public static Theme ParseTheme(JsonElement? theme)
    {
        if (theme is not { ValueKind: JsonValueKind.Object } value) throw InvalidTheme();
        var (lightPaper, lightInk) = (Hex(Get(value, "lightPaper")), Hex(Get(value, "lightInk")));
        var (darkPaper, darkInk) = (Hex(Get(value, "darkPaper")), Hex(Get(value, "darkInk")));
        if (lightPaper is null || lightInk is null || darkPaper is null || darkInk is null) throw InvalidTheme();
        if (Contrast(lightPaper, lightInk) < 4.5 || Contrast(darkPaper, darkInk) < 4.5) throw InvalidTheme();
        var typeface = Text(Get(value, "typeface"));
        if (typeface is null || !Typefaces.Contains(typeface)) throw ApiError.Invalid("invalidTheme", $"typeface must be one of {string.Join(", ", Typefaces)}.");
        var artwork = Text(Get(value, "artwork"));
        if (artwork is null || !Artworks.Contains(artwork)) throw ApiError.Invalid("invalidTheme", $"artwork must be one of {string.Join(", ", Artworks)}.");
        if (Get(value, "allowsMotion") is not { ValueKind: JsonValueKind.True or JsonValueKind.False } motion) throw ApiError.Invalid("invalidTheme", "allowsMotion must be true or false.");
        string? punch = null;
        if (Get(value, "punch") is var chosen && !IsNullOrAbsent(chosen))
        {
            punch = Text(chosen);
            if (punch is null || !PunchShapes.All.Contains(punch)) throw ApiError.Invalid("invalidTheme", $"punch must be one of {string.Join(", ", PunchShapes.All)}.");
            // Saved as "no choice", so choosing the bean on an older card isn't a change to publish.
            if (punch == PunchShapes.Bean) punch = null;
        }
        var look = Choice(value, "look", Looks);
        var mood = Choice(value, "mood", Moods);
        // Saved as "no choice", so choosing dark on an older card isn't a change to publish.
        if (mood == "dark") mood = null;
        // Covers are uploaded through the API and served by short-lived URLs; clients can't set one.
        if (!IsNullOrAbsent(Get(value, "coverURL"))) throw ApiError.Invalid("invalidTheme", "coverURL is set by the server. Upload a cover image instead.");
        return new Theme(lightPaper, lightInk, darkPaper, darkInk, typeface, artwork, motion.GetBoolean(), punch, look, mood, ParseProducts(Get(value, "products")));
    }

    public static ProgramInput ParseProgram(JsonElement? body)
    {
        if (body is not { ValueKind: JsonValueKind.Object } value) throw ApiError.Invalid("invalidBody", "Send a JSON object.");
        var punches = Integer(Get(value, "requiredPunches"), 3, 12) ?? throw ApiError.Invalid("invalidPunches", "Choose between 3 and 12 punches.");
        var reward = Text(Get(value, "rewardDescription")) is { } raw ? JsTrim(raw) : "";
        if (reward.Length == 0) throw ApiError.Invalid("missingReward", "Describe the reward customers earn.");
        if (CharacterCount(reward) > RewardLimit) throw ApiError.Invalid("rewardTooLong", $"Use {RewardLimit} characters or fewer for the reward.");
        var theme = ParseTheme(Get(value, "theme"));
        // The cover travels with the theme, as theme.coverKey. Leaving it out publishes without a cover.
        var cover = Get(value.GetProperty("theme"), "coverKey");
        var coverKey = IsNullOrAbsent(cover) ? null : ImageKey(cover);
        // Optional: absent or null means no limit, which is the default (JOEYY sets none).
        var minutes = Get(value, "minMinutesBetweenStamps");
        int? limit = null;
        if (!IsNullOrAbsent(minutes))
        {
            limit = Integer(minutes, 1, 1440) ?? throw ApiError.Invalid("invalidMinMinutes", "Choose between 1 and 1440 minutes, or no limit.");
        }
        return new ProgramInput(punches, reward, theme, coverKey, limit);
    }

    /// <summary>
    /// True when a publish doesn't mention the wait between stamps, which keeps the live one: the iPhone app doesn't
    /// know the setting and must not clear it. Null still means no wait.
    /// </summary>
    public static bool KeepsWait(JsonElement? body) => body is { ValueKind: JsonValueKind.Object } value && Get(value, "minMinutesBetweenStamps") is null;

    /// <summary>Where an owner wants their stand brought: <c>{ address }</c>.</summary>
    public static string ParseStandRequest(JsonElement? body)
    {
        if (body is not { ValueKind: JsonValueKind.Object } value) throw ApiError.Invalid("invalidBody", "Send a JSON object.");
        var address = Text(Get(value, "address")) is { } raw ? JsTrim(raw) : "";
        if (address.Length == 0) throw ApiError.Invalid("missingAddress", "Enter the address for your stand.");
        // The database counts code points, so a few very long emoji could pass here and not there: hold both limits.
        if (CharacterCount(address) > AddressLimit || address.EnumerateRunes().Count() > 4 * AddressLimit)
        {
            throw ApiError.Invalid("addressTooLong", $"Use {AddressLimit} characters or fewer for the address.");
        }
        return address;
    }

    /// <summary>
    /// Parses an ISO 8601 instant that includes a time zone (for example ...Z or ...-08:00), with JavaScript's rules:
    /// a day past the end of its month rolls into the next, 24:00 is the next midnight, and digits past milliseconds
    /// are dropped. Null (a missing or repeated query value) is refused like any other malformed value.
    /// </summary>
    public static DateTimeOffset ParseInstant(string? value, string name)
    {
        var match = value is null ? Match.Empty : InstantPattern().Match(value);
        if (!match.Success) throw ApiError.Invalid("invalidRange", $"{name} must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z.");
        int Part(int group) => match.Groups[group].Success ? int.Parse(match.Groups[group].ValueSpan, CultureInfo.InvariantCulture) : 0;
        var (year, month, day, hour, minute, second) = (Part(1), Part(2), Part(3), Part(4), Part(5), Part(6));
        var millis = match.Groups[7].Success ? int.Parse(match.Groups[7].Value.PadRight(3, '0')[..3], CultureInfo.InvariantCulture) : 0;
        var zone = match.Groups[8].Value;
        var (zoneHours, zoneMinutes) = zone == "Z" ? (0, 0) : (int.Parse(zone.AsSpan(1, 2), CultureInfo.InvariantCulture), int.Parse(zone.AsSpan(4, 2), CultureInfo.InvariantCulture));
        if (month is < 1 or > 12 || day is < 1 or > 31 || hour > 24 || (hour == 24 && (minute + second > 0 || match.Groups[7].Value.Trim('0').Length > 0)) || minute > 59 || second > 59 || zoneHours > 23 || zoneMinutes > 59)
        {
            throw ApiError.Invalid("invalidRange", $"{name} is not a valid date.");
        }
        var offset = new TimeSpan(zoneHours, zoneMinutes, 0) * (zone.StartsWith('-') ? -1 : 1);
        try
        {
            return new DateTimeOffset(year, month, 1, 0, 0, 0, TimeSpan.Zero)
                .AddDays(day - 1).AddHours(hour).AddMinutes(minute).AddSeconds(second).AddMilliseconds(millis) - offset;
        }
        catch (ArgumentOutOfRangeException)
        {
            // Years 0000 and 9999 can run past what .NET holds. Postgres reads these as -infinity and infinity, which
            // select the same rows as such early or late instants.
            return year < 5000 ? DateTimeOffset.MinValue : DateTimeOffset.MaxValue;
        }
    }

    [GeneratedRegex(@"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?(Z|[+-][0-9]{2}:[0-9]{2})\z", RegexOptions.CultureInvariant)]
    private static partial Regex InstantPattern();
}
