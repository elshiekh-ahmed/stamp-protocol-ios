using System.Collections.Concurrent;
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
    private const string Device = "/v1/web/passkit/v1/devices/device-1/registrations/" + PassType;
    private static readonly string Token = new('a', 64);
    private readonly WebFixture web;
    private readonly FixtureCertificates certificates = new();
    private readonly ConcurrentQueue<string> pushes = new();
    private volatile string apple = "ok";
    private WebWalletConfig config = null!;
    private WebWallet wallet = null!;
    private TestApp app = null!;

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
        // Each test starts with no passes: the push queue is shared by everything in the schema.
        await web.Db.Execute("DELETE FROM web_wallet_passes");
        await web.Db.Execute("DELETE FROM web_wallet_jobs");
        config = WebWalletConfig.FromEnvironment(Env())!;
        wallet = new WebWallet(web.Db.Pool, config, token =>
        {
            pushes.Enqueue(token);
            return apple == "down" ? throw new InvalidOperationException("Apple is down") : Task.FromResult(apple == "gone");
        });
        app = await web.Start(new WebServices { Tags = new StandTags(true), Images = web.Images, Wallet = wallet });
    }

    public async Task DisposeAsync()
    {
        await app.DisposeAsync();
        certificates.Dispose();
    }

    private static async Task Until(Func<Task<bool>> condition)
    {
        for (var i = 0; i < 250; i++)
        {
            if (await condition()) return;
            await Task.Delay(20);
        }
        Assert.Fail("Timed out waiting");
    }

    private Task<long> Count(string table) => web.Db.Scalar<long>($"SELECT COUNT(*) FROM {table}");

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
    public async Task ADinerAddsTheirCardAndStampsUpdateIt()
    {
        var cafe = await web.Cafe(5);
        var browser = new TestBrowser(app);
        var state = (await browser.Tap(cafe.Tag, 1)).GetProperty("state");
        Assert.False(state.TryGetProperty("walletPass", out _));
        var path = $"/cards/{state.GetProperty("card").GetProperty("cardId").GetGuid()}/wallet";
        async Task<JsonElement> Status() => (await browser.Get($"/me/cards/{cafe.Id}")).Json.GetProperty("walletPass");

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
        JsonAssert.Equal(new { outOfDate = false, autoUpdates = false }, await Status());
        // Not registered, so a stamp leaves the downloaded pass behind.
        JsonAssert.Equal(new { outOfDate = true, autoUpdates = false }, (await browser.Tap(cafe.Tag, 2)).GetProperty("state").GetProperty("walletPass"));
        Assert.Empty(pushes);

        var serial = url[15..51];
        var secret = (await web.Db.Scalar<string>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", Guid.Parse(serial)))!;
        Task<Reply> Apple(HttpMethod method, string route, object? json = null, string? key = null, string? since = null)
        {
            var headers = new Dictionary<string, string> { ["Authorization"] = $"ApplePass {key ?? secret}" };
            if (since is not null) headers["If-Modified-Since"] = since;
            return app.Send(method, route, json: json, headers: headers);
        }
        var registration = $"{Device}/{serial}";
        Assert.Equal(401, (await Apple(HttpMethod.Post, registration, new { pushToken = Token }, new string('0', 48))).Code);
        Assert.Equal(401, (await Apple(HttpMethod.Post, registration.Replace(PassType, "pass.other"), new { pushToken = Token })).Code);
        Assert.Equal(400, (await Apple(HttpMethod.Post, registration, new { })).Code);
        Assert.Equal(400, (await Apple(HttpMethod.Post, registration, new { pushToken = "../not-hex" })).Code);
        Assert.Equal(201, (await Apple(HttpMethod.Post, registration, new { pushToken = Token })).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Post, registration, new { pushToken = Token })).Code);
        JsonAssert.Equal(new { outOfDate = false, autoUpdates = true }, await Status());

        var list = (await Apple(HttpMethod.Get, Device)).Json;
        Assert.Equal(serial, Assert.Single(list.GetProperty("serialNumbers").EnumerateArray()).GetString());
        var tag = list.GetProperty("lastUpdated").GetString();
        Assert.Equal(204, (await Apple(HttpMethod.Get, $"{Device}?passesUpdatedSince={tag}")).Code);
        Assert.Equal(404, (await Apple(HttpMethod.Get, Device.Replace("device-1", "unknown"))).Code);

        // A stamp changes the pass: one push, then Wallet sees it changed and downloads it.
        await browser.Tap(cafe.Tag, 3);
        await Until(async () => pushes.Count == 1 && await Count("web_wallet_jobs") == 0);
        Assert.Equal(Token, pushes.Single());
        Assert.Equal(200, (await Apple(HttpMethod.Get, $"{Device}?passesUpdatedSince={tag}")).Code);
        var route = $"/v1/web/passkit/v1/passes/{PassType}/{serial}";
        var fresh = await Apple(HttpMethod.Get, route);
        Assert.Equal(200, fresh.Code);
        Assert.Equal(304, (await Apple(HttpMethod.Get, route, since: fresh.Header("Last-Modified"))).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Get, route, since: "Tue, 01 Jan 2019 00:00:00 GMT")).Code);
        Assert.Equal(401, (await Apple(HttpMethod.Get, route, key: new string('f', 48))).Code);

        // Two changes in the same second: Wallet's whole-second check must still see the second one.
        await web.Db.Execute("UPDATE web_wallet_passes SET updated_at = now() + interval '1 minute', shown = 'older'");
        var earlier = await web.Db.Scalar<DateTime>("SELECT updated_at FROM web_wallet_passes");
        await web.Db.Execute("DELETE FROM web_wallet_registrations");
        Assert.Equal(200, (await Apple(HttpMethod.Get, route)).Code);
        Assert.Equal(earlier.AddSeconds(1), await web.Db.Scalar<DateTime>("SELECT updated_at FROM web_wallet_passes"));
        Assert.Equal(201, (await Apple(HttpMethod.Post, registration, new { pushToken = Token })).Code);

        // A replay changes nothing on the pass, so nothing is pushed.
        await browser.Tap(cafe.Tag, 3);
        await wallet.Flush();
        Assert.Single(pushes);

        // A push Apple doesn't accept stays queued, waits, and is sent by a later flush.
        apple = "down";
        await browser.Tap(cafe.Tag, 4);
        await Until(() => web.Db.Scalar<bool>("SELECT COALESCE(bool_and(attempts = 1 AND next_attempt > now() + interval '20 seconds'), false) FROM web_wallet_jobs"));
        Assert.Equal((0, 0), await wallet.Flush());
        apple = "ok";
        await web.Db.Execute("UPDATE web_wallet_jobs SET next_attempt = now()");
        Assert.Equal((1, 0), await wallet.Flush());
        Assert.Equal(0, await Count("web_wallet_jobs"));

        // Apple says the pass is gone from the device: it's no longer pushed to.
        apple = "gone";
        await browser.Tap(cafe.Tag, 5);
        await Until(async () => await Count("web_wallet_registrations") == 0 && await Count("web_wallet_jobs") == 0);

        Assert.Equal(200, (await Apple(HttpMethod.Post, "/v1/web/passkit/v1/log", new { logs = new[] { "something" } })).Code);
        Assert.Equal(201, (await Apple(HttpMethod.Post, registration, new { pushToken = Token })).Code);
        Assert.Equal(401, (await Apple(HttpMethod.Delete, registration, key: new string('f', 48))).Code);
        Assert.Equal(200, (await Apple(HttpMethod.Delete, registration)).Code);
        Assert.Equal(0, await Count("web_wallet_registrations"));
    }

    [Fact]
    public async Task ACardShowsItsCoverAndItsWalletStatus()
    {
        var cafe = await web.Cafe();
        await web.SetCover(cafe, $"cover-{cafe.Id}");
        var browser = new TestBrowser(app);
        var id = Guid.NewGuid();
        var cardId = (await browser.Tap(cafe.Tag, 1)).GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        var url = (await browser.Post($"/cards/{cardId}/wallet", new { platform = "apple" })).Json.GetProperty("url").GetString()!;
        Assert.Equal(200, (await browser.Get(url["/v1/web".Length..])).Code);

        void Both(JsonElement state, bool outOfDate)
        {
            JsonAssert.Equal(new { outOfDate, autoUpdates = false }, state.GetProperty("walletPass"));
            var theme = state.GetProperty("program").GetProperty("theme");
            Assert.StartsWith($"https://images.test/cover-{cafe.Id}", theme.GetProperty("coverURL").GetString());
            Assert.False(theme.TryGetProperty("coverKey", out _));
        }
        Both((await browser.Get("/me/cards")).Json.GetProperty("cards")[0], outOfDate: false);
        Both((await browser.Tap(cafe.Tag, 2, id)).GetProperty("state"), outOfDate: true);
        Both((await browser.Tap(cafe.Tag, 2, id)).GetProperty("state"), outOfDate: true);
        Both((await browser.Get($"/me/cards/{cafe.Id}")).Json, outOfDate: true);
    }

    [Fact]
    public async Task SigningInMovesTheGuestsPassAndUpdatesIt()
    {
        var cafe = await web.Cafe();
        var sessions = new WebSessions(web.Db.Pool, true, TimeProvider.System);
        var account = new ProvenAccount($"email:{Guid.NewGuid():N}", "email");
        async Task SignIn(TestBrowser browser)
        {
            var context = new Microsoft.AspNetCore.Http.DefaultHttpContext();
            context.Request.Headers.Cookie = $"joeyy_web={browser.Cookie}";
            var session = (await sessions.Load(context.Request))!;
            await web.Db.Pool.Transaction(db => new WebSignIn(sessions, wallet, TimeProvider.System).Complete(db, session, account));
        }
        var first = new TestBrowser(app);
        await first.Tap(cafe.Tag, 1);
        await SignIn(first);
        var guest = new TestBrowser(app);
        var cardId = (await guest.Tap(cafe.Tag, 2)).GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        var url = (await guest.Post($"/cards/{cardId}/wallet", new { platform = "apple" })).Json.GetProperty("url").GetString()!;
        Assert.Equal(200, (await guest.Get(url["/v1/web".Length..])).Code);
        await web.Db.Execute("INSERT INTO web_wallet_registrations (serial, device_id, push_token) SELECT serial, 'device-2', $1 FROM web_wallet_passes", Token);

        await SignIn(guest);
        // The pass showed 1 stamp; the account's card now has 2, so the phone is told.
        Assert.Equal((1, 0), await wallet.Flush());
        Assert.Contains("\"punches\":2", await web.Db.Scalar<string>("SELECT shown FROM web_wallet_passes"));
        Assert.Equal(200, (await first.Get(url["/v1/web".Length..])).Code);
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
