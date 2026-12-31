using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Joeyy.Api.Identity;
using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Auth;

/// <summary>What a successful sign-in or refresh returns. Same fields as Node's Session in services/api/src/signIn.ts.</summary>
public sealed record AuthSession(
    [property: JsonPropertyName("accessToken")] string AccessToken,
    [property: JsonPropertyName("tokenType")] string TokenType,
    [property: JsonPropertyName("expiresIn")] int ExpiresIn,
    [property: JsonPropertyName("refreshToken")] string RefreshToken)
{
    /// <summary>Keeps both tokens out of logs that print the whole object.</summary>
    public override string ToString() => $"{nameof(AuthSession)} {{ ExpiresIn = {ExpiresIn} }}";
}

/// <summary>
/// Accounts and sessions after someone has proven who they are: creates or updates the account, starts a refresh
/// token family, rotates refresh tokens (revoking the whole family when a used one comes back), signs out, and prunes
/// old rows. The SQL is the Node API's (services/api/src/signIn.ts), so both can run on the same database.
/// </summary>
public sealed partial class SignInStore(NpgsqlDataSource pool, TokenSigner signer, LinkedAccounts accounts, TimeProvider clock, ILogger<SignInStore> log)
{
    public const int AccessTokenSeconds = 15 * 60;
    public const int RefreshTokenDays = 60;

    private readonly ILogger<SignInStore> log = log;

    // Static SQL per table, so no table name is ever put into SQL from a variable.
    private const string UpsertCustomer = """
        INSERT INTO customers AS account (subject, email, last_sign_in_at) VALUES ($1, $2, $3)
        ON CONFLICT (subject) DO UPDATE
        SET email = COALESCE(EXCLUDED.email, account.email), last_sign_in_at = EXCLUDED.last_sign_in_at
        """;
    private const string UpsertOwner = """
        INSERT INTO business_owners AS account (subject, email, last_sign_in_at) VALUES ($1, $2, $3)
        ON CONFLICT (subject) DO UPDATE
        SET email = COALESCE(EXCLUDED.email, account.email), last_sign_in_at = EXCLUDED.last_sign_in_at
        """;

    /// <summary>32 random bytes in base64url, as Node's randomBytes(32).toString("base64url") makes them.</summary>
    [GeneratedRegex(@"^[A-Za-z0-9_-]{43}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RefreshTokenShape();

    public static bool IsRefreshTokenShaped(string? token) => token is not null && RefreshTokenShape().IsMatch(token);

    /// <summary>
    /// Signs in to one side: creates the customer or owner record on first sign-in, records the verified email (kept
    /// when this sign-in didn't carry one) and the time, then starts a new session. Check the ID token first, outside
    /// this call, so no database transaction waits on Apple or Google.
    /// </summary>
    public Task<AuthSession> SignInAsync(AuthAudience audience, VerifiedIdentity identity, CancellationToken cancellationToken) =>
        pool.Transaction(async (db, ct) => await SignInAsync(db, audience, await accounts.For(db, audience, identity), identity.Email, ct), cancellationToken);

    /// <summary>
    /// The same, inside the caller's transaction, for an account already proven another way (an emailed code).
    /// <paramref name="subject"/> must be exactly what Node makes ("email:&lt;hash&gt;"), or it opens a new, empty account.
    /// </summary>
    public async Task<AuthSession> SignInAsync(NpgsqlConnection db, AuthAudience audience, string subject, string? email, CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow();
        await using (var upsert = db.Command(audience == AuthAudience.Customer ? UpsertCustomer : UpsertOwner, subject, email, now))
        {
            await upsert.ExecuteNonQueryAsync(cancellationToken);
        }
        return await IssueSessionAsync(db, audience, subject, Guid.NewGuid(), now, cancellationToken);
    }

    /// <summary>
    /// Swaps a refresh token for a new session in the same family. Null means "sign in again": unknown, malformed,
    /// expired, revoked, or already used. An already-used token revokes its whole family, because whoever holds the
    /// newer token and whoever sent this one can't both be the owner.
    /// </summary>
    public async Task<AuthSession?> RefreshAsync(string? refreshToken, CancellationToken cancellationToken)
    {
        if (!IsRefreshTokenShaped(refreshToken)) return null;
        var hash = Hash(refreshToken!);
        return await pool.Transaction(async (db, ct) =>
        {
            var now = clock.GetUtcNow();
            RefreshRow? row;
            await using (var select = db.Command(
                "SELECT id, family_id, audience, subject, expires_at, used_at, revoked_at FROM auth_refresh_tokens WHERE token_hash = $1 FOR UPDATE",
                hash))
            await using (var reader = await select.ExecuteReaderAsync(ct))
            {
                row = await reader.ReadAsync(ct)
                    ? new RefreshRow(
                        reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2), reader.GetString(3),
                        reader.GetFieldValue<DateTimeOffset>(4),
                        reader.IsDBNull(5) ? null : reader.GetFieldValue<DateTimeOffset>(5),
                        reader.IsDBNull(6) ? null : reader.GetFieldValue<DateTimeOffset>(6))
                    : null;
            }
            if (row is null) return null;

            if (row.UsedAt is not null || row.RevokedAt is not null)
            {
                // Committed on purpose: the revocation must stick even though this request fails. Not cancellable,
                // so a caller who hangs up mid-request can't stop the family being revoked.
                await using (var revoke = db.Command(
                    "UPDATE auth_refresh_tokens SET revoked_at = $2 WHERE family_id = $1 AND revoked_at IS NULL", row.FamilyId, now))
                {
                    await revoke.ExecuteNonQueryAsync(CancellationToken.None);
                }
                if (row.UsedAt is not null && row.RevokedAt is null) LogReused(row.FamilyId);
                return null;
            }
            if (row.ExpiresAt <= now) return null;

            await using (var use = db.Command("UPDATE auth_refresh_tokens SET used_at = $2 WHERE id = $1", row.Id, now))
            {
                await use.ExecuteNonQueryAsync(ct);
            }
            return await IssueSessionAsync(db, ParseAudience(row.Audience), row.Subject, row.FamilyId, now, ct);
        }, cancellationToken);
    }

    /// <summary>Revokes the token's whole family. Unknown or malformed tokens do nothing, so sign-out always succeeds.</summary>
    public async Task SignOutAsync(string? refreshToken, CancellationToken cancellationToken)
    {
        if (!IsRefreshTokenShaped(refreshToken)) return;
        await using var db = await pool.OpenConnectionAsync(cancellationToken);
        await using var revoke = db.Command(
            """
            UPDATE auth_refresh_tokens SET revoked_at = $2
            WHERE revoked_at IS NULL AND family_id = (SELECT family_id FROM auth_refresh_tokens WHERE token_hash = $1)
            """,
            Hash(refreshToken!), clock.GetUtcNow());
        await revoke.ExecuteNonQueryAsync(cancellationToken);
    }

    /// <summary>
    /// Deletes refresh tokens a day past expiry and stale code rows. Same rules as Node's pruneAuthRecords. Static, so
    /// the cleanup worker needs only the pool, not the token signer (and its settings) at startup.
    /// </summary>
    public static async Task<(int RefreshTokens, int Codes)> PruneExpiredRecordsAsync(NpgsqlDataSource pool, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var dayAgo = now.AddDays(-1);
        await using var db = await pool.OpenConnectionAsync(cancellationToken);
        await using var tokens = db.Command("DELETE FROM auth_refresh_tokens WHERE expires_at < $1", dayAgo);
        var removedTokens = await tokens.ExecuteNonQueryAsync(cancellationToken);
        await using var codes = db.Command("DELETE FROM auth_codes WHERE window_started_at < $1 AND expires_at < $2", dayAgo, now);
        var removedCodes = await codes.ExecuteNonQueryAsync(cancellationToken);
        return (removedTokens, removedCodes);
    }

    private async Task<AuthSession> IssueSessionAsync(
        NpgsqlConnection db, AuthAudience audience, string subject, Guid familyId, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var refreshToken = Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
        await using (var insert = db.Command(
            """
            INSERT INTO auth_refresh_tokens (family_id, token_hash, audience, subject, created_at, expires_at)
            VALUES ($1, $2, $3, $4, $5, $6)
            """,
            familyId, Hash(refreshToken), AudienceName(audience), subject, now, now.AddDays(RefreshTokenDays)))
        {
            await insert.ExecuteNonQueryAsync(cancellationToken);
        }
        return new AuthSession(signer.Sign(audience, subject, TimeSpan.FromSeconds(AccessTokenSeconds)), "Bearer", AccessTokenSeconds, refreshToken);
    }

    /// <summary>SHA-256 of the token's text, byte for byte what Node's createHash("sha256").update(token) stores.</summary>
    private static byte[] Hash(string refreshToken) => SHA256.HashData(Encoding.UTF8.GetBytes(refreshToken));

    public static string AudienceName(AuthAudience audience) => audience == AuthAudience.Customer ? "customer" : "partner";

    private static AuthAudience ParseAudience(string value) => value switch
    {
        "customer" => AuthAudience.Customer,
        "partner" => AuthAudience.Partner,
        _ => throw new InvalidOperationException("Unknown refresh token audience."),
    };

    private sealed record RefreshRow(
        Guid Id, Guid FamilyId, string Audience, string Subject, DateTimeOffset ExpiresAt, DateTimeOffset? UsedAt, DateTimeOffset? RevokedAt);

    // The family ID only: never the token, its hash or the subject.
    [LoggerMessage(Level = LogLevel.Warning, Message = "Refresh token reused; session revoked. Family {Family}.")]
    private partial void LogReused(Guid family);
}
