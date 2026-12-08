using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>
/// One stand tap, in one transaction: link a stand, redeem a reward, or stamp a card. Mirrors POST /taps in
/// services/api/src/routes/web.ts, including its locks, so both APIs can run on one database.
/// </summary>
public sealed class WebTaps(NpgsqlDataSource pool, WebSessions sessions, bool claimUnknownStands, WebWallet? wallet, TimeProvider clock)
{
    private static readonly JsonSerializerOptions PlainJson = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    /// <summary>The same bytes as the Node API's hash, so a retry works even if the other API answered first.</summary>
    public static byte[] LinkHash(string picc, string cmac, string? enc) =>
        SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(new[] { picc, cmac, enc }, PlainJson));

    /// <summary>The answer as JSON, and a new session's token when this browser needs a cookie.</summary>
    public Task<(string Json, string? Token)> Tap(VerifiedTap tap, byte[] linkHash, Guid? requestId, WebSession? existing) =>
        pool.Transaction(async db =>
        {
            if (requestId is { } id)
            {
                // Two copies of one request arriving together: the second waits, then gets the first's answer.
                await db.Execute("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", $"joeyy.web-tap:{id}");
                var first = await db.QueryFirst(
                    """
                    SELECT t.link_hash, t.customer_id, t.result::text, c.subject
                    FROM web_tap_requests t LEFT JOIN customers c ON c.id = t.customer_id WHERE t.request_id = $1
                    """,
                    row => new
                    {
                        LinkHash = row.GetFieldValue<byte[]>(0),
                        CustomerId = row.IsDBNull(1) ? (Guid?)null : row.GetGuid(1),
                        Result = row.GetString(2),
                        Subject = row.IsDBNull(3) ? null : row.GetString(3),
                    },
                    id);
                if (first is not null)
                {
                    if (!first.LinkHash.AsSpan().SequenceEqual(linkHash)) throw new WebError(409, "requestIdReused", "This request ID was already used for another tap.");
                    // The first answer may have carried this browser's new cookie. Only for a card with no account
                    // behind it: an account needs a sign-in, not a request ID.
                    var anonymous = first.Subject?.StartsWith(WebSession.AnonymousPrefix, StringComparison.Ordinal) == true;
                    var token = existing is null && anonymous ? (await sessions.Create(db, first.CustomerId)).Token : null;
                    return (first.Result, token);
                }
            }

            var (answer, customerId, newToken) = await TapOnce(db, tap, existing);
            if (wallet is not null)
            {
                if (answer.State is not null) await wallet.AddStatus(db, customerId ?? existing!.CustomerId, [answer.State]);
                // Pushes go with the stamp, in this transaction; only passes whose card changed get one.
                if (customerId is { } stamped) await wallet.Enqueue(db, stamped);
            }
            var json = JsonSerializer.Serialize(answer, WebJson.Options);
            if (requestId is { } fresh)
            {
                await db.Execute("DELETE FROM web_tap_requests WHERE created_at < now() - interval '2 days'");
                await db.Execute(
                    "INSERT INTO web_tap_requests (request_id, link_hash, customer_id, result) VALUES ($1, $2, $3, $4::jsonb)",
                    fresh, linkHash, Database.NullableUuid(customerId), json);
            }
            return (json, newToken);
        });

    private async Task<(WebTapResult Answer, Guid? CustomerId, string? NewToken)> TapOnce(NpgsqlConnection db, VerifiedTap tap, WebSession? existing)
    {
        // JavaScript dates hold milliseconds; matching that keeps stored times the same from either API.
        var now = DateTimeOffset.FromUnixTimeMilliseconds(clock.GetUtcNow().ToUnixTimeMilliseconds());
        // The one statement that stops replays: the counter is accepted only if it beats the last.
        var stand = await db.QueryFirst(
            """
            UPDATE readers SET last_counter = $2, last_tap_at = $3
            WHERE kind = 'stand' AND tag_uid = $1 AND last_counter < $2
            RETURNING id, business_id, status
            """,
            row => new { Id = row.GetGuid(0), BusinessId = row.GetGuid(1), Status = row.GetString(2) },
            tap.TagUid, tap.Counter, now);
        if (stand is null) return (await NotAccepted(db, tap, existing, now), null, null);

        if (stand.Status == "allocated")
        {
            // The owner's pairing window turns the first tap on one of their stands into linking it.
            var linking = await db.QueryFirst(
                "SELECT pairing_expires_at > $2 AND current_version_id IS NOT NULL FROM businesses WHERE id = $1 FOR UPDATE",
                row => !row.IsDBNull(0) && row.GetBoolean(0), stand.BusinessId, now);
            if (!linking) return (new WebTapResult("tagNotActive") { Business = await Business(db, stand.BusinessId) }, null, null);
            await db.Execute("UPDATE readers SET status = 'active', activated_at = $2, label = $3 WHERE id = $1", stand.Id, now, await NextStandLabel(db, stand.BusinessId));
            return (await Linked(db, stand.BusinessId), null, null);
        }
        if (stand.Status == "disabled") return (new WebTapResult("tagDisabled") { Business = await Business(db, stand.BusinessId) }, null, null);

        var session = existing;
        string? newToken = null;
        if (session is null) (session, newToken) = await sessions.Create(db);
        return (await Stamp(db, session, stand.Id, stand.BusinessId, tap, now), session.CustomerId, newToken);
    }

    /// <summary>No stand took this counter: a tag nobody has, or a link that was already used.</summary>
    private async Task<WebTapResult> NotAccepted(NpgsqlConnection db, VerifiedTap tap, WebSession? existing, DateTimeOffset now)
    {
        var known = await db.QueryFirst("SELECT business_id FROM readers WHERE kind = 'stand' AND tag_uid = $1", row => (Guid?)row.GetGuid(0), tap.TagUid);
        if (known is { } businessId)
        {
            return new WebTapResult("replayed") { State = existing is null ? null : await WebCards.State(db, existing.CustomerId, businessId) };
        }
        if (!claimUnknownStands) return new WebTapResult("invalidTag");
        var linking = await db.QueryAll(
            "SELECT id FROM businesses WHERE pairing_expires_at > $1 AND current_version_id IS NOT NULL FOR UPDATE", row => row.GetGuid(0), now);
        if (linking is not [var claimedBy]) return new WebTapResult("invalidTag");
        await db.Execute(
            """
            INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash, label, last_counter, activated_at, last_tap_at)
            VALUES ($1, 'stand', $2, 'active', $3, $4, $5, $6, $6)
            """,
            claimedBy, tap.TagUid, StandCredentialHash(tap.TagUid), await NextStandLabel(db, claimedBy), tap.Counter, now);
        return await Linked(db, claimedBy);
    }

    private static async Task<WebTapResult> Stamp(NpgsqlConnection db, WebSession session, Guid standId, Guid businessId, VerifiedTap tap, DateTimeOffset now)
    {
        var customerId = session.CustomerId;
        var identity = session.Identity();
        // Serializes this customer's taps, so two at once can't both open or roll over a card.
        await db.Execute("SELECT 1 FROM customers WHERE id = $1 FOR UPDATE", customerId);

        // An open redeem window turns this tap into the redemption instead of a stamp.
        if (await WebRedeem.UseOpenWindow(db, customerId, businessId, now) is { } redemption)
        {
            return new WebTapResult("redeemed") { State = await WebCards.State(db, customerId, businessId), Redemption = redemption, Identity = identity };
        }

        // No built-in limit on repeat taps; only the business's own minimum gap, if it set one.
        var gap = await db.QueryFirst(
            """
            SELECT v.min_minutes_between_stamps,
                   (SELECT MAX(p.occurred_at) FROM punches p JOIN cards c ON c.id = p.card_id
                    WHERE c.customer_id = $2 AND p.business_id = $1)
            FROM businesses b LEFT JOIN program_versions v ON v.id = b.current_version_id
            WHERE b.id = $1
            """,
            row => row.IsDBNull(0) || row.IsDBNull(1) ? (DateTimeOffset?)null : row.GetFieldValue<DateTimeOffset>(1).AddMinutes(row.GetInt32(0)),
            businessId, customerId);
        if (gap is { } nextStampAt && now < nextStampAt && await WebCards.State(db, customerId, businessId) is { } waiting)
        {
            return new WebTapResult("cooldown") { State = waiting, NextStampAt = WebJson.Iso(nextStampAt), Identity = identity };
        }

        var punch = await WebCards.AddPunch(db, customerId, businessId, standId, $"tag:{tap.TagUid}:{tap.Counter}", now);
        // An active stand whose business has no live card can't happen through the API; say so plainly if it does.
        if (punch is null) return new WebTapResult("tagNotActive") { Business = await Business(db, businessId) };
        var state = (await WebCards.State(db, customerId, businessId))!;
        return punch.RewardId is { } rewardId
            ? new WebTapResult("completed") { State = state, Reward = state.RewardsAvailable.Single(reward => reward.RewardId == rewardId), Identity = identity }
            : new WebTapResult("stamped") { State = state, StartedNewCard = punch.StartedNewCard, Identity = identity };
    }

    private static async Task<WebTapResult> Linked(NpgsqlConnection db, Guid businessId)
    {
        await db.Execute("UPDATE businesses SET pairing_expires_at = NULL WHERE id = $1", businessId);
        return new WebTapResult("standLinked") { Business = await Business(db, businessId) };
    }

    private static Task<WebBusiness?> Business(NpgsqlConnection db, Guid id) =>
        db.QueryFirst("SELECT id, name, location FROM businesses WHERE id = $1", row => new WebBusiness(row.GetGuid(0), row.GetString(1), row.GetString(2)), id);

    /// <summary>"Counter stand" for the first stand, then "Stand 2", "Stand 3"…</summary>
    private static async Task<string> NextStandLabel(NpgsqlConnection db, Guid businessId)
    {
        var count = await db.QueryFirst(
            "SELECT COUNT(*)::int FROM readers WHERE business_id = $1 AND kind = 'stand' AND status <> 'allocated'", row => row.GetInt32(0), businessId);
        return count == 0 ? "Counter stand" : $"Stand {count + 1}";
    }

    /// <summary>readers.credential_hash is required and unique; a stand has no credential, so it hashes its tag.</summary>
    private static string StandCredentialHash(string tagUid) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"tag:{tagUid}")));
}
