using System.Text.Json;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;

namespace Joeyy.Api.Tests;

/// <summary>The business site's stand routes and a day's activity. Ported from services/api/test/stands.test.ts.</summary>
public sealed class StandTests(WebFixture web) : IClassFixture<WebFixture>
{
    private long counter = 100;
    private TestApp App => web.App;

    private long Next() => Interlocked.Increment(ref counter);

    private Task<Reply> AsOwner(string subject, HttpMethod method, string path) => App.Partner(subject, method, path);

    private static string Outcome(JsonElement tap) => tap.GetProperty("outcome").GetString()!;

    /// <summary>A stand packed for the owner's business but not linked yet.</summary>
    private async Task<string> Allocate(string subject)
    {
        var reply = await AsOwner(subject, HttpMethod.Post, "/v1/dev/stands");
        Assert.Equal(201, reply.Code);
        return reply.Json.GetProperty("tagUid").GetString()!;
    }

    /// <summary>A fresh tap link's picc, from POST /v1/dev/taps/{tag}.</summary>
    private async Task<string> DevTapPicc(string tag)
    {
        var reply = await App.Send(HttpMethod.Post, $"/v1/dev/taps/{tag}");
        Assert.Equal(200, reply.Code);
        var next = new Uri(new Uri("http://x"), reply.Json.GetProperty("next").GetString());
        Assert.Equal("/t", next.AbsolutePath);
        var query = System.Web.HttpUtility.ParseQueryString(next.Query);
        Assert.Equal("dev", query["cmac"]);
        return query["picc"]!;
    }

    /// <summary>A business with a published card and one stand, linked by the owner's own tap.</summary>
    private async Task<(Guid BusinessId, string Tag)> BusinessWithStand(string subject, int requiredPunches = 10)
    {
        var (businessId, _) = await App.BusinessWithProgram(subject, requiredPunches);
        var tag = await Allocate(subject);
        await AsOwner(subject, HttpMethod.Post, "/v1/partner/stands/pairing");
        Assert.Equal("standLinked", Outcome(await new TestBrowser(App).Tap(tag, 1)));
        return (businessId, tag);
    }

    [Fact]
    public async Task NeedAnOwnerTokenAndABusinessAndPairingNeedsAPublishedCard()
    {
        Assert.Equal(401, (await App.Get("/v1/partner/stands")).Code);
        Assert.Equal("businessNotFound", (await AsOwner("owner-none", HttpMethod.Get, "/v1/partner/stands")).Error());
        await App.Partner("owner-draft", HttpMethod.Put, "/v1/partner/business", new { name = "Draft", location = "Seattle" });
        JsonAssert.Equal(new { stands = Array.Empty<object>(), pairing = (object?)null, request = (object?)null, paused = false }, (await AsOwner("owner-draft", HttpMethod.Get, "/v1/partner/stands")).Json);
        var refused = await AsOwner("owner-draft", HttpMethod.Post, "/v1/partner/stands/pairing");
        Assert.Equal(409, refused.Code);
        JsonAssert.Equal(new { error = "noLiveProgram", message = "Publish your card before linking a stand." }, refused.Json);
    }

    [Fact]
    public async Task AnOwnersPairingWindowLinksTheFirstTapOnTheirAllocatedStandInsteadOfStamping()
    {
        await App.BusinessWithProgram("owner-link");
        var tag = await Allocate("owner-link");
        // Allocated but not linked: not listed, and a tap stamps nothing.
        Assert.Equal(0, (await AsOwner("owner-link", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands").GetArrayLength());
        Assert.Equal("tagNotActive", Outcome(await new TestBrowser(App).Tap(tag, Next())));

        var opened = (await AsOwner("owner-link", HttpMethod.Post, "/v1/partner/stands/pairing")).Json;
        var left = DateTimeOffset.Parse(opened.GetProperty("pairing").GetProperty("expiresAt").GetString()!) - DateTimeOffset.UtcNow;
        Assert.InRange(left.TotalSeconds, 110, 120);
        var closed = (await AsOwner("owner-link", HttpMethod.Delete, "/v1/partner/stands/pairing")).Json;
        Assert.Equal(JsonValueKind.Null, closed.GetProperty("pairing").ValueKind);
        Assert.Equal("tagNotActive", Outcome(await new TestBrowser(App).Tap(tag, Next())));

        await App.Partner("owner-link", HttpMethod.Put, "/v1/partner/stands/request", new { address = "1 Pine St, Seattle" });
        await AsOwner("owner-link", HttpMethod.Post, "/v1/partner/stands/pairing");
        var owner = new TestBrowser(App);
        var linked = await owner.Tap(tag, Next());
        Assert.Equal("standLinked", Outcome(linked));
        Assert.Equal("Cafe owner-link", linked.GetProperty("business").GetProperty("name").GetString());
        // Linking makes no customer and no punch.
        Assert.Null(owner.Cookie);

        var body = (await AsOwner("owner-link", HttpMethod.Get, "/v1/partner/stands")).Json;
        Assert.Equal(JsonValueKind.Null, body.GetProperty("pairing").ValueKind);
        // The stand arrived: the request is closed and its address gone.
        Assert.Equal(JsonValueKind.Null, body.GetProperty("request").ValueKind);
        var stand = Assert.Single(body.GetProperty("stands").EnumerateArray());
        Assert.Equal(["standId", "label", "status", "linkedAt", "lastTapAt"], stand.EnumerateObject().Select(p => p.Name));
        Assert.Equal(("Counter stand", "active"), (stand.GetProperty("label").GetString(), stand.GetProperty("status").GetString()));
        Assert.True(DateTimeOffset.Parse(stand.GetProperty("linkedAt").GetString()!) > DateTimeOffset.UtcNow.AddMinutes(-1));
        Assert.NotNull(stand.GetProperty("lastTapAt").GetString());

        // From now on it stamps.
        Assert.Equal("stamped", Outcome(await new TestBrowser(App).Tap(tag, Next())));
    }

    [Fact]
    public async Task AStandAllocatedToAnotherBusinessNeverLinks()
    {
        await App.BusinessWithProgram("owner-mine");
        await App.BusinessWithProgram("owner-theirs");
        var tag = await Allocate("owner-theirs");
        await AsOwner("owner-mine", HttpMethod.Post, "/v1/partner/stands/pairing");
        Assert.Equal("tagNotActive", Outcome(await new TestBrowser(App).Tap(tag, Next())));
        var mine = (await AsOwner("owner-mine", HttpMethod.Get, "/v1/partner/stands")).Json;
        Assert.Equal(0, mine.GetProperty("stands").GetArrayLength());
        Assert.Equal(JsonValueKind.Object, mine.GetProperty("pairing").ValueKind);
        Assert.Equal(0, (await AsOwner("owner-theirs", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands").GetArrayLength());
    }

    [Fact]
    public async Task TurningAStandOffIsScopedToTheOwnersOwnStandsAndIsForGood()
    {
        var (_, tag) = await BusinessWithStand("owner-turn");
        await App.BusinessWithProgram("owner-other");
        var standId = (await AsOwner("owner-turn", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands")[0].GetProperty("standId").GetGuid();
        foreach (var id in new[] { Guid.NewGuid().ToString(), "not-an-id" })
        {
            var missing = await AsOwner("owner-turn", HttpMethod.Post, $"/v1/partner/stands/{id}/turn-off");
            Assert.Equal(404, missing.Code);
            JsonAssert.Equal(new { error = "standNotFound", message = "This stand isn't linked to your business." }, missing.Json);
        }
        Assert.Equal(404, (await AsOwner("owner-other", HttpMethod.Post, $"/v1/partner/stands/{standId}/turn-off")).Code);

        var off = await AsOwner("owner-turn", HttpMethod.Post, $"/v1/partner/stands/{standId.ToString().ToUpperInvariant()}/turn-off");
        Assert.Equal(200, off.Code);
        Assert.Equal("disabled", off.Json.GetProperty("stands")[0].GetProperty("status").GetString());
        Assert.Equal("tagDisabled", Outcome(await new TestBrowser(App).Tap(tag, Next())));
        // Turning off twice is harmless, and keeps when it was first turned off.
        Task<DateTime> Revoked() => web.Db.Scalar<DateTime>("SELECT revoked_at FROM readers WHERE id = $1", standId);
        var firstOff = await Revoked();
        Assert.Equal(200, (await AsOwner("owner-turn", HttpMethod.Post, $"/v1/partner/stands/{standId}/turn-off")).Code);
        Assert.Equal(firstOff, await Revoked());
        // It's off for good: there's no turning it back on, and a tap on it never stamps again.
        Assert.Equal(404, (await AsOwner("owner-turn", HttpMethod.Post, $"/v1/partner/stands/{standId}/turn-on")).Code);
        Assert.Equal("tagDisabled", Outcome(await new TestBrowser(App).Tap(tag, Next())));
    }

    [Fact]
    public async Task LaterStandsAreNumbered()
    {
        await BusinessWithStand("owner-many");
        await App.Partner("owner-many", HttpMethod.Put, "/v1/partner/stands/request", new { address = "1 Pine St, Seattle" });
        await AsOwner("owner-many", HttpMethod.Post, "/v1/partner/stands/pairing");
        var body = (await AsOwner("owner-many", HttpMethod.Post, "/v1/dev/stands/touch")).Json;
        Assert.Equal(["Counter stand", "Stand 2"], body.GetProperty("stands").EnumerateArray().Select(stand => stand.GetProperty("label").GetString()));
        Assert.Equal(JsonValueKind.Null, body.GetProperty("pairing").ValueKind);
        Assert.Equal(JsonValueKind.Null, body.GetProperty("request").ValueKind);
    }

    [Fact]
    public async Task AskingForAStandSavesTheAddressAndAskingAgainReplacesIt()
    {
        await App.Partner("owner-ask", HttpMethod.Put, "/v1/partner/business", new { name = "Ask", location = "Seattle" });
        Task<Reply> Ask(object body) => App.Partner("owner-ask", HttpMethod.Put, "/v1/partner/stands/request", body);
        Assert.Equal("missingAddress", (await Ask(new { address = "  " })).Error());
        Assert.Equal("missingAddress", (await Ask(new { })).Error());
        Assert.Equal("missingAddress", (await Ask(new { address = "a\0b" })).Error());
        Assert.Equal("addressTooLong", (await Ask(new { address = new string('a', 201) })).Error());

        Assert.Equal(200, (await Ask(new { address = " 1 Pine St, Seattle " })).Code);
        var again = (await Ask(new { address = "2 Pike St, Seattle" })).Json.GetProperty("request");
        Assert.Equal("2 Pike St, Seattle", again.GetProperty("address").GetString());
        Assert.True(DateTimeOffset.Parse(again.GetProperty("requestedAt").GetString()!) > DateTimeOffset.UtcNow.AddMinutes(-1));

        // Another owner never sees it.
        await App.BusinessWithProgram("owner-ask-other");
        Assert.Equal(JsonValueKind.Null, (await AsOwner("owner-ask-other", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("request").ValueKind);
        Assert.Equal(401, (await App.Send(HttpMethod.Put, "/v1/partner/stands/request", json: new { address = "x" })).Code);
    }

    [Fact]
    public async Task APausedCardStampsNothingButARewardStillWorks()
    {
        var (_, tag) = await BusinessWithStand("owner-pause", 3);
        var diner = new TestBrowser(App);
        for (var i = 0; i < 3; i++) await diner.Tap(tag, Next());

        Assert.True((await AsOwner("owner-pause", HttpMethod.Put, "/v1/partner/pause")).Json.GetProperty("paused").GetBoolean());
        var refused = await diner.Tap(tag, Next());
        Assert.Equal("tagNotActive", Outcome(refused));
        Assert.True(refused.GetProperty("paused").GetBoolean());
        var card = (await diner.Get("/me/cards")).Json.GetProperty("cards")[0];
        Assert.Equal(3, card.GetProperty("card").GetProperty("punches").GetInt32());

        var rewardId = card.GetProperty("rewardsAvailable")[0].GetProperty("rewardId").GetGuid();
        Assert.Equal(200, (await diner.Post("/redeem-intents", new { rewardId })).Code);
        Assert.Equal("redeemed", Outcome(await diner.Tap(tag, Next())));

        Assert.False((await AsOwner("owner-pause", HttpMethod.Delete, "/v1/partner/pause")).Json.GetProperty("paused").GetBoolean());
        Assert.Equal("stamped", Outcome(await diner.Tap(tag, Next())));
    }

    [Fact]
    public async Task PublishingWithoutMentioningTheWaitKeepsItAndNullClearsIt()
    {
        await App.BusinessWithProgram("owner-wait");
        async Task<JsonElement> Publish(string reward, params (string, object?)[] extra)
        {
            var body = Owners.Program(reward: reward);
            foreach (var (name, value) in extra) body[name] = value;
            var reply = await App.Partner("owner-wait", HttpMethod.Post, "/v1/partner/program/versions", body);
            Assert.True(reply.Code == 201, reply.Body);
            return reply.Json.GetProperty("minMinutesBetweenStamps");
        }
        Assert.Equal(120, (await Publish("One drink", ("minMinutesBetweenStamps", 120))).GetInt32());
        Assert.Equal(120, (await Publish("Two drinks")).GetInt32());
        Assert.Equal(JsonValueKind.Null, (await Publish("Two drinks", ("minMinutesBetweenStamps", null))).ValueKind);
    }

    [Fact]
    public async Task TheDashboardCountsPeopleWhoCameBackAnotherDayAndCardsOneStampAway()
    {
        var (businessId, tag) = await BusinessWithStand("owner-back", 3);
        await App.Partner("owner-back", HttpMethod.Put, "/v1/partner/business", new { name = "Back", location = "Seattle", timeZone = "America/Los_Angeles" });
        async Task Visits(params string[] at)
        {
            var browser = new TestBrowser(App);
            foreach (var instant in at)
            {
                await browser.Tap(tag, Next());
                await web.Db.Execute("UPDATE punches SET occurred_at = $2::timestamptz WHERE business_id = $1 AND occurred_at > now() - interval '1 minute'", businessId, instant);
            }
        }
        // Two days in UTC, but one evening in Seattle: not a return.
        await Visits("2026-11-03T23:30:00Z", "2026-11-04T01:00:00Z");
        await Visits("2026-11-03T18:00:00Z", "2026-11-05T18:00:00Z", "2026-11-06T18:00:00Z");
        await Visits("2026-11-03T18:00:00Z");
        var counts = (await AsOwner("owner-back", HttpMethod.Get, "/v1/partner/dashboard?to=2026-12-01T00:00:00Z")).Json;
        Assert.Equal((3, 1, 1), (counts.GetProperty("enrolledCardholders").GetInt32(), counts.GetProperty("returningCardholders").GetInt32(), counts.GetProperty("oneStampAway").GetInt32()));
    }

    [Fact]
    public async Task ActivityListsTheDaysStampsAndRewardsUsedNewestFirstAndNeverWho()
    {
        var (_, tag) = await BusinessWithStand("owner-activity", 3);
        var start = WebJson.Iso(DateTimeOffset.UtcNow.AddSeconds(-1));
        var diner = new TestBrowser(App);
        // Taps are saved to the millisecond; a pause between them keeps their order certain.
        async Task Tap(TestBrowser browser)
        {
            await browser.Tap(tag, Next());
            await Task.Delay(5);
        }
        for (var i = 0; i < 3; i++) await Tap(diner);
        await Tap(new TestBrowser(App));
        var rewardId = (await diner.Get("/me/cards")).Json.GetProperty("cards")[0].GetProperty("rewardsAvailable")[0].GetProperty("rewardId").GetGuid();
        Assert.Equal(200, (await diner.Post("/redeem-intents", new { rewardId })).Code);
        await Tap(diner);
        var end = WebJson.Iso(DateTimeOffset.UtcNow.AddSeconds(1));

        var reply = await AsOwner("owner-activity", HttpMethod.Get, $"/v1/partner/activity?from={start}&to={end}");
        Assert.Equal(200, reply.Code);
        var activity = reply.Json.GetProperty("activity").EnumerateArray().ToList();
        Assert.Equal([("used", (int?)null), ("first", 1), ("earned", 3), ("stamp", 2), ("first", 1)],
            activity.Select(item => (item.GetProperty("kind").GetString(), item.GetProperty("punches").ValueKind == JsonValueKind.Null ? (int?)null : item.GetProperty("punches").GetInt32())));
        foreach (var item in activity) Assert.Equal(["kind", "at", "punches"], item.EnumerateObject().Select(p => p.Name));

        // Half-open range: nothing at or after `to`, and `from` is optional.
        Assert.Equal(0, (await AsOwner("owner-activity", HttpMethod.Get, $"/v1/partner/activity?to={start}")).Json.GetProperty("activity").GetArrayLength());
        Assert.Equal(400, (await AsOwner("owner-activity", HttpMethod.Get, "/v1/partner/activity")).Code);
        Assert.Equal("invalidRange", (await AsOwner("owner-activity", HttpMethod.Get, $"/v1/partner/activity?from={end}&to={start}")).Error());
    }

    [Fact]
    public async Task ADevTapLinkAlwaysCarriesANewerCounter()
    {
        var (_, tag) = await BusinessWithStand("owner-devtap");
        var browser = new TestBrowser(App);
        Assert.Equal("stamped", Outcome((await browser.Post("/taps", new { picc = await DevTapPicc(tag), cmac = "dev" })).Json));
        var second = (await browser.Post("/taps", new { picc = await DevTapPicc(tag), cmac = "dev" })).Json;
        Assert.Equal(2, second.GetProperty("state").GetProperty("card").GetProperty("punches").GetInt32());
        var missing = await App.Send(HttpMethod.Post, "/v1/dev/taps/dev-nope");
        Assert.Equal(404, missing.Code);
        JsonAssert.Equal(new { error = "standNotFound", message = "No stand has this tag." }, missing.Json);
    }

    [Fact]
    public async Task ADevTapLinkForAPlaceUsesItsFirstWorkingStand()
    {
        var (businessId, tag) = await BusinessWithStand("owner-placetap");
        var reply = await App.Send(HttpMethod.Post, $"/v1/dev/places/{businessId}/tap");
        Assert.Equal(200, reply.Code);
        Assert.StartsWith($"/t?picc={tag}.", reply.Json.GetProperty("next").GetString());
        Assert.EndsWith("&cmac=dev", reply.Json.GetProperty("next").GetString());

        // A place with no linked stand, an unknown ID and a malformed one are all placeNotFound.
        var (draft, _) = await App.BusinessWithProgram("owner-placetap-none");
        await Allocate("owner-placetap-none");
        foreach (var id in new[] { draft.ToString(), Guid.NewGuid().ToString(), "not-an-id" })
        {
            var missing = await App.Send(HttpMethod.Post, $"/v1/dev/places/{id}/tap");
            Assert.Equal(404, missing.Code);
            Assert.Equal("placeNotFound", missing.Error());
        }
    }

    [Fact]
    public async Task AllocatingTakesARealTagUidOnceAndRefusesAnythingElse()
    {
        Assert.Equal(401, (await App.Send(HttpMethod.Post, "/v1/dev/stands")).Code);
        Assert.Equal("businessNotFound", (await AsOwner("owner-alloc-none", HttpMethod.Post, "/v1/dev/stands")).Error());

        await App.BusinessWithProgram("owner-alloc");
        Assert.Matches("^dev-[0-9a-f]{12}$", await Allocate("owner-alloc"));
        var uid = Convert.ToHexString(Guid.NewGuid().ToByteArray()[..7]);
        var real = await App.Partner("owner-alloc", HttpMethod.Post, "/v1/dev/stands", new { tagUid = uid.ToLowerInvariant() });
        Assert.Equal(201, real.Code);
        JsonAssert.Equal(new { tagUid = uid }, real.Json);
        var again = await App.Partner("owner-alloc", HttpMethod.Post, "/v1/dev/stands", new { tagUid = uid });
        Assert.Equal(409, again.Code);
        JsonAssert.Equal(new { error = "standTaken", message = "That tag is already allocated to a business." }, again.Json);
        foreach (var bad in new object?[] { "ABC", uid + "0", "Z" + uid[1..], 42, null })
        {
            var refused = await App.Partner("owner-alloc", HttpMethod.Post, "/v1/dev/stands", new { tagUid = bad });
            Assert.Equal(400, refused.Code);
            Assert.Equal("invalidTagUid", refused.Error());
        }
        // Allocated stands aren't listed until the owner links them.
        Assert.Equal(0, (await AsOwner("owner-alloc", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands").GetArrayLength());
    }

    [Fact]
    public async Task TouchNeedsAnOpenPairingWindowAndAnOwnerToken()
    {
        await App.BusinessWithProgram("owner-touch");
        var closed = await AsOwner("owner-touch", HttpMethod.Post, "/v1/dev/stands/touch");
        Assert.Equal(409, closed.Code);
        JsonAssert.Equal(new { error = "pairingClosed", message = "Start linking a stand first." }, closed.Json);
        Assert.Equal(401, (await App.Send(HttpMethod.Post, "/v1/dev/stands/touch")).Code);

        await AsOwner("owner-touch", HttpMethod.Post, "/v1/partner/stands/pairing");
        var touched = (await AsOwner("owner-touch", HttpMethod.Post, "/v1/dev/stands/touch")).Json;
        var stand = Assert.Single(touched.GetProperty("stands").EnumerateArray());
        Assert.Equal(("Counter stand", "active"), (stand.GetProperty("label").GetString(), stand.GetProperty("status").GetString()));
        Assert.Equal(JsonValueKind.Null, touched.GetProperty("pairing").ValueKind);
    }

    [Fact]
    public async Task DevRoutesDontExistUnlessAuthModeIsDev()
    {
        await using var live = await TestApp.Start(web.Db.Pool, null, settings: new Dictionary<string, string?>
        {
            ["Auth:Mode"] = "live",
            ["Auth:Issuer"] = "https://api.joeyy.example",
            ["Auth:SigningKey"] = Joeyy.Api.Auth.TokenSigner.GeneratePrivateRsaJwkJson("live-dev-routes"),
        });
        await live.BusinessWithProgram("owner-live");
        foreach (var path in new[] { "/v1/dev/stands", "/v1/dev/stands/touch", "/v1/dev/taps/dev-anything", $"/v1/dev/places/{Guid.NewGuid()}/tap" })
        {
            var reply = await live.Partner("owner-live", HttpMethod.Post, path);
            Assert.Equal(404, reply.Code);
            Assert.Equal("notFound", reply.Error());
        }
    }
}
