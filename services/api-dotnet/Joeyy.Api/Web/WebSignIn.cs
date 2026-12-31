using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>An account someone has just proven is theirs, for example with an emailed code.</summary>
/// <param name="Subject">customers.subject, exactly as /v1/auth makes it (email:…, phone:…, apple:… or google:…). Any other value opens a new, empty account.</param>
/// <param name="Method">"email", "phone", "apple" or "google".</param>
public sealed record ProvenAccount(string Subject, string Method, string? Email = null, string? MaskedPhone = null);

public sealed record MovedStamps(Guid BusinessId, int Stamps);

public sealed record WebSignInResult(WebIdentity Identity, List<MovedStamps> Moved, int RestoredCards, int RestoredRewards);

/// <summary>
/// The last step of a website sign-in: puts this browser on the account and brings its guest stamps along. Mirrors
/// signInBrowser and mergeInto in services/api/src/routes/web.ts. Checking the code comes first, in the same
/// transaction. After committing, call <see cref="WebWallet.Kick"/>.
/// </summary>
public sealed class WebSignIn(WebSessions sessions, WebWallet? wallet, TimeProvider clock)
{
    /// <summary>
    /// New to JOEYY and this browser is a guest: the guest simply becomes the account. Otherwise the browser moves to
    /// the account, merging its guest cards first. A browser signed in to another account just moves.
    /// </summary>
    public async Task<WebSignInResult> Complete(NpgsqlConnection db, WebSession session, ProvenAccount proven)
    {
        var now = clock.GetUtcNow();
        var guest = session.IsAnonymous;
        await db.Execute("SELECT 1 FROM customers WHERE id = $1 FOR UPDATE", session.CustomerId);
        var found = await db.QueryFirst("SELECT id FROM customers WHERE subject = $1 FOR UPDATE", row => (Guid?)row.GetGuid(0), proven.Subject);
        List<MovedStamps> moved = [];
        var restored = (Cards: 0, Rewards: 0);

        if (found is null && guest)
        {
            await db.Execute("UPDATE customers SET subject = $2 WHERE id = $1", session.CustomerId, proven.Subject);
            found = session.CustomerId;
        }
        var accountId = found ?? await db.QueryFirst("INSERT INTO customers (subject) VALUES ($1) RETURNING id", row => row.GetGuid(0), proven.Subject);
        await db.Execute("UPDATE customers SET email = COALESCE($2::text, email), last_sign_in_at = $3 WHERE id = $1", accountId, proven.Email, now);

        if (accountId != session.CustomerId)
        {
            restored = await db.QueryFirst(
                """
                SELECT (SELECT COUNT(DISTINCT business_id) FROM cards WHERE customer_id = $1)::int,
                       (SELECT COUNT(*) FROM rewards WHERE customer_id = $1 AND redeemed_at IS NULL)::int
                """,
                row => (row.GetInt32(0), row.GetInt32(1)), accountId);
            if (guest) moved = await Merge(db, session.CustomerId, accountId, now);
        }

        await db.Execute(
            """
            UPDATE web_sessions SET customer_id = $2, signed_in_with = $3, masked_phone = $4,
                pending_channel = NULL, pending_target_hash = NULL, pending_masked = NULL, pending_email = NULL
            WHERE id = $1
            """,
            session.Id, accountId, proven.Method, proven.MaskedPhone);
        // The guest is now empty; anything still pointing at it goes with it.
        if (guest && accountId != session.CustomerId) await db.Execute("DELETE FROM customers WHERE id = $1", session.CustomerId);
        // Merged stamps change the account's passes, including any that just moved to it.
        if (wallet is not null) await WebWallet.MarkChanged(db, accountId);
        return new WebSignInResult((await sessions.Read(db, session.Id)).Identity(), moved, restored.Cards, restored.Rewards);
    }

    /// <summary>
    /// Each guest stamp counts once and goes onto the account's card for that business. A card that fills earns its
    /// reward, and extra stamps start the next card. Full cards move as they are: their stamps already paid for
    /// their rewards.
    /// </summary>
    internal static async Task<List<MovedStamps>> Merge(NpgsqlConnection db, Guid guestId, Guid accountId, DateTimeOffset now)
    {
        var moved = new List<MovedStamps>();
        var cards = await db.QueryAll(
            "SELECT id, business_id, punches, status FROM cards WHERE customer_id = $1 ORDER BY business_id, (status = 'active') DESC, created_at DESC",
            row => new { Id = row.GetGuid(0), BusinessId = row.GetGuid(1), Punches = row.GetInt32(2), Open = row.GetString(3) == "active" }, guestId);
        foreach (var business in cards.GroupBy(card => card.BusinessId))
        {
            var newest = business.First();
            var hasCard = await db.QueryFirst("SELECT 1 FROM cards WHERE customer_id = $1 AND business_id = $2 LIMIT 1", _ => true, accountId, business.Key);
            // With no card there yet, the guest's cards simply change hands. Otherwise only the full ones do.
            await db.Execute(
                "UPDATE cards SET customer_id = $1 WHERE customer_id = $2 AND business_id = $3 AND (NOT $4 OR status <> 'active')", accountId, guestId, business.Key, hasCard);
            await db.Execute("UPDATE rewards SET customer_id = $1 WHERE customer_id = $2 AND business_id = $3", accountId, guestId, business.Key);
            var stamps = hasCard ? 0 : newest.Punches;
            if (hasCard && newest.Open)
            {
                // Replay the open card's stamps onto the account, through the same lifecycle as a tap.
                var punches = await db.QueryAll("SELECT id FROM punches WHERE card_id = $1 ORDER BY occurred_at, id", row => row.GetGuid(0), newest.Id);
                foreach (var punch in punches) await WebCards.MovePunch(db, accountId, business.Key, punch, now);
                await db.Execute("DELETE FROM cards WHERE id = $1", newest.Id);
                stamps = punches.Count;
            }
            if (stamps > 0) moved.Add(new MovedStamps(business.Key, stamps));
        }
        // Used reward windows keep their history; an open one moves unless the account has its own there.
        await db.Execute(
            """
            UPDATE redeem_intents i SET customer_id = $1
            WHERE i.customer_id = $2 AND (i.used_at IS NOT NULL OR NOT EXISTS (
                SELECT 1 FROM redeem_intents o WHERE o.customer_id = $1 AND o.business_id = i.business_id AND o.used_at IS NULL))
            """,
            accountId, guestId);
        // Wallet passes move too, so a pass already on the diner's phone keeps updating, now showing the account's card.
        // Where the account has its own pass for that business, the moved one is kept but superseded: it still
        // updates, and new downloads get the account's.
        await db.Execute(
            """
            UPDATE web_wallet_passes p SET customer_id = $1, superseded = p.superseded OR EXISTS (
                SELECT 1 FROM web_wallet_passes o WHERE o.customer_id = $1 AND o.business_id = p.business_id AND NOT o.superseded)
            WHERE p.customer_id = $2
            """,
            accountId, guestId);
        // The account's card order wins; this browser's only counts if the account never set one.
        await db.Execute("UPDATE customers SET card_order = COALESCE(card_order, (SELECT card_order FROM customers WHERE id = $2)) WHERE id = $1", accountId, guestId);
        return moved;
    }
}
