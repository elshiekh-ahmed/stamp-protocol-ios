using Joeyy.Api.Infrastructure;
using SkiaSharp;

namespace Joeyy.Api.Images;

public sealed record ProcessedImage(byte[] Data, string ContentType, string Extension, int Width, int Height);

/// <summary>Image rules (docs/backend-spec.md sections 8.1 and 10). Mirrors processImage in services/api/src/images.ts.</summary>
public static class ImageProcessing
{
    public static readonly string[] Kinds = ["logo", "cover", "store"];
    /// <summary>The largest upload the API accepts.</summary>
    public const int MaxUploadBytes = 5 * 1024 * 1024;
    /// <summary>Refuses decompression bombs: a small file that decodes to an enormous bitmap.</summary>
    private const long MaxInputPixels = 50_000_000;

    public static ApiError UnsupportedType() => new(415, "unsupportedImageType", "Use a PNG or JPEG image.");
    public static ApiError TooLarge() => new(413, "imageTooLarge", "Use an image smaller than 5 MB.");
    private static ApiError Unreadable() => ApiError.Invalid("invalidImage", "This image couldn't be read. Choose a different PNG or JPEG.");

    /// <summary>
    /// Checks that the bytes really are a PNG or JPEG (the Content-Type header is not trusted), then re-encodes them.
    /// Re-encoding applies the camera's rotation, converts to sRGB, scales oversized images down to fit 1024 (logo)
    /// or 2048 (photos) pixels, and drops all metadata (EXIF, including GPS location), so nothing but pixels is stored.
    /// </summary>
    public static async Task<ProcessedImage> Process(byte[] data, string kind)
    {
        if (data.Length == 0) throw Unreadable();
        if (data.Length > MaxUploadBytes) throw TooLarge();
        await OneAtATime.WaitAsync();
        try { return Reencode(data, kind == "logo" ? 1024 : 2048); }
        catch (Exception error) when (error is not ApiError) { throw Unreadable(); }
        finally { OneAtATime.Release(); }
    }

    /// <summary>
    /// Re-encoding holds the whole picture at full size (up to 200 MB at the pixel limit), unlike sharp in the Node API,
    /// which streams. One at a time keeps parallel uploads from exhausting the container's memory.
    /// </summary>
    private static readonly SemaphoreSlim OneAtATime = new(1);

    private static ProcessedImage Reencode(byte[] data, int maxDimension)
    {
        using var encoded = SKData.CreateCopy(data);
        using var codec = SKCodec.Create(encoded) ?? throw Unreadable();
        var png = codec.EncodedFormat == SKEncodedImageFormat.Png;
        if (!png && codec.EncodedFormat != SKEncodedImageFormat.Jpeg) throw UnsupportedType();
        var (width, height) = (codec.Info.Width, codec.Info.Height);
        // Checked from the header, before anything is decoded.
        if ((long)width * height > MaxInputPixels) throw Unreadable();

        // Decoding into sRGB converts from the file's colour profile, if it has one. A truncated or damaged file fails.
        var alpha = png ? SKAlphaType.Premul : SKAlphaType.Opaque;
        using var decoded = new SKBitmap(new SKImageInfo(width, height, SKColorType.Rgba8888, alpha, SKColorSpace.CreateSrgb()));
        if (codec.GetPixels(decoded.Info, decoded.GetPixels()) != SKCodecResult.Success) throw Unreadable();
        decoded.SetImmutable();

        // The camera's rotation (EXIF orientation) turns the stored pixels upright; scaling never enlarges.
        var origin = codec.EncodedOrigin;
        var sideways = origin is SKEncodedOrigin.LeftTop or SKEncodedOrigin.RightTop or SKEncodedOrigin.RightBottom or SKEncodedOrigin.LeftBottom;
        var (uprightWidth, uprightHeight) = sideways ? (height, width) : (width, height);
        var scale = Math.Min(1, (double)maxDimension / Math.Max(uprightWidth, uprightHeight));
        var outWidth = Math.Max(1, (int)Math.Round(uprightWidth * scale, MidpointRounding.AwayFromZero));
        var outHeight = Math.Max(1, (int)Math.Round(uprightHeight * scale, MidpointRounding.AwayFromZero));

        // The output has no colour space: its pixels are already sRGB, and the encoders then write no profile.
        // Skia's encoders write no EXIF or other metadata either.
        using var output = new SKBitmap(new SKImageInfo(outWidth, outHeight, SKColorType.Rgba8888, alpha));
        using (var canvas = new SKCanvas(output))
        using (var image = SKImage.FromBitmap(decoded))
        {
            canvas.Clear(SKColors.Transparent);
            canvas.Scale((float)outWidth / uprightWidth, (float)outHeight / uprightHeight);
            canvas.Concat(Upright(origin, width, height));
            canvas.DrawImage(image, 0, 0, new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear));
        }
        using var pixels = output.PeekPixels();
        using var result = png
            ? pixels.Encode(new SKPngEncoderOptions(SKPngEncoderFilterFlags.AllFilters, 9))
            : pixels.Encode(new SKJpegEncoderOptions(85, SKJpegEncoderDownsample.Downsample420, SKJpegEncoderAlphaOption.Ignore));
        if (result is null) throw new InvalidOperationException("The image couldn't be encoded.");
        return new ProcessedImage(result.ToArray(), png ? "image/png" : "image/jpeg", png ? "png" : "jpg", outWidth, outHeight);
    }

    /// <summary>Maps the stored pixels (width × height) onto the upright picture, for each EXIF orientation.</summary>
    private static SKMatrix Upright(SKEncodedOrigin origin, float width, float height) => origin switch
    {
        // SKMatrix(scaleX, skewX, transX, skewY, scaleY, transY, 0, 0, 1): x' = scaleX·x + skewX·y + transX, and so on.
        SKEncodedOrigin.TopRight => new(-1, 0, width, 0, 1, 0, 0, 0, 1),
        SKEncodedOrigin.BottomRight => new(-1, 0, width, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.BottomLeft => new(1, 0, 0, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.LeftTop => new(0, 1, 0, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightTop => new(0, -1, height, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightBottom => new(0, -1, height, -1, 0, width, 0, 0, 1),
        SKEncodedOrigin.LeftBottom => new(0, 1, 0, -1, 0, width, 0, 0, 1),
        _ => SKMatrix.Identity,
    };
}
