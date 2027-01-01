using System.Text.Json;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Joeyy.Api.Partner;
using Joeyy.Api.Web;
using Npgsql;
using SkiaSharp;

namespace Joeyy.Api.Dev;

/// <summary>
/// Prototype mode only (NATIVE_PROTOTYPE_MODE=1, which production refuses): the Apple Wallet pass of a published card with any number of stamps, so a business can try its card
/// in Wallet before it has a stand. Nothing is stored and no real stamp or reward is involved. The pass doesn't update
/// itself: the app asks for a new one after every demo stamp and swaps it in, which the same serial number allows.
/// </summary>
internal static class TryPass
{
    private static readonly HttpClient Pictures = new() { Timeout = TimeSpan.FromSeconds(5), MaxResponseContentBufferSize = 10_000_000 };

    public static void MapTryPass(this WebApplication app, NpgsqlDataSource pool, IImageStore images, NativeServices native)
    {
        // Drawing and signing is real work, and this is open to anyone who can reach the dev server.
        var limit = new RateLimiter(60, TimeSpan.FromMinutes(1));
        app.MapGroup("/v1/dev").WithApiErrors(app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Dev")).MapPost("/places/{businessId}/pass", async (HttpContext context, string businessId) =>
        {
            if (limit.TryHit(context.Connection.RemoteIpAddress?.ToString() ?? "unknown") is not null) throw new ApiError(429, "tooManyRequests", "Too many tries. Wait a minute.");
            var body = await PartnerEndpoints.Body(context.Request);
            var place = WebEndpoints.Uuid(businessId) is { } id ? await pool.With(null, db => db.QueryFirst(
                $"SELECT {BusinessRow.Columns}, v.id, v.version, v.required_punches, v.reward_description, v.theme::text, v.cover_key, v.published_at, v.min_minutes_between_stamps " +
                "FROM businesses b JOIN program_versions v ON v.id = b.current_version_id AND v.business_id = b.id WHERE b.id = $1",
                row => ((BusinessRow Business, VersionRow Version)?)(BusinessRow.Read(row), VersionRow.Read(row, 7)), id)) : null;
            if (place is not var (business, version)) throw new ApiError(404, "placeNotFound", "This place isn't on JOEYY.");
            var stamps = Count(body, "stamps", version.RequiredPunches);
            var rewards = Count(body, "rewards", 99);
            var program = version.Program();
            using var cover = await Picture(images, program.CoverKey);
            using var logo = program.Theme.Products?.Contains("tokenLogo") == true ? await Picture(images, business.LogoKey) : null;
            var design = CardDesign.For(program) with { Cover = cover, Logo = logo };
            // The app shows a photo instead of products, so Wallet does too.
            if (cover is not null) design = design with { Products = [] };
            var card = new NativeCard(business.Id, business.Id, business.Name, stamps, version.RequiredPunches, rewards, "", 1, program.Theme.Punch ?? PunchShapes.Bean) { Design = design };
            return Results.Bytes(await native.Wallet.Options.Render(card, ""), "application/vnd.apple.pkpass");
        }).AllowAnonymous();
    }

    private static int Count(JsonElement? body, string name, int most) =>
        body is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty(name, out var number) && number.ValueKind == JsonValueKind.Number && number.TryGetInt32(out var count) && count >= 0 && count <= most
            ? count : throw new ApiError(400, "invalidCount", $"Send {name} as a number from 0 to {most}.");

    /// <summary>A picture that can't be fetched leaves the card without it rather than failing the whole pass.</summary>
    private static async Task<SKImage?> Picture(IImageStore images, string? key)
    {
        if (key is null) return null;
        try { return SKImage.FromEncodedData(await Pictures.GetByteArrayAsync(await images.Url(key))); }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException or InvalidOperationException or UriFormatException) { return null; }
    }
}
