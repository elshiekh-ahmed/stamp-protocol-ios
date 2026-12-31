using Joeyy.Api.Identity;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.SignIn;
using Joeyy.Api.Web;
using Npgsql;

namespace Joeyy.Api.Auth;

/// <summary>
/// One person, one account: "Continue with Google" and an emailed code for the same address open the same account,
/// the email one ("email:&lt;hash&gt;"). A Google account from before this rule is joined to it the next time its
/// owner signs in either way.
/// <para>
/// Only where Google speaks for the address (<see cref="VerifiedIdentity.OwnedEmail"/>). Google also has accounts
/// under other companies' addresses, checked once, perhaps years ago; joining those could hand a new owner of the
/// address someone else's cards. They keep their own "google:&lt;id&gt;" account. So does everyone while email codes
/// are off, and Apple accounts always.
/// </para>
/// </summary>
public sealed class LinkedAccounts(SignInCodes codes)
{
    /// <summary>The account a Google or Apple sign-in opens. Call it in the sign-in's transaction, before using the account.</summary>
    public async Task<string> For(NpgsqlConnection db, AuthAudience audience, VerifiedIdentity identity)
    {
        if (identity.OwnedEmail is not { } address || !codes.EmailEnabled) return identity.Subject;
        var account = $"email:{codes.TargetHash("email", address)}";
        await Lock(db, account);
        return await Join(db, audience, identity.Subject, account) ? account : identity.Subject;
    }

    /// <summary>
    /// The same for someone who has just proven <paramref name="address"/> with a code: brings in a Google account
    /// left over from before. Only Gmail addresses, because a saved address doesn't say whether Google runs its domain.
    /// </summary>
    public async Task JoinOlder(NpgsqlConnection db, AuthAudience audience, string account, string? address)
    {
        if (address is null || !VerifiedIdentity.IsGmail(address)) return;
        await Lock(db, account);
        var older = await db.QueryAll(
            audience == AuthAudience.Customer
                ? "SELECT subject FROM customers WHERE email = $1 AND subject LIKE 'google:%' ORDER BY created_at"
                : "SELECT subject FROM business_owners WHERE email = $1 AND subject LIKE 'google:%' ORDER BY created_at",
            row => row.GetString(0), address);
        foreach (var subject in older) await Join(db, audience, subject, account);
    }

    /// <summary>Two sign-ins for one address at the same moment take turns, or both could create or join the account.</summary>
    private static Task Lock(NpgsqlConnection db, string account) =>
        db.Execute("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", $"joeyy.account:{account}");

    /// <summary>Makes <paramref name="from"/> part of <paramref name="into"/>. False when they have to stay apart.</summary>
    private static async Task<bool> Join(NpgsqlConnection db, AuthAudience audience, string from, string into)
    {
        if (!(audience == AuthAudience.Customer ? await JoinCustomer(db, from, into) : await JoinOwner(db, from, into))) return false;
        // Phones signed in to the old account stay signed in: their next refresh is for the joined one.
        await db.Execute("UPDATE auth_refresh_tokens SET subject = $2 WHERE audience = $3 AND subject = $1", from, into, SignInStore.AudienceName(audience));
        return true;
    }

    private static async Task<bool> JoinCustomer(NpgsqlConnection db, string from, string into)
    {
        var old = await Find(db, "SELECT id FROM customers WHERE subject = $1 FOR UPDATE", from);
        if (old is null) return true;
        if (await Find(db, "SELECT id FROM customers WHERE subject = $1 FOR UPDATE", into) is not { } account)
        {
            await db.Execute("UPDATE customers SET subject = $2 WHERE id = $1", old, into);
            return true;
        }
        await WebSignIn.Merge(db, old.Value, account, DateTimeOffset.UtcNow);
        // Browsers signed in to it follow, and so does a name if the account has none.
        await db.Execute("UPDATE web_sessions SET customer_id = $2 WHERE customer_id = $1", old, account);
        await db.Execute("UPDATE customers SET display_name = COALESCE(display_name, (SELECT display_name FROM customers WHERE id = $1)) WHERE id = $2", old, account);
        await WebWallet.MarkChanged(db, account);
        await db.Execute("DELETE FROM customers WHERE id = $1", old);
        return true;
    }

    /// <summary>An owner has one business. When both accounts have one, neither can be dropped, so they stay apart.</summary>
    private static async Task<bool> JoinOwner(NpgsqlConnection db, string from, string into)
    {
        var old = await Find(db, "SELECT id FROM business_owners WHERE subject = $1 FOR UPDATE", from);
        if (old is null) return true;
        if (await Find(db, "SELECT id FROM business_owners WHERE subject = $1 FOR UPDATE", into) is not { } account)
        {
            await db.Execute("UPDATE business_owners SET subject = $2 WHERE id = $1", old, into);
            return true;
        }
        await db.Execute("UPDATE businesses SET owner_id = $2 WHERE owner_id = $1 AND NOT EXISTS (SELECT 1 FROM businesses WHERE owner_id = $2)", old, account);
        return await db.Execute("DELETE FROM business_owners o WHERE id = $1 AND NOT EXISTS (SELECT 1 FROM businesses WHERE owner_id = o.id)", old) > 0;
    }

    private static Task<Guid?> Find(NpgsqlConnection db, string sql, string subject) => db.QueryFirst(sql, row => (Guid?)row.GetGuid(0), subject);
}
