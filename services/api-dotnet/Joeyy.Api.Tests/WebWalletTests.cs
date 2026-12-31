using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Text;
using System.Text.Json;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;
using SkiaSharp;

namespace Joeyy.Api.Tests;

/// <summary>Apple Wallet passes for the website's cards. Ported from services/api/test/webWallet.test.ts.</summary>
public sealed class WebWalletTests : IClassFixture<WebFixture>, IAsyncLifetime
{
    private const string PassType = "pass.com.joeyy.test";
    private readonly WebFixture web;
    private readonly FixtureCertificates certificates = new();
    private readonly ConcurrentQueue<string> pushes = new();
    /// <summary>What Apple does with a push: "ok", "gone" (the device dropped the pass) or "down".</summary>
    private volatile string apple = "ok";
    /// <summary>The push itself; a test swaps it to make Apple hang.</summary>
    private Func<string, Task<bool>> push = null!;
    private WebWalletConfig config = null!;
    private WebWallet wallet = null!;
    private TestApp app = null!;
    private long counter = 100;

    public WebWalletTests(WebFixture web) => this.web = web;

    private Dictionary<string, string?> Env(params (string Name, string? Value)[] changes)
    {
        string Read(string path) => File.ReadAllText(path);
        var env = new Dictionary<string, string?>
        {
            ["WALLET_PASS_TYPE_ID"] = PassType, ["WALLET_TEAM_ID"] = "ABCDE12345", ["PUBLIC_BASE_URL"] = "https://joeyy.test/",
            ["WALLET_SIGNER_CERT"] = Convert.ToBase64String(Encoding.UTF8.GetBytes(Read(certificates.SignerCert))),
            ["WALLET_SIGNER_KEY"] = Read(certificates.SignerKey), ["WALLET_WWDR_CERT"] = Read(certificates.RootCert),
        };
        foreach (var (name, value) in changes) env[name] = value;
        return env;
    }

    public async Task InitializeAsync()
    {
        // Each test starts with no passes or phones: the push queue is shared by everything in the schema.
        await web.Db.Execute("DELETE FROM web_wallet_passes");
        await web.Db.Execute("DELETE FROM web_wallet_jobs");
        await web.Db.Execute("DELETE FROM web_wallet_devices");
        config = WebWalletConfig.FromEnvironment(Env())!;
        push = token =>
        {
            pushes.Enqueue(token);
            return apple switch
            {
                "down" => throw new InvalidOperationException("Apple is down"),
                "gone" => Task.FromResult(true),
                _ => Task.FromResult(false),
            };
        };
        wallet = new WebWallet(web.Db.Pool, config, token => push(token));
        app = await web.Start(new WebServices { Tags = new StandTags(true), Wallet = wallet, TapLimits = WebFixture.Unlimited });
    }

    public async Task DisposeAsync()
    {
        await wallet.Idle();
        await app.DisposeAsync();
        certificates.Dispose();
    }

    private long Next() => Interlocked.Increment(ref counter);

    /// <summary>A push token as Apple makes them: hex.</summary>
    private static string Token(int n) => n.ToString("x").PadLeft(64, 'a');

    private static string Outcome(JsonElement tap) => tap.GetProperty("outcome").GetString()!;

    /// <summary>Lets the worker finish everything a request started.</summary>
    private async Task Settle()
    {
        await wallet.Idle();
        await wallet.Kick();
    }

    private static async Task Until(Func<bool> condition)
    {
        for (var i = 0; i < 250 && !condition(); i++) await Task.Delay(20);
        Assert.True(condition(), "Timed out waiting");
    }

    private Task<long> Count(string sql, params object?[] args) => web.Db.Scalar<long>($"SELECT COUNT(*) FROM {sql}", args);

    private Task<string?> Shown(Guid serial) => web.Db.Scalar<string>("SELECT shown FROM web_wallet_passes WHERE serial = $1", serial);

    private Task<Reply> Apple(HttpMethod method, string route, string secret, object? json = null, Dictionary<string, string>? headers = null) =>
        app.Send(method, $"/v1/web/passkit/v1{route}", json: json, headers: new(headers ?? []) { ["Authorization"] = $"ApplePass {secret}" });

    private sealed record Diner(TestCafe Cafe, TestBrowser Browser, string Url, Guid Serial, string Secret)
    {
        public string Download => Url["/v1/web".Length..];
        public string Route => $"/passes/{PassType}/{Serial}";
    }

    /// <summary>A diner with a stamp at a new café, and their pass downloaded.</summary>
    private async Task<Diner> DinerWithPass(TestCafe? cafe = null)
    {
        cafe ??= await web.Cafe(5);
        var browser = new TestBrowser(app);
        var cardId = (await browser.Tap(cafe.Tag, Next())).GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        var url = (await browser.Post($"/cards/{cardId}/wallet", new { platform = "apple" })).Json.GetProperty("url").GetString()!;
        var serial = Guid.Parse(url[15..51]);
        var diner = new Diner(cafe, browser, url, serial, (await web.Db.Scalar<string>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", serial))!);
        Assert.Equal(200, (await browser.Get(diner.Download)).Code);
        return diner;
    }

    private Task<Reply> Register(Diner diner, string device, string token) =>
        Apple(HttpMethod.Post, $"/devices/{device}/registrations/{PassType}/{diner.Serial}", diner.Secret, new { pushToken = token });

    private static Dictionary<string, byte[]> Unzip(byte[] pass)
    {
        using var zip = new ZipArchive(new MemoryStream(pass));
        return zip.Entries.ToDictionary(entry => entry.FullName, entry =>
        {
            using var stream = entry.Open();
            using var copy = new MemoryStream();
            stream.CopyTo(copy);
            return copy.ToArray();
        });
    }

    [Fact]
    public void SettingsAreAllOrNothing()
    {
        Assert.Null(WebWalletConfig.FromEnvironment(new Dictionary<string, string?>()));
        Assert.Equal("https://joeyy.test", config.BaseUrl);
        // The pass's links open the website: this address, unless the site has its own.
        Assert.Equal("https://joeyy.test", config.SiteUrl);
        Assert.Equal("https://site.test", WebWalletConfig.FromEnvironment(Env(("WEB_ORIGINS", "https://site.test, https://other.test")))!.SiteUrl);
        void Refused(string mentions, string name, string? value) =>
            Assert.Contains(mentions, Assert.Throws<ConfigurationException>(() => WebWalletConfig.FromEnvironment(Env((name, value)))).Message);
        Refused("WALLET_SIGNER_KEY", "WALLET_SIGNER_KEY", null);
        Refused("https", "PUBLIC_BASE_URL", "http://joeyy.test");
        Refused("10-character", "WALLET_TEAM_ID", "short");
        Refused("pass.com", "WALLET_PASS_TYPE_ID", "com.joeyy");
        Refused("don't match", "WALLET_SIGNER_KEY", File.ReadAllText(certificates.RootKey));
        Refused("don't match", "WALLET_WWDR_CERT", "not a certificate");
    }

    [Fact]
    public async Task WithoutWalletSetUpTheButtonGetsNoLink()
    {
        var cafe = await web.Cafe();
        var browser = new TestBrowser(web.App);
        var tapped = await browser.Tap(cafe.Tag, 1);
        var cardId = tapped.GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        JsonAssert.Equal(new { url = "" }, (await browser.Post($"/cards/{cardId}/wallet", new { platform = "apple" })).Json);
        Assert.Equal(404, (await browser.Get($"/wallet/{Guid.NewGuid()}.pkpass")).Code);
        Assert.Equal(404, (await web.App.Get($"/v1/web/passkit/v1/passes/{PassType}/{Guid.NewGuid()}")).Code);
    }

    [Fact]
    public async Task TheAppGetsTheSamePassAsTheWebsiteAndItsTapsPushTheUpdate()
    {
        // The diner's guest becomes an account, as a first sign-in on the website makes it; the app signs in to it.
        var diner = await DinerWithPass();
        var subject = $"apple:{Guid.NewGuid():N}";
        await web.Db.Execute("UPDATE customers SET subject = $2 WHERE id = (SELECT customer_id FROM web_wallet_passes WHERE serial = $1)", diner.Serial, subject);
        var token = app.CustomerToken(subject);
        var card = Assert.Single((await app.Get("/v1/customer/cards", token)).Json.GetProperty("cards").EnumerateArray());
        var pass = $"/v1/customer/cards/{card.GetProperty("card").GetProperty("cardId").GetGuid()}/pass";

        var download = await app.Post(pass, token);
        Assert.Equal(200, download.Code);
        Assert.Equal("application/vnd.apple.pkpass", download.Header("Content-Type"));
        Assert.StartsWith("PK", download.Body);
        // Still the one pass the website made, and nobody else's token reaches it.
        Assert.Equal(1, await Count("web_wallet_passes WHERE serial = $1 AND NOT superseded", diner.Serial));
        Assert.Equal(1, await Count("web_wallet_passes"));
        await web.Db.Execute("INSERT INTO customers (subject) VALUES ('apple:stranger') ON CONFLICT DO NOTHING");
        Assert.Equal(404, (await app.Post(pass, app.CustomerToken("apple:stranger"))).Code);
        Assert.Equal(404, (await app.Post("/v1/customer/cards/not-a-card/pass", token)).Code);

        // Wallet holds the pass; a stamp from the app reaches it like one from the website.
        Assert.Equal(201, (await Register(diner, "device-app", Token(7))).Code);
        await Settle();
        pushes.Clear();
        var tapped = (await app.Post("/v1/customer/taps", token, new { url = $"https://try.thejoeyy.site/tagtt?picc_data={diner.Cafe.Tag}.{Next()}&cmac=dev" })).Json;
        Assert.Equal("stamped", Outcome(tapped));
        Assert.True(tapped.GetProperty("state").GetProperty("walletPass").GetProperty("autoUpdates").GetBoolean());
        await Until(() => pushes.Contains(Token(7)));
        Assert.Contains("\"punches\":2,", await Shown(diner.Serial));
    }

    [Fact]
    public async Task ADinerAddsTheirCardWalletRegistersItAndAStampPushesTheUpdate()
    {
        var cafe = await web.Cafe(5);
        var browser = new TestBrowser(app);
        var state = (await browser.Tap(cafe.Tag, 1)).GetProperty("state");
        Assert.False(state.TryGetProperty("walletPass", out _));
        var path = $"/cards/{state.GetProperty("card").GetProperty("cardId").GetGuid()}/wallet";
        async Task<JsonElement> Card() => (await browser.Get("/me/cards")).Json.GetProperty("cards")[0];

        JsonAssert.Equal(new { url = "" }, (await browser.Post(path, new { platform = "google" })).Json);
        Assert.Equal(400, (await browser.Post(path, new { platform = "other" })).Code);
        var url = (await browser.Post(path, new { platform = "apple" })).Json.GetProperty("url").GetString()!;
        Assert.Matches(@"^/v1/web/wallet/[0-9a-f-]{36}\.pkpass$", url);
        // Asking again gives the same pass. Another browser can't ask for it, or download it.
        Assert.Equal(url, (await browser.Post(path, new { platform = "apple" })).Json.GetProperty("url").GetString());
        var stranger = new TestBrowser(app);
        Assert.Equal(404, (await stranger.Post(path, new { platform = "apple" })).Code);
        await stranger.Tap((await web.Cafe()).Tag, 1);
        Assert.Equal(404, (await stranger.Post(path, new { platform = "apple" })).Code);
        Assert.Equal(404, (await stranger.Get(url["/v1/web".Length..])).Code);

        var download = await browser.Get(url["/v1/web".Length..]);
        Assert.Equal(200, download.Code);
        Assert.Equal("application/vnd.apple.pkpass", download.Header("Content-Type"));
        Assert.Equal("no-store", download.Header("Cache-Control"));
        Assert.StartsWith("PK", download.Body);
        var serial = Guid.Parse(url[15..51]);
        var secret = (await web.Db.Scalar<string>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", serial))!;
        Assert.Contains("\"punches\":1,", await Shown(serial));
        // Downloaded but not registered: the diner may have cancelled Safari's preview, so the page still offers Add to
        // Wallet (Wallet always registers a pass it really adds).
        Assert.False((await Card()).TryGetProperty("walletPass", out _));

        // Wallet registers the device; a wrong secret, pass type or token is refused.
        var registration = $"/devices/device-1/registrations/{PassType}/{serial}";
        Assert.Equal(401, (await Apple(HttpMethod.Post, registration, new string('0', 48), new { pushToken = Token(1) })).Code);
        Assert.Equal(401, (await Apple(HttpMethod.Post, registration.Replace(PassType, "pass.other"), secret, new { pushToken = Token(1) })).Code);
        Assert.Equal(400, (await Apple(HttpMethod.Post, registration, secret, new { })).Code);
        Assert.Equal(400, (await Apple(HttpMethod.Post, registration, secret, new { pushToken = "push-1/../x" })).Code);
        Assert.Equal(201, (await Apple(HttpMethod.Post, registration, secret, new { pushToken = Token(1) })).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Post, registration, secret, new { pushToken = Token(1) })).Code);
        JsonAssert.Equal(new { outOfDate = false, autoUpdates = true }, (await Card()).GetProperty("walletPass"));
        await Settle();
        // A new registration gets one push, so Wallet checks for anything newer.
        Assert.Equal([Token(1)], pushes.ToArray());
        pushes.Clear();

        var device = $"/devices/device-1/registrations/{PassType}";
        var list = await Apple(HttpMethod.Get, device, secret);
        Assert.Equal(serial, Assert.Single(list.Json.GetProperty("serialNumbers").EnumerateArray()).GetGuid());
        var since = list.Json.GetProperty("lastUpdated").GetString();
        Assert.Equal(204, (await Apple(HttpMethod.Get, $"{device}?passesUpdatedSince={since}", secret)).Code);
        Assert.Equal(404, (await Apple(HttpMethod.Get, device.Replace("device-1", "unknown"), secret)).Code);

        // A stamp changes the pass: one push, then Wallet sees it changed and downloads it.
        await browser.Tap(cafe.Tag, 2);
        await Settle();
        Assert.Equal([Token(1)], pushes.ToArray());
        Assert.Equal(serial, Assert.Single((await Apple(HttpMethod.Get, $"{device}?passesUpdatedSince={since}", secret)).Json.GetProperty("serialNumbers").EnumerateArray()).GetGuid());
        var route = $"/passes/{PassType}/{serial}";
        var fresh = await Apple(HttpMethod.Get, route, secret);
        Assert.Equal(200, fresh.Code);
        Assert.StartsWith("PK", fresh.Body);
        Assert.Equal("no-store", fresh.Header("Cache-Control"));
        Assert.Equal(304, (await Apple(HttpMethod.Get, route, secret, headers: new() { ["If-Modified-Since"] = fresh.Header("Last-Modified")! })).Code);
        Assert.Equal(304, (await Apple(HttpMethod.Get, route, secret, headers: new() { ["If-None-Match"] = fresh.Header("ETag")! })).Code);
        Assert.Equal(401, (await Apple(HttpMethod.Get, route, new string('f', 48))).Code);

        // A replay changes nothing on the pass, so nothing is pushed.
        await browser.Tap(cafe.Tag, 2);
        await Settle();
        Assert.Single(pushes);

        // Apple says the device dropped the pass: it's no longer pushed to.
        apple = "gone";
        await browser.Tap(cafe.Tag, 3);
        await Settle();
        Assert.Equal(2, pushes.Count);
        Assert.Equal(0, await Count("web_wallet_registrations WHERE serial = $1", serial));
        Assert.Equal(0, await Count("web_wallet_devices WHERE device_id = 'device-1'"));
        apple = "ok";

        // A push Apple doesn't accept stays queued, waits, and is sent by a later flush.
        Assert.Equal(201, (await Apple(HttpMethod.Post, registration, secret, new { pushToken = Token(3) })).Code);
        await Settle();
        apple = "down";
        await browser.Tap(cafe.Tag, 4);
        await Settle();
        Assert.True(await web.Db.Scalar<bool>("SELECT attempts = 1 AND next_attempt > now() FROM web_wallet_jobs WHERE device_id = 'device-1'"));
        Assert.Equal((0, 0), await wallet.Flush());
        apple = "ok";
        await web.Db.Execute("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = 'device-1'");
        Assert.Equal((1, 0), await wallet.Flush());
        Assert.Equal(Token(3), pushes.Last());
        Assert.Equal(0, await Count("web_wallet_jobs WHERE device_id = 'device-1'"));

        // Unregistering works with the secret, and forgets the device once it holds no passes.
        Assert.Equal(401, (await Apple(HttpMethod.Delete, registration, new string('f', 48))).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Delete, registration, secret)).Code);
        Assert.Equal(0, await Count("web_wallet_registrations WHERE serial = $1", serial));
        Assert.Equal(0, await Count("web_wallet_devices WHERE device_id = 'device-1'"));
    }

    [Fact]
    public async Task ASlowOrUnreachableAppleNeverHoldsUpStamps()
    {
        // Two diners, each with a pass on their own phone.
        var one = await DinerWithPass();
        var two = await DinerWithPass();
        Assert.Equal(201, (await Register(one, "slow-1", Token(11))).Code);
        Assert.Equal(201, (await Register(two, "slow-2", Token(12))).Code);
        await Settle();

        // Apple stops answering.
        var stuck = new TaskCompletionSource();
        var waiting = 0;
        push = async token =>
        {
            Interlocked.Increment(ref waiting);
            await stuck.Task;
            pushes.Enqueue(token);
            return false;
        };
        try
        {
            await one.Browser.Tap(one.Cafe.Tag, Next());
            await Until(() => waiting > 0);

            // Meanwhile both diners tap, each answered straight away and stamped, and a burst of other taps (more than
            // the pool's connections) all get answers. Sent at once on one stand they can arrive out of order, making an
            // earlier counter a replay.
            var started = Stopwatch.StartNew();
            Assert.Equal("stamped", Outcome(await one.Browser.Tap(one.Cafe.Tag, Next())));
            Assert.Equal("stamped", Outcome(await two.Browser.Tap(two.Cafe.Tag, Next())));
            var burst = await Task.WhenAll(Enumerable.Range(0, 15).Select(_ => new TestBrowser(app).Tap(two.Cafe.Tag, Next())));
            Assert.All(burst, tap => Assert.Contains(Outcome(tap), new[] { "stamped", "replayed" }));
            Assert.True(started.Elapsed < TimeSpan.FromSeconds(2), $"taps took {started.ElapsedMilliseconds} ms while Apple hung");
        }
        finally
        {
            stuck.SetResult();
        }
        await Settle();
        // Once Apple answers, both phones hear about their stamps.
        Assert.Contains(Token(11), pushes);
        Assert.Contains(Token(12), pushes);
        Assert.Equal(0, await Count("web_wallet_jobs WHERE device_id IN ('slow-1', 'slow-2')"));
    }

    [Fact]
    public async Task ABusinessRenamingItselfOrChangingItsCardUpdatesPasses()
    {
        var diner = await DinerWithPass();
        Assert.Equal(201, (await Register(diner, "rename-2", Token(22))).Code);
        await Settle();
        var before = (await Apple(HttpMethod.Get, diner.Route, diner.Secret)).Header("Last-Modified")!;
        pushes.Clear();

        // The owner renames the place: the pass is pushed and downloads again.
        Assert.Equal(200, (await app.Partner(diner.Cafe.Name, HttpMethod.Put, "/v1/partner/business", new { name = "Cafe renamed", location = "Seattle" })).Code);
        await Settle();
        Assert.Equal([Token(22)], pushes);
        var renamed = await Apple(HttpMethod.Get, diner.Route, diner.Secret, headers: new() { ["If-Modified-Since"] = before });
        Assert.Equal(200, renamed.Code);
        Assert.Contains("\"name\":\"Cafe renamed\"", await Shown(diner.Serial));

        // Publishing a new card does too, for a card with no stamps yet: it moves to the new card.
        await web.Db.Execute("UPDATE cards SET punches = 0 WHERE business_id = $1", diner.Cafe.Id);
        pushes.Clear();
        Assert.Equal(201, (await app.Partner(diner.Cafe.Name, HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(5, "Two drinks"))).Code);
        await Settle();
        Assert.Equal([Token(22)], pushes);
        Assert.Contains("Two drinks", await Shown(diner.Serial));
    }

    [Fact]
    public async Task AChangeNobodyMarkedIsNeverAnsweredWithNotModified()
    {
        var diner = await DinerWithPass();
        Assert.Equal(201, (await Register(diner, "rename-1", Token(21))).Code);
        await Settle();
        var before = (await Apple(HttpMethod.Get, diner.Route, diner.Secret)).Header("Last-Modified")!;
        // The business edits its card (through the Node API, or straight in the database): the pass downloads again.
        await web.Db.Execute("UPDATE businesses SET location = 'Tacoma' WHERE id = $1", diner.Cafe.Id);
        Assert.Equal(200, (await Apple(HttpMethod.Get, diner.Route, diner.Secret, headers: new() { ["If-Modified-Since"] = before })).Code);
        Assert.Contains("\"location\":\"Tacoma\"", await Shown(diner.Serial));
    }

    [Fact]
    public async Task TwoChangesInTheSameSecondStillGiveANewerLastModified()
    {
        var diner = await DinerWithPass();
        Assert.Equal(201, (await Register(diner, "second-1", Token(31))).Code);
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        var first = (await Apple(HttpMethod.Get, diner.Route, diner.Secret)).Header("Last-Modified")!;
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        var second = await Apple(HttpMethod.Get, diner.Route, diner.Secret, headers: new() { ["If-Modified-Since"] = first });
        Assert.Equal(200, second.Code);
        Assert.True(DateTimeOffset.Parse(second.Header("Last-Modified")!) > DateTimeOffset.Parse(first));
    }

    [Fact]
    public async Task AStampBeforeWalletRegistersThePassStillReachesThePhone()
    {
        var diner = await DinerWithPass();
        // Stamped before any device registered: nothing to push to yet.
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        pushes.Clear();
        Assert.Equal(201, (await Register(diner, "catchup-1", Token(41))).Code);
        await Settle();
        Assert.Equal([Token(41)], pushes.ToArray());
        // Wallet then lists the device's passes and downloads this one: it has the missed stamp.
        Assert.Equal(200, (await Apple(HttpMethod.Get, $"/devices/catchup-1/registrations/{PassType}", diner.Secret)).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Get, diner.Route, diner.Secret)).Code);
        Assert.Contains("\"punches\":2,", await Shown(diner.Serial));
    }

    [Fact]
    public async Task AStampThatCommitsWhileWalletRegistersThePassStillReachesThePhone()
    {
        var diner = await DinerWithPass();
        var customerId = await web.Db.Scalar<Guid>("SELECT customer_id FROM web_wallet_passes WHERE serial = $1", diner.Serial);
        // A tap's transaction: the stamp is written and the pass marked, but not committed yet.
        await using (var tap = await web.Db.Pool.OpenConnectionAsync())
        {
            await using var transaction = await tap.BeginTransactionAsync();
            await tap.Execute("UPDATE cards SET punches = punches + 1 WHERE customer_id = $1", customerId);
            await wallet.MarkChanged(tap, customerId);
            // Meanwhile Wallet registers the pass, and the worker runs.
            var registered = Register(diner, "race-1", Token(45));
            await Task.Delay(100);
            pushes.Clear();
            await transaction.CommitAsync();
            Assert.Equal(201, (await registered).Code);
        }
        await Settle();
        await Settle();
        // The stamp's change was published after it committed, so the pass shows it.
        Assert.Contains("\"punches\":2,", await Shown(diner.Serial));
        Assert.Contains(Token(45), pushes);
    }

    [Fact]
    public async Task ADevicesNewestPushTokenIsUsedAndADeadTokenRemovesTheDevice()
    {
        var diner = await DinerWithPass();
        Assert.Equal(201, (await Register(diner, "token-1", Token(51))).Code);
        Assert.Equal(200, (await Register(diner, "token-1", Token(52))).Code);
        await Settle();
        pushes.Clear();
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        Assert.Equal([Token(52)], pushes.ToArray());

        apple = "gone";
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        Assert.Equal(0, await Count("web_wallet_devices WHERE device_id = 'token-1'"));
        Assert.Equal(0, await Count("web_wallet_registrations WHERE device_id = 'token-1'"));
    }

    [Fact]
    public async Task TwoServersFlushingAtOnceSendEachPushOnce()
    {
        var diner = await DinerWithPass();
        Assert.Equal(201, (await Register(diner, "two-1", Token(61))).Code);
        await Settle();
        var other = new WebWallet(web.Db.Pool, config, token => push(token));
        // Apple is down for the first try, so the job stays queued.
        apple = "down";
        await diner.Browser.Tap(diner.Cafe.Tag, Next());
        await Settle();
        apple = "ok";
        pushes.Clear();
        // Both servers find the same job due.
        await web.Db.Execute("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = 'two-1'");
        var both = await Task.WhenAll(wallet.Flush(), other.Flush());
        Assert.Equal(1, both.Sum(flushed => flushed.Sent));
        Assert.Equal([Token(61)], pushes.ToArray());
    }

    [Fact]
    public async Task APassTakesAtMostTenDevicesAndWalletsLogTakesOnlyShortListsOfStrings()
    {
        var diner = await DinerWithPass();
        for (var i = 0; i < 10; i++) Assert.Equal(201, (await Register(diner, $"limit-{i}", Token(100 + i))).Code);
        Assert.Equal(400, (await Register(diner, "limit-10", Token(110))).Code);
        // A device already there can still update its token. Tokens are at most 200 characters, devices 128.
        Assert.Equal(200, (await Register(diner, "limit-3", Token(111))).Code);
        Assert.Equal(400, (await Register(diner, "limit-3", new string('a', 201))).Code);
        Assert.Equal(400, (await Register(diner, new string('d', 129), Token(112))).Code);

        Task<Reply> Log(object body) => Apple(HttpMethod.Post, "/log", diner.Secret, body);
        Assert.Equal(200, (await Log(new { logs = new[] { "something went wrong" } })).Code);
        Assert.Equal(400, (await Log(new { logs = "not a list" })).Code);
        Assert.Equal(400, (await Log(new { logs = new[] { new { nested = true } } })).Code);
        Assert.Equal(400, (await Log(new { logs = Enumerable.Repeat("x", 101) })).Code);
    }

    [Fact]
    public async Task WalletsLogReportsNeverReachTheAppsLog()
    {
        var logs = new CapturingLogs();
        var quiet = new WebWallet(web.Db.Pool, config, _ => Task.FromResult(false));
        await using var logged = await TestApp.Start(web.Db.Pool, null, logs, web: new WebServices { Tags = new StandTags(true), Wallet = quiet }, images: web.Images);
        var sent = await logged.Send(HttpMethod.Post, "/v1/web/passkit/v1/log", json: new { logs = new[] { "device secret-device-id pass 11111111-2222-3333-4444-555555555555" } });
        Assert.Equal(200, sent.Code);
        Assert.DoesNotContain(logs.Lines, line => line.Contains("secret-device-id", StringComparison.Ordinal) || line.Contains("11111111-2222", StringComparison.Ordinal));
    }

    [Fact]
    public async Task AddingAPassWhileASignInMovesAGuestsPassIntoTheAccountDoesntFail()
    {
        var cafe = await web.Cafe(5);
        async Task<Guid> Card(TestBrowser browser) => (await browser.Tap(cafe.Tag, Next())).GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        Task<Guid> Owner(Guid cardId) => web.Db.Scalar<Guid>("SELECT customer_id FROM cards WHERE id = $1", cardId);
        var accountCard = await Card(new TestBrowser(app));
        var guest = new TestBrowser(app);
        var guestCard = await Card(guest);
        var guestSerial = Guid.Parse((await guest.Post($"/cards/{guestCard}/wallet", new { platform = "apple" })).Json.GetProperty("url").GetString()![15..51]);
        var (accountId, guestId) = (await Owner(accountCard), await Owner(guestCard));

        // A sign-in holds the account's row, as WebSignIn does, then moves the guest's pass over.
        await using var signIn = await web.Db.Pool.OpenConnectionAsync();
        await using var transaction = await signIn.BeginTransactionAsync();
        await signIn.Execute("SELECT 1 FROM customers WHERE id = $1 FOR UPDATE", accountId);
        var adding = wallet.PassFor(accountId, accountCard);
        await Task.Delay(200);
        await signIn.Execute(
            """
            UPDATE web_wallet_passes p SET customer_id = $1, superseded = p.superseded OR EXISTS (
                SELECT 1 FROM web_wallet_passes o WHERE o.customer_id = $1 AND o.business_id = p.business_id AND NOT o.superseded)
            WHERE p.customer_id = $2
            """,
            accountId, guestId);
        await transaction.CommitAsync();
        // The account's download gets the pass that moved in, already on the guest's phone.
        Assert.Equal(guestSerial, await adding);
    }

    [Fact]
    public async Task SigningInKeepsAGuestsPassOnThePhoneWorkingShowingTheAccountsCard()
    {
        var sessions = new WebSessions(web.Db.Pool, true, TimeProvider.System);
        var account = new ProvenAccount($"email:{Guid.NewGuid():N}", "email");
        async Task SignIn(TestBrowser browser)
        {
            var context = new Microsoft.AspNetCore.Http.DefaultHttpContext();
            context.Request.Headers.Cookie = $"joeyy_web={browser.Cookie}";
            var session = (await sessions.Load(context.Request))!;
            await web.Db.Pool.Transaction(db => new WebSignIn(sessions, wallet, TimeProvider.System).Complete(db, session, account));
            _ = wallet.Kick();
        }
        // The account already has a pass for this café, on its own phone.
        var owner = await DinerWithPass();
        await SignIn(owner.Browser);
        Assert.Equal(201, (await Register(owner, "merge-account", Token(71))).Code);

        // A guest browser at the same café adds its own pass, on another phone.
        var guest = await DinerWithPass(owner.Cafe);
        Assert.Equal(201, (await Register(guest, "merge-guest", Token(72))).Code);
        await Settle();
        pushes.Clear();

        // The guest signs in: their stamp moves to the account, and both phones hear about it.
        await SignIn(guest.Browser);
        await Settle();
        Assert.Equal(new[] { Token(71), Token(72) }.Order(), pushes.Order());
        Assert.True(await web.Db.Scalar<bool>("SELECT superseded FROM web_wallet_passes WHERE serial = $1", guest.Serial));
        Assert.Equal(1, await web.Db.Scalar<long>("SELECT COUNT(DISTINCT customer_id) FROM web_wallet_passes"));
        // The guest's pass still downloads, now with the account's two stamps, and counts as updating.
        Assert.Equal(200, (await Apple(HttpMethod.Get, guest.Route, guest.Secret)).Code);
        Assert.Contains("\"punches\":2,", await Shown(guest.Serial));
        var card = (await guest.Browser.Get("/me/cards")).Json.GetProperty("cards")[0];
        JsonAssert.Equal(new { outOfDate = false, autoUpdates = true }, card.GetProperty("walletPass"));
        // New downloads get the account's own pass.
        var cardId = card.GetProperty("card").GetProperty("cardId").GetGuid();
        Assert.Equal(owner.Url, (await guest.Browser.Post($"/cards/{cardId}/wallet", new { platform = "apple" })).Json.GetProperty("url").GetString());
    }

    [Fact]
    public async Task TheWorkerGetsThroughEveryMarkedPassAndEveryDuePushPastOneThatFails()
    {
        var diner = await DinerWithPass();
        // A pass that can't be saved fails every time.
        var broken = await DinerWithPass();
        await web.Db.Execute(
            $"""
            CREATE OR REPLACE FUNCTION broken_pass() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN IF NEW.serial = '{broken.Serial}' THEN RAISE EXCEPTION 'broken pass'; END IF; RETURN NEW; END $$;
            CREATE OR REPLACE TRIGGER broken_pass BEFORE UPDATE ON web_wallet_passes FOR EACH ROW EXECUTE FUNCTION broken_pass();
            """);
        await web.Db.Execute("UPDATE businesses SET location = 'Tacoma' WHERE id = $1", broken.Cafe.Id);
        await Settle();
        var serials = await web.Db.Pool.With(null, db => db.QueryAll(
            """
            INSERT INTO web_wallet_passes (customer_id, business_id, auth_token, superseded)
            SELECT customer_id, business_id, md5(random()::text) || left(md5(random()::text), 16), true FROM web_wallet_passes, generate_series(1, 150)
            WHERE serial = $1 RETURNING serial
            """,
            row => row.GetGuid(0), diner.Serial));
        await web.Db.Execute("INSERT INTO web_wallet_dirty (serial, since) SELECT serial, now() - interval '1 hour' FROM web_wallet_passes WHERE serial <> $1", broken.Serial);
        // The oldest mark is the broken pass.
        await web.Db.Execute("INSERT INTO web_wallet_dirty (serial, since) VALUES ($1, now() - interval '2 hours')", broken.Serial);
        Assert.True(await wallet.Publish() >= 150);
        Assert.Equal([broken.Serial], await web.Db.Pool.With(null, db => db.QueryAll("SELECT serial FROM web_wallet_dirty", row => row.GetGuid(0))));
        await web.Db.Execute("DROP TRIGGER broken_pass ON web_wallet_passes");
        Assert.Equal(serials.Count, (int)await Count("web_wallet_passes WHERE serial = ANY($1) AND shown LIKE '%\"punches\":1,%'", serials.ToArray()));

        // 60 phones waiting for a push: one flush sends them all.
        var devices = Enumerable.Range(0, 60).Select(i => $"many-{i}").ToArray();
        await web.Db.Execute(
            "INSERT INTO web_wallet_devices (device_id, push_token) SELECT device, lpad(to_hex(n), 64, 'b') FROM unnest($1::text[]) WITH ORDINALITY AS t(device, n)",
            [devices]);
        await web.Db.Execute("INSERT INTO web_wallet_jobs (device_id) SELECT unnest($1::text[])", [devices]);
        Assert.True((await wallet.Flush()).Sent >= 60);
        Assert.Equal(0, await Count("web_wallet_jobs WHERE device_id = ANY($1)", [devices]));
    }

    [Fact]
    public async Task ACardShowsItsCoverAndThatWalletKeepsItUpdated()
    {
        var cafe = await web.Cafe();
        await web.SetCover(cafe, $"cover-{cafe.Id}");
        var diner = await DinerWithPass(cafe);
        Assert.Equal(201, (await Register(diner, "cover-1", Token(5))).Code);

        void Both(JsonElement state)
        {
            JsonAssert.Equal(new { outOfDate = false, autoUpdates = true }, state.GetProperty("walletPass"));
            var theme = state.GetProperty("program").GetProperty("theme");
            Assert.StartsWith($"https://images.test/cover-{cafe.Id}", theme.GetProperty("coverURL").GetString());
            Assert.False(theme.TryGetProperty("coverKey", out _));
        }
        Both((await diner.Browser.Get("/me/cards")).Json.GetProperty("cards")[0]);
        var link = Next();
        Both((await diner.Browser.Tap(cafe.Tag, link)).GetProperty("state"));
        Both((await diner.Browser.Tap(cafe.Tag, link)).GetProperty("state"));
        Both((await diner.Browser.Get($"/me/cards/{cafe.Id}")).Json);
    }

    [Fact]
    public void ThePassIsSignedAndShowsTheCard()
    {
        var serial = Guid.NewGuid();
        var card = Sample with { Dates = [.. Sample.Dates.Take(3)], Punches = 3 };
        var files = Unzip(WebPass.Build(config, card, serial, new string('b', 48)));
        Assert.Equal(12, files.Count);
        foreach (var property in JsonDocument.Parse(files["manifest.json"]).RootElement.EnumerateObject())
        {
            Assert.Equal(Convert.ToHexStringLower(SHA1.HashData(files[property.Name])), property.Value.GetString());
        }
        var cms = new SignedCms(new ContentInfo(files["manifest.json"]), detached: true);
        cms.Decode(files["signature"]);
        cms.CheckSignature(verifySignatureOnly: true);

        var json = JsonDocument.Parse(files["pass.json"]).RootElement;
        Assert.Equal("https://joeyy.test/v1/web/passkit", json.GetProperty("webServiceURL").GetString());
        Assert.Equal(serial, json.GetProperty("serialNumber").GetGuid());
        Assert.Equal("rgb(123, 113, 101)", json.GetProperty("labelColor").GetString());
        var fields = json.GetProperty("storeCard");
        JsonAssert.Equal(new[] { new { key = "status", label = "Visits", value = "3/8" } }, fields.GetProperty("headerFields"));
        Assert.DoesNotContain("changeMessage", fields.GetRawText());
        var ready = JsonDocument.Parse(Unzip(WebPass.Build(config, card with { RewardsReady = 1 }, serial, "t"))["pass.json"]).RootElement.GetProperty("storeCard").GetRawText();
        Assert.Contains("\"Ready\"", ready);
        Assert.Contains("\"changeMessage\":\"%@\"", ready);
    }

    /// <summary>The string the Node API stores, so neither API sees the other's passes as changed.</summary>
    [Fact]
    public void SnapshotsAreTheNodeApis() => Assert.Equal(
        """{"businessId":"6a2e3d81-7b49-4f12-a0c3-819d62e00101","name":"Café \"Ünï\" & <Sons> ☕🍪\\\n\u0001","location":"","timeZone":"America/Los_Angeles","reward":"It's free","punches":1,"required":8,"rewardsReady":0,"paper":"#F7EFD9","ink":"#2F241E","dates":["2026-12-01T07:30:00.123Z"]}""",
        (Sample with { Name = "Café \"Ünï\" & <Sons> ☕🍪\\\n\u0001", Location = "", Reward = "It's free", Punches = 1, Dates = [DateTimeOffset.Parse("2026-12-01T07:30:00.123456Z")] }).Snapshot());

    [Theory]
    [InlineData("Norema Cafe", "NC")]
    [InlineData("Tallow & Rye", "TR")]
    [InlineData("joeyy", "JO")]
    [InlineData("🍪 bar", "🍪B")]
    public void Initials(string name, string expected) => Assert.Equal(expected, WebPassArt.Initials(name));

    [Fact]
    public void StampDatesAreInTheCafesTimeZone()
    {
        var lateEvening = DateTimeOffset.Parse("2026-12-01T07:30:00Z");
        Assert.Equal(30, WebPassArt.Local(lateEvening, "America/Los_Angeles").Day);
        Assert.Equal(1, WebPassArt.Local(lateEvening, "Nowhere/Unknown").Day);
    }

    [Fact]
    public void ArtworkHasWalletsSizes()
    {
        foreach (var (png, width, height) in new[] { (WebPassArt.Strip(Sample, 3), 1125, 369), (WebPassArt.Monogram("NC", "#2F241E", 2), 100, 100), (WebPassArt.Icon(3), 87, 87) })
        {
            using var bitmap = SKBitmap.Decode(png);
            Assert.Equal((width, height), (bitmap.Width, bitmap.Height));
        }
        // For comparing with the Node API's artwork by eye.
        if (Environment.GetEnvironmentVariable("PASS_ART_OUT") is { Length: > 0 } folder)
        {
            File.WriteAllBytes(Path.Combine(folder, "strip-net.png"), WebPassArt.Strip(Sample, 3));
            File.WriteAllBytes(Path.Combine(folder, "logo-net.png"), WebPassArt.Monogram("NC", "#2F241E", 3));
            File.WriteAllBytes(Path.Combine(folder, "icon-net.png"), WebPassArt.Icon(3));
        }
    }

    private static readonly WebPassCard Sample = new(
        Guid.Parse("6a2e3d81-7b49-4f12-a0c3-819d62e00101"), "Norema Cafe", "Seattle", "America/Los_Angeles", "A free coffee", 5, 8, 0, "#F7EFD9", "#2F241E",
        [.. new[] { "2026-08-11", "2026-09-02", "2026-11-11", "2026-11-24", "2026-12-01" }.Select(day => DateTimeOffset.Parse($"{day}T20:00:00Z"))]);
}
