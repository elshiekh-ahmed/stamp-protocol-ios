using Joeyy.Api.Infrastructure;
using SkiaSharp;

namespace Joeyy.Api.Native;

/// <summary>
/// The pictures on a Wallet pass: the app's cut-paper card (apps/ios/JOEYY/Shared/Design/PaperCard.swift). One piece of
/// coloured card per stamp in the cafe's shape, over a deep strip with the stamped punches. Keep the shapes, colours and
/// the way a cafe's look is picked in step with the app. The only words are the cafe's name in the logo corner, because
/// iOS 27 cuts logoText off after about seven letters. Everything else is a field, so VoiceOver reads it.
/// </summary>
public static class WalletCardArt
{
    internal enum Shape { Tracks, Puffs, Stones }

    private static readonly SKColor Free = new(0x8F, 0xE8, 0xD6);
    private static readonly float[] Tilt = [24, -18, 14, -26, 20];

    /// <summary>A punch on a 40×40 square, the same drawing as PunchShape.swift: inked areas, inked lines, and lines left without ink.</summary>
    private sealed record Punch(string Ink, string Lines = "", float LineWidth = 0, string Crease = "", float CreaseWidth = 0);

    private const string Star = "M20 5L24.47 14.85L35.22 16.06L27.23 23.35L29.4 33.94L20 28.6L10.6 33.94L12.77 23.35L4.78 16.06L15.53 14.85Z";

    /// <summary>Every shape in <see cref="PunchShapes"/> except the bean, which <see cref="Bean"/> draws.</summary>
    private static readonly Dictionary<string, Punch> Punches = new()
    {
        ["book"] = new("M20 11C15 7 8 6.5 3 8.5V30.5C8 28.5 15 29 20 33C25 29 32 28.5 37 30.5V8.5C32 6.5 25 7 20 11Z", Crease: "M20 12V31", CreaseWidth: 2.6f),
        ["bread"] = new("M8 20C1 15 5 7 12 7H28C35 7 39 15 32 20V31Q32 34 29 34H11Q8 34 8 31Z", Crease: "M15 14L13 20M22 14L20 20M29 14L27 20", CreaseWidth: 2.8f),
        ["cup"] = new("M5 9H28V19C28 26 23 31 16.5 31C10 31 5 26 5 19Z", "M27 12.5C38 11 37 24 26 23.5M6.7 34.7H26.3", 3.4f),
        ["flower"] = new(string.Concat(Enumerable.Range(0, 5).Select(petal => Oval(20 + 9.5 * Math.Sin(petal * Math.Tau / 5), 20 - 9.5 * Math.Cos(petal * Math.Tau / 5), 7.6, 7.6))) + Oval(20, 20, 6, 6),
            Crease: Oval(20, 20, 2.3, 2.3), CreaseWidth: 4.6f),
        ["paw"] = new(Oval(20, 27, 10, 8.5) + Oval(7, 18, 4, 5) + Oval(15, 10, 4, 5.5) + Oval(25, 10, 4, 5.5) + Oval(33, 18, 4, 5)),
        ["scissors"] = new("", "M14 26L27 5M26 26L13 5" + Oval(11, 31, 5, 5) + Oval(29, 31, 5, 5), 4),
        ["star"] = new(Star, Star, 3),
        ["heart"] = new("M20 35C6 26 3 20 4 14C5 4 16 3 20 12C24 3 35 4 36 14C37 20 34 26 20 35Z"),
        ["leaf"] = new("M34 5C14 5 4 14 7 32C25 35 35 25 34 5Z", Crease: "M7 32L24 16", CreaseWidth: 2.8f),
    };

    private static string Oval(double x, double y, double width, double height) => FormattableString.Invariant(
        $"M{x - width:0.###} {y:0.###}a{width} {height} 0 1 0 {width * 2} 0a{width} {height} 0 1 0 {-width * 2} 0z");

    /// <summary>A cafe's colour (<paramref name="Solid"/>), its dark version for text and stamps, and its shape.</summary>
    internal sealed record Look(Shape Shape, SKColor Solid, SKColor Deep)
    {
        public SKColor Ink { get; init; } = SKColors.White;
        public SKColor Tint => Mix(Solid, SKColors.White, 0.55f);
        /// <summary>Small labels on the deep colour.</summary>
        public SKColor Label => Mix(Solid, SKColors.White, 0.35f);

        /// <summary>The published look when the card has one. Its stamps are drawn in the ink on light paper.</summary>
        public static Look For(NativeCard card) => card.Design is not { } design ? For(card.CafeId)
            : new(For(card.CafeId).Shape, design.Ink == SKColors.White ? design.Solid : design.Ink, design.Background) { Ink = design.Ink };

        /// <summary>The same pick as LiveCafes.place in the app, so a cafe has one look everywhere.</summary>
        public static Look For(Guid cafeId) => (cafeId.ToByteArray().Sum(part => part) % 3) switch
        {
            0 => Of(Shape.Tracks, new(0xFF, 0x8A, 0x4C)),
            1 => Of(Shape.Puffs, new(0x8C, 0xCB, 0xF7)),
            _ => Of(Shape.Stones, new(0xDD, 0xB0, 0x94)),
        };

        private static Look Of(Shape shape, SKColor solid)
        {
            solid.ToHsv(out var hue, out var saturation, out _);
            return new(shape, solid, SKColor.FromHsv(hue, Math.Min(88, 55 + saturation * 0.5f), 36));
        }

        /// <summary>One layer of cut paper: the first stamps are the deepest, the last the lightest.</summary>
        public SKColor Layer(int index, int count)
        {
            var step = (float)index / Math.Max(1, count - 1);
            var middle = Mix(Deep, Solid, 0.45f);
            return step < 0.5f ? Mix(middle, Solid, 0.5f + step) : Mix(Solid, SKColors.White, (step - 0.5f) * 0.6f);
        }
    }

    internal static SKColor Mix(SKColor from, SKColor to, float amount)
    {
        byte Channel(byte a, byte b) => (byte)Math.Round(a + (b - a) * amount);
        return new(Channel(from.Red, to.Red), Channel(from.Green, to.Green), Channel(from.Blue, to.Blue));
    }

    /// <summary>
    /// artwork.png, 358×448 points: fills the whole pass on iOS 27. Seen on a phone: Wallet enlarges it by about 9%, trims
    /// 14 points off each side, writes over the top 45, and covers everything below 338 with the title and footer.
    /// </summary>
    public static byte[] Artwork(NativeCard card, int scale) => Png(358, 448, scale, canvas =>
    {
        var look = Look.For(card);
        canvas.Clear(look.Deep);
        if (card.Design is { Products.Count: > 0 } design)
        {
            Grain(canvas, new SKRect(0, 0, 358, 448), scale);
            ProductCardArt.Draw(canvas, card, design, new SKRect(24, 52, 334, 330));
            return;
        }
        var art = new SKRect(0, 58, 358, 238);
        Paper(canvas, look, card, art);
        Grain(canvas, art, scale);
        var perRow = card.Target <= 6 ? card.Target : (card.Target + 1) / 2;
        var rows = (card.Target + perRow - 1) / perRow;
        Stamps(canvas, look, card, new SKRect(26, art.Bottom + 6, 332, art.Bottom + 92), perRow, rows == 1 ? 21 : 17);
    });

    /// <summary>strip.png, 375×144 points: the picture on iPhones before iOS 27.</summary>
    public static byte[] Strip(NativeCard card, int scale) => Png(375, 144, scale, canvas =>
    {
        var look = Look.For(card);
        // Exactly the pass's background colour, so the picture runs into the rest of the card.
        canvas.Clear(look.Deep);
        if (card.Design is { Products.Count: > 0 } design)
        {
            ProductCardArt.Draw(canvas, card, design, new SKRect(14, 6, 361, 140));
            return;
        }
        var art = new SKRect(0, 0, 375, 86);
        Paper(canvas, look, card, art);
        Grain(canvas, art, scale);
        Stamps(canvas, look, card, new SKRect(16, art.Bottom, 359, 144), card.Target, card.Target > 8 ? 13.5f : 17);
    });

    private static readonly Lazy<SKTypeface?> NameFont = new(() =>
        SKTypeface.FromStream(typeof(WalletCardArt).Assembly.GetManifestResourceStream("Oswald_600SemiBold")));

    /// <summary>False for a name in letters the font doesn't have (Japanese, say): the pass then uses logoText instead.</summary>
    public static bool CanDrawName(string name) => NameFont.Value is { } font && name.Trim().Length > 0 && font.ContainsGlyphs(name.Trim());

    /// <summary>
    /// The logo corner: the cafe's name as big as the corner allows, on two lines when that lets it be bigger, after a punch
    /// in the cafe's colour. A card of products already has pictures, so there the name gets the punch's room too.
    /// </summary>
    public static byte[] Logo(NativeCard card, int width, int height, int scale) => Png(width, height, scale, canvas =>
    {
        var look = Look.For(card);
        var radius = Math.Min(13, height * 0.4f);
        var canDraw = CanDrawName(card.CafeName);
        var onlyName = canDraw && card.Design is { Products.Count: > 0 };
        if (!onlyName) Stamp(canvas, card.Punch, radius * 0.95f, height / 2f, radius, 20, look);
        if (!canDraw) return;
        var left = onlyName ? 0 : radius * 1.9f + 7;
        var room = width - left - 1;
        using var font = new SKFont(NameFont.Value, 100) { Subpixel = true, Hinting = SKFontHinting.None };
        float Size(string[] lines) => Math.Min(lines.Length == 1 ? Math.Min(34, height * 0.85f) : height * 0.47f, 100 * room / lines.Max(line => font.MeasureText(line)));
        var words = card.CafeName.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var lines = Enumerable.Range(1, words.Length)
            .Select(cut => new[] { string.Join(' ', words[..cut]), string.Join(' ', words[cut..]) }.Where(line => line.Length > 0).ToArray())
            // The biggest lettering; between equals, the most even split.
            .OrderByDescending(Size).ThenBy(split => split.Max(line => font.MeasureText(line))).First();
        // A very long name gets an ellipsis rather than tiny letters.
        font.Size = Math.Max(9, Size(lines));
        using var paint = new SKPaint { Color = look.Ink, IsAntialias = true };
        var step = font.Size * 1.1f;
        var baseline = height / 2f + font.Size * 0.36f - step * (lines.Length - 1) / 2;
        foreach (var line in lines)
        {
            var text = line;
            while (text.Length > 1 && font.MeasureText(text) > room + 0.5f) text = text.TrimEnd('…')[..^1].TrimEnd() + "…";
            canvas.DrawText(text, left, baseline, SKTextAlign.Left, font, paint);
            baseline += step;
        }
    });

    /// <summary>The same punch on the cafe's dark colour. Wallet rounds the corners.</summary>
    public static byte[] Icon(NativeCard card, int scale) => Png(38, 38, scale, canvas =>
    {
        var look = Look.For(card);
        canvas.Clear(look.Deep);
        Stamp(canvas, card.Punch, 19, 19, 13, 20, look);
    });

    private static byte[] Png(int width, int height, int scale, Action<SKCanvas> draw)
    {
        using var bitmap = new SKBitmap(width * scale, height * scale, SKColorType.Rgba8888, SKAlphaType.Premul);
        using (var canvas = new SKCanvas(bitmap))
        {
            canvas.Clear(SKColors.Transparent);
            canvas.Scale(scale);
            draw(canvas);
        }
        using var image = SKImage.FromBitmap(bitmap);
        using var data = image.Encode(SKEncodedImageFormat.Png, 100);
        return data.ToArray();
    }

    // Cut paper

    private static void Paper(SKCanvas canvas, Look look, NativeCard card, SKRect area)
    {
        canvas.Save();
        canvas.ClipRect(area);
        canvas.Clear(look.Tint);
        if (card.Design?.Cover is { } photo)
        {
            Cover(canvas, photo, area);
            canvas.Restore();
            return;
        }
        canvas.Translate(area.Left, area.Top);
        using var shadow = SKImageFilter.CreateDropShadow(0, -0.8f, 1.3f, 1.3f, new SKColor(0x32, 0x12, 0x06, 92));
        // Later layers sit further back, so they're drawn first.
        for (var index = Math.Min(card.Stamps, card.Target) - 1; index >= 0; index--)
        {
            // Neighbouring stones take turns being lighter and darker, so each one shows.
            var tone = look.Shape == Shape.Stones ? new[] { 1, 4, 0, 3, 6 }[index % 5] * card.Target / 10 : index;
            using var path = Piece(look.Shape, index, card.Target, area.Width, area.Height);
            using var paint = new SKPaint { Color = look.Layer(tone, card.Target), IsAntialias = true, ImageFilter = shadow };
            canvas.DrawPath(path, paint);
        }
        canvas.Restore();
    }

    private static SKPath Piece(Shape shape, int index, int count, float width, float height)
    {
        var step = (float)(index + 1) / count;
        var path = new SKPath { FillType = SKPathFillType.Winding };
        switch (shape)
        {
            case Shape.Tracks:
            {
                float slope = Math.Min(26, height * 0.2f), y = height - step * (height - slope - 4);
                path.AddPoly([new(0, y + slope), new(width, y - slope), new(width, height * 2), new(0, height * 2)]);
                break;
            }
            case Shape.Puffs:
            {
                var across = Math.Max(2, MathF.Round(width / 76));
                float puff = width / across, rise = Math.Min(puff * 0.42f, height * 0.24f), y = height - step * (height - rise - 4);
                var start = index % 2 == 0 ? 0 : -puff / 2;
                path.AddRect(new SKRect(0, y, width, height * 2));
                for (var number = 0; number <= across; number++)
                {
                    path.AddOval(SKRect.Create(start + number * puff, y - rise, puff, rise * 2));
                }
                break;
            }
            default:
            {
                // Little piles of five, one after another.
                int piles = (count + 4) / 5, row = index % 5, pile = index / 5;
                float slot = width / piles, tall = (height - 6) / 5;
                var wide = slot * new[] { 0.88f, 0.74f, 0.8f, 0.56f, 0.4f }[row];
                var nudge = new[] { 0, 0.03f, -0.025f, 0.025f, -0.01f }[row] * slot * (pile == 0 ? 1 : -1);
                path.AddRoundRect(SKRect.Create(slot * (pile + 0.5f) - wide / 2 + nudge, height - (row + 1) * tall - 3, wide, tall - 3), tall / 2, tall / 2);
                break;
            }
        }
        return path;
    }

    /// <summary>A picture filling an area, cut off evenly where it's too long.</summary>
    internal static void Cover(SKCanvas canvas, SKImage picture, SKRect area)
    {
        var size = Math.Max(area.Width / picture.Width, area.Height / picture.Height);
        canvas.DrawImage(picture, SKRect.Create(area.MidX - picture.Width * size / 2, area.MidY - picture.Height * size / 2, picture.Width * size, picture.Height * size),
            new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear));
    }

    // Stamps

    private static void Stamps(SKCanvas canvas, Look look, NativeCard card, SKRect area, int perRow, float radius)
    {
        var rows = (card.Target + perRow - 1) / perRow;
        float across = area.Width / perRow, down = area.Height / rows;
        radius = Math.Min(radius, across / 2 - 1);
        for (var index = 0; index < card.Target; index++)
        {
            float x = area.Left + across * (index % perRow + 0.5f), y = area.Top + down * (index / perRow + 0.5f);
            // The last spot is the reward.
            if (index == card.Target - 1)
            {
                var full = card.Stamps >= card.Target;
                Spot(canvas, x, y, radius, Free, full);
                if (PunchShapes.IsDrink(card.Punch)) Cup(canvas, x, y, radius, full ? look.Deep : Free);
                else Gift(canvas, x, y, radius, full ? look.Deep : Free);
            }
            else if (index < card.Stamps) Stamp(canvas, card.Punch, x, y, radius, Tilt[index % 5], look);
            else Spot(canvas, x, y, radius, SKColors.White.WithAlpha(115), false);
        }
    }

    private static void Spot(SKCanvas canvas, float x, float y, float radius, SKColor rim, bool filled)
    {
        using var fill = new SKPaint { Color = filled ? rim : SKColors.Black.WithAlpha(34), IsAntialias = true };
        canvas.DrawCircle(x, y, radius - 0.8f, fill);
        using var line = new SKPaint { Color = rim, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 1.6f };
        canvas.DrawCircle(x, y, radius - 0.8f, line);
    }

    /// <summary>One stamp in the place's own shape. A shape this version doesn't know is a bean.</summary>
    private static void Stamp(SKCanvas canvas, string shape, float x, float y, float radius, float tilt, Look look) =>
        Stamp(canvas, shape, x, y, radius, tilt, look.Solid, look.Deep);

    internal static void Stamp(SKCanvas canvas, string shape, float x, float y, float radius, float tilt, SKColor ink, SKColor crease)
    {
        if (!Punches.TryGetValue(shape, out var punch))
        {
            Bean(canvas, x, y, radius, tilt, ink, crease);
            return;
        }
        canvas.Save();
        canvas.Translate(x, y);
        // Only a bean still looks right turned a long way.
        canvas.RotateDegrees(tilt * 0.3f);
        canvas.Scale(radius / 20);
        canvas.Translate(-20, -20);
        Fill(canvas, punch.Ink, ink);
        Line(canvas, punch.Lines, ink, punch.LineWidth);
        Line(canvas, punch.Crease, crease, punch.CreaseWidth);
        canvas.Restore();
    }

    private static void Fill(SKCanvas canvas, string drawing, SKColor color)
    {
        if (drawing.Length == 0) return;
        using var path = SKPath.ParseSvgPathData(drawing);
        using var paint = new SKPaint { Color = color, IsAntialias = true };
        canvas.DrawPath(path, paint);
    }

    private static void Line(SKCanvas canvas, string drawing, SKColor color, float width)
    {
        if (drawing.Length == 0) return;
        using var path = SKPath.ParseSvgPathData(drawing);
        using var paint = new SKPaint { Color = color, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = width, StrokeCap = SKStrokeCap.Round, StrokeJoin = SKStrokeJoin.Round };
        canvas.DrawPath(path, paint);
    }

    /// <summary>A wrapped present, for a reward that isn't a drink.</summary>
    internal static void Gift(SKCanvas canvas, float x, float y, float radius, SKColor color)
    {
        canvas.Save();
        canvas.Translate(x, y);
        canvas.Scale(radius / 20);
        Fill(canvas, "M-9 -4H-0.9V0H-9ZM0.9 -4H9V0H0.9ZM-7.6 1.6H-0.9V9.5H-7.6ZM0.9 1.6H7.6V9.5H0.9Z", color);
        Line(canvas, "M0 -4.8C-7 -4.8 -7 -10.8 -3.6 -10.4C-1.2 -10 0 -7 0 -4.8C0 -7 1.2 -10 3.6 -10.4C7 -10.8 7 -4.8 0 -4.8", color, 1.8f);
        canvas.Restore();
    }

    private static void Bean(SKCanvas canvas, float x, float y, float radius, float tilt, SKColor color, SKColor crease)
    {
        canvas.Save();
        canvas.Translate(x, y);
        canvas.RotateDegrees(tilt);
        using var fill = new SKPaint { Color = color, IsAntialias = true };
        canvas.DrawOval(0, 0, radius * 0.72f, radius, fill);
        using var line = new SKPaint { Color = crease, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = radius * 0.14f, StrokeCap = SKStrokeCap.Round };
        using var path = new SKPath();
        path.MoveTo(0, -radius * 0.76f);
        path.CubicTo(radius * 0.4f, -radius * 0.2f, -radius * 0.4f, radius * 0.2f, 0, radius * 0.76f);
        canvas.DrawPath(path, line);
        canvas.Restore();
    }

    private static void Cup(SKCanvas canvas, float x, float y, float radius, SKColor color)
    {
        canvas.Save();
        canvas.Translate(x, y);
        canvas.Scale(radius / 20);
        using var fill = new SKPaint { Color = color, IsAntialias = true };
        using var cup = new SKPath();
        cup.MoveTo(-9, -7);
        cup.LineTo(5, -7);
        cup.LineTo(5, -2);
        cup.CubicTo(5, 2, 2, 4, -2, 4);
        cup.CubicTo(-6, 4, -9, 2, -9, -2);
        cup.Close();
        canvas.DrawPath(cup, fill);
        canvas.DrawRoundRect(SKRect.Create(-10, 6, 16, 2.2f), 1.1f, 1.1f, fill);
        using var handle = new SKPaint { Color = color, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 2 };
        canvas.DrawArc(new SKRect(1.5f, -5.6f, 9, 0.6f), -80, 160, false, handle);
        canvas.Restore();
    }

    /// <summary>The app's quiet paper grain. One small tile repeated, which also keeps the PNGs small enough to download quickly.</summary>
    private static void Grain(SKCanvas canvas, SKRect area, int scale)
    {
        const int size = 128;
        using var tile = new SKBitmap(size, size, SKColorType.Rgba8888, SKAlphaType.Unpremul);
        var random = new Random(4559); // Fixed, so the same card always gives the same picture.
        for (var y = 0; y < size; y++)
        {
            for (var x = 0; x < size; x++)
            {
                var value = random.Next(-2, 3) * 5;
                tile.SetPixel(x, y, value >= 0 ? new SKColor(255, 255, 255, (byte)value) : new SKColor(38, 38, 38, (byte)-value));
            }
        }
        using var shader = SKShader.CreateBitmap(tile, SKShaderTileMode.Repeat, SKShaderTileMode.Repeat, SKMatrix.CreateScale(1f / scale, 1f / scale));
        using var paint = new SKPaint { Shader = shader };
        canvas.DrawRect(area, paint);
    }
}
