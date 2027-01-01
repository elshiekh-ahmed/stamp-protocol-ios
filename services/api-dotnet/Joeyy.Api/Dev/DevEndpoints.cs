using System.Security.Claims;
using System.Security.Cryptography;
using System.Text.Json;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Joeyy.Api.Partner;
using Joeyy.Api.Web;
using Npgsql;

namespace Joeyy.Api.Dev;

/// <summary>
/// Development only (docs/web-connect.md): mapped when AUTH_MODE=dev, and the routes don't exist otherwise. They stand
/// in for what needs hardware or the warehouse: packing a stand for a business, the owner's phone touching it, and a
/// diner's phone reading a fresh SUN message from it. Ported from services/api/src/routes/dev.ts.
/// </summary>
public static class DevEndpoints
{
    private static ApiError StandNotFound() => new(404, "standNotFound", "No stand has this tag.");

    /// <summary>A real NTAG 424 DNA UID: 7 bytes, as the tag check reports it (upper-case hex).</summary>
    private static bool IsRealUid(string uid) => uid.Length == 14 && uid.All(char.IsAsciiHexDigitUpper);

    /// <summary>Adds a stand for the business. A tag that's already a stand's, here or anywhere, is standTaken.</summary>
    private static async Task Allocate(NpgsqlConnection db, Guid businessId, string tagUid, string? label = null, DateTimeOffset? activatedAt = null)
    {
        // Linked stands have a label and a link time; allocated ones have neither.
        var added = await db.Execute(
            """
            INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash, label, activated_at)
            VALUES ($1, 'stand', $2, $3, $4, $5, $6)
            ON CONFLICT DO NOTHING
            """,
            businessId, tagUid, activatedAt is null ? "allocated" : "active", WebTaps.StandCredentialHash(tagUid), label, activatedAt);
        if (added != 1) throw new ApiError(409, "standTaken", "That tag is already allocated to a business.");
    }

    private static string DevTag() => $"dev-{Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(6))}";

    /// <summary>
    /// A tap link with a counter newer than any this stand has sent, like the demo's "Add a stamp". The counter is a
    /// timestamp so links made one after another keep going up. Nothing is stored: the counter is only used when the
    /// link is opened.
    /// </summary>
    private static object TapLink(string tagUid, long lastCounter)
    {
        var counter = Math.Max(lastCounter + 1, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        return new { next = $"/t?picc={Uri.EscapeDataString($"{tagUid}.{counter}")}&cmac=dev" };
    }

    public static void MapDev(this WebApplication app, NpgsqlDataSource pool, IImageStore images, NativeServices? native)
    {
        var dev = app.MapGroup("/v1/dev").WithApiErrors(app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Dev"));
        var owner = dev.MapGroup("").RequireAuthorization(AuthPolicies.Partner);

        // Allocates a stand to the owner's business, as packing one for them would. Body { tagUid } allocates a real
        // tag by its 14-hex-digit UID (then the owner links it with a real tap while pairing is open); without it, a
        // made-up dev tag.
        owner.MapPost("/stands", async (HttpRequest request, ClaimsPrincipal user) =>
        {
            var body = await PartnerEndpoints.Body(request);
            await using var db = await pool.OpenConnectionAsync();
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject());
            var tagUid = DevTag();
            if (body is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty("tagUid", out _))
            {
                tagUid = value.StringProperty("tagUid")?.ToUpperInvariant() ?? "";
                if (!IsRealUid(tagUid)) throw new ApiError(400, "invalidTagUid", "Use the tag's 7-byte UID as 14 hex digits.");
            }
            await Allocate(db, business.Id, tagUid);
            return Json.Send(new { tagUid }, 201);
        });

        // The owner's phone touching a new stand from their kit while pairing is open: allocates and links one.
        owner.MapPost("/stands/touch", async (ClaimsPrincipal user) => Json.Send(await pool.Transaction(async db =>
        {
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject(), lockRow: true);
            var now = DateTimeOffset.UtcNow;
            if (!await db.QueryFirst("SELECT 1 FROM businesses WHERE id = $1 AND pairing_expires_at > $2", _ => true, business.Id, now))
            {
                throw new ApiError(409, "pairingClosed", "Start linking a stand first.");
            }
            await Allocate(db, business.Id, DevTag(), await WebTaps.NextStandLabel(db, business.Id), now);
            await db.Execute("UPDATE businesses SET pairing_expires_at = NULL, stand_address = NULL, stand_requested_at = NULL WHERE id = $1", business.Id);
            return await StandEndpoints.StandsJson(db, business.Id, now);
        })));

        // A tap link for a place's first working stand, so any place can be tested by its ID.
        dev.MapPost("/places/{businessId}/tap", async (string businessId) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var stand = WebEndpoints.Uuid(businessId) is { } id ? await db.QueryFirst(
                "SELECT tag_uid, last_counter FROM readers WHERE kind = 'stand' AND status = 'active' AND business_id = $1 ORDER BY created_at LIMIT 1",
                row => ((string TagUid, long LastCounter)?)(row.GetString(0), row.GetInt64(1)), id) : null;
            return stand is { } found
                ? Json.Send(TapLink(found.TagUid, found.LastCounter))
                : throw new ApiError(404, "placeNotFound", "No place with this ID has a working stand. GET /v1/places lists the IDs.");
        });

        if (native is not null) app.MapTryPass(dev, pool, images, native);

        dev.MapPost("/taps/{tagUid}", async (string tagUid) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var lastCounter = await db.QueryFirst("SELECT last_counter FROM readers WHERE kind = 'stand' AND tag_uid = $1", row => (long?)row.GetInt64(0), tagUid);
            return lastCounter is { } last ? Json.Send(TapLink(tagUid, last)) : throw StandNotFound();
        });
    }
}
