using System.Text.Json;
using Joeyy.Api.Tests.Support;

namespace Joeyy.Api.Tests;

/// <summary>Two published places and one business still being set up.</summary>
public sealed class PlacesFixture : IAsyncLifetime
{
    public WebFixture Web { get; } = new();
    public Guid Norema { get; private set; }
    public Guid Noemi { get; private set; }

    public async Task InitializeAsync()
    {
        await Web.InitializeAsync();
        // Names are "Cafe <subject>" from BusinessWithProgram; renamed for realistic searches.
        (Norema, _) = await Web.App.BusinessWithProgram("owner-norema", 10);
        await Web.App.Partner("owner-norema", HttpMethod.Put, "/v1/partner/business", new { name = "Norema Cafe", location = "Capitol Hill, Seattle" });
        (Noemi, _) = await Web.App.BusinessWithProgram("owner-noemi", 6);
        await Web.App.Partner("owner-noemi", HttpMethod.Put, "/v1/partner/business", new { name = "Little Norema 100%", location = "Fremont" });
        // Set up but never published: not a place yet.
        await Web.App.Partner("owner-draft", HttpMethod.Put, "/v1/partner/business", new { name = "Norema Draft", location = "Seattle" });
    }

    public Task DisposeAsync() => Web.DisposeAsync();
}

/// <summary>Ported from services/api/test/places.test.ts.</summary>
public sealed class PlacesTests(PlacesFixture f) : IClassFixture<PlacesFixture>
{
    private TestApp App => f.Web.App;

    private Task<Reply> Search(string query) => App.Get($"/v1/places?query={Uri.EscapeDataString(query)}", App.CustomerToken("diner-1"));

    private static IEnumerable<Guid> Ids(Reply reply) => reply.Json.GetProperty("places").EnumerateArray().Select(place => place.GetProperty("id").GetGuid());

    [Fact]
    public async Task AreOpenToAnyoneAndATokenMakesNoDifference()
    {
        var anonymous = await App.Get("/v1/places?query=norema");
        Assert.Equal(200, anonymous.Code);
        Assert.Equal(anonymous.Body, (await Search("norema")).Body);
        var place = await App.Get($"/v1/places/{f.Norema}");
        Assert.Equal(200, place.Code);
        Assert.Equal("Norema Cafe", place.Json.GetProperty("name").GetString());
        Assert.Null(place.Header("Cache-Control"));
    }

    [Fact]
    public async Task SearchFindsNamesCaseInsensitivelyPrefixesFirstAndSkipsUnpublishedBusinesses()
    {
        var reply = await Search("  noREMA ");
        Assert.Equal(200, reply.Code);
        var places = reply.Json.GetProperty("places");
        Assert.Equal(["Norema Cafe", "Little Norema 100%"], places.EnumerateArray().Select(place => place.GetProperty("name").GetString()));
        var first = places[0];
        Assert.Equal(["id", "clientId", "name", "location", "logoKey", "logoURL", "storePhotoKey", "storePhotoURL", "timeZone", "currentProgramVersionId", "program"], first.EnumerateObject().Select(p => p.Name));
        Assert.Equal((f.Norema, f.Norema), (first.GetProperty("id").GetGuid(), first.GetProperty("clientId").GetGuid()));
        Assert.Equal("Capitol Hill, Seattle", first.GetProperty("location").GetString());
        var program = first.GetProperty("program");
        Assert.Equal(first.GetProperty("currentProgramVersionId").GetGuid(), program.GetProperty("versionId").GetGuid());
        Assert.Equal((10, "One drink", "serif"),
            (program.GetProperty("requiredPunches").GetInt32(), program.GetProperty("rewardDescription").GetString(), program.GetProperty("theme").GetProperty("typeface").GetString()));
    }

    [Fact]
    public async Task SearchByExactClientIdInAnyCase() => Assert.Equal([f.Noemi], Ids(await Search(f.Noemi.ToString().ToUpperInvariant())));

    [Fact]
    public async Task WildcardsAreTextNotPatterns()
    {
        Assert.Equal([f.Noemi], Ids(await Search("100%")));
        Assert.Equal([f.Noemi], Ids(await Search("%")));
        Assert.Empty(Ids(await Search("_")));
    }

    [Fact]
    public async Task AnEmptyOverlongOrRepeatedQueryIsRefused()
    {
        JsonAssert.Equal(new { error = "invalidQuery", message = "Type a place's name to search." }, (await Search("   ")).Json);
        Assert.Equal(400, (await Search("")).Code);
        JsonAssert.Equal(new { error = "invalidQuery", message = "Use a shorter search." }, (await Search(new string('x', 41))).Json);
        Assert.Equal(400, (await App.Get("/v1/places?query=a&query=b")).Code);
    }

    [Fact]
    public async Task APlaceReadsWithItsLiveCardAndUnknownMalformedAndUnpublishedIdsAre404()
    {
        var reply = await App.Get($"/v1/places/{f.Norema}", App.CustomerToken("diner-1"));
        Assert.Equal(200, reply.Code);
        Assert.Equal(("Norema Cafe", 1), (reply.Json.GetProperty("name").GetString(), reply.Json.GetProperty("program").GetProperty("version").GetInt32()));
        Assert.Equal(JsonValueKind.Null, reply.Json.GetProperty("program").GetProperty("theme").GetProperty("coverURL").ValueKind);

        var draft = (await App.Partner("owner-draft", HttpMethod.Get, "/v1/partner/business")).Json.GetProperty("id").GetString();
        foreach (var id in new[] { Guid.NewGuid().ToString(), "not-an-id", draft })
        {
            var missing = await App.Get($"/v1/places/{id}");
            Assert.Equal(404, missing.Code);
            JsonAssert.Equal(new { error = "placeNotFound", message = "This place isn't on JOEYY." }, missing.Json);
        }
    }

    [Fact]
    public async Task TheListHasOnlyPlacesWithAPublishedCardAndALinkedStandNewestFirst()
    {
        async Task<List<Guid>> List()
        {
            var reply = await App.Get("/v1/places");
            Assert.Equal(200, reply.Code);
            return Ids(reply).ToList();
        }
        Assert.Empty(await List());
        var stands = new List<Guid>();
        foreach (var (owner, id) in new[] { ("owner-norema", f.Norema), ("owner-noemi", f.Noemi) })
        {
            var tag = $"dev-{Guid.NewGuid():N}";
            await f.Web.Db.Execute("INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash) VALUES ($1, 'stand', $2, 'allocated', $2)", id, tag);
            await App.Partner(owner, HttpMethod.Post, "/v1/partner/stands/pairing");
            await new TestBrowser(App).Tap(tag, 1);
            stands.Add((await App.Partner(owner, HttpMethod.Get, "/v1/partner/stands")).Json.GetProperty("stands")[0].GetProperty("standId").GetGuid());
        }
        // An allocated stand that was never linked doesn't count.
        var draft = (await App.Partner("owner-draft", HttpMethod.Get, "/v1/partner/business")).Json.GetProperty("id").GetGuid();
        await f.Web.Db.Execute("INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash) VALUES ($1, 'stand', 'draft-tag', 'allocated', 'draft-tag')", draft);
        Assert.Equal([f.Noemi, f.Norema], await List());
        // The same shape as search.
        var listed = (await App.Get("/v1/places")).Json.GetProperty("places")[1];
        Assert.Equal(((await Search("norema cafe")).Json.GetProperty("places")[0]).GetRawText(), listed.GetRawText());

        // Turning off a place's only stand takes it off the list; search still finds it.
        await App.Partner("owner-noemi", HttpMethod.Post, $"/v1/partner/stands/{stands[1]}/turn-off");
        Assert.Equal([f.Norema], await List());
        Assert.Equal([f.Noemi], Ids(await Search("little")));
    }

    [Fact]
    public async Task CorsAllowsTheWebsitesOriginsWithCredentialsOnPlaces()
    {
        var allowed = await App.Get("/v1/places", headers: new() { ["Origin"] = WebFixture.Origin });
        Assert.Equal((WebFixture.Origin, "true", "Origin"), (allowed.Header("Access-Control-Allow-Origin"), allowed.Header("Access-Control-Allow-Credentials"), allowed.Header("Vary")));

        var preflight = await App.Send(HttpMethod.Options, $"/v1/places/{f.Norema}", headers: new() { ["Origin"] = WebFixture.Origin, ["Access-Control-Request-Method"] = "GET" });
        Assert.Equal(204, preflight.Code);
        Assert.Equal(("GET, POST, PUT, DELETE", "authorization, content-type", "600"),
            (preflight.Header("Access-Control-Allow-Methods"), preflight.Header("Access-Control-Allow-Headers"), preflight.Header("Access-Control-Max-Age")));

        var stranger = await App.Get("/v1/places", headers: new() { ["Origin"] = "https://evil.example" });
        Assert.Equal((null, "Origin"), (stranger.Header("Access-Control-Allow-Origin"), stranger.Header("Vary")));
    }

    /// <summary>The website's business pages call the API at its own address, with a bearer token.</summary>
    [Theory]
    [InlineData("/v1/partner/business")]
    [InlineData("/v1/auth/refresh")]
    public async Task CorsLetsTheWebsitesBusinessPagesCallTheOwnersRoutes(string path)
    {
        Task<Reply> Preflight(string origin) => App.Send(HttpMethod.Options, path, headers: new() { ["Origin"] = origin, ["Access-Control-Request-Method"] = "POST", ["Access-Control-Request-Headers"] = "authorization,content-type" });
        var allowed = await Preflight(WebFixture.Origin);
        Assert.Equal((204, WebFixture.Origin, "authorization, content-type"), (allowed.Code, allowed.Header("Access-Control-Allow-Origin"), allowed.Header("Access-Control-Allow-Headers")));
        Assert.Null((await Preflight("https://evil.example")).Header("Access-Control-Allow-Origin"));

        // The page must be able to read a refusal too: a 401 is what makes it refresh its token.
        var refused = await App.Get("/v1/partner/business", headers: new() { ["Origin"] = WebFixture.Origin });
        Assert.Equal((401, WebFixture.Origin), (refused.Code, refused.Header("Access-Control-Allow-Origin")));
    }

    [Fact]
    public async Task WithoutTheWebsitesRoutesNoOriginIsAllowed()
    {
        await using var app = await TestApp.Start(f.Web.Db.Pool, null);
        var reply = await app.Get($"/v1/places/{f.Norema}", headers: new() { ["Origin"] = WebFixture.Origin });
        Assert.Equal((200, null, "Origin"), (reply.Code, reply.Header("Access-Control-Allow-Origin"), reply.Header("Vary")));
    }
}
