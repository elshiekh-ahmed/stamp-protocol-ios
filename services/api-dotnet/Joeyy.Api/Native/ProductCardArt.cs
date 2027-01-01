using System.Collections.Concurrent;
using SkiaSharp;

namespace Joeyy.Api.Native;

/// <summary>
/// A product card on a Wallet pass: one sheet of the business's colour with a 3D picture for every stamp and a cut-out
/// for every stamp still to come. The layout, shapes and colours are those of apps/ios/JOEYY/Shared/Design/CardProducts.swift,
/// and Passes/Products holds the same pictures; keep them in step.
/// </summary>
internal static class ProductCardArt
{
    private static readonly SKColor Free = new(0x8F, 0xE8, 0xD6);
    private static readonly SKColor DeepFree = new(0x0B, 0x5D, 0x55);

    private sealed record Shape(string Cut, string Straw = "", bool Round = true, float GiftHeight = 0);

    private static readonly Shape Latte = new(Oval(0, -1, 48.5, 44)), Doughnut = new(Oval(0, 0, 50, 44.5)), Cookie = new(Oval(0, 0, 48, 45)), Badge = new(Oval(0, -1, 45.5, 44.5)),
        Croissant = new("M-24 -30.5Q-14 -37 -7 -37.5Q0 -38 7 -37.5Q14 -37 21 -33.5Q28 -30 33 -25.5Q38 -21 41 -16Q44 -11 46.5 -6.5Q49 -2 49.5 2.5Q50 7 49 13.5Q48 20 45.5 24Q43 28 39.5 30Q36 32 32.5 30Q29 28 25 23.5Q21 19 15.5 16Q10 13 4 12.5Q-2 12 -6.5 14Q-11 16 -15 20.5Q-19 25 -21.5 30Q-24 35 -28 35.75Q-32 36.5 -37 33.25Q-42 30 -44 25Q-46 20 -47 14Q-48 8 -45.5 -0.5Q-43 -9 -38.5 -16.5Q-34 -24 -24 -30.5Z", GiftHeight: 13),
        Boba = new("M-19.5 -1H19.5Q21.5 -1 21.8 -3L30.5 -84Q34 -84.5 34 -87.5Q34 -91 30.5 -91.5A30.5 23.5 0 0 0 -30.5 -91.5L-30.5 -91.5Q-34 -91 -34 -87.5Q-34 -84.5 -30.5 -84L-21.8 -3Q-21.5 -1 -19.5 -1Z", "M10.6 -106L14.8 -130L6.4 -131L2.2 -106Z", false, 44),
        Iced = new("M-19.5 -1H19.5Q21.5 -1 21.8 -3L31 -90Q34.5 -90.5 34.5 -93.5Q34.5 -97 31 -97.5L28 -102H-28L-31 -97.5Q-34.5 -97 -34.5 -93.5Q-34.5 -90.5 -31 -90L-21.8 -3Q-21.5 -1 -19.5 -1Z", "M10 -98L14.4 -134L8.4 -135L4 -98Z", false, 44),
        Togo = new("M-19.5 -1H19.5Q21.5 -1 21.8 -3L30.5 -95Q33.8 -95.5 33.8 -98.5Q33.8 -102 30.5 -102.5L27.5 -109Q26.5 -113 20.5 -113.5H-20.5Q-26.5 -113 -27.5 -109L-30.5 -102.5Q-33.8 -102 -33.8 -98.5Q-33.8 -95.5 -30.5 -95L-21.8 -3Q-21.5 -1 -19.5 -1Z", "", false, 44);

    private static Shape For(string product) => product switch
    {
        _ when product.StartsWith("latte", StringComparison.Ordinal) || product == "americano" => Latte,
        _ when product.StartsWith("iced", StringComparison.Ordinal) || product == "coldBrew" => Iced,
        _ when product.StartsWith("togo", StringComparison.Ordinal) => Togo,
        _ when product.StartsWith("boba", StringComparison.Ordinal) => Boba,
        _ when product.StartsWith("doughnut", StringComparison.Ordinal) => Doughnut,
        _ when product.StartsWith("croissant", StringComparison.Ordinal) => Croissant,
        _ when product.StartsWith("cookie", StringComparison.Ordinal) => Cookie,
        _ => Badge,
    };

    private static string Oval(double x, double y, double width, double height) => FormattableString.Invariant(
        $"M{x - width:0.###} {y:0.###}a{width} {height} 0 1 0 {width * 2} 0a{width} {height} 0 1 0 {-width * 2} 0z");

    private static readonly ConcurrentDictionary<string, SKImage?> Pictures = new();

    /// <summary>Null for a product this version has no picture of.</summary>
    internal static SKImage? Picture(string product) => Pictures.GetOrAdd(product, name =>
    {
        using var file = typeof(ProductCardArt).Assembly.GetManifestResourceStream($"product/{name}");
        using var data = file is null ? null : SKData.Create(file);
        return data is null ? null : SKImage.FromEncodedData(data);
    });

    internal readonly record struct Spot(SKPoint Center, string Product);

    /// <summary>ProductLayout in the app: as many rows as make the products largest, each row in the middle.</summary>
    internal static (float Scale, SKSize Cell, List<Spot> Spots, bool HasCups) Layout(IReadOnlyList<string> products, int count, SKRect area)
    {
        var hasCups = products.Any(product => !For(product).Round);
        var unit = hasCups ? new SKSize(82, 143) : new SKSize(110, 94);
        float Fit(int[] widths) => new[] { hasCups ? 1.3f : 1.2f, area.Width / (widths.Max() * unit.Width), area.Height / (widths.Length * unit.Height) }.Min();
        // The biggest products win, but rows that look the same from the top and the bottom beat slightly bigger ones.
        float Score(int[] widths) => Fit(widths) * (widths.SequenceEqual(Enumerable.Reverse(widths)) ? 1 : 0.75f) * (1 - 0.01f * widths.Length);
        var widths = Enumerable.Range(1, Math.Min(4, count)).Select(rows => Rows(count, rows)).MaxBy(Score)!;
        var scale = Fit(widths);
        var cell = new SKSize(unit.Width * scale, unit.Height * scale);
        var spots = new List<Spot>();
        for (var row = 0; row < widths.Length; row++)
        {
            var width = widths[row];
            for (var column = 0; column < width; column++)
            {
                var shift = products.Count > 2 ? spots.Count / products.Count * 2 : 0;
                spots.Add(new(new(area.MidX + (column - (width - 1) / 2f) * cell.Width, area.MidY + (row - (widths.Length - 1) / 2f) * cell.Height),
                    products[(spots.Count + shift) % products.Count]));
            }
        }
        return (scale, cell, spots, hasCups);
    }

    /// <summary>How many go in each row, as even as they can be: 3, 2, 3 for eight and 2, 3, 3, 2 for ten.</summary>
    internal static int[] Rows(int count, int rows)
    {
        int[] longer = (rows, count % rows) switch
        {
            (3, 1) => [1],
            (3, 2) => [0, 2],
            (4, 2) => [1, 2],
            (_, var extra) => [.. Enumerable.Range(0, extra)],
        };
        return [.. Enumerable.Range(0, rows).Select(row => count / rows + (longer.Contains(row) ? 1 : 0))];
    }

    public static void Draw(SKCanvas canvas, NativeCard card, CardDesign design, SKRect area)
    {
        var (scale, cell, spots, hasCups) = Layout(design.Products, card.Target, area);
        for (var index = 0; index < spots.Count; index++)
        {
            var (center, product) = spots[index];
            var shape = For(product);
            // Round things beside standing cups are drawn smaller, like in the app.
            var small = shape.Round && hasCups;
            var bottom = center.Y + cell.Height / 2;
            canvas.Save();
            canvas.Translate(center.X, !shape.Round ? bottom - 6 * scale : small ? bottom - 54 * scale : center.Y);
            canvas.Scale(small ? scale * 0.72f : scale);
            if (index < card.Stamps && Picture(product) is { } picture) Stamp(canvas, picture, shape, product, card, design);
            else Hole(canvas, shape, design, index == card.Target - 1);
            canvas.Restore();
        }
    }

    private static readonly SKSamplingOptions Smooth = new(SKFilterMode.Linear, SKMipmapMode.Linear);

    private static void Stamp(SKCanvas canvas, SKImage picture, Shape shape, string product, NativeCard card, CardDesign design)
    {
        canvas.DrawImage(picture, shape.Round ? SKRect.Create(-88, -88, 176, 176) : SKRect.Create(-85, -162, 170, 214), Smooth);
        if (product != "tokenLogo") return;
        const float radius = 28, middle = -2;
        if (design.Logo is { } logo)
        {
            canvas.Save();
            using var circle = new SKPath();
            circle.AddCircle(0, middle, radius);
            canvas.ClipPath(circle, antialias: true);
            WalletCardArt.Cover(canvas, logo, SKRect.Create(-radius, middle - radius, radius * 2, radius * 2));
            canvas.Restore();
        }
        else WalletCardArt.Stamp(canvas, card.Punch, 0, middle, 18, 0, design.Shade(0.52f), new SKColor(0xFB, 0xF5, 0xEC));
    }

    private static void Hole(SKCanvas canvas, Shape shape, CardDesign design, bool isReward)
    {
        using var cut = SKPath.ParseSvgPathData(shape.Cut);
        if (shape.Straw.Length > 0)
        {
            using var straw = SKPath.ParseSvgPathData(shape.Straw);
            using var behind = new SKPaint { Color = isReward ? Free : design.Hole, IsAntialias = true };
            canvas.DrawPath(straw, behind);
        }
        using (var fill = new SKPaint { Color = isReward ? Free : design.Hole, IsAntialias = true }) canvas.DrawPath(cut, fill);
        // The edge of the card throws a shadow into the hole: everything around the hole, blurred and moved in.
        canvas.Save();
        canvas.ClipPath(cut, antialias: true);
        using (var around = new SKPath { FillType = SKPathFillType.EvenOdd })
        {
            around.AddRect(SKRect.Create(-150, -250, 300, 400));
            around.AddPath(cut);
            using var blur = SKMaskFilter.CreateBlur(SKBlurStyle.Normal, 2.6f);
            using var shadow = new SKPaint { Color = SKColors.Black.WithAlpha((byte)(isReward ? 76 : 128)), IsAntialias = true, MaskFilter = blur };
            canvas.Translate(2.5f, 3.5f);
            canvas.DrawPath(around, shadow);
        }
        canvas.Restore();
        using (var rim = new SKPaint { Color = SKColors.White.WithAlpha(76), IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 0.9f }) canvas.DrawPath(cut, rim);
        if (shape == Doughnut && !isReward)
        {
            using var middle = new SKPaint { Color = design.Background, IsAntialias = true };
            canvas.DrawOval(0, -1, 10, 8.6f, middle);
        }
        if (isReward) WalletCardArt.Gift(canvas, 0, -shape.GiftHeight, 27, DeepFree);
    }
}
