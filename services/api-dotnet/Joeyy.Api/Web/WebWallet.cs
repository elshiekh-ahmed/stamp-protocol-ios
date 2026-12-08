using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Infrastructure;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>On a card: whether Wallet keeps the diner's pass updated, and whether the pass is behind.</summary>
public sealed record WebWalletStatus(bool OutOfDate, bool AutoUpdates);

/// <summary>
/// Apple Wallet passes for the website's cards: one per diner and business, always showing their open card there.
/// Mirrors services/api/src/wallet/service.ts, on the same tables and locks.
///   1. Adding the pass, Wallet registers the device and its push token.
///   2. A stamp or redemption calls <see cref="Enqueue"/> in its own transaction, so the push is saved with it.
///   3. <see cref="Flush"/> sends the pushes, retrying until Apple accepts them. Wallet then asks what changed.
/// </summary>
/// <param name="sendPush">Returns true when Apple says the push token is no longer valid; throws for anything retryable.</param>
public sealed partial class WebWallet(NpgsqlDataSource pool, WebWalletConfig config, Func<string, Task<bool>> sendPush)
{
    /// <summary>Installed passes remember this address, so it can't change.</summary>
    public const string ServicePath = "/v1/web/passkit";

    public ILogger Log { get; set; } = NullLogger.Instance;

    private sealed record Pass(Guid Serial, Guid CustomerId, Guid BusinessId, string Token, string? Shown, DateTimeOffset UpdatedAt);

    private const string SelectPass = "SELECT p.serial, p.customer_id, p.business_id, p.auth_token, p.shown, p.updated_at FROM web_wallet_passes p";

    private static Pass ReadPass(NpgsqlDataReader row) =>
        new(row.GetGuid(0), row.GetGuid(1), row.GetGuid(2), row.GetString(3), row.IsDBNull(4) ? null : row.GetString(4), row.GetFieldValue<DateTimeOffset>(5));

    /// <summary>The diner's open card at the pass's business, as the pass shows it. Null once they have no card there.</summary>
    private static async Task<WebPassCard?> Card(NpgsqlConnection db, Pass pass) => await db.QueryFirst(
        """
        SELECT b.name, b.location, b.time_zone, v.reward_description, c.punches, v.required_punches,
               (SELECT COUNT(*) FROM rewards r WHERE r.customer_id = $1 AND r.business_id = $2 AND r.redeemed_at IS NULL)::int,
               v.theme->>'lightPaper', v.theme->>'lightInk',
               ARRAY(SELECT p.occurred_at FROM punches p WHERE p.card_id = c.id ORDER BY p.occurred_at, p.id)
        FROM cards c JOIN businesses b ON b.id = c.business_id JOIN program_versions v ON v.id = c.program_version_id
        WHERE c.customer_id = $1 AND c.business_id = $2
        ORDER BY (c.status = 'active') DESC, c.created_at DESC, c.id DESC LIMIT 1
        """,
        row => new WebPassCard(
            pass.BusinessId, row.GetString(0), row.GetString(1), row.GetString(2), row.GetString(3), row.GetInt32(4), row.GetInt32(5), row.GetInt32(6),
            row.GetString(7), row.GetString(8), [.. row.GetFieldValue<DateTime[]>(9).Select(date => new DateTimeOffset(date))]),
        pass.CustomerId, pass.BusinessId);

    /// <summary>The pass for one of the diner's cards, made the first time. Null when the card isn't theirs.</summary>
    public async Task<Guid?> PassFor(Guid customerId, Guid cardId)
    {
        await using var db = await pool.OpenConnectionAsync();
        return await db.QueryFirst(
            """
            INSERT INTO web_wallet_passes (customer_id, business_id, auth_token)
            SELECT customer_id, business_id, $3 FROM cards WHERE id = $2 AND customer_id = $1
            ON CONFLICT (customer_id, business_id) DO UPDATE SET customer_id = EXCLUDED.customer_id
            RETURNING serial
            """,
            row => (Guid?)row.GetGuid(0), customerId, cardId, RandomNumberGenerator.GetHexString(48, lowercase: true));
    }

    /// <summary>The signed pass, built from the card as it is now, if this diner owns it.</summary>
    public async Task<byte[]?> Download(Guid serial, Guid customerId)
    {
        await using var db = await pool.OpenConnectionAsync();
        var pass = await db.QueryFirst($"{SelectPass} WHERE p.serial = $1 AND p.customer_id = $2", ReadPass, serial, customerId);
        return pass is null ? null : (await Render(pass))?.Bytes;
    }

    private async Task<(byte[] Bytes, DateTimeOffset UpdatedAt)?> Render(Pass pass)
    {
        WebPassCard? card;
        await using (var db = await pool.OpenConnectionAsync()) card = await Card(db, pass);
        if (card is null) return null;
        // Something changed without a stamp (the business renamed itself): record it, so other devices holding this
        // pass hear about it too.
        var updatedAt = card.Snapshot() is var shown && shown == pass.Shown ? pass.UpdatedAt : await pool.Transaction(db => Changed(db, pass.Serial, shown));
        return (WebPass.Build(config, card, pass.Serial, pass.Token), updatedAt);
    }

    /// <summary>Fills in WalletPass on each card the diner has a pass for.</summary>
    public async Task AddStatus(NpgsqlConnection db, Guid customerId, IReadOnlyCollection<WebCardState> states)
    {
        var passes = await db.QueryAll(
            """
            SELECT p.serial, p.customer_id, p.business_id, p.auth_token, p.shown, p.updated_at,
                   EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial)
            FROM web_wallet_passes p WHERE p.customer_id = $1
            """,
            row => (Pass: ReadPass(row), Registered: row.GetBoolean(6)), customerId);
        foreach (var (pass, registered) in passes)
        {
            if (states.FirstOrDefault(state => state.Business.Id == pass.BusinessId) is not { } state) continue;
            if (registered) state.WalletPass = new WebWalletStatus(OutOfDate: false, AutoUpdates: true);
            // Never downloaded: the diner didn't add it, so the page still offers Add to Wallet.
            else if (pass.Shown is not null) state.WalletPass = new WebWalletStatus((await Card(db, pass))?.Snapshot() != pass.Shown, AutoUpdates: false);
        }
    }

    /// <summary>
    /// Records what a pass now shows, gives it the next change tag, and queues a push for every device that holds
    /// it. Tags come from one lock held until commit, so Wallet's "changed since" can't skip a late commit.
    /// updated_at moves at least a second, because Wallet's If-Modified-Since check only has whole seconds.
    /// </summary>
    private static async Task<DateTimeOffset> Changed(NpgsqlConnection db, Guid serial, string? shown)
    {
        await db.Execute("SELECT pg_advisory_xact_lock(hashtextextended('joeyy.web-wallet.change-tag', 0))");
        var updatedAt = await db.QueryFirst(
            """
            UPDATE web_wallet_passes SET shown = $2, change_tag = nextval('web_wallet_change_seq'),
                updated_at = GREATEST(now(), updated_at + interval '1 second')
            WHERE serial = $1 RETURNING updated_at
            """,
            row => row.GetFieldValue<DateTimeOffset>(0), serial, shown);
        await db.Execute(
            """
            INSERT INTO web_wallet_jobs (device_id) SELECT device_id FROM web_wallet_registrations WHERE serial = $1
            ON CONFLICT (device_id) DO UPDATE SET generation = web_wallet_jobs.generation + 1, attempts = 0, next_attempt = now()
            """,
            serial);
        return updatedAt;
    }

    /// <summary>
    /// Queues pushes for the diner's registered passes whose card changed. Call it inside the transaction that
    /// changed the card, then call <see cref="Flush"/> after committing.
    /// </summary>
    public async Task Enqueue(NpgsqlConnection db, Guid customerId)
    {
        var passes = await db.QueryAll(
            $"{SelectPass} WHERE p.customer_id = $1 AND EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial)", ReadPass, customerId);
        foreach (var pass in passes)
        {
            var shown = (await Card(db, pass))?.Snapshot();
            if (shown != pass.Shown) await Changed(db, pass.Serial, shown);
        }
    }

    /// <summary>
    /// Sends the pushes that are due. A failed one stays queued for later; one for a removed pass drops that
    /// device. Never throws: the worker calls it again.
    /// </summary>
    public async Task<(int Sent, int Failed)> Flush()
    {
        int sent = 0, failed = 0;
        try
        {
            List<string> devices;
            await using (var db = await pool.OpenConnectionAsync())
            {
                devices = await db.QueryAll("SELECT device_id FROM web_wallet_jobs WHERE next_attempt <= now() ORDER BY next_attempt LIMIT 50", row => row.GetString(0));
            }
            foreach (var device in devices)
            {
                var delivered = await pool.Transaction(db => Deliver(db, device));
                if (delivered == true) sent++;
                if (delivered == false) failed++;
            }
        }
        catch (Exception error)
        {
            Log.LogError(error, "Website Wallet worker failed; queued pushes are kept.");
        }
        if (failed > 0) Log.LogWarning("{Failed} website Wallet pushes failed; retrying later.", failed);
        return (sent, failed);
    }

    /// <summary>
    /// True: Apple accepted the push. False: it failed and waits. Null: nothing to send. The job stays locked while
    /// Apple answers; SKIP LOCKED lets several servers flush without sending twice or deleting a newer job.
    /// </summary>
    private async Task<bool?> Deliver(NpgsqlConnection db, string device)
    {
        var job = await db.QueryFirst(
            "SELECT generation, attempts FROM web_wallet_jobs WHERE device_id = $1 AND next_attempt <= now() FOR UPDATE SKIP LOCKED",
            row => new { Generation = row.GetInt64(0), Attempts = row.GetInt32(1) }, device);
        if (job is null) return null;
        var pushToken = await db.QueryFirst(
            "SELECT push_token FROM web_wallet_registrations WHERE device_id = $1 ORDER BY created_at DESC LIMIT 1", row => row.GetString(0), device);
        bool gone;
        try { gone = pushToken is null || await sendPush(pushToken); }
        catch
        {
            // 30 s, then doubling, at most an hour.
            var wait = Math.Min(3600, 30 * (1 << Math.Min(job.Attempts, 7)));
            await db.Execute(
                "UPDATE web_wallet_jobs SET attempts = attempts + 1, next_attempt = now() + make_interval(secs => $3) WHERE device_id = $1 AND generation = $2",
                device, job.Generation, (double)wait);
            return false;
        }
        if (gone) await db.Execute("DELETE FROM web_wallet_registrations WHERE device_id = $1", device);
        await db.Execute("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", device, job.Generation);
        return gone ? null : true;
    }

    // Apple's pass web service. Wallet calls these itself; the website never does.
    // https://developer.apple.com/documentation/walletpasses/adding-a-web-service-to-update-passes

    [GeneratedRegex(@"^ApplePass ([0-9a-f]{48})\z", RegexOptions.CultureInvariant)]
    private static partial Regex Authorization();

    /// <summary>Apple's push tokens are hex. The column holds up to 200 characters.</summary>
    [GeneratedRegex(@"^[0-9a-fA-F]{32,200}\z", RegexOptions.CultureInvariant)]
    private static partial Regex PushToken();

    /// <summary>The pass a request is about, if its type, serial and secret all match.</summary>
    private async Task<Pass?> Authorized(HttpRequest request, string passType, string serial)
    {
        if (passType != config.PassType || !Guid.TryParseExact(serial, "D", out var id)) return null;
        if (Authorization().Match(request.Headers.Authorization.ToString()) is not { Success: true } secret) return null;
        await using var db = await pool.OpenConnectionAsync();
        return await db.QueryFirst($"{SelectPass} WHERE p.serial = $1 AND p.auth_token = $2", ReadPass, id, secret.Groups[1].Value);
    }

    public void Map(WebApplication app)
    {
        var apple = app.MapGroup($"{ServicePath}/v1").AddEndpointFilter(async (invocation, next) =>
        {
            try { return await next(invocation); }
            catch (BodyError error) { return WebJson.Send(new { error = "invalidBody", message = error.Message }, error.Status); }
            catch (Exception error)
            {
                Log.LogError(error, "Website Wallet request failed.");
                return WebJson.Send(new { error = "internal", message = "Something went wrong. Try again." }, 500);
            }
        });
        const string registration = "/devices/{device}/registrations/{passType}/{serial}";

        apple.MapPost(registration, async (HttpContext context, string device, string passType, string serial) =>
        {
            var body = await Json.ReadBody(context.Request);
            if (await Authorized(context.Request, passType, serial) is not { } pass) return Results.StatusCode(401);
            var pushToken = body is { ValueKind: JsonValueKind.Object } value ? value.StringProperty("pushToken") : null;
            if (pushToken is null || !PushToken().IsMatch(pushToken) || device.Length > 128) return Results.StatusCode(400);
            await using var db = await pool.OpenConnectionAsync();
            var created = await db.QueryFirst(
                """
                INSERT INTO web_wallet_registrations (serial, device_id, push_token) VALUES ($1, $2, $3)
                ON CONFLICT (serial, device_id) DO UPDATE SET push_token = EXCLUDED.push_token
                RETURNING (xmax = 0)
                """,
                row => row.GetBoolean(0), pass.Serial, device, pushToken);
            return Results.StatusCode(created ? 201 : 200);
        });

        apple.MapDelete(registration, async (HttpContext context, string device, string passType, string serial) =>
        {
            if (await Authorized(context.Request, passType, serial) is not { } pass) return Results.StatusCode(401);
            await using var db = await pool.OpenConnectionAsync();
            await db.Execute("DELETE FROM web_wallet_registrations WHERE serial = $1 AND device_id = $2", pass.Serial, device);
            return Results.StatusCode(200);
        });

        apple.MapGet("/devices/{device}/registrations/{passType}", async (HttpContext context, string device, string passType) =>
        {
            if (passType != config.PassType) return Results.StatusCode(404);
            await using var db = await pool.OpenConnectionAsync();
            var passes = await db.QueryAll(
                """
                SELECT p.serial, p.change_tag FROM web_wallet_passes p JOIN web_wallet_registrations r ON r.serial = p.serial
                WHERE r.device_id = $1 ORDER BY p.change_tag
                """,
                row => (Serial: row.GetGuid(0), Tag: row.GetInt64(1)), device);
            if (passes.Count == 0) return Results.StatusCode(404);
            _ = long.TryParse(context.Request.Query["passesUpdatedSince"], out var since);
            var changed = passes.Where(pass => pass.Tag > since).ToList();
            return changed.Count == 0
                ? Results.StatusCode(204)
                : WebJson.Send(new { serialNumbers = changed.Select(pass => pass.Serial), lastUpdated = $"{changed[^1].Tag}" });
        });

        apple.MapGet("/passes/{passType}/{serial}", async (HttpContext context, string passType, string serial) =>
        {
            if (await Authorized(context.Request, passType, serial) is not { } pass) return Results.StatusCode(401);
            // HTTP dates are whole seconds.
            if (context.Request.GetTypedHeaders().IfModifiedSince is { } since && pass.UpdatedAt.ToUnixTimeSeconds() <= since.ToUnixTimeSeconds()) return Results.StatusCode(304);
            if (await Render(pass) is not { } rendered) return Results.StatusCode(401);
            context.Response.Headers.LastModified = rendered.UpdatedAt.ToString("r");
            return Results.Bytes(rendered.Bytes, MediaType);
        });

        // Wallet reports problems with this service here. Worth reading when updates don't arrive.
        apple.MapPost("/log", async (HttpContext context) =>
        {
            if (await Json.ReadBody(context.Request) is { ValueKind: JsonValueKind.Object } body && body.TryGetProperty("logs", out var logs) && logs.ValueKind == JsonValueKind.Array)
            {
                foreach (var line in logs.EnumerateArray().Take(20).Select(item => item.ToString())) Log.LogWarning("Wallet says {Line}", line[..Math.Min(line.Length, 500)]);
            }
            return Results.StatusCode(200);
        });
    }

    public const string MediaType = "application/vnd.apple.pkpass";
}

/// <summary>Sends queued pushes every 15 seconds, so a push that failed (or a server that restarted) catches up.</summary>
public sealed class WebWalletWorker(WebWallet wallet) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stopping)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(15));
        try
        {
            do await wallet.Flush();
            while (await timer.WaitForNextTickAsync(stopping));
        }
        catch (OperationCanceledException) { /* shutting down */ }
    }
}
