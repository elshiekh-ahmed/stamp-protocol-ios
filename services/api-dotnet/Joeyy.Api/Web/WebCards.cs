using System.Text.Json.Nodes;
using Joeyy.Api.Infrastructure;
using Npgsql;
using NpgsqlTypes;

namespace Joeyy.Api.Web;

public sealed record PunchOutcome(bool StartedNewCard, Guid? RewardId);

/// <summary>
/// The card lifecycle and what a diner sees of it. Mirrors services/api/src/cards.ts and cardStates in
/// services/api/src/routes/web.ts. Callers lock the customer row first, so two punches for one customer never
/// race to open or roll over a card.
/// </summary>
public static class WebCards
{
    private static Task Notify(NpgsqlConnection db, Guid businessId, string kind, string payload) =>
        db.Execute("INSERT INTO notifications (business_id, kind, payload) VALUES ($1, $2, $3::jsonb)", businessId, kind, payload);

    /// <summary>reward.waiting carries the business's new all-time count of unredeemed rewards. Never names the customer.</summary>
    public static async Task NotifyRewardsWaiting(NpgsqlConnection db, Guid businessId)
    {
        var waiting = await db.QueryFirst("SELECT COUNT(*)::int FROM rewards WHERE business_id = $1 AND redeemed_at IS NULL", row => row.GetInt32(0), businessId);
        await Notify(db, businessId, "reward.waiting", $$"""{"rewardsWaiting":{{waiting}}}""");
    }

    /// <summary>
    /// Adds one stamp to the customer's card at the business: enrolls on the live version if they have no card,
    /// rolls a full card over into a new one with this stamp as its first, and earns exactly one reward when the
    /// card fills. Null when the business has no live card to enroll on.
    /// </summary>
    public static Task<PunchOutcome?> AddPunch(NpgsqlConnection db, Guid customerId, Guid businessId, Guid readerId, string eventId, DateTimeOffset occurredAt) =>
        Punch(db, customerId, businessId, occurredAt, cardId => db.Execute(
            "INSERT INTO punches (business_id, card_id, reader_id, event_id, occurred_at) VALUES ($1, $2, $3, $4, $5)",
            businessId, cardId, readerId, eventId, occurredAt));

    /// <summary>
    /// Moves a stamp from another card onto the customer's card (a sign-in merge), with the same rules as a new one.
    /// A card it fills is completed <paramref name="now"/>, not when the stamp was tapped.
    /// </summary>
    public static async Task MovePunch(NpgsqlConnection db, Guid customerId, Guid businessId, Guid punchId, DateTimeOffset now) =>
        _ = await Punch(db, customerId, businessId, now, cardId => db.Execute("UPDATE punches SET card_id = $1 WHERE id = $2", cardId, punchId))
            ?? throw new InvalidOperationException("The business has no live card to move a stamp to.");

    private static async Task<PunchOutcome?> Punch(NpgsqlConnection db, Guid customerId, Guid businessId, DateTimeOffset at, Func<Guid, Task> record)
    {
        var card = await db.QueryFirst(
            """
            SELECT c.id, c.punches, c.status, v.required_punches
            FROM cards c JOIN program_versions v ON v.id = c.program_version_id
            WHERE c.customer_id = $1 AND c.business_id = $2
            ORDER BY (c.status = 'active') DESC, c.created_at DESC, c.id DESC
            LIMIT 1 FOR UPDATE OF c
            """,
            row => new { Id = row.GetGuid(0), Punches = row.GetInt32(1), Status = row.GetString(2), Required = row.GetInt32(3) },
            customerId, businessId);
        var startedNewCard = false;
        if (card is not { Status: "active" })
        {
            var live = await db.QueryFirst(
                "SELECT v.id, v.required_punches FROM businesses b JOIN program_versions v ON v.id = b.current_version_id WHERE b.id = $1",
                row => new { Id = row.GetGuid(0), Required = row.GetInt32(1) },
                businessId);
            if (live is null) return null;
            startedNewCard = card is not null;
            var id = await db.QueryFirst(
                "INSERT INTO cards (business_id, customer_id, program_version_id) VALUES ($1, $2, $3) RETURNING id",
                row => row.GetGuid(0), businessId, customerId, live.Id);
            card = new { Id = id, Punches = 0, Status = "active", live.Required };
            if (startedNewCard) await Notify(db, businessId, "card.rolledOver", "{}");
        }

        await record(card.Id);
        var punches = card.Punches + 1;
        if (punches < card.Required)
        {
            await db.Execute("UPDATE cards SET punches = $2 WHERE id = $1", card.Id, punches);
            return new PunchOutcome(startedNewCard, null);
        }
        await db.Execute("UPDATE cards SET punches = $2, status = 'completed', completed_at = $3 WHERE id = $1", card.Id, punches, at);
        var rewardId = await db.QueryFirst(
            "INSERT INTO rewards (business_id, card_id, customer_id, earned_at) VALUES ($1, $2, $3, $4) RETURNING id",
            row => row.GetGuid(0), businessId, card.Id, customerId, at);
        await NotifyRewardsWaiting(db, businessId);
        return new PunchOutcome(startedNewCard, rewardId);
    }

    /// <summary>
    /// The customer's newest card at each business (or only <paramref name="businessId"/>), with its version's
    /// rules and look. A cover is theme.coverKey until <see cref="CoverLinks"/> signs it, and
    /// <see cref="WebWallet.AddStatus"/> fills in WalletPass.
    /// </summary>
    public static async Task<List<WebCardState>> States(NpgsqlConnection db, Guid customerId, Guid? businessId = null)
    {
        // A parameter belongs to one command, so each query gets its own.
        NpgsqlParameter Only() => Database.NullableUuid(businessId);
        var states = await db.QueryAll(
            """
            SELECT DISTINCT ON (c.business_id) c.id, c.business_id, c.punches, c.status, b.name, b.location,
                   v.id, v.version, v.required_punches, v.reward_description, v.theme::text, v.min_minutes_between_stamps, v.cover_key
            FROM cards c
            JOIN businesses b ON b.id = c.business_id
            JOIN program_versions v ON v.id = c.program_version_id
            WHERE c.customer_id = $1 AND ($2 IS NULL OR c.business_id = $2)
            ORDER BY c.business_id, (c.status = 'active') DESC, c.created_at DESC, c.id DESC
            """,
            row => new WebCardState(
                new WebBusiness(row.GetGuid(1), row.GetString(4), row.GetString(5)),
                new WebProgram(
                    row.GetGuid(6), row.GetInt32(7), row.GetInt32(8), row.GetString(9), Theme(row.GetString(10), row.IsDBNull(12) ? null : row.GetString(12)),
                    row.IsDBNull(11) ? null : row.GetInt32(11)),
                // A closed card (claimed early in the app) is full, like a completed one.
                new WebCard(row.GetGuid(0), row.GetInt32(2), row.GetInt32(8), row.GetString(3) == "active" ? "active" : "completed"),
                [], []),
            customerId, Only());
        var byBusiness = states.ToDictionary(state => state.Business.Id);

        // The reward's description is the one its card promised, even if the business has changed it since.
        var rewards = await db.QueryAll(
            """
            SELECT r.business_id, r.id, v.reward_description, r.earned_at
            FROM rewards r JOIN cards c ON c.id = r.card_id JOIN program_versions v ON v.id = c.program_version_id
            WHERE r.customer_id = $1 AND r.redeemed_at IS NULL AND ($2 IS NULL OR r.business_id = $2)
            ORDER BY r.earned_at, r.id
            """,
            row => (Business: row.GetGuid(0), Reward: new WebReward(row.GetGuid(1), row.GetString(2), WebJson.Iso(row.GetFieldValue<DateTimeOffset>(3)))),
            customerId, Only());
        foreach (var (business, reward) in rewards) byBusiness.GetValueOrDefault(business)?.RewardsAvailable.Add(reward);

        var visits = await db.QueryAll(
            """
            SELECT business_id, occurred_at FROM (
                SELECT p.business_id, p.occurred_at,
                       ROW_NUMBER() OVER (PARTITION BY p.business_id ORDER BY p.occurred_at DESC, p.id DESC) AS n
                FROM punches p JOIN cards c ON c.id = p.card_id
                WHERE c.customer_id = $1 AND ($2 IS NULL OR p.business_id = $2)
            ) recent WHERE n <= 10
            ORDER BY occurred_at DESC
            """,
            row => (Business: row.GetGuid(0), At: WebJson.Iso(row.GetFieldValue<DateTimeOffset>(1))),
            customerId, Only());
        foreach (var (business, at) in visits) byBusiness.GetValueOrDefault(business)?.RecentVisits.Add(at);
        return states;
    }

    private static JsonObject Theme(string json, string? coverKey)
    {
        var theme = JsonNode.Parse(json)!.AsObject();
        if (coverKey is not null) theme["coverKey"] = coverKey;
        return theme;
    }

    public static async Task<WebCardState?> State(NpgsqlConnection db, Guid customerId, Guid businessId) =>
        (await States(db, customerId, businessId)).SingleOrDefault();

    /// <summary>The diner's own order first; cards it doesn't list follow, most recent visit first.</summary>
    public static async Task<List<WebCardState>> Ordered(NpgsqlConnection db, Guid customerId)
    {
        var states = await States(db, customerId);
        var chosen = await db.QueryFirst("SELECT card_order FROM customers WHERE id = $1", row => row.IsDBNull(0) ? [] : row.GetFieldValue<Guid[]>(0), customerId) ?? [];
        int Rank(WebCardState state) => Array.IndexOf(chosen, state.Business.Id) is var index and >= 0 ? index : int.MaxValue;
        return
        [
            .. states.OrderBy(Rank)
                .ThenByDescending(state => state.RecentVisits.FirstOrDefault() ?? "", StringComparer.Ordinal)
                .ThenBy(state => state.Business.Name, StringComparer.OrdinalIgnoreCase),
        ];
    }

    /// <summary>Businesses that don't exist are dropped.</summary>
    public static Task SetOrder(NpgsqlConnection db, Guid customerId, Guid[] businessIds) =>
        db.Execute(
            """
            UPDATE customers SET card_order = ARRAY(
                SELECT id FROM unnest($2) WITH ORDINALITY AS chosen (id, n)
                WHERE EXISTS (SELECT 1 FROM businesses b WHERE b.id = chosen.id) ORDER BY n)
            WHERE id = $1
            """,
            customerId, new NpgsqlParameter { NpgsqlDbType = NpgsqlDbType.Array | NpgsqlDbType.Uuid, Value = businessIds });
}
