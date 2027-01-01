using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Joeyy.Api.Identity;
using Joeyy.Api.Infrastructure;
using Microsoft.Extensions.Options;
using Npgsql;

namespace Joeyy.Api.SignIn;

/// <summary>What sendSignInCode answers: sent, or how many seconds until another code may be sent.</summary>
public readonly record struct SendResult(int? WaitSeconds)
{
    public static readonly SendResult Sent = new(null);
    public bool WasSent => WaitSeconds is null;
}

/// <summary>
/// One-time codes sent by email, kept in auth_codes. A port of sendSignInCode and useSignInCode in
/// services/api/src/signIn.ts, sharing the table, hashes and limits, so an address has one code and one set of
/// limits whichever API (or app or website) asked for it.
/// </summary>
public sealed class SignInCodes(NpgsqlDataSource pool, IOptions<SignInOptions> options, ICodeSender email, TimeProvider clock, ILogger<SignInCodes> log)
{
    public static readonly TimeSpan CodeLifetime = TimeSpan.FromMinutes(10);
    public static readonly TimeSpan ResendAfter = TimeSpan.FromSeconds(30);
    public const int MaxAttempts = 5;
    /// <summary>Codes sent to one address per hour.</summary>
    public const int SendsPerHour = 5;
    /// <summary>Per client IP, per hour, across all sign-in routes.</summary>
    public const int SignInsPerIpPerHour = 60;
    /// <summary>Per client IP, per hour, across code requests.</summary>
    public const int CodeStartsPerIpPerHour = 10;

    private static readonly TimeSpan Window = TimeSpan.FromHours(1);

    private byte[] Pepper => Encoding.UTF8.GetBytes(options.Value.Pepper);

    public bool EmailEnabled => options.Value.EmailEnabled;

    /// <summary>The keyed hash of a normalized address, as lowercase hex. Also the account's ID: "email:&lt;hash&gt;".</summary>
    public string TargetHash(string channel, string target) =>
        Convert.ToHexStringLower(HMACSHA256.HashData(Pepper, Encoding.UTF8.GetBytes($"{channel}:{target}")));

    /// <summary>
    /// The account (customers.subject or business_owners.subject) an Apple or Google sign-in opens. A Gmail address
    /// opens the account an emailed code for it opens, whether or not codes are on. Everyone else has the provider's own
    /// account: Google checked other companies' addresses once, and those can pass to someone new, Workspace ones too.
    /// Someone who changes their Gmail address gets a new account; a code to the old address still opens the old one.
    /// </summary>
    public string AccountFor(VerifiedIdentity identity) =>
        identity is { Provider: IdentityProvider.Google, Email: { } address } && address.EndsWith("@gmail.com", StringComparison.Ordinal)
            ? $"email:{TargetHash("email", address)}"
            : identity.Subject;

    internal byte[] CodeHash(string key, string code) => HMACSHA256.HashData(Pepper, Encoding.UTF8.GetBytes($"code:{key}:{code}"));

    /// <summary>
    /// Sends a new email code to a normalized address, within its resend gap and hourly limit. The send happens
    /// inside the transaction, so a failed send uses up neither. Throws a 503 emailUnavailable when it fails or takes
    /// longer than <see cref="SignInOptions.SendTimeout"/>.
    /// </summary>
    public Task<SendResult> SendEmail(string address, CancellationToken cancellationToken = default)
    {
        const string channel = "email";
        var key = TargetHash(channel, address);
        var code = RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6", System.Globalization.CultureInfo.InvariantCulture);
        var now = clock.GetUtcNow();
        var hashed = CodeHash(key, code);

        return pool.Transaction(async db =>
        {
            var row = await db.QueryFirst(
                "SELECT sent_at, window_started_at, sends_in_window FROM auth_codes WHERE target_hash = $1 FOR UPDATE",
                r => new { SentAt = r.GetFieldValue<DateTimeOffset>(0), WindowStartedAt = r.GetFieldValue<DateTimeOffset>(1), Sends = r.GetInt32(2) }, key);
            if (row is not null)
            {
                var sinceSent = now - row.SentAt;
                if (sinceSent < ResendAfter) return new SendResult(Seconds(ResendAfter - sinceSent));
                var windowEnds = row.WindowStartedAt + Window;
                var sameWindow = windowEnds > now;
                if (sameWindow && row.Sends >= SendsPerHour) return new SendResult(Seconds(windowEnds - now));
                await db.Execute(
                    """
                    UPDATE auth_codes
                    SET code_hash = $2, expires_at = $3, attempts = 0, sent_at = $4, window_started_at = $5, sends_in_window = $6
                    WHERE target_hash = $1
                    """,
                    key, hashed, now + CodeLifetime, now, sameWindow ? row.WindowStartedAt : now, sameWindow ? row.Sends + 1 : 1);
            }
            else
            {
                var inserted = await db.Execute(
                    """
                    INSERT INTO auth_codes (target_hash, channel, code_hash, expires_at, sent_at, window_started_at, sends_in_window)
                    VALUES ($1, $2, $3, $4, $5, $5, 1) ON CONFLICT (target_hash) DO NOTHING
                    """,
                    key, channel, hashed, now + CodeLifetime, now);
                // Another request for the same address got there first.
                if (inserted == 0) return new SendResult((int)ResendAfter.TotalSeconds);
            }
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(options.Value.SendTimeout);
            try
            {
                await email.SendCode(address, code, timeout.Token);
            }
            // Our own timeout is a failed send; only the caller cancelling is passed on.
            catch (Exception error) when (error is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
            {
                // The provider's message can repeat the address, so only its type is logged.
                log.LogError("Sign-in code not sent through {Sender}: {Error}", email.Label, error.GetType().Name);
                throw new ApiError(503, "emailUnavailable", "We couldn't send an email right now. Try again soon.");
            }
            return SendResult.Sent;
        });
    }

    /// <summary>
    /// Checks a code for the address whose keyed hash is <paramref name="key"/>, inside the caller's transaction. A
    /// right code is used up; a wrong one counts as a guess, and too many wrong guesses void the code. The caller
    /// must commit even when this returns false, so the guess is counted.
    /// </summary>
    public async Task<bool> Use(NpgsqlConnection db, string key, string code)
    {
        var row = await db.QueryFirst(
            "SELECT code_hash, expires_at, attempts FROM auth_codes WHERE target_hash = $1 FOR UPDATE",
            r => new { Hash = r.IsDBNull(0) ? null : r.GetFieldValue<byte[]>(0), ExpiresAt = r.GetFieldValue<DateTimeOffset>(1), Attempts = r.GetInt32(2) }, key);
        if (row?.Hash is null || row.ExpiresAt <= clock.GetUtcNow()) return false;
        if (!CryptographicOperations.FixedTimeEquals(row.Hash, CodeHash(key, code)))
        {
            await db.Execute(
                """
                UPDATE auth_codes SET attempts = $2::int, code_hash = CASE WHEN $2::int >= $3::int THEN NULL ELSE code_hash END
                WHERE target_hash = $1
                """,
                key, row.Attempts + 1, MaxAttempts);
            return false;
        }
        await db.Execute("UPDATE auth_codes SET code_hash = NULL WHERE target_hash = $1", key);
        return true;
    }

    private static int Seconds(TimeSpan wait) => (int)Math.Ceiling(wait.TotalSeconds);
}

/// <summary>Email addresses, read exactly as the Node API's parseEmail reads them.</summary>
public static partial class EmailAddress
{
    [GeneratedRegex("""^[^\s@<>()"',;:\\]+@[^\s@<>()"',;:\\]+\.[^\s@<>()"',;:\\]{2,}\z""", RegexOptions.CultureInvariant)]
    private static partial Regex Pattern();

    /// <summary>The address trimmed and lowercased, or null when it isn't a usable address.</summary>
    public static string? Parse(string? value)
    {
        if (value is null) return null;
        var email = value.Trim().ToLowerInvariant();
        if (email.Length > 254 || !Pattern().IsMatch(email) || email.Split('@')[0].Length > 64) return null;
        return email;
    }
}
