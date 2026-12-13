using System.Buffers.Binary;
using System.Text;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using SkiaSharp;

namespace Joeyy.Api.Tests;

/// <summary>Test pictures, made with the same library the API uses.</summary>
public static class Pictures
{
    /// <summary>A 1×1 GIF, which Skia can read but not write.</summary>
    public static readonly byte[] Gif = Convert.FromBase64String("R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==");

    /// <summary>A solid-colour picture, or random pixels (which don't compress) with <paramref name="noise"/>.</summary>
    public static byte[] Make(SKEncodedImageFormat format, int width = 64, int height = 48, bool noise = false, SKColorSpace? space = null)
    {
        using var bitmap = new SKBitmap(new SKImageInfo(width, height, SKColorType.Rgba8888, SKAlphaType.Premul, space));
        var pixels = bitmap.GetPixelSpan();
        if (noise) Random.Shared.NextBytes(pixels);
        for (var i = 0; i < pixels.Length; i += 4)
        {
            if (!noise) (pixels[i], pixels[i + 1], pixels[i + 2]) = ((byte)200, (byte)80, (byte)40);
            pixels[i + 3] = 255;
        }
        return Encode(bitmap, format);
    }

    public static byte[] Encode(SKBitmap bitmap, SKEncodedImageFormat format)
    {
        using var data = bitmap.Encode(format, 90);
        return data.ToArray();
    }

    public static SKBitmap Decode(byte[] data) => SKBitmap.Decode(data);

    /// <summary>
    /// A JPEG carrying EXIF: orientation 6 (stored sideways, shown turned clockwise) and a copyright line. Its left
    /// half is red and its right half blue, so the upright picture is red on top.
    /// </summary>
    public static byte[] SidewaysWithExif(int width, int height)
    {
        using var bitmap = new SKBitmap(new SKImageInfo(width, height, SKColorType.Rgba8888, SKAlphaType.Opaque));
        using (var canvas = new SKCanvas(bitmap))
        {
            canvas.Clear(SKColors.Blue);
            canvas.DrawRect(0, 0, width / 2f, height, new SKPaint { Color = SKColors.Red });
        }
        var jpeg = Encode(bitmap, SKEncodedImageFormat.Jpeg);

        // TIFF, big-endian: a header, then IFD0 with Orientation (SHORT 6) and Copyright (ASCII), then the text.
        var copyright = Encoding.ASCII.GetBytes("Secret Owner\0");
        var tiff = new byte[8 + 2 + 2 * 12 + 4 + copyright.Length];
        "MM\0*"u8.CopyTo(tiff);
        BinaryPrimitives.WriteInt32BigEndian(tiff.AsSpan(4), 8);
        BinaryPrimitives.WriteInt16BigEndian(tiff.AsSpan(8), 2);
        void Entry(int at, ushort tag, ushort type, int count, int value)
        {
            BinaryPrimitives.WriteUInt16BigEndian(tiff.AsSpan(at), tag);
            BinaryPrimitives.WriteUInt16BigEndian(tiff.AsSpan(at + 2), type);
            BinaryPrimitives.WriteInt32BigEndian(tiff.AsSpan(at + 4), count);
            BinaryPrimitives.WriteInt32BigEndian(tiff.AsSpan(at + 8), value);
        }
        Entry(10, 0x0112, 3, 1, 6 << 16);
        Entry(22, 0x8298, 2, copyright.Length, 38);
        copyright.CopyTo(tiff, 38);

        var exif = "Exif\0\0"u8.ToArray().Concat(tiff).ToArray();
        var segment = new byte[4 + exif.Length];
        (segment[0], segment[1]) = (0xFF, 0xE1);
        BinaryPrimitives.WriteUInt16BigEndian(segment.AsSpan(2), (ushort)(2 + exif.Length));
        exif.CopyTo(segment, 4);
        // Right after the start-of-image marker.
        return [.. jpeg[..2], .. segment, .. jpeg[2..]];
    }
}

/// <summary>Mirrors the "image processing" tests in services/api/test/images.test.ts.</summary>
public sealed class ImageProcessingTests
{
    private static async Task Refused(int status, string code, byte[] data, string kind = "logo")
    {
        var error = await Assert.ThrowsAsync<ApiError>(() => ImageProcessing.Process(data, kind));
        Assert.Equal((status, code), (error.Status, error.Code));
    }

    [Fact]
    public async Task KeepsPngAndJpegAndTellsTheRealFormatFromTheBytes()
    {
        var png = await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Png), "logo");
        Assert.Equal(("image/png", "png", 64, 48), (png.ContentType, png.Extension, png.Width, png.Height));
        var jpeg = await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Jpeg), "cover");
        Assert.Equal(("image/jpeg", "jpg"), (jpeg.ContentType, jpeg.Extension));
        using var codec = SKCodec.Create(SKData.CreateCopy(jpeg.Data));
        Assert.Equal(SKEncodedImageFormat.Jpeg, codec.EncodedFormat);
    }

    [Fact]
    public async Task RejectsOtherFormatsUnreadableFilesAndOversizedFiles()
    {
        await Refused(415, "unsupportedImageType", Pictures.Make(SKEncodedImageFormat.Webp));
        await Refused(415, "unsupportedImageType", Pictures.Gif);
        await Refused(400, "invalidImage", Encoding.ASCII.GetBytes("not an image at all"));
        await Refused(400, "invalidImage", []);
        await Refused(400, "invalidImage", Pictures.Make(SKEncodedImageFormat.Png, 400, 400, noise: true)[..2000]);
        await Refused(413, "imageTooLarge", new byte[ImageProcessing.MaxUploadBytes + 1]);
    }

    [Fact]
    public async Task RefusesADecompressionBombFromItsHeader()
    {
        // A small JPEG whose header claims 8000 × 8000 pixels (64 million, over the 50 million limit).
        var jpeg = Pictures.Make(SKEncodedImageFormat.Jpeg, 16, 16);
        var frame = Enumerable.Range(0, jpeg.Length - 1).First(i => jpeg[i] == 0xFF && jpeg[i + 1] == 0xC0);
        BinaryPrimitives.WriteUInt16BigEndian(jpeg.AsSpan(frame + 5), 8000);
        BinaryPrimitives.WriteUInt16BigEndian(jpeg.AsSpan(frame + 7), 8000);
        using (var codec = SKCodec.Create(SKData.CreateCopy(jpeg))) Assert.Equal(8000, codec.Info.Width);
        await Refused(400, "invalidImage", jpeg);
    }

    [Fact]
    public async Task StripsMetadataIncludingLocationAndAppliesTheCamerasRotation()
    {
        var original = Pictures.SidewaysWithExif(80, 40);
        Assert.Contains("Secret Owner", Encoding.ASCII.GetString(original));
        using (var codec = SKCodec.Create(SKData.CreateCopy(original))) Assert.Equal(SKEncodedOrigin.RightTop, codec.EncodedOrigin);

        var processed = await ImageProcessing.Process(original, "cover");
        var text = Encoding.ASCII.GetString(processed.Data);
        foreach (var metadata in new[] { "Exif", "Secret Owner", "ICC_PROFILE" }) Assert.DoesNotContain(metadata, text);
        using (var codec = SKCodec.Create(SKData.CreateCopy(processed.Data))) Assert.Equal(SKEncodedOrigin.TopLeft, codec.EncodedOrigin);
        // Orientation 6 means the picture is stored sideways; the stored copy is turned upright.
        Assert.Equal((40, 80), (processed.Width, processed.Height));
        using var upright = Pictures.Decode(processed.Data);
        Assert.Equal((40, 80), (upright.Width, upright.Height));
        Assert.True(upright.GetPixel(20, 10).Red > 200 && upright.GetPixel(20, 10).Blue < 60, "red on top");
        Assert.True(upright.GetPixel(20, 70).Blue > 200 && upright.GetPixel(20, 70).Red < 60, "blue below");
    }

    [Fact]
    public async Task ConvertsToSrgbAndDropsTheColourProfile()
    {
        var p3 = SKColorSpace.CreateRgb(SKColorSpaceTransferFn.Srgb, SKColorSpaceXyz.DisplayP3);
        var wide = Pictures.Make(SKEncodedImageFormat.Png, space: p3);
        Assert.Contains("iCCP", Encoding.ASCII.GetString(wide));

        var processed = await ImageProcessing.Process(wide, "logo");
        Assert.DoesNotContain("iCCP", Encoding.ASCII.GetString(processed.Data));
        using var converted = Pictures.Decode(processed.Data);
        using var plain = Pictures.Decode((await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Png), "logo")).Data);
        // The same stored numbers mean a more saturated colour in Display P3, so its sRGB copy has more red.
        Assert.Equal(new SKColor(200, 80, 40), plain.GetPixel(0, 0));
        Assert.True(converted.GetPixel(0, 0).Red > 210, converted.GetPixel(0, 0).ToString());
    }

    [Fact]
    public async Task ScalesLargeImagesDownAndNeverScalesSmallOnesUp()
    {
        var logo = await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Png, 3000, 1500), "logo");
        Assert.Equal((1024, 512), (logo.Width, logo.Height));
        var cover = await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Jpeg, 3000, 1500), "cover");
        Assert.Equal((2048, 1024), (cover.Width, cover.Height));
        using (var decoded = Pictures.Decode(cover.Data)) Assert.Equal((2048, 1024), (decoded.Width, decoded.Height));
        var small = await ImageProcessing.Process(Pictures.Make(SKEncodedImageFormat.Png, 10, 20), "cover");
        Assert.Equal((10, 20), (small.Width, small.Height));
    }
}

/// <summary>A store whose writes can be made to fail, or to do something first.</summary>
public sealed class HookedImages(IImageStore inner) : IImageStore
{
    public Func<string, Task>? BeforePut { get; set; }
    public Func<string, Task>? BeforeRemove { get; set; }
    public List<string> Removed { get; } = [];

    public async Task Put(string key, byte[] data, string contentType)
    {
        if (BeforePut is not null) await BeforePut(key);
        await inner.Put(key, data, contentType);
    }

    public async Task Remove(string key)
    {
        if (BeforeRemove is not null) await BeforeRemove(key);
        await inner.Remove(key);
        Removed.Add(key);
    }

    public Task<string> Url(string key) => inner.Url(key);
}

/// <summary>Mirrors the "POST /v1/partner/images" tests in services/api/test/images.test.ts.</summary>
public sealed class PartnerImageTests : IAsyncLifetime
{
    private TestDatabase db = null!;
    private TestApp app = null!;
    private string folder = null!;
    private LocalImageStore store = null!;

    public async Task InitializeAsync()
    {
        db = await TestDatabase.Create();
        folder = Directory.CreateTempSubdirectory("joeyy-images-").FullName;
        store = new LocalImageStore(folder, "http://localhost", TimeSpan.FromMinutes(15));
        app = await TestApp.Start(db.Pool, null, images: store);
    }

    public async Task DisposeAsync()
    {
        await app.DisposeAsync();
        await db.DisposeAsync();
        Directory.Delete(folder, recursive: true);
    }

    /// <summary>A business owned by <paramref name="subject"/>, made the way PUT /v1/partner/business makes one.</summary>
    public static async Task<Guid> Business(TestDatabase db, string subject)
    {
        var owner = await db.Scalar<Guid>("INSERT INTO business_owners (subject) VALUES ($1) RETURNING id", subject);
        return await db.Scalar<Guid>("INSERT INTO businesses (owner_id, name, location) VALUES ($1, $2, 'Seattle') RETURNING id", owner, $"Cafe {subject}");
    }

    public static Task<Reply> Upload(TestApp app, string subject, string kind, byte[] data, string? contentType = "image/png") =>
        app.SendBytes($"/v1/partner/images?kind={kind}", app.PartnerToken(subject), data, contentType);

    private Task<long> Stored() => db.Scalar<long>("SELECT COUNT(*) FROM images");

    [Fact]
    public async Task NeedsATokenAndABusiness()
    {
        var png = Pictures.Make(SKEncodedImageFormat.Png);
        var anonymous = await app.SendBytes("/v1/partner/images?kind=logo", null, png, "image/png");
        Assert.Equal(401, anonymous.Code);
        JsonAssert.Equal(new { error = "unauthorized", message = "Sign in again." }, anonymous.Json);
        var noBusiness = await Upload(app, "img-nobody", "logo", png);
        Assert.Equal(404, noBusiness.Code);
        JsonAssert.Equal(new { error = "businessNotFound", message = "Set up your business first." }, noBusiness.Json);
    }

    [Fact]
    public async Task StoresTheImageUnderTheCallersBusinessAndReturnsAWorkingExpiringUrl()
    {
        var businessId = await Business(db, "img-owner");
        var uploaded = await Upload(app, "img-owner", "logo", Pictures.Make(SKEncodedImageFormat.Png, 2000, 1000));
        Assert.Equal(201, uploaded.Code);
        var body = uploaded.Json;
        var key = body.GetProperty("key").GetString()!;
        Assert.Matches($@"^businesses/{businessId}/logo/[0-9a-f-]{{36}}\.png$", key);
        Assert.Equal(("logo", "image/png", 1024, 512),
            (body.GetProperty("kind").GetString(), body.GetProperty("contentType").GetString(), body.GetProperty("width").GetInt32(), body.GetProperty("height").GetInt32()));
        Assert.Equal(["key", "kind", "url", "contentType", "width", "height", "byteSize"], body.EnumerateObject().Select(p => p.Name));

        var url = body.GetProperty("url").GetString()!;
        Assert.StartsWith("http://localhost/dev/images/", url);
        using var download = await app.Client.GetAsync(url["http://localhost".Length..]);
        var bytes = await download.Content.ReadAsByteArrayAsync();
        Assert.Equal(("image/png", body.GetProperty("byteSize").GetInt32()), (download.Content.Headers.ContentType?.MediaType, bytes.Length));
        using (var decoded = Pictures.Decode(bytes)) Assert.Equal(1024, decoded.Width);

        var row = await db.Scalar<string>("SELECT business_id || ' ' || kind || ' ' || byte_size FROM images WHERE storage_key = $1", key);
        Assert.Equal($"{businessId} logo {bytes.Length}", row);
    }

    [Fact]
    public async Task RejectsABadKindAWrongTypeAMislabeledFileAndAFileOver5Mb()
    {
        await Business(db, "img-strict");
        var png = Pictures.Make(SKEncodedImageFormat.Png);
        async Task Refused(int status, string error, Task<Reply> request)
        {
            var reply = await request;
            Assert.Equal((status, error), (reply.Code, reply.Json.GetProperty("error").GetString()));
        }

        await Refused(400, "invalidImageKind", Upload(app, "img-strict", "banner", png));
        await Refused(400, "invalidImageKind", Upload(app, "img-strict", "", png));
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "logo", png, "image/heic"));
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "logo", png, null));
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "logo", """{"image":"data"}"""u8.ToArray(), "application/json"));
        await Refused(400, "invalidBody", Upload(app, "img-strict", "logo", "{nope"u8.ToArray(), "application/json"));
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "logo", Pictures.Make(SKEncodedImageFormat.Webp), "image/png"));
        await Refused(400, "invalidImage", Upload(app, "img-strict", "logo", "GIF89a nope"u8.ToArray(), "image/jpeg"));
        await Refused(413, "imageTooLarge", Upload(app, "img-strict", "cover", new byte[ImageProcessing.MaxUploadBytes + 1], "image/jpeg"));
        await Refused(413, "imageTooLarge", Upload(app, "img-strict", "cover", new byte[ImageProcessing.MaxUploadBytes + 1], "application/json"));
        // Like Fastify, a type that isn't an image, JSON or text (or no type at all) is refused before the size is checked.
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "cover", new byte[ImageProcessing.MaxUploadBytes + 1], "application/octet-stream"));
        await Refused(415, "unsupportedImageType", Upload(app, "img-strict", "cover", new byte[ImageProcessing.MaxUploadBytes + 1], null));
        Assert.Equal(0, await Stored());

        // The limit is 5 MB exactly: a file of that size is read, then judged on its contents.
        await Refused(400, "invalidImage", Upload(app, "img-strict", "cover", new byte[ImageProcessing.MaxUploadBytes], "image/jpeg"));
    }

    [Fact]
    public async Task AStorageFailureIs503AndAFailedSaveRemovesTheStoredFile()
    {
        var businessId = await Business(db, "img-fail");
        var png = Pictures.Make(SKEncodedImageFormat.Png);
        var images = new HookedImages(store) { BeforePut = _ => throw new InvalidOperationException("storage is down") };
        await using var app = await TestApp.Start(db.Pool, null, images: images);
        var down = await Upload(app, "img-fail", "logo", png);
        Assert.Equal(503, down.Code);
        JsonAssert.Equal(new { error = "imageStorageUnavailable", message = "Images can't be saved right now. Try again." }, down.Json);
        Assert.Equal(0, await Stored());

        // The business is deleted while the file is stored, so recording the image fails.
        images.BeforePut = _ => db.Execute("DELETE FROM businesses WHERE id = $1", businessId);
        var failed = await Upload(app, "img-fail", "logo", png);
        Assert.Equal(500, failed.Code);
        JsonAssert.Equal(new { error = "internal", message = "Something went wrong. Try again." }, failed.Json);
        var removed = Assert.Single(images.Removed);
        Assert.False(File.Exists(Path.Combine(folder, removed)));
        Assert.Empty(Directory.GetFiles(folder, "*", SearchOption.AllDirectories));
    }
}
