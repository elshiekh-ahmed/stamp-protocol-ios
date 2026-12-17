using System.Security.Claims;
using Joeyy.Api.Auth;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Web;
using Npgsql;

namespace Joeyy.Api.Partner;

/// <summary>
/// Stands (docs/web-connect.md, decisions 4 and 5) and a day's activity, for the business site. Ported from
/// services/api/src/routes/stands.ts. Mapped on the partner group, so every route has passed the owner token check and
/// resolves the business from the token's subject, never from the client.
///
/// A stand is allocated to a business when it's packed. It isn't listed here until it's linked: the owner opens a
/// 2-minute pairing window, and the first tap on one of the business's allocated stands while it's open activates that
/// stand instead of stamping (see POST /v1/web/taps). A stand allocated to another business never links.
/// </summary>
public static class StandEndpoints
{
    private const int PairingSeconds = 120;
    private const int ActivityLimit = 50;

    private static ApiError StandNotFound() => new(404, "standNotFound", "This stand isn't linked to your business.");

    /// <summary><c>{ stands, pairing }</c>, the answer to every stand route. Allocated (unlinked) stands aren't listed.</summary>
    internal static async Task<object> StandsJson(NpgsqlConnection db, Guid businessId, DateTimeOffset now)
    {
        var rows = await db.QueryAll(
            """
            SELECT r.id, r.label, r.status, r.activated_at, r.last_tap_at, b.pairing_expires_at
            FROM businesses b LEFT JOIN readers r ON r.business_id = b.id AND r.kind = 'stand' AND r.status <> 'allocated'
            WHERE b.id = $1
            ORDER BY r.activated_at, r.id
            """,
            row => (Id: row.IsDBNull(0) ? (Guid?)null : row.GetGuid(0), Label: row.IsDBNull(1) ? null : row.GetString(1), Status: row.IsDBNull(2) ? null : row.GetString(2),
                LinkedAt: row.IsDBNull(3) ? (DateTimeOffset?)null : row.GetFieldValue<DateTimeOffset>(3),
                LastTapAt: row.IsDBNull(4) ? (DateTimeOffset?)null : row.GetFieldValue<DateTimeOffset>(4),
                Expires: row.IsDBNull(5) ? (DateTimeOffset?)null : row.GetFieldValue<DateTimeOffset>(5)),
            businessId);
        var expires = rows.FirstOrDefault().Expires;
        return new
        {
            stands = rows.Where(row => row.Id is not null).Select(row => new
            {
                standId = row.Id,
                label = row.Label ?? "Stand",
                status = row.Status,
                linkedAt = WebJson.Iso(row.LinkedAt!.Value),
                lastTapAt = row.LastTapAt is { } tap ? WebJson.Iso(tap) : null,
            }),
            pairing = expires > now ? new { expiresAt = WebJson.Iso(expires.Value) } : null,
        };
    }

    internal static void MapStands(this RouteGroupBuilder partner, NpgsqlDataSource pool)
    {
        partner.MapGet("/stands", async (ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject());
            return Json.Send(await StandsJson(db, business.Id, DateTimeOffset.UtcNow));
        });

        partner.MapPost("/stands/pairing", async (ClaimsPrincipal user) => Json.Send(await pool.Transaction(async db =>
        {
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject(), lockRow: true);
            // A stand can't stamp a card that doesn't exist yet.
            if (business.CurrentVersionId is null) throw new ApiError(409, "noLiveProgram", "Publish your card before linking a stand.");
            var now = DateTimeOffset.UtcNow;
            await db.Execute("UPDATE businesses SET pairing_expires_at = $2 WHERE id = $1", business.Id, now.AddSeconds(PairingSeconds));
            return await StandsJson(db, business.Id, now);
        })));

        partner.MapDelete("/stands/pairing", async (ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject());
            await db.Execute("UPDATE businesses SET pairing_expires_at = NULL WHERE id = $1", business.Id);
            return Json.Send(await StandsJson(db, business.Id, DateTimeOffset.UtcNow));
        });

        partner.MapPost("/stands/{standId}/turn-off", async (ClaimsPrincipal user, string standId) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject());
            if (WebEndpoints.Uuid(standId) is not { } id) throw StandNotFound();
            // Turning off is for good (lost, stolen, replaced): its taps answer tagDisabled from now on.
            var updated = await db.Execute(
                """
                UPDATE readers SET status = 'disabled', revoked_at = COALESCE(revoked_at, now())
                WHERE id = $1 AND business_id = $2 AND kind = 'stand' AND status <> 'allocated'
                """, id, business.Id);
            if (updated != 1) throw StandNotFound();
            return Json.Send(await StandsJson(db, business.Id, DateTimeOffset.UtcNow));
        });

        // A day's visits for the business site's Today page. Kinds: "first" (a diner's first stamp here), "stamp",
        // "earned" (the stamp that filled a card), "used" (a reward redeemed). Never names or identifies a customer: no
        // IDs, no card IDs, nothing to link two rows to one person.
        partner.MapGet("/activity", async (HttpContext context, ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await PartnerEndpoints.RequireBusiness(db, user.GetRequiredSubject());
            var (from, to) = PartnerEndpoints.Range(context.Request);
            // Which stamp a punch was (its number on its card, and whether it was the diner's first here) depends on
            // earlier punches, so the window runs over everything before `to`.
            var activity = await db.QueryAll(
                """
                WITH numbered AS (
                    SELECT p.occurred_at AS at,
                           ROW_NUMBER() OVER (PARTITION BY p.card_id ORDER BY p.occurred_at, p.id)::int AS on_card,
                           ROW_NUMBER() OVER (PARTITION BY c.customer_id ORDER BY p.occurred_at, p.id) AS overall,
                           v.required_punches
                    FROM punches p
                    JOIN cards c ON c.id = p.card_id AND c.business_id = p.business_id
                    JOIN program_versions v ON v.id = c.program_version_id
                    WHERE p.business_id = $1 AND p.occurred_at < $3
                )
                SELECT CASE WHEN overall = 1 THEN 'first' WHEN on_card >= required_punches THEN 'earned' ELSE 'stamp' END AS kind,
                       at, on_card AS punches
                FROM numbered WHERE $2::timestamptz IS NULL OR at >= $2
                UNION ALL
                SELECT 'used', redeemed_at, NULL FROM rewards
                WHERE business_id = $1 AND redeemed_at < $3 AND ($2::timestamptz IS NULL OR redeemed_at >= $2)
                ORDER BY at DESC
                LIMIT $4
                """,
                row => new { kind = row.GetString(0), at = WebJson.Iso(row.GetFieldValue<DateTimeOffset>(1)), punches = row.IsDBNull(2) ? (int?)null : row.GetInt32(2) },
                business.Id, PartnerEndpoints.Instant(from), PartnerEndpoints.Instant(to), ActivityLimit);
            return Json.Send(new { activity });
        });
    }
}
