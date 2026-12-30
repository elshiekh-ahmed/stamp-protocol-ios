using System.Text.Json;
using System.Text.RegularExpressions;
using Joeyy.Api.Images;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;

namespace Joeyy.Api.Tests;

public sealed record TestCafe(Guid Id, string Name, string Tag);

/// <summary>Numbers each link, so a test can tell a fresh one from a saved one. Keys containing "broken" fail.</summary>
public sealed class TestImages : IImageStore
{
    private int made;
    public Task Put(string key, byte[] data, string contentType) => Task.CompletedTask;
    public Task Remove(string key) => Task.CompletedTask;
    public Task<string> Url(string key) =>
        key.Contains("broken", StringComparison.Ordinal) ? throw new InvalidOperationException("storage is down") : Task.FromResult($"https://images.test/{key}?n={Interlocked.Increment(ref made)}");
}

public sealed class WebFixture : IAsyncLifetime
{
    public const string Origin = "https://joeyy.test";
    /// <summary>The test server has no client address, so every test's requests would share one address limit.</summary>
    public static TapLimits Unlimited => new(1_000_000, 1_000_000);
    private const string Theme = """{"lightPaper":"#F7EFD9","lightInk":"#2F241E","darkPaper":"#2F241E","darkInk":"#F7EFD9","typeface":"serif","artwork":"cloud","allowsMotion":true}""";

    public TestDatabase Db { get; private set; } = null!;
    public TestApp App { get; private set; } = null!;
    public TestImages Images { get; } = new();

    public async Task InitializeAsync()
    {
        Db = await TestDatabase.Create();
        App = await Start(new WebServices { Tags = new StandTags(true), Origins = [Origin], ClaimUnknownStands = true, TapLimits = Unlimited });
    }

    public Task<TestApp> Start(WebServices web, TimeProvider? time = null) => TestApp.Start(Db.Pool, null, web: web, time: time, images: Images);

    /// <summary>A café with a published card and one stand.</summary>
    public async Task<TestCafe> Cafe(int punches = 10, int? minMinutes = null, string status = "active", string? tag = null)
    {
        var name = $"Cafe {Guid.NewGuid():N}";
        tag ??= $"dev-{Guid.NewGuid():N}";
        var owner = await Db.Scalar<Guid>("INSERT INTO business_owners (subject) VALUES ($1) RETURNING id", name);
        var id = await Db.Scalar<Guid>("INSERT INTO businesses (owner_id, name, location) VALUES ($1, $2, 'Seattle') RETURNING id", owner, name);
        var version = await Db.Scalar<Guid>(
            """
            INSERT INTO program_versions (business_id, version, required_punches, reward_description, theme, min_minutes_between_stamps)
            VALUES ($1, 1, $2, 'One drink', $3::jsonb, $4::int) RETURNING id
            """, id, punches, Theme, minMinutes);
        await Db.Execute("UPDATE businesses SET current_version_id = $2 WHERE id = $1", id, version);
        await Db.Execute(
            """
            INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash, activated_at)
            VALUES ($1, 'stand', $2, $3, $2, CASE WHEN $3 = 'allocated' THEN NULL ELSE now() END)
            """, id, tag, status);
        return new TestCafe(id, name, tag);
    }

    /// <summary>Publishes a second version of the card, with a cover.</summary>
    public async Task SetCover(TestCafe cafe, string key)
    {
        await Db.Execute("INSERT INTO images (business_id, kind, storage_key, content_type, byte_size, width, height) VALUES ($1, 'cover', $2, 'image/png', 1, 1, 1)", cafe.Id, key);
        var version = await Db.Scalar<Guid>(
            """
            INSERT INTO program_versions (business_id, version, required_punches, reward_description, theme, cover_key)
            VALUES ($1, 2, 10, 'One drink', $3::jsonb, $2) RETURNING id
            """, cafe.Id, key, Theme);
        await Db.Execute("UPDATE businesses SET current_version_id = $2 WHERE id = $1", cafe.Id, version);
    }

    public async Task DisposeAsync()
    {
        await App.DisposeAsync();
        await Db.DisposeAsync();
    }
}

/// <summary>A browser on the website: keeps the joeyy_web cookie between calls.</summary>
public sealed class TestBrowser(TestApp app)
{
    public string? Cookie { get; private set; }
    public string? LastSetCookie { get; private set; }

    public async Task<Reply> Call(HttpMethod method, string path, object? json = null, Dictionary<string, string>? headers = null, string? raw = null)
    {
        headers = new(headers ?? []);
        if (Cookie is not null) headers["Cookie"] = $"other=1; joeyy_web={Cookie}";
        var reply = await app.Send(method, $"/v1/web{path}", json: json, headers: headers, rawBody: raw);
        LastSetCookie = reply.Header("Set-Cookie");
        if (LastSetCookie is not null) Cookie = Regex.Match(LastSetCookie, "^joeyy_web=([^;]*)").Groups[1].Value;
        return reply;
    }

    public Task<Reply> Get(string path) => Call(HttpMethod.Get, path);
    public Task<Reply> Post(string path, object json) => Call(HttpMethod.Post, path, json);

    public async Task<JsonElement> Tap(string tag, long counter)
    {
        var reply = await Post("/taps", new { picc = $"{tag}.{counter}", cmac = "dev" });
        Assert.True(reply.Code == 200, reply.Body);
        return reply.Json;
    }
}

/// <summary>/v1/web taps, cards and redeem windows. Ported from services/api/test/web.test.ts.</summary>
public sealed class WebTests(WebFixture web) : IClassFixture<WebFixture>
{
    private TestBrowser Browser() => new(web.App);
    private static string Outcome(JsonElement tap) => tap.GetProperty("outcome").GetString()!;
    private static JsonElement State(JsonElement tap) => tap.GetProperty("state");
    private static int Punches(JsonElement state) => state.GetProperty("card").GetProperty("punches").GetInt32();
    private static int Rewards(JsonElement state) => state.GetProperty("rewardsAvailable").GetArrayLength();

    [Fact]
    public async Task FirstTapStampsAnAnonymousCardAndSetsTheCookie()
    {
        var cafe = await web.Cafe(5);
        var browser = Browser();
        var tapped = await browser.Tap(cafe.Tag, 1);
        Assert.Equal(["identity", "outcome", "startedNewCard", "state"], JsonAssert.Keys(tapped));
        Assert.Equal("stamped", Outcome(tapped));
        Assert.False(tapped.GetProperty("startedNewCard").GetBoolean());
        JsonAssert.Equal(new { kind = "anonymous" }, tapped.GetProperty("identity"));
        var state = State(tapped);
        Assert.Equal(["business", "card", "program", "recentVisits", "rewardsAvailable"], JsonAssert.Keys(state));
        JsonAssert.Equal(new { id = cafe.Id, name = cafe.Name, location = "Seattle" }, state.GetProperty("business"));
        Assert.Equal(["cardId", "punches", "requiredPunches", "status"], JsonAssert.Keys(state.GetProperty("card")));
        Assert.Equal("serif", state.GetProperty("program").GetProperty("theme").GetProperty("typeface").GetString());
        Assert.Equal(1, state.GetProperty("recentVisits").GetArrayLength());
        Assert.Matches(@"^joeyy_web=[A-Za-z0-9_-]{43}; Path=/v1/web; HttpOnly; SameSite=Lax; Max-Age=34560000; Secure$", browser.LastSetCookie);

        Assert.Matches("^web:[0-9a-f-]{36}$", await web.Db.Scalar<string>(
            "SELECT c.subject FROM web_sessions s JOIN customers c ON c.id = s.customer_id WHERE s.token_hash = sha256(convert_to($1, 'UTF8'))", browser.Cookie));
        Assert.Equal($"tag:{cafe.Tag}:1", await web.Db.Scalar<string>("SELECT event_id FROM punches WHERE business_id = $1", cafe.Id));

        // The same browser keeps the same card.
        Assert.Equal(2, Punches(State(await browser.Tap(cafe.Tag, 2))));
        Assert.Null(browser.LastSetCookie);
    }

    [Fact]
    public async Task AReusedOrOlderCounterAddsNothing()
    {
        var cafe = await web.Cafe();
        var browser = Browser();
        await browser.Tap(cafe.Tag, 5);
        // The same link again from the browser it stamped (a lost answer, a reload): it's their stamp.
        var reused = await browser.Tap(cafe.Tag, 5);
        Assert.Equal("replayed", Outcome(reused));
        Assert.True(reused.GetProperty("alreadyStamped").GetBoolean());
        Assert.Equal(1, Punches(State(reused)));
        Assert.Equal(["alreadyStamped", "outcome", "state"], JsonAssert.Keys(reused));
        // A link that stamped nobody here isn't theirs.
        var older = await browser.Tap(cafe.Tag, 4);
        Assert.Equal("replayed", Outcome(older));
        Assert.False(older.TryGetProperty("alreadyStamped", out _));
        // A browser with no card here hears only that.
        JsonAssert.Equal(new { outcome = "replayed" }, await Browser().Tap(cafe.Tag, 5));
        // Another diner with a card here sees their card, but not someone else's stamp as theirs.
        var other = Browser();
        await other.Tap(cafe.Tag, 6);
        var shared = await other.Tap(cafe.Tag, 5);
        Assert.Equal("replayed", Outcome(shared));
        Assert.False(shared.TryGetProperty("alreadyStamped", out _));
        Assert.Equal(2, Punches(State(await browser.Tap(cafe.Tag, 7))));
    }

    [Theory]
    [InlineData("""{"picc":"dev-nobody.1","cmac":"dev"}""")]
    [InlineData("""{"picc":"nope","cmac":"dev"}""")]
    [InlineData("""{"picc":"dev-x.1","cmac":""}""")]
    [InlineData("""{"picc":"dev-x.1","cmac":"dev","enc":null}""")]
    [InlineData("""{"picc":12,"cmac":"dev"}""")]
    [InlineData("""{"picc":"\ud800","cmac":"dev"}""")]
    [InlineData("{}")]
    public async Task ALinkThatProvesNothingIsInvalid(string body)
    {
        var browser = Browser();
        var reply = await browser.Call(HttpMethod.Post, "/taps", raw: body);
        Assert.Equal(200, reply.Code);
        JsonAssert.Equal(new { outcome = "invalidTag" }, reply.Json);
        Assert.Null(browser.Cookie);
    }

    [Fact]
    public async Task FillingACardEarnsOneRewardAndTheNextTapRollsOver()
    {
        var cafe = await web.Cafe(3);
        var browser = Browser();
        await browser.Tap(cafe.Tag, 1);
        await browser.Tap(cafe.Tag, 2);
        var full = await browser.Tap(cafe.Tag, 3);
        Assert.Equal("completed", Outcome(full));
        Assert.Equal("completed", State(full).GetProperty("card").GetProperty("status").GetString());
        Assert.Equal("One drink", full.GetProperty("reward").GetProperty("rewardDescription").GetString());
        Assert.Equal(1, Rewards(State(full)));

        var rolled = await browser.Tap(cafe.Tag, 4);
        Assert.Equal("stamped", Outcome(rolled));
        Assert.True(rolled.GetProperty("startedNewCard").GetBoolean());
        Assert.Equal(1, Punches(State(rolled)));
        Assert.Equal(1, Rewards(State(rolled)));
        await browser.Tap(cafe.Tag, 5);
        Assert.Equal(2, Rewards(State(await browser.Tap(cafe.Tag, 6))));
        Assert.Equal("reward.waiting {\"rewardsWaiting\": 1},card.rolledOver {},reward.waiting {\"rewardsWaiting\": 2}",
            await web.Db.Scalar<string>("SELECT string_agg(kind || ' ' || payload::text, ',' ORDER BY created_at) FROM notifications WHERE business_id = $1", cafe.Id));
    }

    [Fact]
    public async Task StandsThatAreNotWorkingStampNothing()
    {
        var off = await web.Cafe(status: "disabled");
        var tapped = await Browser().Tap(off.Tag, 1);
        Assert.Equal("tagDisabled", Outcome(tapped));
        Assert.Equal(off.Name, tapped.GetProperty("business").GetProperty("name").GetString());

        var packed = await web.Cafe(status: "allocated");
        var browser = Browser();
        Assert.Equal("tagNotActive", Outcome(await browser.Tap(packed.Tag, 5)));
        Assert.Null(browser.Cookie);
        // It still uses up its counter.
        Assert.Equal("replayed", Outcome(await browser.Tap(packed.Tag, 5)));
    }

    [Fact]
    public async Task ThePairingWindowLinksStands()
    {
        var cafe = await web.Cafe(status: "allocated");
        Task Pair(string when) => web.Db.Execute($"UPDATE businesses SET pairing_expires_at = now() {when} WHERE id = $1", cafe.Id);
        Task<string?> Label(string tag) => web.Db.Scalar<string>("SELECT label FROM readers WHERE tag_uid = $1 AND status = 'active'", tag);
        await Pair("- interval '1 second'");
        Assert.Equal("tagNotActive", Outcome(await Browser().Tap(cafe.Tag, 1)));
        await Pair("+ interval '2 minutes'");
        Assert.Equal("standLinked", Outcome(await Browser().Tap(cafe.Tag, 2)));
        Assert.Equal("Counter stand", await Label(cafe.Tag));

        // A chip nobody has is claimed only while one café's window is open (AUTH_MODE=dev). The last link closed it.
        var unknown = $"dev-{Guid.NewGuid():N}";
        Assert.Equal("invalidTag", Outcome(await Browser().Tap(unknown, 1)));
        await Pair("+ interval '2 minutes'");
        Assert.Equal("standLinked", Outcome(await Browser().Tap(unknown, 1)));
        Assert.Equal("Stand 2", await Label(unknown));
        Assert.Equal("stamped", Outcome(await Browser().Tap(unknown, 2)));

        await Pair("+ interval '2 minutes'");
        await using var live = await web.Start(new WebServices { Tags = new StandTags(true) });
        Assert.Equal("invalidTag", Outcome(await new TestBrowser(live).Tap($"dev-{Guid.NewGuid():N}", 1)));
        await web.Db.Execute("UPDATE businesses SET pairing_expires_at = NULL WHERE id = $1", cafe.Id);
    }

    [Fact]
    public async Task AnOpenRedeemWindowTurnsTheNextTapIntoASingleUseRedemption()
    {
        var cafe = await web.Cafe(3);
        var browser = Browser();
        for (var i = 1; i <= 3; i++) await browser.Tap(cafe.Tag, i);
        var rewardId = (await browser.Get("/me/cards")).Json.GetProperty("cards")[0].GetProperty("rewardsAvailable")[0].GetProperty("rewardId").GetGuid();
        Assert.Equal(404, (await Browser().Post("/redeem-intents", new { rewardId })).Code);

        // A cancelled window doesn't redeem, and neither does an expired one.
        async Task<JsonElement> Open() => (await browser.Post("/redeem-intents", new { rewardId })).Json;
        var cancelled = (await Open()).GetProperty("intentId").GetGuid();
        Assert.Equal(204, (await browser.Call(HttpMethod.Delete, $"/redeem-intents/{cancelled}")).Code);
        Assert.Equal(404, (await browser.Get($"/redeem-intents/{cancelled}")).Code);
        Assert.Equal("stamped", Outcome(await browser.Tap(cafe.Tag, 4)));
        var expired = (await Open()).GetProperty("intentId").GetGuid();
        await web.Db.Execute("UPDATE redeem_intents SET created_at = now() - interval '3 minutes', expires_at = now() - interval '1 minute' WHERE id = $1", expired);
        Assert.Equal("stamped", Outcome(await browser.Tap(cafe.Tag, 5)));

        var opened = await Open();
        var intentId = opened.GetProperty("intentId").GetGuid();
        Assert.Equal(cafe.Id, opened.GetProperty("businessId").GetGuid());
        Assert.InRange((opened.GetProperty("expiresAt").GetDateTimeOffset() - DateTimeOffset.UtcNow).TotalSeconds, 110, 120);
        JsonAssert.Equal(new { intent = opened }, (await browser.Get($"/redeem-intents/{intentId}")).Json);
        Assert.Equal(404, (await Browser().Get($"/redeem-intents/{intentId}")).Code);

        var redeemed = await browser.Tap(cafe.Tag, 6);
        Assert.Equal("redeemed", Outcome(redeemed));
        var redemption = redeemed.GetProperty("redemption");
        Assert.Equal(rewardId, redemption.GetProperty("rewardId").GetGuid());
        Assert.Equal(rewardId.ToString()[^4..].ToUpperInvariant(), redemption.GetProperty("code").GetString());
        Assert.Equal(0, Rewards(State(redeemed)));
        Assert.Equal(2, Punches(State(redeemed)));
        JsonAssert.Equal(redemption, (await browser.Get($"/redeem-intents/{intentId}")).Json.GetProperty("redemption"));

        // Used once: the next tap stamps.
        Assert.Equal("completed", Outcome(await browser.Tap(cafe.Tag, 7)));
        Assert.Equal(404, (await browser.Post("/redeem-intents", new { rewardId })).Code);
    }

    [Fact]
    public async Task TapsAndRedeemWindowsAreLimitedPerDinerAndPerAddress()
    {
        var cafe = await web.Cafe();
        await using var app = await web.Start(new WebServices { Tags = new StandTags(true), TapLimits = new TapLimits(perDiner: 2, perAddress: 4) });
        var browser = new TestBrowser(app);
        // The first tap has no session yet, so only the address counts it.
        for (var i = 1; i <= 3; i++) Assert.Equal("stamped", Outcome(await browser.Tap(cafe.Tag, i)));
        var refused = await browser.Post("/taps", new { picc = $"{cafe.Tag}.4", cmac = "dev" });
        Assert.Equal(429, refused.Code);
        JsonAssert.Equal(new { error = "tooManyRequests", code = "tooManyRequests", message = "Too many tries. Wait a bit and try again." }, refused.Json);
        Assert.NotNull(refused.Header("Retry-After"));
        Assert.Equal(3, await web.Db.Scalar<long>("SELECT count(*) FROM punches WHERE business_id = $1", cafe.Id));
        // A fifth request from the same address is refused whoever sends it.
        Assert.Equal(429, (await new TestBrowser(app).Post("/taps", new { picc = $"{cafe.Tag}.5", cmac = "dev" })).Code);

        await using var redeemApp = await web.Start(new WebServices { Tags = new StandTags(true), TapLimits = new TapLimits(perDiner: 1) });
        var diner = new TestBrowser(redeemApp);
        await diner.Tap(cafe.Tag, 6);
        Assert.Equal(404, (await diner.Post("/redeem-intents", new { rewardId = Guid.NewGuid() })).Code);
        Assert.Equal(429, (await diner.Post("/redeem-intents", new { rewardId = Guid.NewGuid() })).Code);
    }

    [Fact]
    public async Task ACafesMinimumGapAnswersCooldownUntilItPasses()
    {
        var cafe = await web.Cafe(minMinutes: 30);
        var browser = Browser();
        var first = await browser.Tap(cafe.Tag, 1);
        Assert.Equal(30, State(first).GetProperty("program").GetProperty("minMinutesBetweenStamps").GetInt32());
        var soon = await browser.Tap(cafe.Tag, 2);
        Assert.Equal("cooldown", Outcome(soon));
        Assert.Equal(1, Punches(State(soon)));
        Assert.InRange((soon.GetProperty("nextStampAt").GetDateTimeOffset() - DateTimeOffset.UtcNow).TotalMinutes, 29, 30);
        await web.Db.Execute("UPDATE punches SET occurred_at = now() - interval '31 minutes' WHERE business_id = $1", cafe.Id);
        Assert.Equal("stamped", Outcome(await browser.Tap(cafe.Tag, 3)));
    }

    [Fact]
    public async Task RealChipsStampAndDevLinksAreRefusedInSunMode()
    {
        await web.Cafe(tag: "04DE5F1EACC040");
        await using var app = await web.Start(new WebServices { Tags = new StandTags(false, new SunKeys(new byte[16], new byte[16])) });
        var browser = new TestBrowser(app);
        async Task<string> Tap(string cmac) => Outcome((await browser.Post("/taps", new { picc = "EF963FF7828658A599F3041510671E88", cmac })).Json);
        Assert.Equal("invalidTag", await Tap("94EED9EE65337087"));
        Assert.Equal("stamped", await Tap("94EED9EE65337086"));
        Assert.Equal("replayed", await Tap("94EED9EE65337086"));
        Assert.Equal("invalidTag", Outcome(await browser.Tap("04DE5F1EACC040", 99)));
    }

    [Fact]
    public async Task CardsAreNewestVisitFirstUnlessTheDinerChoseAnOrder()
    {
        var empty = await Browser().Get("/me/cards");
        JsonAssert.Equal(new { identity = new { kind = "anonymous" }, cards = Array.Empty<object>() }, empty.Json);
        Assert.Equal("no-store", empty.Header("Cache-Control"));

        var (a, b, browser) = (await web.Cafe(), await web.Cafe(), Browser());
        await browser.Tap(a.Tag, 1);
        await Task.Delay(5);
        await browser.Tap(b.Tag, 1);
        async Task<Guid[]> Order() =>
            [.. (await browser.Get("/me/cards")).Json.GetProperty("cards").EnumerateArray().Select(card => card.GetProperty("business").GetProperty("id").GetGuid())];
        Assert.Equal([b.Id, a.Id], await Order());
        Assert.Equal(204, (await browser.Call(HttpMethod.Put, "/me/cards/order", new { businessIds = new object[] { a.Id, "junk", 7, Guid.NewGuid() } })).Code);
        Assert.Equal([a.Id, b.Id], await Order());
        Assert.Equal(400, (await browser.Call(HttpMethod.Put, "/me/cards/order", new { businessIds = "nope" })).Code);

        Assert.Equal(1, Punches((await browser.Get($"/me/cards/{b.Id}")).Json));
        JsonAssert.Equal(new { error = "notFound", code = "notFound", message = "No card here yet." }, (await browser.Get($"/me/cards/{Guid.NewGuid()}")).Json);
        Assert.Equal(404, (await browser.Get("/me/cards/not-an-id")).Code);
        Assert.Equal(404, (await Browser().Get($"/me/cards/{b.Id}")).Code);
    }

    [Fact]
    public async Task CoverLinksAreFreshNeverSavedAndNeverCostAStamp()
    {
        static JsonElement Theme(JsonElement state) => state.GetProperty("program").GetProperty("theme");
        var (cafe, browser) = (await web.Cafe(), Browser());
        await web.SetCover(cafe, $"cover-{cafe.Id}.png");
        var links = new[]
        {
            State(await browser.Tap(cafe.Tag, 1)),
            State(await browser.Tap(cafe.Tag, 1)),
            (await browser.Get("/me/cards")).Json.GetProperty("cards")[0],
            (await browser.Get($"/me/cards/{cafe.Id}")).Json,
        }.Select(state =>
        {
            Assert.False(Theme(state).TryGetProperty("coverKey", out _));
            return Theme(state).GetProperty("coverURL").GetString()!;
        }).ToArray();
        Assert.All(links, link => Assert.StartsWith($"https://images.test/cover-{cafe.Id}.png?n=", link));
        Assert.Equal(4, links.Distinct().Count());

        var broken = await web.Cafe();
        await web.SetCover(broken, $"broken-{broken.Id}.png");
        var tapped = await browser.Tap(broken.Tag, 1);
        Assert.Equal(("stamped", 1), (Outcome(tapped), Punches(State(tapped))));
        Assert.Equal(["allowsMotion", "artwork", "darkInk", "darkPaper", "lightInk", "lightPaper", "typeface"], JsonAssert.Keys(Theme(State(tapped))));
    }

    [Fact]
    public async Task SignedInBrowsersSeeTheirAccountMasked()
    {
        var cafe = await web.Cafe();
        var browser = Browser();
        await browser.Tap(cafe.Tag, 1);
        await web.Db.Execute(
            "UPDATE customers SET subject = $1, email = 'sample@example.com', display_name = 'Zoë' WHERE id = (SELECT customer_id FROM cards WHERE business_id = $2)",
            $"email:{Guid.NewGuid()}", cafe.Id);
        JsonAssert.Equal(new { kind = "account", method = "email", maskedEmail = "s•••@example.com", displayName = "Zoë" }, (await browser.Get("/me/cards")).Json.GetProperty("identity"));
    }

    [Fact]
    public async Task AStaleSessionIsANewBrowser()
    {
        var cafe = await web.Cafe();
        var browser = Browser();
        await browser.Tap(cafe.Tag, 1);
        Task Seen(string ago) => web.Db.Execute($"UPDATE web_sessions SET last_seen_at = now() - interval '{ago}' WHERE customer_id = (SELECT customer_id FROM cards WHERE business_id = $1)", cafe.Id);
        await Seen("399 days");
        Assert.Equal(1, (await browser.Get("/me/cards")).Json.GetProperty("cards").GetArrayLength());
        Assert.True(await web.Db.Scalar<bool>("SELECT last_seen_at > now() - interval '1 minute' FROM web_sessions WHERE customer_id = (SELECT customer_id FROM cards WHERE business_id = $1)", cafe.Id));
        await Seen("401 days");
        Assert.Equal(0, (await browser.Get("/me/cards")).Json.GetProperty("cards").GetArrayLength());
    }

    [Fact]
    public async Task OnlyOurOriginsMayWriteOrReadAcrossSites()
    {
        Task<Reply> Tap(string origin) => Browser().Call(HttpMethod.Post, "/taps", new { }, new() { ["Origin"] = origin });
        foreach (var origin in new[] { "https://evil.example", "null" })
        {
            var refused = await Tap(origin);
            Assert.Equal(403, refused.Code);
            Assert.Equal("forbiddenOrigin", refused.Json.GetProperty("code").GetString());
            Assert.Null(refused.Header("Access-Control-Allow-Origin"));
        }
        Assert.Equal(200, (await Tap("http://localhost")).Code);
        Assert.Equal(WebFixture.Origin, (await Tap(WebFixture.Origin)).Header("Access-Control-Allow-Origin"));
        var preflight = await Browser().Call(HttpMethod.Options, "/taps", headers: new() { ["Origin"] = WebFixture.Origin });
        Assert.Equal(204, preflight.Code);
        Assert.Equal("GET, POST, PUT, DELETE", preflight.Header("Access-Control-Allow-Methods"));
        Assert.Equal(404, (await Browser().Call(HttpMethod.Options, "/taps", headers: new() { ["Origin"] = "https://evil.example" })).Code);
    }

    [Fact]
    public async Task UnreadableBodiesAreRefused()
    {
        foreach (var raw in new[] { "{", "[]", "" })
        {
            var reply = await Browser().Call(HttpMethod.Post, "/taps", raw: raw);
            Assert.Equal(400, reply.Code);
            Assert.Equal("invalidBody", reply.Json.GetProperty("error").GetString());
        }
        Assert.Equal(413, (await Browser().Post("/taps", new { picc = new string('a', 70_000) })).Code);
    }

    [Fact]
    public async Task TheRoutesAreOffByDefault()
    {
        await using var app = await TestApp.Start(web.Db.Pool, null);
        Assert.Equal(404, (await new TestBrowser(app).Get("/me/cards")).Code);
    }

    [Fact]
    public async Task TapsAtTheSameMomentNeverStampTwiceOrLoseAStamp()
    {
        var cafe = await web.Cafe(3);
        // One link sent 8 times at once, from 8 browsers: one stamp.
        var same = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => Browser().Tap(cafe.Tag, 1)));
        Assert.Equal(1, same.Count(tap => Outcome(tap) == "stamped"));
        // One browser sending one link 8 times at once (a resend while the first is still going): one stamp, and every
        // other answer says it's theirs.
        var resender = Browser();
        await resender.Tap(cafe.Tag, 2);
        var resent = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => resender.Tap(cafe.Tag, 3)));
        Assert.Equal(1, resent.Count(tap => Outcome(tap) == "stamped"));
        Assert.All(resent.Where(tap => Outcome(tap) == "replayed"), tap => Assert.True(tap.GetProperty("alreadyStamped").GetBoolean()));
        Assert.Equal(3, await web.Db.Scalar<long>("SELECT COUNT(*) FROM punches WHERE business_id = $1", cafe.Id));

        // One diner at six more of the café's stands at once: every stamp counts, and cards fill in turn.
        var diner = Browser();
        await diner.Tap(cafe.Tag, 4);
        var stands = Enumerable.Range(0, 6).Select(_ => $"dev-{Guid.NewGuid():N}").ToArray();
        foreach (var tag in stands)
        {
            await web.Db.Execute("INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash, activated_at) VALUES ($1, 'stand', $2, 'active', $2, now())", cafe.Id, tag);
        }
        await Task.WhenAll(stands.Select(tag => diner.Tap(tag, 1)));
        var state = (await diner.Get($"/me/cards/{cafe.Id}")).Json;
        Assert.Equal(1, Punches(state));
        Assert.Equal(2, Rewards(state));
    }
}
