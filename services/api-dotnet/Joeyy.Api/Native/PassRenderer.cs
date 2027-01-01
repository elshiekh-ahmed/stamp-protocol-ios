using Joeyy.Api.Infrastructure;
using System.Text.Json;
using Joeyy.Api.Passes;
using SkiaSharp;

namespace Joeyy.Api.Native;

/// <summary>
/// Builds the Apple Wallet .pkpass in the cafe's colours, like its card in the app. One pass carries two looks:
/// posterGeneric (iOS 27 and later) with our picture across the whole card, and storeCard for older iPhones, where the
/// picture is a strip. Wallet picks. <see cref="WalletCardArt"/> draws the pictures and <see cref="PassPackage"/> signs.
/// The Node reference (services/api/wallet.mjs) still draws the first, plain pass.
/// </summary>
public sealed class PassRenderer(NativeConfig config)
{
    /// <param name="token">Empty for a pass that doesn't update itself.</param>
    public Task<byte[]> Render(NativeCard card, string token) => Task.Run(() => Build(card, token));

    private byte[] Build(NativeCard card, string token)
    {
        var files = new List<(string Name, byte[] Bytes)> { ("pass.json", PassJson(card, token)) };
        foreach (var (suffix, scale) in new[] { ("", 1), ("@2x", 2), ("@3x", 3) })
        {
            files.Add(($"icon{suffix}.png", WalletCardArt.Icon(card, scale)));
            files.Add(($"logo{suffix}.png", WalletCardArt.Logo(card, 160, 50, scale)));
            files.Add(($"primaryLogo{suffix}.png", WalletCardArt.Logo(card, 126, 30, scale)));
            files.Add(($"strip{suffix}.png", WalletCardArt.Strip(card, scale)));
            // Every iPhone with iOS 27 is @2x or @3x.
            if (scale > 1) files.Add(($"artwork{suffix}.png", WalletCardArt.Artwork(card, scale)));
        }
        return PassPackage.Sign(files, new SigningIdentity(config.Signer, config.Wwdr));
    }

    private sealed record Field(string Key, string Label, string Value, string? TextAlignment = null);

    private byte[] PassJson(NativeCard card, string token)
    {
        var look = WalletCardArt.Look.For(card);
        var left = Math.Max(0, card.Target - card.Stamps);
        var count = $"{card.Stamps} of {card.Target}";
        var ready = card.RewardsAvailable;
        var design = card.Design;
        var prize = design is null ? PunchShapes.IsDrink(card.Punch) ? "drink" : "reward" : Prize(design.Reward);
        // A reward in the business's own words can't be made plural by adding an s.
        var free = design is not null ? ready == 1 ? $"Your free {prize}" : $"{ready} rewards" : ready == 1 ? $"1 free {prize}" : $"{ready} free {prize}s";
        var terms = design is null ? "Cafe Wallet Prototype test pass. Not redeemable for real purchases." : "A card from the JOEYY test app, to try. Not redeemable for real purchases.";
        return JsonSerializer.SerializeToUtf8Bytes(new
        {
            formatVersion = 1,
            passTypeIdentifier = config.PassType,
            teamIdentifier = config.TeamId,
            serialNumber = card.Id,
            organizationName = "JOEYY",
            description = $"{card.CafeName} stamp card",
            // The logo picture has the name; iOS 27 would cut this off ("Monorai…").
            logoText = WalletCardArt.CanDrawName(card.CafeName) ? null : card.CafeName,
            backgroundColor = Rgb(look.Deep),
            foregroundColor = Rgb(look.Ink),
            labelColor = Rgb(design?.Label ?? look.Label),
            footerBackgroundColor = Rgb(look.Deep),
            // The top of the picture is already dark.
            suppressHeaderDarkening = true,
            webServiceURL = token.Length == 0 ? null : config.BaseUrl + "/wallet",
            authenticationToken = token.Length == 0 ? null : token,
            // No barcode: stamps come from the stand, nothing scans the pass, and it would cover the picture.
            posterGeneric = new
            {
                headerFields = new[] { new Field("poster-stamps", "STAMPS", count) },
                // Without a label, Wallet shows the first one as the title.
                primaryFields = new[] { new Field("poster-progress", "", left == 0 ? $"Your free {prize} is ready" : $"{left} more to a free {prize}") },
                footerFields = new[]
                {
                    // Wallet doesn't show this label, so the value has to make sense alone.
                    new Field("poster-rewards", ready > 0 ? "READY TO USE" : "TO GET A STAMP", ready > 0 ? ready > 1 || design is null ? $"{free} ready to use" : $"{free} is ready to use" : "Scan the stand for a stamp"),
                },
                backFields = new[] { new Field("poster-terms", "Prototype", terms) },
            },
            storeCard = new
            {
                headerFields = new[] { new Field("stamps", "STAMPS", count) },
                secondaryFields = new[]
                {
                    ready > 0 ? new Field("rewards", "READY TO USE", free) : new Field("rewards", "NEXT REWARD", $"Free {prize}"),
                    new Field("left", "TO GO", $"{left}", "PKTextAlignmentRight"),
                },
                backFields = new[] { new Field("terms", "Prototype", terms) },
            },
        }, Json);
    }

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };

    /// <summary>"Latte" and "Free Latte" both read "latte" in the middle of a sentence; "$5 off" stays as it is.</summary>
    private static string Prize(string reward)
    {
        var words = reward.Trim();
        if (words.StartsWith("free ", StringComparison.OrdinalIgnoreCase)) words = words[5..].TrimStart();
        return words.Length > 1 && char.IsUpper(words[0]) && !char.IsUpper(words[1]) ? char.ToLowerInvariant(words[0]) + words[1..] : words;
    }

    private static string Rgb(SKColor color) => $"rgb({color.Red},{color.Green},{color.Blue})";
}
