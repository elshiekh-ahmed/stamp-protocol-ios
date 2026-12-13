using System.Globalization;
using SkiaSharp;

namespace Joeyy.Api.Web;

/// <summary>
/// The website pass's pictures: the shapes, angles, inks and fonts of services/api/src/wallet/art.ts, which match the
/// website's passport page. Measurements are in points; <c>scale</c> makes the @2x and @3x sizes.
/// </summary>
public static class WebPassArt
{
    private static readonly SKColor[] Inks = [new(0x2E, 0x4A, 0x8A), new(0xA0, 0x30, 0x2A), new(0x3B, 0x6B, 0x4A), new(0x6A, 0x3D, 0x8A)];
    private static readonly Lazy<SKTypeface> OswaldMedium = Font("Oswald_500Medium");
    private static readonly Lazy<SKTypeface> OswaldSemiBold = Font("Oswald_600SemiBold");
    private static readonly Lazy<SKTypeface> InstrumentSerif = Font("InstrumentSerif_400Regular");

    private static Lazy<SKTypeface> Font(string name) => new(() =>
        SKTypeface.FromStream(typeof(WebPassArt).Assembly.GetManifestResourceStream(name)) ?? throw new InvalidOperationException($"Missing font {name}"));

    /// <summary>A small stable number from a business ID, so each place's stamps sit the same way every time.</summary>
    private static int Seed(Guid businessId) => businessId.ToString().Aggregate(0, (value, letter) => (value * 31 + letter) % 997);

    /// <summary>"Norema Cafe" → "NC", "Tallow &amp; Rye" → "TR".</summary>
    public static string Initials(string name)
    {
        var words = name.Replace('&', ' ').Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var letters = words.Length > 1 ? words.Take(2).SelectMany(word => word.EnumerateRunes().Take(1)) : name.EnumerateRunes().Take(2);
        return string.Concat(letters).ToUpperInvariant();
    }

    /// <summary>An instant in the business's time zone, or in UTC for a zone this machine doesn't know.</summary>
    public static DateTimeOffset Local(DateTimeOffset instant, string timeZone) =>
        TimeZoneInfo.TryFindSystemTimeZoneById(timeZone, out var zone) ? TimeZoneInfo.ConvertTime(instant, zone) : instant.ToUniversalTime();

    /// <summary>The passport page as a 375 × 123 pt strip: dated ink stamps, then dashed empty slots.</summary>
    public static byte[] Strip(WebPassCard card, int scale)
    {
        const float width = 375, height = 123;
        // Wallet trims the strip's sides on narrower cards, so keep the stamps clear of the edges.
        const float padX = 34;
        var seed = Seed(card.BusinessId);
        var perRow = card.Required <= 6 ? card.Required : (card.Required + 1) / 2;
        var rows = (card.Required + perRow - 1) / perRow;
        float cellWidth = (width - padX * 2) / perRow, cellHeight = (height - 10) / rows;
        var unit = Math.Min(cellWidth, cellHeight);
        return Png(width, height, scale, canvas =>
        {
            canvas.Clear(SKColor.Parse(card.Paper));
            SecurityLines(canvas, 25, 7, Inks[0].WithAlpha(18));
            SecurityLines(canvas, -25, 9, Inks[1].WithAlpha(13));
            for (var index = 0; index < card.Required; index++)
            {
                canvas.Save();
                canvas.Translate(padX + cellWidth * (index % perRow) + cellWidth / 2, 5 + cellHeight * (index / perRow) + cellHeight / 2);
                if (index < card.Punches) Stamp(canvas, card, index, seed, cellWidth, unit);
                else EmptySlot(canvas, card, index, unit);
                canvas.Restore();
            }
        });
    }

    private static void SecurityLines(SKCanvas canvas, float degrees, float gap, SKColor color)
    {
        using var paint = new SKPaint { Color = color, IsAntialias = true };
        canvas.Save();
        canvas.RotateDegrees(degrees);
        for (var x = -60 * gap; x <= 60 * gap; x += gap) canvas.DrawRect(x, -420, 0.3f, 840, paint);
        canvas.Restore();
    }

    private static void Stamp(SKCanvas canvas, WebPassCard card, int index, int seed, float cellWidth, float unit)
    {
        var ink = Inks[(index + seed) % Inks.Length];
        // One layer, so the whole stamp sinks into the paper like ink.
        using var layer = new SKPaint { BlendMode = SKBlendMode.Multiply, Color = SKColors.Black.WithAlpha(224) };
        canvas.SaveLayer(layer);
        canvas.RotateDegrees((index + seed) * 29 % 34 - 17);
        using var outer = new SKPath();
        using var inner = new SKPath();
        switch ((index + seed) % 3)
        {
            case 0:
                outer.AddCircle(0, 0, unit * 0.43f);
                inner.AddCircle(0, 0, unit * 0.43f - 3.4f);
                break;
            case 1:
                var box = Centered(Math.Min(cellWidth * 0.9f, unit * 1.05f) / 2, unit * 0.66f / 2);
                outer.AddRoundRect(box, 4, 4);
                inner.AddRoundRect(SKRect.Inflate(box, -3.4f, -3.4f), 2.5f, 2.5f);
                break;
            default:
                var oval = Centered(Math.Min(cellWidth * 0.47f, unit * 0.54f), unit * 0.35f);
                outer.AddOval(oval);
                inner.AddOval(SKRect.Inflate(oval, -3.4f, -3.4f));
                break;
        }
        using var wash = new SKPaint { Color = ink.WithAlpha(15), IsAntialias = true };
        canvas.DrawPath(outer, wash);
        using var line = new SKPaint { Color = ink, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 2.2f };
        canvas.DrawPath(outer, line);
        line.StrokeWidth = 0.9f;
        canvas.DrawPath(inner, line);
        var label = index < card.Dates.Count ? Local(card.Dates[index], card.TimeZone).ToString("MMM d", CultureInfo.InvariantCulture).ToUpperInvariant() : "JOEYY";
        CenteredText(canvas, label, unit * 0.04f, OswaldSemiBold.Value, unit * 0.22f, ink);
        CenteredText(canvas, $"NO. {index + 1}", unit * 0.2f, OswaldMedium.Value, unit * 0.11f, ink, spacing: 0.8f);
        canvas.Restore();
    }

    private static void EmptySlot(SKCanvas canvas, WebPassCard card, int index, float unit)
    {
        var ink = SKColor.Parse(card.Ink);
        var last = index == card.Required - 1;
        using var dashes = SKPathEffect.CreateDash([3.2f, 2.6f], 0);
        using var line = new SKPaint { Color = ink.WithAlpha(107), IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 1.2f, PathEffect = dashes };
        canvas.DrawCircle(0, 0, unit * 0.3f, line);
        CenteredText(canvas, last ? "FREE" : $"{index + 1}", unit * 0.06f, OswaldMedium.Value, unit * (last ? 0.15f : 0.17f), ink.WithAlpha(153));
    }

    /// <summary>The logo slot: the restaurant's initials in a thin ring, like the passport page's header.</summary>
    public static byte[] Monogram(string initials, string inkHex, int scale) => Png(50, 50, scale, canvas =>
    {
        var ink = SKColor.Parse(inkHex);
        using var ring = new SKPaint { Color = ink.WithAlpha(128), IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 1.2f };
        canvas.Translate(25, 0);
        canvas.DrawCircle(0, 25, 23.5f, ring);
        // Letters the font doesn't have would draw as boxes; an empty ring looks better.
        if (InstrumentSerif.Value.ContainsGlyphs(initials)) CenteredText(canvas, initials, 31.5f, InstrumentSerif.Value, 20, ink);
    });

    /// <summary>The app icon Wallet shows on the lock screen and in notifications: the JOEYY tile.</summary>
    public static byte[] Icon(int scale) => Png(29, 29, scale, canvas =>
    {
        using var tile = new SKPaint { Color = new SKColor(0xEF, 0xE6, 0xD2), IsAntialias = true };
        using var dot = new SKPaint { Color = new SKColor(0x11, 0x15, 0x22), IsAntialias = true };
        canvas.DrawRoundRect(0, 0, 29, 29, 7, 7, tile);
        canvas.DrawCircle(14.5f, 14.5f, 5.8f, dot);
    });

    private static SKRect Centered(float halfWidth, float halfHeight) => new(-halfWidth, -halfHeight, halfWidth, halfHeight);

    /// <summary>Text centred on x = 0, with its baseline at <paramref name="y"/>.</summary>
    private static void CenteredText(SKCanvas canvas, string text, float y, SKTypeface typeface, float size, SKColor color, float spacing = 0)
    {
        using var paint = new SKPaint { Color = color, IsAntialias = true };
        using var font = new SKFont(typeface, size) { Subpixel = true, Hinting = SKFontHinting.None, Edging = SKFontEdging.Antialias };
        if (spacing == 0)
        {
            canvas.DrawText(text, 0, y, SKTextAlign.Center, font, paint);
            return;
        }
        var widths = text.Select(letter => font.MeasureText(letter.ToString()) + spacing).ToArray();
        var x = -widths.Sum() / 2;
        for (var i = 0; i < text.Length; x += widths[i++]) canvas.DrawText(text[i].ToString(), x, y, SKTextAlign.Left, font, paint);
    }

    private static byte[] Png(float width, float height, int scale, Action<SKCanvas> draw)
    {
        using var bitmap = new SKBitmap((int)width * scale, (int)height * scale);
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
}
