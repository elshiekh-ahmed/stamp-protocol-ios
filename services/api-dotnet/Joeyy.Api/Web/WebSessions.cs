using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Web;

public sealed record WebSession(
    Guid Id, Guid CustomerId, string Subject, string? Email, string? DisplayName, string? SignedInWith, string? MaskedPhone, DateTimeOffset LastSeenAt)
{
    public const string AnonymousPrefix = "web:";

    public bool IsAnonymous => Subject.StartsWith(AnonymousPrefix, StringComparison.Ordinal);

    public WebIdentity Identity()
    {
        if (IsAnonymous) return new WebIdentity("anonymous");
        // How this browser signed in, or for an account it reached another way, how the account was made.
        var prefix = Subject.Split(':')[0];
        var method = SignedInWith ?? (prefix is "phone" or "email" or "apple" or "google" ? prefix : "phone");
        return new WebIdentity(
            "account",
            method,
            MaskedPhone: method == "phone" && !string.IsNullOrEmpty(MaskedPhone) ? MaskedPhone : null,
            MaskedEmail: method != "phone" && !string.IsNullOrEmpty(Email) ? MaskEmail(Email) : null,
            DisplayName: string.IsNullOrEmpty(DisplayName) ? null : DisplayName);
    }

    /// <summary>"s•••@icloud.com"</summary>
    internal static string MaskEmail(string email) => Regex.Replace(email, "^(.)[^@]*", "$1•••", RegexOptions.CultureInvariant);
}

/// <summary>
/// A browser is identified by an HttpOnly cookie: 32 random bytes, stored only as a SHA-256 hash in web_sessions,
/// pointing at a customer. A new browser gets an anonymous customer. The same cookie and rows as the Node API, so
/// a diner keeps their cards whichever one answers.
/// </summary>
public sealed partial class WebSessions(NpgsqlDataSource pool, bool secureCookie, TimeProvider clock)
{
    private const string Cookie = "joeyy_web";
    private static readonly TimeSpan Lifetime = TimeSpan.FromDays(400);
    /// <summary>last_seen_at is written at most this often, so reads don't each cost a write.</summary>
    private static readonly TimeSpan SeenEvery = TimeSpan.FromHours(1);

    private const string Select = """
        SELECT s.id, s.customer_id, c.subject, c.email, c.display_name, s.signed_in_with, s.masked_phone, s.last_seen_at
        FROM web_sessions s JOIN customers c ON c.id = s.customer_id
        """;

    [GeneratedRegex(@"^[A-Za-z0-9_-]{43}\z", RegexOptions.CultureInvariant)]
    private static partial Regex TokenPattern();

    private static byte[] Hash(string token) => SHA256.HashData(Encoding.UTF8.GetBytes(token));

    private static string? Text(NpgsqlDataReader row, int column) => row.IsDBNull(column) ? null : row.GetString(column);

    private static WebSession Map(NpgsqlDataReader row) => new(
        row.GetGuid(0), row.GetGuid(1), row.GetString(2), Text(row, 3), Text(row, 4), Text(row, 5), Text(row, 6), row.GetFieldValue<DateTimeOffset>(7));

    private static string? Token(HttpRequest request)
    {
        foreach (var part in string.Join(';', request.Headers.Cookie.ToArray()).Split(';'))
        {
            var pair = part.Trim().Split('=', 2);
            if (pair[0] != Cookie) continue;
            return pair.Length == 2 && TokenPattern().IsMatch(pair[1]) ? pair[1] : null;
        }
        return null;
    }

    /// <summary>This browser's session, or null for a browser with no cookie (or a stale or unknown one).</summary>
    public async Task<WebSession?> Load(HttpRequest request)
    {
        if (Token(request) is not { } token) return null;
        var now = clock.GetUtcNow();
        await using var db = await pool.OpenConnectionAsync();
        var session = await db.QueryFirst($"{Select} WHERE s.token_hash = $1 AND s.last_seen_at > $2", Map, Hash(token), now - Lifetime);
        if (session is not null && now - session.LastSeenAt > SeenEvery)
        {
            await db.Execute("UPDATE web_sessions SET last_seen_at = now() WHERE id = $1", session.Id);
        }
        return session;
    }

    /// <summary>
    /// A session for a new anonymous customer. The caller sets the cookie after committing.
    /// </summary>
    public async Task<(WebSession Session, string Token)> Create(NpgsqlConnection db)
    {
        var customer = await db.QueryFirst(
            "INSERT INTO customers (subject) VALUES ($1) RETURNING id", row => row.GetGuid(0), $"{WebSession.AnonymousPrefix}{Guid.NewGuid()}");
        var token = Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
        var id = await db.QueryFirst(
            "INSERT INTO web_sessions (token_hash, customer_id) VALUES ($1, $2) RETURNING id", row => row.GetGuid(0), Hash(token), customer);
        return (await Read(db, id), token);
    }

    public async Task<WebSession> Read(NpgsqlConnection db, Guid id) => (await Find(db, id))!;

    /// <summary>The session with this ID, or null if it has ended.</summary>
    public Task<WebSession?> Find(NpgsqlConnection db, Guid id) => db.QueryFirst($"{Select} WHERE s.id = $1", Map, id);

    public void SetCookie(HttpResponse response, string token) => Write(response, token, (long)Lifetime.TotalSeconds);

    /// <summary>Tells the browser to forget its cookie.</summary>
    public void ClearCookie(HttpResponse response) => Write(response, "", 0);

    private void Write(HttpResponse response, string value, long maxAge) =>
        response.Headers.SetCookie = $"{Cookie}={value}; Path=/v1/web; HttpOnly; SameSite=Lax; Max-Age={maxAge}{(secureCookie ? "; Secure" : "")}";

    /// <summary>Ends this browser's session, whatever state it's in. The customer and its cards stay.</summary>
    public async Task End(HttpRequest request)
    {
        if (Token(request) is not { } token) return;
        await using var db = await pool.OpenConnectionAsync();
        await db.Execute("DELETE FROM web_sessions WHERE token_hash = $1", Hash(token));
    }
}
