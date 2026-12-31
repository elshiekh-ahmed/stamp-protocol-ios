using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Infrastructure;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>On a card: Wallet keeps one of the diner's passes for it updated.</summary>
public sealed record WebWalletStatus(bool OutOfDate, bool AutoUpdates)
{
    public static readonly WebWalletStatus Updating = new(OutOfDate: false, AutoUpdates: true);
}

/// <summary>
/// Apple Wallet passes for the website's cards (migration 0008): one per diner and business, always showing their
/// open card there. Mirrors services/api/src/wallet/service.ts step for step, on the same tables and locks:
///   1. Adding the pass, Wallet registers the device and its push token.
///   2. Anything that can change a pass calls <see cref="MarkChanged"/> in its own transaction: one row in
///      web_wallet_dirty, no push, nothing that can wait on Apple.
///   3. The worker (<see cref="Kick"/>, after a tap and every 15 seconds) works out what each marked pass shows now,
///      gives the changed ones a new change tag and queues a push per device (<see cref="Publish"/>), then sends the
///      pushes with no database lock held while Apple answers (<see cref="Flush"/>), retrying with backoff.
///   4. Wallet asks which of its passes changed, then downloads each one.
/// Only one backend may run this against a database: set WALLET_* on one of them.
/// </summary>
/// <param name="sendPush">Returns true when Apple says the push token is no longer valid; throws for anything retryable.</param>
public sealed partial class WebWallet(NpgsqlDataSource pool, WebWalletConfig config, Func<string, Task<bool>> sendPush)
{
    /// <summary>Installed passes remember this address, so it can't change.</summary>
    public const string ServicePath = "/v1/web/passkit";
    public const string MediaType = "application/vnd.apple.pkpass";

    /// <summary>A claimed push that never finished (the server stopped mid-push) is tried again after this.</summary>
    private const double LeaseSeconds = 120;
    /// <summary>Pushes claimed at a time: each may wait 10 s for Apple, so a batch always ends within its lease.</summary>
    private const int PushBatch = 10;
    private const int PublishBatch = 100;
    /// <summary>How many devices one pass may be registered on. Every change pushes to each of them.</summary>
    private const int DevicesPerPass = 10;

    public ILogger Log { get; set; } = NullLogger.Instance;

    private readonly Lock gate = new();
    private Task? running;
    private bool again;
    private DateTime expiryLoggedAt = DateTime.MinValue;

    private sealed record Pass(Guid Serial, Guid CustomerId, Guid BusinessId, string Token, string? Shown, DateTimeOffset UpdatedAt, long ChangeTag);

    private sealed record Job(string Device, long Generation, int Attempts, string? PushToken);

    private const string SelectPass = "SELECT serial, customer_id, business_id, auth_token, shown, updated_at, change_tag FROM web_wallet_passes";

    private static Pass ReadPass(NpgsqlDataReader row) => new(
        row.GetGuid(0), row.GetGuid(1), row.GetGuid(2), row.GetString(3), row.IsDBNull(4) ? null : row.GetString(4),
        row.GetFieldValue<DateTimeOffset>(5), row.GetInt64(6));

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
    public Task<Guid?> PassFor(Guid customerId, Guid cardId) => pool.Transaction(async db =>
    {
        // Waits for a sign-in merging passes into this account (it holds the account's row), so the two never claim
        // the same business's pass at once.
        await db.Execute("SELECT 1 FROM customers WHERE id = $1 FOR KEY SHARE", customerId);
        return await db.QueryFirst(
            """
            WITH card AS (SELECT business_id FROM cards WHERE id = $2 AND customer_id = $1)
            INSERT INTO web_wallet_passes (customer_id, business_id, auth_token)
            SELECT $1, business_id, $3 FROM card
            ON CONFLICT (customer_id, business_id) WHERE NOT superseded DO UPDATE SET customer_id = EXCLUDED.customer_id
            RETURNING serial
            """,
            row => (Guid?)row.GetGuid(0), customerId, cardId, RandomNumberGenerator.GetHexString(48, lowercase: true));
    });

    /// <summary>
    /// Notes that the diner's passes may show something new. Call it in the transaction that made the change, then
    /// <see cref="Kick"/> after it commits. Every pass is noted, registered or not: a registration that commits while
    /// this transaction is still open would otherwise miss the change.
    /// </summary>
    public static Task MarkChanged(NpgsqlConnection db, Guid customerId) => db.Execute(
        """
        INSERT INTO web_wallet_dirty (serial) SELECT serial FROM web_wallet_passes WHERE customer_id = $1
        ON CONFLICT (serial) DO UPDATE SET since = clock_timestamp()
        """,
        customerId);

    /// <summary>Like <see cref="MarkChanged"/>, for every pass of one business: its name, place or card changed.</summary>
    public Task MarkBusinessChanged(NpgsqlConnection db, Guid businessId) => db.Execute(
        """
        INSERT INTO web_wallet_dirty (serial) SELECT serial FROM web_wallet_passes WHERE business_id = $1
        ON CONFLICT (serial) DO UPDATE SET since = clock_timestamp()
        """,
        businessId);

    /// <summary>
    /// Gives a pass that shows something new the next change tag and a later Last-Modified, and queues a push for every
    /// device that holds it. Tags come from one lock held until commit, so Wallet's "changed since" can't skip a change
    /// that commits late. Last-Modified is whole seconds in HTTP, so it always moves on by at least a second.
    /// </summary>
    private static async Task<(DateTimeOffset UpdatedAt, long ChangeTag)> Changed(NpgsqlConnection db, Guid serial, string? shown)
    {
        await db.Execute("SELECT pg_advisory_xact_lock(hashtextextended('joeyy.web-wallet.change-tag', 0))");
        var updated = await db.QueryFirst(
            """
            UPDATE web_wallet_passes
            SET shown = $2, change_tag = nextval('web_wallet_change_seq'),
                updated_at = GREATEST(date_trunc('second', clock_timestamp()), date_trunc('second', updated_at) + interval '1 second')
            WHERE serial = $1 RETURNING updated_at, change_tag
            """,
            row => (row.GetFieldValue<DateTimeOffset>(0), row.GetInt64(1)), serial, shown);
        await db.Execute(
            """
            INSERT INTO web_wallet_jobs (device_id)
            SELECT r.device_id FROM web_wallet_registrations r JOIN web_wallet_devices d ON d.device_id = r.device_id WHERE r.serial = $1
            ON CONFLICT (device_id) DO UPDATE SET generation = web_wallet_jobs.generation + 1, attempts = 0, next_attempt = now()
            """,
            serial);
        return updated;
    }

    /// <summary>What the pass shows now. Records a change nobody marked yet, so other devices hear about it too.</summary>
    private async Task<(WebPassCard? Card, DateTimeOffset UpdatedAt, long ChangeTag)> State(Pass pass)
    {
        WebPassCard? card;
        await using (var db = await pool.OpenConnectionAsync()) card = await Card(db, pass);
        var shown = card?.Snapshot();
        if (shown == pass.Shown) return (card, pass.UpdatedAt, pass.ChangeTag);
        var recorded = await pool.Transaction(async db =>
        {
            var current = await db.QueryFirst($"{SelectPass} WHERE serial = $1 FOR NO KEY UPDATE", ReadPass, pass.Serial);
            // Gone, or someone else recorded it first.
            if (current is null) return pass;
            if (current.Shown == shown) return current;
            var (updatedAt, changeTag) = await Changed(db, pass.Serial, shown);
            return current with { UpdatedAt = updatedAt, ChangeTag = changeTag };
        });
        return (card, recorded.UpdatedAt, recorded.ChangeTag);
    }

    private async Task<Pass?> Find(Guid serial)
    {
        await using var db = await pool.OpenConnectionAsync();
        return await db.QueryFirst($"{SelectPass} WHERE serial = $1", ReadPass, serial);
    }

    /// <summary>The signed pass as it is now, for its owner's browser.</summary>
    public async Task<byte[]?> Render(Guid serial, Guid customerId)
    {
        if (await Find(serial) is not { } pass || pass.CustomerId != customerId) return null;
        var (card, _, _) = await State(pass);
        return card is null ? null : WebPass.Build(config, card, pass.Serial, pass.Token);
    }

    /// <summary>
    /// Sets WalletPass on the cards where Wallet keeps one of the diner's passes updated (a device registered it),
    /// superseded ones included. A pass that was only downloaded isn't counted: the diner may have cancelled it, so the
    /// page still offers Add to Wallet.
    /// </summary>
    public async Task Status(NpgsqlConnection db, Guid customerId, IEnumerable<WebCardState> states)
    {
        var updating = await db.QueryAll(
            """
            SELECT DISTINCT p.business_id FROM web_wallet_passes p
            WHERE p.customer_id = $1 AND EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial)
            """,
            row => row.GetGuid(0), customerId);
        foreach (var state in states.Where(state => updating.Contains(state.Business.Id))) state.WalletPass = WebWalletStatus.Updating;
    }

    /// <summary>
    /// Works out what each marked pass shows now; the changed ones get a new tag and pushes queued. Goes through every
    /// mark once, oldest first, each pass in its own short transaction. A pass that fails is logged and stays marked
    /// for the next run, without holding up the others. A pass marked again while this ran stays marked.
    /// </summary>
    public async Task<int> Publish()
    {
        var changed = 0;
        var after = (Since: "-infinity", Serial: Guid.Empty);
        try
        {
            while (true)
            {
                List<(string Since, Guid Serial)> marked;
                await using (var db = await pool.OpenConnectionAsync())
                {
                    // `since` goes round as text, as in the Node API, so it matches exactly when the mark is cleared.
                    marked = await db.QueryAll(
                        "SELECT since::text, serial FROM web_wallet_dirty WHERE (since, serial) > ($1::timestamptz, $2) ORDER BY since, serial LIMIT $3",
                        row => (row.GetString(0), row.GetGuid(1)), after.Since, after.Serial, PublishBatch);
                }
                foreach (var (since, serial) in marked)
                {
                    try
                    {
                        if (await pool.Transaction(db => PublishOne(db, serial, since))) changed++;
                    }
                    catch (Exception error) { Log.LogError(error, "Website Wallet publish failed for one pass; it stays marked."); }
                }
                if (marked.Count < PublishBatch) break;
                after = marked[^1];
            }
        }
        catch (Exception error) { Log.LogError(error, "Website Wallet publish failed."); }
        return changed;
    }

    /// <summary>One marked pass. True when it shows something new.</summary>
    private static async Task<bool> PublishOne(NpgsqlConnection db, Guid serial, string since)
    {
        // Lock order is the pass, then its mark, then the shared change-tag lock. FOR NO KEY UPDATE: a tap marking the
        // pass takes FOR KEY SHARE on it (the mark's foreign key) while holding its mark, so it must never wait on this.
        var pass = await db.QueryFirst($"{SelectPass} WHERE serial = $1 FOR NO KEY UPDATE", ReadPass, serial);
        // Only a mark this run saw: one made again meanwhile has a newer `since` and stays.
        var cleared = await db.Execute("DELETE FROM web_wallet_dirty WHERE serial = $1 AND since = $2::timestamptz", serial, since);
        if (cleared == 0 || pass is null) return false;
        var shown = (await Card(db, pass))?.Snapshot();
        if (shown == pass.Shown) return false;
        await Changed(db, serial, shown);
        return true;
    }

    /// <summary>
    /// Sends the pushes that are due, a few at a time until none are left. Each is claimed for a couple of minutes in a
    /// short transaction, sent with no lock held, then finished by its generation: a newer change that arrived meanwhile
    /// keeps its job. A failed push waits and is tried again; one Apple says is for a removed pass drops that device.
    /// Never throws: the worker calls it again.
    /// </summary>
    public async Task<(int Sent, int Failed)> Flush()
    {
        int sent = 0, failed = 0;
        try
        {
            CheckCertificate();
            while (true)
            {
                List<Job> claimed;
                await using (var db = await pool.OpenConnectionAsync())
                {
                    claimed = await db.QueryAll(
                        """
                        UPDATE web_wallet_jobs j SET next_attempt = now() + make_interval(secs => $1)
                        FROM (SELECT device_id FROM web_wallet_jobs WHERE next_attempt <= now() ORDER BY next_attempt LIMIT $2 FOR UPDATE SKIP LOCKED) due
                        WHERE j.device_id = due.device_id
                        RETURNING j.device_id, j.generation, j.attempts, (SELECT d.push_token FROM web_wallet_devices d WHERE d.device_id = j.device_id)
                        """,
                        row => new Job(row.GetString(0), row.GetInt64(1), row.GetInt32(2), row.IsDBNull(3) ? null : row.GetString(3)),
                        LeaseSeconds, PushBatch);
                }
                foreach (var job in claimed)
                {
                    try
                    {
                        var outcome = await PushOne(job);
                        if (outcome == true) sent++;
                        if (outcome == false) failed++;
                    }
                    // Stays claimed until its lease ends.
                    catch (Exception error) { Log.LogError(error, "Website Wallet push failed."); }
                }
                if (claimed.Count < PushBatch) break;
            }
        }
        catch (Exception error) { Log.LogError(error, "Website Wallet flush failed."); }
        return (sent, failed);
    }

    /// <summary>True: Apple accepted it. False: it failed and waits. Null: the device no longer has the pass.</summary>
    private async Task<bool?> PushOne(Job job)
    {
        bool gone;
        try { gone = job.PushToken is null || await sendPush(job.PushToken); }
        catch (Exception error)
        {
            Log.LogWarning("A website Wallet push failed; retrying later. {Reason}", error.Message);
            // 30 s, then doubling, at most an hour.
            var wait = Math.Min(3600, 30 * (1 << Math.Min(job.Attempts, 7)));
            await using var db = await pool.OpenConnectionAsync();
            await db.Execute(
                "UPDATE web_wallet_jobs SET attempts = attempts + 1, next_attempt = now() + make_interval(secs => $3) WHERE device_id = $1 AND generation = $2",
                job.Device, job.Generation, (double)wait);
            return false;
        }
        if (!gone)
        {
            await using var db = await pool.OpenConnectionAsync();
            await db.Execute("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", job.Device, job.Generation);
            return true;
        }
        await pool.Transaction(async db =>
        {
            // The pass is gone from that device, unless it registered again with a new token meanwhile.
            var dropped = job.PushToken is null ||
                await db.Execute("DELETE FROM web_wallet_devices WHERE device_id = $1 AND push_token = $2", job.Device, job.PushToken) > 0;
            if (dropped)
            {
                await db.Execute("DELETE FROM web_wallet_registrations WHERE device_id = $1", job.Device);
                await db.Execute("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", job.Device, job.Generation);
            }
            else
            {
                await db.Execute("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = $1 AND generation = $2", job.Device, job.Generation);
            }
        });
        return null;
    }

    /// <summary>An expired certificate makes every push fail; say so plainly, at most hourly.</summary>
    private void CheckCertificate()
    {
        var expires = config.Identity.Signer.NotAfter.ToUniversalTime();
        var now = DateTime.UtcNow;
        if (expires > now || now - expiryLoggedAt < TimeSpan.FromHours(1)) return;
        expiryLoggedAt = now;
        Log.LogError("The website Wallet certificate expired on {Expired:o}: passes can't update until it's renewed.", expires);
    }

    /// <summary>
    /// Publishes marked passes and sends due pushes, one run at a time in this process. A call while a run is going
    /// makes it go round once more, so nothing marked meanwhile waits for the timer. Never throws.
    /// </summary>
    public Task Kick()
    {
        lock (gate)
        {
            if (running is not null)
            {
                again = true;
                return running;
            }
            return running = Run();
        }
    }

    private async Task Run()
    {
        await Task.Yield();
        while (true)
        {
            lock (gate) again = false;
            await Publish();
            await Flush();
            lock (gate)
            {
                // Cleared together with the last check of `again`, so any kick from here on starts a new run.
                if (!again)
                {
                    running = null;
                    return;
                }
            }
        }
    }

    /// <summary>Completes when the run in progress (if any) is done.</summary>
    public Task Idle()
    {
        lock (gate) return running ?? Task.CompletedTask;
    }

    /// <summary>Keeps a device's push token and its registration for this pass: 201 when new, 200 when known, 400 when the pass is full.</summary>
    public Task<int> Register(Guid serial, string device, string pushToken) => pool.Transaction(async db =>
    {
        // FOR NO KEY UPDATE: see PublishOne.
        await db.Execute("SELECT 1 FROM web_wallet_passes WHERE serial = $1 FOR NO KEY UPDATE", serial);
        var (count, mine) = await db.QueryFirst(
            "SELECT COUNT(*)::int, COALESCE(bool_or(device_id = $2), false) FROM web_wallet_registrations WHERE serial = $1",
            row => (row.GetInt32(0), row.GetBoolean(1)), serial, device);
        if (!mine && count >= DevicesPerPass) return 400;
        var before = await db.QueryFirst("SELECT push_token FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", row => row.GetString(0), device);
        await db.Execute(
            """
            INSERT INTO web_wallet_devices (device_id, push_token) VALUES ($1, $2)
            ON CONFLICT (device_id) DO UPDATE SET push_token = EXCLUDED.push_token, updated_at = now()
            """,
            device, pushToken);
        // A new token for a push still waiting: send it to the new token straight away.
        if (before is not null && before != pushToken) await db.Execute("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = $1", device);
        await db.Execute("INSERT INTO web_wallet_registrations (serial, device_id) VALUES ($1, $2) ON CONFLICT DO NOTHING", serial, device);
        if (mine) return 200;
        // One push to the new device, as the native Wallet does: Wallet then asks what changed and fetches anything
        // newer than the pass it holds, so a stamp it missed (between the download and this registration) still reaches it.
        await db.Execute(
            """
            INSERT INTO web_wallet_jobs (device_id) VALUES ($1)
            ON CONFLICT (device_id) DO UPDATE SET generation = web_wallet_jobs.generation + 1, attempts = 0, next_attempt = now()
            """,
            device);
        return 201;
    });

    public Task Unregister(Guid serial, string device) => pool.Transaction(async db =>
    {
        // The device first, as registering takes it, so a registration made meanwhile is seen.
        await db.Execute("SELECT 1 FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", device);
        await db.Execute("DELETE FROM web_wallet_registrations WHERE serial = $1 AND device_id = $2", serial, device);
        await DropIfUnused(db, device);
    });

    /// <summary>
    /// After an account is deleted: forgets each of these devices (its push token and push) that holds no passes
    /// anymore. Static, as the tables exist even when Wallet isn't set up. Mirrors forgetUnusedDevices in Node.
    /// </summary>
    public static async Task ForgetUnusedDevices(NpgsqlDataSource pool, IEnumerable<string> devices)
    {
        foreach (var device in devices)
        {
            await pool.Transaction(async db =>
            {
                await db.Execute("SELECT 1 FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", device);
                await DropIfUnused(db, device);
            });
        }
    }

    /// <summary>With the device's row locked: removes it and its push when no registration is left.</summary>
    private static async Task DropIfUnused(NpgsqlConnection db, string device)
    {
        if (await db.QueryFirst("SELECT 1 FROM web_wallet_registrations WHERE device_id = $1 LIMIT 1", _ => true, device)) return;
        await db.Execute("DELETE FROM web_wallet_jobs WHERE device_id = $1", device);
        await db.Execute("DELETE FROM web_wallet_devices WHERE device_id = $1", device);
    }

    // Apple's pass web service. Wallet calls these itself; the website never does.
    // https://developer.apple.com/documentation/walletpasses/adding-a-web-service-to-update-passes

    [GeneratedRegex(@"^ApplePass ([0-9a-f]{48})\z", RegexOptions.CultureInvariant)]
    private static partial Regex Authorization();

    /// <summary>Apple's push tokens are hex (64 characters today); at most 200, what the database keeps.</summary>
    [GeneratedRegex(@"^[0-9a-fA-F]{32,200}\z", RegexOptions.CultureInvariant)]
    private static partial Regex PushToken();

    /// <summary>Printable ASCII with no path, query or fragment characters, as the native Wallet requires.</summary>
    [GeneratedRegex(@"^[!-~-[/\\?#]]{1,128}\z", RegexOptions.CultureInvariant)]
    private static partial Regex DeviceId();

    /// <summary>The pass a request is about, if its type, serial and secret all match.</summary>
    private async Task<Pass?> Authorized(HttpRequest request, string passType, string serial)
    {
        if (passType != config.PassType || !Guid.TryParseExact(serial, "D", out var id)) return null;
        if (Authorization().Match(request.Headers.Authorization.ToString()) is not { Success: true } secret) return null;
        var pass = await Find(id);
        // Compared without leaking, through timing, how much of the secret matched.
        return pass is not null && CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(pass.Token), Encoding.ASCII.GetBytes(secret.Groups[1].Value))
            ? pass
            : null;
    }

    public void Map(WebApplication app)
    {
        var apple = app.MapGroup($"{ServicePath}/v1").AddEndpointFilter(async (invocation, next) =>
        {
            // Passes carry their secret: never let anything between here and the phone keep a copy.
            invocation.HttpContext.Response.Headers.CacheControl = "no-store";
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
            if (await Authorized(context.Request, passType, serial) is not { } pass) return Results.StatusCode(401);
            var body = await Json.ReadBody(context.Request);
            var pushToken = body is { ValueKind: JsonValueKind.Object } value ? value.StringProperty("pushToken") : null;
            if (pushToken is null || !PushToken().IsMatch(pushToken) || !DeviceId().IsMatch(device)) return Results.StatusCode(400);
            var status = await Register(pass.Serial, device, pushToken);
            if (status == 201) _ = Kick();
            return Results.StatusCode(status);
        });

        apple.MapDelete(registration, async (HttpContext context, string device, string passType, string serial) =>
        {
            if (await Authorized(context.Request, passType, serial) is not { } pass) return Results.StatusCode(401);
            await Unregister(pass.Serial, device);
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
            // Checks the card first, so a change nobody marked yet (the business edited its card) is never answered
            // with "not modified".
            var (card, updatedAt, changeTag) = await State(pass);
            if (card is null) return Results.StatusCode(401);
            var etag = $"\"{changeTag}\"";
            context.Response.Headers.ETag = etag;
            context.Response.Headers.LastModified = updatedAt.ToString("r");
            var match = context.Request.Headers.IfNoneMatch.ToString();
            // HTTP dates are whole seconds; Last-Modified always moves on by at least one.
            var unchanged = match.Length > 0
                ? match == etag
                : context.Request.GetTypedHeaders().IfModifiedSince is { } since && updatedAt.ToUnixTimeSeconds() <= since.ToUnixTimeSeconds();
            return unchanged ? Results.StatusCode(304) : Results.Bytes(WebPass.Build(config, card, pass.Serial, pass.Token), MediaType);
        });

        // Wallet reports problems with this service here. Its lines name devices and passes, and anyone can post here,
        // so (as in the native Wallet) the shape is checked and nothing is logged.
        apple.MapPost("/log", async (HttpContext context) =>
        {
            var body = await Json.ReadBody(context.Request);
            var fine = body is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty("logs", out var logs) &&
                logs.ValueKind == JsonValueKind.Array && logs.GetArrayLength() <= 100 && logs.EnumerateArray().All(line => line.ValueKind == JsonValueKind.String);
            return Results.StatusCode(fine ? 200 : 400);
        });
    }
}

/// <summary>Publishes marked passes and sends queued pushes every 15 seconds, so nothing waits on a tap to catch up.</summary>
public sealed class WebWalletWorker(WebWallet wallet) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stopping)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(15));
        try
        {
            do _ = wallet.Kick();
            while (await timer.WaitForNextTickAsync(stopping));
        }
        catch (OperationCanceledException) { /* shutting down */ }
        await wallet.Idle();
    }
}
