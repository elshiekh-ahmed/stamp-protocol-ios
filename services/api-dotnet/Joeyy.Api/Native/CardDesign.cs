using Joeyy.Api.Partner;
using SkiaSharp;

namespace Joeyy.Api.Native;

/// <summary>
/// The look a business published, for its Wallet pass. The colours are worked out like MerchantTheme in the app
/// (PaperCard.swift, CardLook.swift and CardProducts.swift). Without one, a pass keeps the cafe's own paper look.
/// </summary>
public sealed record CardDesign(SKColor Solid, string Mood, IReadOnlyList<string> Products, string Reward)
{
    /// <summary>The business's logo, for the logo stamp. Null draws its punch shape.</summary>
    public SKImage? Logo { get; init; }
    /// <summary>The business's own photo, which then fills the card instead of cut paper.</summary>
    public SKImage? Cover { get; init; }

    public static CardDesign For(ProgramInput program) => new(
        SKColor.Parse(program.Theme.LightPaper), program.Theme.Mood ?? "dark",
        // Newer products than this server knows are left out, like in the app.
        [.. (program.Theme.Products ?? []).Where(product => ProductCardArt.Picture(product) is not null)], program.RewardDescription);

    /// <summary>The same hue at another brightness: quiet for greys, rich for anything with a colour of its own.</summary>
    public SKColor Shade(float brightness)
    {
        Solid.ToHsv(out var hue, out var saturation, out _);
        return saturation < 8 ? SKColor.FromHsv(hue, saturation, brightness * 47) : SKColor.FromHsv(hue, Math.Min(88, 55 + saturation * 0.5f), brightness * 100);
    }

    private SKColor Deep => Shade(0.36f);

    /// <summary>A product card is one flat sheet; any other card has its words and stamps on the deep colour.</summary>
    public SKColor Background => Products.Count == 0 ? Deep : Mood switch { "light" => WalletCardArt.Mix(Solid, SKColors.White, 0.68f), "bright" => Solid, _ => Shade(0.52f) };
    public SKColor Ink => Products.Count == 0 || Mood is not ("light" or "bright") ? SKColors.White : WalletCardArt.Mix(Deep, SKColors.Black, 0.5f);
    public SKColor Label => WalletCardArt.Mix(Ink, Background, 0.2f);
    public SKColor Hole => Mood switch { "light" => WalletCardArt.Mix(Solid, Deep, 0.28f), "bright" => WalletCardArt.Mix(Solid, Deep, 0.62f), _ => Shade(0.26f) };
}
