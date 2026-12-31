using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Auth;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.SignIn;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>
/// The website's sign-in and account routes: email codes, sign-out, the display name, and deleting the account. Same
/// paths, status codes and bodies as services/api/src/routes/web.ts. Phone codes aren't ported yet, so they answer
/// signInUnavailable, as the Node API does when they're off.
/// </summary>
public static partial class WebEndpoints
{
    private sealed record PendingCode(string? Channel, string? Key, string? Email);

    [GeneratedRegex(@"^[0-9]{6}\z", RegexOptions.CultureInvariant)]
    private static partial Regex SixDigits();

    [GeneratedRegex(@"\s", RegexOptions.CultureInvariant)]
    private static partial Regex Space();

    [GeneratedRegex(@"\s+", RegexOptions.CultureInvariant)]
    private static partial Regex Spaces();

    private static ApiError SignInUnavailable() => new(503, "signInUnavailable", "This sign-in option isn't available yet.");
    private static ApiError InvalidCode() => ApiError.Invalid("invalidCode", "That code is wrong or has expired. Ask for a new one.");

    private static void MapAccount(RouteGroupBuilder web, NpgsqlDataSource pool, WebSessions sessions, WebWallet? wallet, SignInCodes codes, LinkedAccounts accounts, TimeProvider clock)
    {
        var signIn = new WebSignIn(sessions, wallet, clock);
        var perIp = new RateLimiter(SignInCodes.SignInsPerIpPerHour, TimeSpan.FromHours(1), clock);
        var codeStartsPerIp = new RateLimiter(SignInCodes.CodeStartsPerIpPerHour, TimeSpan.FromHours(1), clock);

        web.MapPost("/email/start", async (HttpContext context) =>
        {
            if (!codes.EmailEnabled) throw SignInUnavailable();
            Limit(perIp, context);
            var body = await ObjectBody(context.Request);
            var address = EmailAddress.Parse(Text(body, "email")) ?? throw ApiError.Invalid("invalidEmail", "Enter a valid email address.");
            Limit(codeStartsPerIp, context);

            var session = await sessions.Load(context.Request);
            if (session is null)
            {
                (session, var token) = await pool.Transaction(sessions.Create);
                sessions.SetCookie(context.Response, token);
            }
            var sent = await codes.SendEmail(address);
            if (sent.WaitSeconds is { } wait)
            {
                context.Response.Headers.RetryAfter = wait.ToString(CultureInfo.InvariantCulture);
                throw new ApiError(429, "tooManyRequests", "A code was sent recently. Wait a bit before asking for another.");
            }
            var masked = WebSession.MaskEmail(address);
            await pool.With(null, db => db.Execute(
                """
                UPDATE web_sessions SET pending_channel = 'email', pending_target_hash = $2, pending_masked = $3, pending_email = $4
                WHERE id = $1
                """,
                session.Id, codes.TargetHash("email", address), masked, address));
            return WebJson.Send(new { maskedEmail = masked });
        });

        web.MapPost("/email/verify", async (HttpContext context) =>
        {
            if (!codes.EmailEnabled) throw SignInUnavailable();
            Limit(perIp, context);
            var body = await ObjectBody(context.Request);
            var session = await sessions.Load(context.Request);
            var pending = session is null ? null : await pool.With(null, db => db.QueryFirst(
                "SELECT pending_channel, pending_target_hash, pending_email FROM web_sessions WHERE id = $1",
                row => new PendingCode(NullableText(row, 0), NullableText(row, 1), NullableText(row, 2)), session.Id));
            if (session is null || pending is not { Channel: "email", Key: { } key }) throw ApiError.Invalid("expired", "Ask for a new code.");
            var code = Space().Replace(Text(body, "code") ?? "", "");
            if (!SixDigits().IsMatch(code)) throw InvalidCode();

            // A wrong guess must be counted even though the request fails, so the transaction returns the outcome
            // instead of throwing.
            var result = await pool.Transaction(async db =>
            {
                if (!await codes.Use(db, key, code)) return null;
                await accounts.JoinOlder(db, AuthAudience.Customer, $"email:{key}", pending.Email);
                return await signIn.Complete(db, session, new ProvenAccount($"email:{key}", "email", pending.Email));
            });
            if (result is null) throw InvalidCode();
            // Not awaited: the worker works out the pushes for the passes the merge changed.
            _ = wallet?.Kick();
            return WebJson.Send(result);
        });

        web.MapPost("/phone/start", () => { throw SignInUnavailable(); });
        web.MapPost("/phone/verify", () => { throw SignInUnavailable(); });

        web.MapPost("/sign-out", async (HttpContext context) =>
        {
            // The account keeps everything; only this browser's session ends. A guest's cards stay with its customer
            // row, out of reach, so the businesses' counts don't change.
            await sessions.End(context.Request);
            sessions.ClearCookie(context.Response);
            return Results.StatusCode(204);
        });

        web.MapPut("/me/profile", async (HttpContext context) =>
        {
            var body = await ObjectBody(context.Request);
            var session = await sessions.Load(context.Request);
            // A name needs somewhere lasting to live, so not for a guest.
            if (session is null || session.IsAnonymous) throw ApiError.NotFound("Sign in to add a name.");
            var name = DisplayName(Text(body, "displayName"));
            await pool.With(null, db => db.Execute("UPDATE customers SET display_name = $2 WHERE id = $1", session.CustomerId, name));
            return WebJson.Send((session with { DisplayName = name }).Identity());
        });

        web.MapDelete("/me", async (HttpContext context) =>
        {
            var session = await sessions.Load(context.Request);
            if (session is null || session.IsAnonymous) throw ApiError.NotFound("No account to delete.");
            var devices = await pool.Transaction(async db =>
            {
                // The apps' sessions for this account stop working too.
                await db.Execute(
                    "UPDATE auth_refresh_tokens SET revoked_at = now() WHERE audience = 'customer' AND subject = $1 AND revoked_at IS NULL", session.Subject);
                var registered = await db.QueryAll(
                    """
                    SELECT DISTINCT r.device_id FROM web_wallet_registrations r JOIN web_wallet_passes p ON p.serial = r.serial
                    WHERE p.customer_id = $1
                    """,
                    row => row.GetString(0), session.CustomerId);
                // Cascades to its cards, punches, rewards, reward windows, every browser signed in to it, and its
                // Wallet passes: a pass still on a phone stops updating (Wallet keeps showing its last state).
                await db.Execute("DELETE FROM customers WHERE id = $1", session.CustomerId);
                return registered;
            });
            // The phones that held only this account's passes: their push tokens and pushes go too.
            await WebWallet.ForgetUnusedDevices(pool, devices);
            sessions.ClearCookie(context.Response);
            return Results.StatusCode(204);
        });
    }

    private static string? NullableText(NpgsqlDataReader row, int column) => row.IsDBNull(column) ? null : row.GetString(column);

    private static void Limit(RateLimiter limiter, HttpContext context)
    {
        if (limiter.TryHit(context.Connection.RemoteIpAddress?.ToString() ?? "unknown") is not { } wait) return;
        context.Response.Headers.RetryAfter = wait.ToString(CultureInfo.InvariantCulture);
        throw new ApiError(429, "tooManyRequests", "Too many tries. Wait a bit and try again.");
    }

    /// <summary>
    /// Letters, marks, digits, spaces and a little punctuation: no control characters, links or emoji walls. At most
    /// 40 characters, counted as Unicode code points like the Node API. Empty clears the name.
    /// </summary>
    internal static string? DisplayName(string? value)
    {
        var invalid = ApiError.Invalid("invalidName", "Use up to 40 letters.");
        if (value is null) throw invalid;
        var name = Spaces().Replace(value.Normalize(NormalizationForm.FormC), " ").Trim();
        var runes = name.EnumerateRunes().ToList();
        if (runes.Count > 40 || !runes.All(Allowed)) throw invalid;
        return name.Length == 0 ? null : name;

        static bool Allowed(Rune rune) => rune.Value is ' ' or '\'' or '’' or '.' or '-' || Rune.GetUnicodeCategory(rune) switch
        {
            UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter
                or UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter
                or UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark
                or UnicodeCategory.DecimalDigitNumber or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber => true,
            _ => false,
        };
    }
}
