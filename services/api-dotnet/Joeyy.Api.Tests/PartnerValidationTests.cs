using System.Text.Json;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Partner;

namespace Joeyy.Api.Tests;

/// <summary>Ported from services/api/test/validation.test.ts.</summary>
public sealed class PartnerValidationTests
{
    private static JsonElement Parse(object value) => JsonSerializer.SerializeToElement(value);

    private static string Code(Action parse) => Assert.Throws<ApiError>(parse).Code;

    private static Theme Theme(params (string, object?)[] changes) => PartnerValidation.ParseTheme(Parse(Owners.Theme(changes)));

    [Fact]
    public void TimeZonesAreIanaNamesAndAliasesSavedAsSent()
    {
        string Zone(object? zone) => PartnerValidation.ParseBusiness(Parse(new { name = "a", timeZone = zone })).TimeZone;
        foreach (var zone in new[] { "America/Los_Angeles", "Asia/Kolkata", "Asia/Calcutta", "Europe/Kyiv", "Europe/Kiev", "US/Pacific", "UTC" })
            Assert.Equal(zone, Zone(zone));
        foreach (var zone in new object[] { "Mars/Olympus", "asia/kolkata", "+05:30", "Pacific Standard Time", "Factory", "", 5 })
            Assert.Equal("invalidTimeZone", Code(() => Zone(zone)));
        // Wallet art shows dates in the saved zone, so the tz database must know every name on the list (the aspnet base image ships tzdata-legacy for the aliases; CI installs it).
        Assert.All(PartnerValidation.TimeZones, zone => Assert.True(TimeZoneInfo.TryFindSystemTimeZoneById(zone, out _), zone));
    }

    [Fact]
    public void EveryCardPalettePresetInTheAppPassesTheContrastRule()
    {
        // JOEYY/BusinessModels.swift CardPalette.all
        string[][] presets =
        [
            ["#F7EFD9", "#2F241E", "#2F241E", "#F7EFD9"], ["#F5A174", "#351B13", "#5C2C20", "#FFE6D5"],
            ["#DDE9F2", "#213849", "#223844", "#DCE8F2"], ["#E8DFC8", "#353E2D", "#31382D", "#F0E7D2"],
            ["#F2CB58", "#443015", "#49391D", "#FFE6A5"], ["#CED9BA", "#283B2B", "#293D30", "#E0EACF"],
            ["#D6C9EC", "#342545", "#392A49", "#EEDFFB"],
        ];
        foreach (var preset in presets) Theme(("lightPaper", preset[0]), ("lightInk", preset[1]), ("darkPaper", preset[2]), ("darkInk", preset[3]));
        Assert.Equal(21, Math.Round(PartnerValidation.Contrast("#000000", "#FFFFFF")));
    }

    [Fact]
    public void ThemesAreNormalizedAndRejectedWhenInvalid()
    {
        Assert.Equal("#F7EFD9", Theme(("lightPaper", "#f7efd9")).LightPaper);
        foreach (var change in new (string, object?)[] { ("lightInk", "#EEEEEE"), ("darkInk", "F7EFD9"), ("darkInk", "#F7EFD9\n"), ("typeface", "comic"), ("artwork", "paper"), ("allowsMotion", "yes"), ("punch", "surfboard"), ("punch", 3), ("look", "steps"), ("look", 1), ("mood", "gloomy"), ("coverURL", "https://example.com/a.jpg") })
        {
            Assert.Equal("invalidTheme", Code(() => Theme(change)));
        }
        Assert.Equal("invalidTheme", Code(() => PartnerValidation.ParseTheme(Parse("plain"))));
        foreach (var shape in PunchShapes.All) Assert.Equal(shape == "bean" ? null : shape, Theme(("punch", shape)).Punch);
        Assert.Null(Theme(("punch", null)).Punch);
        foreach (var look in PartnerValidation.Looks) Assert.Equal(look, Theme(("look", look)).Look);
        foreach (var mood in PartnerValidation.Moods) Assert.Equal(mood == "dark" ? null : mood, Theme(("mood", mood)).Mood);
        Assert.Equal(Theme(), Theme(("look", null), ("mood", null)));
    }

    [Fact]
    public void ProductsAreOneToFourDifferentOnesAndCompareByContentsAndOrder()
    {
        foreach (var product in PartnerValidation.Products) Assert.Equal([product], Theme(("products", new[] { product })).Products!);
        Assert.Equal(Theme(), Theme(("products", null)));
        var pair = Theme(("products", new[] { "cookieChip", "latteHeart" }));
        Assert.Equal(["cookieChip", "latteHeart"], pair.Products!);
        // Two separate lists, as the saved card and a new publish are.
        var again = Theme(("products", new[] { "cookieChip", "latteHeart" }));
        Assert.True(pair == again);
        Assert.Equal(pair.GetHashCode(), again.GetHashCode());
        Assert.False(pair == Theme(("products", new[] { "latteHeart", "cookieChip" })));
        Assert.False(pair == Theme());
        foreach (var products in new object[] { Array.Empty<string>(), new[] { "pizza" }, new[] { 3 }, new string?[] { null }, "latteHeart", new { }, new[] { "latteHeart", "latteHeart" }, PartnerValidation.Products[..5] })
        {
            Assert.Equal("invalidTheme", Code(() => Theme(("products", products))));
        }
    }

    [Fact]
    public void ProgramRulesMatchProgramDraftValidated()
    {
        ProgramInput Program(params (string Name, object? Value)[] changes)
        {
            var program = Owners.Program(10, "  One drink  ");
            foreach (var (name, value) in changes) program[name] = value;
            return PartnerValidation.ParseProgram(Parse(program));
        }
        Assert.Equal("One drink", Program().RewardDescription);
        Assert.Equal(10, Program(("requiredPunches", 10.0)).RequiredPunches);
        foreach (var punches in new object[] { 2, 13, 4.5, "4", true })
        {
            Assert.Equal("invalidPunches", Code(() => Program(("requiredPunches", punches))));
        }
        Assert.Equal("missingReward", Code(() => Program(("rewardDescription", "   "))));
        Assert.Equal("missingReward", Code(() => Program(("rewardDescription", null))));
        Assert.Equal("rewardTooLong", Code(() => Program(("rewardDescription", new string('x', 61)))));
        Program(("rewardDescription", new string('x', 60)));
        // The business's own repeat-stamp limit is optional; absent or null means none.
        Assert.Null(Program().MinMinutesBetweenStamps);
        Assert.Null(Program(("minMinutesBetweenStamps", null)).MinMinutesBetweenStamps);
        Assert.Equal(30, Program(("minMinutesBetweenStamps", 30)).MinMinutesBetweenStamps);
        foreach (var minutes in new object[] { 0, 1441, 2.5, "30" })
        {
            Assert.Equal("invalidMinMinutes", Code(() => Program(("minMinutesBetweenStamps", minutes))));
        }
        Assert.Equal("invalidBody", Code(() => PartnerValidation.ParseProgram(null)));
        // Two programs that would look and behave the same are equal.
        Assert.Equal(Program(), Program(("theme", Owners.Theme(("lightPaper", "#f7efd9"), ("coverKey", null)))));
    }

    [Fact]
    public void BusinessRulesMatchPartnerStoreSaveBusiness()
    {
        BusinessInput Business(object body) => PartnerValidation.ParseBusiness(Parse(body));
        Assert.Equal(new BusinessInput("Norema", "Seattle", "UTC"), Business(new { name = " Norema ", location = " Seattle\u00A0\uFEFF" }));
        Assert.Equal("missingName", Code(() => Business(new { name = "" })));
        Assert.Equal("missingName", Code(() => Business(new { name = 5 })));
        Assert.Equal("nameTooLong", Code(() => Business(new { name = new string('x', 41) })));
        Assert.Equal("invalidLocation", Code(() => Business(new { name = "a", location = (string?)null })));
        Assert.Equal("locationTooLong", Code(() => Business(new { name = "a", location = new string('x', 121) })));
        Assert.Equal("UTC", Business(new { name = "a", timeZone = (string?)null }).TimeZone);
        Assert.Equal(new BusinessInput("a", "", "UTC", true, null), Business(new { name = "a", logoKey = (string?)null }));
        Assert.Equal("unknownImage", Code(() => Business(new { name = "a", logoKey = 42 })));
        Assert.Equal("invalidBody", Code(() => PartnerValidation.ParseBusiness(Parse(new[] { 1 }))));
        // Text the database can't store is refused like a missing value, never a 500.
        Assert.Equal("missingName", Code(() => PartnerValidation.ParseBusiness(JsonDocument.Parse("{\"name\":\"\\ud800\"}").RootElement)));
        Assert.Equal("missingName", Code(() => Business(new { name = "a\0b" })));
    }

    [Fact]
    public void LimitsCountCharactersTheWaySwiftDoes()
    {
        Assert.Equal(1, PartnerValidation.CharacterCount("\u2615\uFE0F"));
        Assert.Equal(1, PartnerValidation.CharacterCount("\U0001F469\u200D\U0001F469\u200D\U0001F467"));
        PartnerValidation.ParseBusiness(Parse(new { name = string.Concat(Enumerable.Repeat("\u2615\uFE0F", 40)) }));
    }

    [Fact]
    public void InstantsFollowJavaScriptsDateRules()
    {
        DateTimeOffset At(string value) => PartnerValidation.ParseInstant(value, "to");
        Assert.Equal(DateTimeOffset.Parse("2026-11-09T16:00:00Z"), At("2026-11-09T08:00:00-08:00"));
        Assert.Equal(DateTimeOffset.Parse("2026-03-02T00:00:00Z"), At("2026-02-30T00:00Z"));
        Assert.Equal(DateTimeOffset.Parse("2026-01-02T00:00:00Z"), At("2026-01-01T24:00Z"));
        Assert.Equal(DateTimeOffset.Parse("2026-01-01T00:00:00.123Z"), At("2026-01-01T00:00:00.123456789Z"));
        Assert.Equal(DateTimeOffset.MinValue, At("0000-01-01T00:00Z"));
        foreach (var value in new[] { "2026-13-01T00:00Z", "2026-01-32T00:00Z", "2026-01-01T24:00:01Z", "2026-01-01T24:00:00.0001Z", "2026-01-01T23:60Z", "2026-01-01T00:00+24:00" })
        {
            Assert.Equal("to is not a valid date.", Assert.Throws<ApiError>(() => At(value)).Message);
        }
        foreach (var value in new[] { "2026-11-05", "2026-11-05T00:00", " 2026-11-05T00:00Z", "2026-11-05T00:00Z\n", "\uFF12\uFF10\uFF12\uFF16-11-05T00:00Z" })
        {
            Assert.Equal("to must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z.", Assert.Throws<ApiError>(() => At(value)).Message);
        }
    }
}
