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

    /// <summary>A stand packed for the business but not linked yet (what POST /v1/dev/stands makes in the Node API).</summary>
    private async Task<string> Allocate(Guid businessId)
    {
        var tag = $"dev-{Guid.NewGuid():N}";
        await web.Db.Execute("INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash) VALUES ($1, 'stand', $2, 'allocated', $2)", businessId, tag);
        return tag;
    }

    /// <summary>A business with a published card and one stand, linked by the owner's own tap.</summary>
    private async Task<(Guid BusinessId, string Tag)> BusinessWithStand(string subject, int requiredPunches = 10)
    {
        var (businessId, _) = await App.BusinessWithProgram(subject, requiredPunches);
        var tag = await Allocate(businessId);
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
        JsonAssert.Equal(new { stands = Array.Empty<object>(), pairing = (object?)null }, (await AsOwner("owner-draft", HttpMethod.Get, "/v1/partner/stands")).Json);
        var refused = await AsOwner("owner-draft", HttpMethod.Post, "/v1/partner/stands/pairing");
        Assert.Equal(409, refused.Code);
        JsonAssert.Equal(new { error = "noLiveProgram", message = "Publish your card before linking a stand." }, refused.Json);
    }

    [Fact]
    public async Task AnOwnersPairingWindowLinksTheFirstTapOnTheirAllocatedStandInsteadOfStamping()
    {
        var (businessId, _) = await App.BusinessWithProgram("owner-link");
        var tag = await Allocate(businessId);
        // Allocated but not linked: not listed, and a tap stamps nothing.
        Assert.Equal(0, (await AsOwner("owner-link", HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands").GetArrayLength());
        Assert.Equal("tagNotActive", Outcome(await new TestBrowser(App).Tap(tag, Next())));

        var opened = (await AsOwner("owner-link", HttpMethod.Post, "/v1/partner/stands/pairing")).Json;
        var left = DateTimeOffset.Parse(opened.GetProperty("pairing").GetProperty("expiresAt").GetString()!) - DateTimeOffset.UtcNow;
        Assert.InRange(left.TotalSeconds, 110, 120);
        var closed = (await AsOwner("owner-link", HttpMethod.Delete, "/v1/partner/stands/pairing")).Json;
        Assert.Equal(JsonValueKind.Null, closed.GetProperty("pairing").ValueKind);
        Assert.Equal("tagNotActive", Outcome(await new TestBrowser(App).Tap(tag, Next())));

        await AsOwner("owner-link", HttpMethod.Post, "/v1/partner/stands/pairing");
        var owner = new TestBrowser(App);
        var linked = await owner.Tap(tag, Next());
        Assert.Equal("standLinked", Outcome(linked));
        Assert.Equal("Cafe owner-link", linked.GetProperty("business").GetProperty("name").GetString());
        // Linking makes no customer and no punch.
        Assert.Null(owner.Cookie);

        var body = (await AsOwner("owner-link", HttpMethod.Get, "/v1/partner/stands")).Json;
        Assert.Equal(JsonValueKind.Null, body.GetProperty("pairing").ValueKind);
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
        var (theirs, _) = await App.BusinessWithProgram("owner-theirs");
        var tag = await Allocate(theirs);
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
        var (businessId, _) = await BusinessWithStand("owner-many");
        var tag = await Allocate(businessId);
        await AsOwner("owner-many", HttpMethod.Post, "/v1/partner/stands/pairing");
        Assert.Equal("standLinked", Outcome(await new TestBrowser(App).Tap(tag, 1)));
        var body = (await AsOwner("owner-many", HttpMethod.Get, "/v1/partner/stands")).Json;
        Assert.Equal(["Counter stand", "Stand 2"], body.GetProperty("stands").EnumerateArray().Select(stand => stand.GetProperty("label").GetString()));
        Assert.Equal(JsonValueKind.Null, body.GetProperty("pairing").ValueKind);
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
}
