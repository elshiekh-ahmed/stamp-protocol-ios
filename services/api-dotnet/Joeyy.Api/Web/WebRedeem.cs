using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>"Use your reward now?": for 2 minutes, the diner's next tap there redeems the reward instead of stamping.</summary>
public sealed class WebRedeem(NpgsqlDataSource pool, TimeProvider clock)
{
    private static readonly TimeSpan Window = TimeSpan.FromMinutes(2);

    /// <summary>Null when the reward isn't this customer's, or is already used.</summary>
    public Task<WebRedeemIntent?> Open(Guid customerId, Guid rewardId) => pool.Transaction(async db =>
    {
        // The customer row first, as taps take it: a tap redeeming this window then waits its turn
        // instead of locking the window and the reward in the opposite order (a deadlock).
        await db.Execute("SELECT 1 FROM customers WHERE id = $1 FOR UPDATE", customerId);
        var business = await db.QueryFirst(
            "SELECT business_id FROM rewards WHERE id = $1 AND customer_id = $2 AND redeemed_at IS NULL FOR UPDATE", row => (Guid?)row.GetGuid(0), rewardId, customerId);
        if (business is not { } businessId) return null;
        // One open window per business: starting again replaces the last one.
        await db.Execute("DELETE FROM redeem_intents WHERE customer_id = $1 AND business_id = $2 AND used_at IS NULL", customerId, businessId);
        var now = clock.GetUtcNow();
        return await db.QueryFirst(
            """
            INSERT INTO redeem_intents (customer_id, business_id, reward_id, created_at, expires_at)
            VALUES ($1, $2, $3, $4, $5) RETURNING id, reward_id, business_id, expires_at
            """,
            Intent, customerId, businessId, rewardId, now, now + Window);
    });

    /// <summary>Only the browser that opened it can read it: the waiting page and the staff screen both live there.</summary>
    public async Task<(WebRedeemIntent Intent, WebRedemption? Redemption)?> Read(Guid customerId, Guid intentId)
    {
        await using var db = await pool.OpenConnectionAsync();
        return await db.QueryFirst(
            """
            SELECT i.id, i.reward_id, i.business_id, i.expires_at, i.used_at, i.code, v.reward_description
            FROM redeem_intents i JOIN rewards r ON r.id = i.reward_id JOIN cards c ON c.id = r.card_id
            JOIN program_versions v ON v.id = c.program_version_id
            WHERE i.id = $1 AND i.customer_id = $2
            """,
            row => ((WebRedeemIntent, WebRedemption?)?)(Intent(row), row.IsDBNull(4)
                ? null
                : new WebRedemption(row.GetGuid(1), row.GetString(6), WebJson.Iso(row.GetFieldValue<DateTimeOffset>(4)), row.GetString(5), row.GetGuid(0))),
            intentId, customerId);
    }

    public async Task Cancel(Guid customerId, Guid intentId)
    {
        await using var db = await pool.OpenConnectionAsync();
        await db.Execute("DELETE FROM redeem_intents WHERE id = $1 AND customer_id = $2 AND used_at IS NULL", intentId, customerId);
    }

    /// <summary>Inside a tap: redeems the reward if this customer has an open window here. Null when they don't.</summary>
    public static async Task<WebRedemption?> UseOpenWindow(NpgsqlConnection db, Guid customerId, Guid businessId, DateTimeOffset now)
    {
        var open = await db.QueryFirst(
            """
            SELECT i.id, i.reward_id FROM redeem_intents i JOIN rewards r ON r.id = i.reward_id
            WHERE i.customer_id = $1 AND i.business_id = $2 AND i.used_at IS NULL AND i.expires_at > $3 AND r.redeemed_at IS NULL
            FOR UPDATE OF i, r
            """,
            row => new { Id = row.GetGuid(0), RewardId = row.GetGuid(1) },
            customerId, businessId, now);
        if (open is null) return null;
        // The short code on the staff screen: the reward ID's last four characters.
        var code = open.RewardId.ToString("N")[^4..].ToUpperInvariant();
        await db.Execute("UPDATE rewards SET redeemed_at = $2 WHERE id = $1", open.RewardId, now);
        await db.Execute("UPDATE redeem_intents SET used_at = $2, code = $3 WHERE id = $1", open.Id, now, code);
        await WebCards.NotifyRewardsWaiting(db, businessId);
        var description = await db.QueryFirst(
            """
            SELECT v.reward_description FROM rewards r JOIN cards c ON c.id = r.card_id
            JOIN program_versions v ON v.id = c.program_version_id WHERE r.id = $1
            """,
            row => row.GetString(0), open.RewardId);
        return new WebRedemption(open.RewardId, description!, WebJson.Iso(now), code, open.Id);
    }

    private static WebRedeemIntent Intent(NpgsqlDataReader row) =>
        new(row.GetGuid(0), row.GetGuid(1), row.GetGuid(2), WebJson.Iso(row.GetFieldValue<DateTimeOffset>(3)));
}
