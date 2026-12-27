using SkiaSharp;

namespace Joeyy.Api.Native;

/// <summary>
/// The pictures on a Wallet pass: the app's cut-paper card (apps/ios/JOEYY/Shared/Design/PaperCard.swift). One piece of
/// coloured card per stamp in the cafe's shape, over a deep strip with the stamped beans. Keep the shapes, colours and
/// the way a cafe's look is picked in step with the app. The only words are the cafe's name in the logo corner, because
/// iOS 27 cuts logoText off after about seven letters. Everything else is a field, so VoiceOver reads it.
/// </summary>
public static class WalletCardArt
{
    internal enum Shape { Tracks, Puffs, Stones }

    private static readonly SKColor Free = new(0x8F, 0xE8, 0xD6);
    private static readonly float[] BeanTilt = [24, -18, 14, -26, 20];

    /// <summary>A cafe's colour (<paramref name="Solid"/>), its dark version for text and stamps, and its shape.</summary>
    internal sealed record Look(Shape Shape, SKColor Solid, SKColor Deep)
    {
        public SKColor Tint => Mix(Solid, SKColors.White, 0.55f);
        /// <summary>Small labels on the deep colour.</summary>
        public SKColor Label => Mix(Solid, SKColors.White, 0.35f);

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

    private static SKColor Mix(SKColor from, SKColor to, float amount)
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
        var look = Look.For(card.CafeId);
        canvas.Clear(look.Deep);
        var art = new SKRect(0, 58, 358, 238);
        Paper(canvas, look, card, art);
        Grain(canvas, art, scale);
        var perRow = card.Target <= 6 ? card.Target : (card.Target + 1) / 2;
        var rows = (card.Target + perRow - 1) / perRow;
        Beans(canvas, look, card, new SKRect(26, art.Bottom + 6, 332, art.Bottom + 92), perRow, rows == 1 ? 21 : 17);
    });

    /// <summary>strip.png, 375×144 points: the picture on iPhones before iOS 27.</summary>
    public static byte[] Strip(NativeCard card, int scale) => Png(375, 144, scale, canvas =>
    {
        var look = Look.For(card.CafeId);
        // Exactly the pass's background colour, so the picture runs into the rest of the card.
        canvas.Clear(look.Deep);
        var art = new SKRect(0, 0, 375, 86);
        Paper(canvas, look, card, art);
        Grain(canvas, art, scale);
        Beans(canvas, look, card, new SKRect(16, art.Bottom, 359, 144), card.Target, card.Target > 8 ? 13.5f : 17);
    });

    private static readonly Lazy<SKTypeface?> NameFont = new(() =>
        SKTypeface.FromStream(typeof(WalletCardArt).Assembly.GetManifestResourceStream("Oswald_600SemiBold")));

    /// <summary>False for a name in letters the font doesn't have (Japanese, say): the pass then uses logoText instead.</summary>
    public static bool CanDrawName(string name) => NameFont.Value is { } font && name.Trim().Length > 0 && font.ContainsGlyphs(name.Trim());

    /// <summary>The logo corner: a bean in the cafe's colour and the cafe's name, on two lines when that lets it be bigger.</summary>
    public static byte[] Logo(NativeCard card, int width, int height, int scale) => Png(width, height, scale, canvas =>
    {
        var look = Look.For(card.CafeId);
        var radius = Math.Min(13, height * 0.4f);
        Bean(canvas, radius * 0.95f, height / 2f, radius, 20, look.Solid, look.Deep);
        if (!CanDrawName(card.CafeName)) return;
        var left = radius * 1.9f + 7;
        var room = width - left - 1;
        using var font = new SKFont(NameFont.Value, 100) { Subpixel = true, Hinting = SKFontHinting.None };
        float Size(string[] lines) => Math.Min(lines.Length == 1 ? 20 : Math.Min(17, height * 0.47f), 100 * room / lines.Max(line => font.MeasureText(line)));
        var words = card.CafeName.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var lines = Enumerable.Range(1, words.Length)
            .Select(cut => new[] { string.Join(' ', words[..cut]), string.Join(' ', words[cut..]) }.Where(line => line.Length > 0).ToArray())
            // The biggest lettering; between equals, the most even split.
            .OrderByDescending(Size).ThenBy(split => split.Max(line => font.MeasureText(line))).First();
        // A very long name gets an ellipsis rather than tiny letters.
        font.Size = Math.Max(9, Size(lines));
        using var paint = new SKPaint { Color = SKColors.White, IsAntialias = true };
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

    /// <summary>The same bean on the cafe's dark colour. Wallet rounds the corners.</summary>
    public static byte[] Icon(NativeCard card, int scale) => Png(38, 38, scale, canvas =>
    {
        var look = Look.For(card.CafeId);
        canvas.Clear(look.Deep);
        Bean(canvas, 19, 19, 13, 20, look.Solid, look.Deep);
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

    // Stamps

    private static void Beans(SKCanvas canvas, Look look, NativeCard card, SKRect area, int perRow, float radius)
    {
        var rows = (card.Target + perRow - 1) / perRow;
        float across = area.Width / perRow, down = area.Height / rows;
        radius = Math.Min(radius, across / 2 - 1);
        for (var index = 0; index < card.Target; index++)
        {
            float x = area.Left + across * (index % perRow + 0.5f), y = area.Top + down * (index / perRow + 0.5f);
            // The last spot is the free drink.
            if (index == card.Target - 1)
            {
                var full = card.Stamps >= card.Target;
                Spot(canvas, x, y, radius, Free, full);
                Cup(canvas, x, y, radius, full ? look.Deep : Free);
            }
            else if (index < card.Stamps) Bean(canvas, x, y, radius, BeanTilt[index % 5], look.Solid, look.Deep);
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
