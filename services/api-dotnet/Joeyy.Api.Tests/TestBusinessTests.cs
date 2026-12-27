using Joeyy.Api.Auth;
using Joeyy.Api.Native;
using Joeyy.Api.Tests.Support;

namespace Joeyy.Api.Tests;

/// <summary>The JOEYY Dev app's test businesses: made from just a name, published, found only when asked for, deleted.</summary>
public sealed class TestBusinessTests(PartnerFixture f) : IClassFixture<PartnerFixture>
{
    private TestApp App => f.App;

    private sealed record Made(Guid Id, string Token, string RefreshToken);

    private async Task<Made> Create(string name)
    {
        var reply = await App.Post("/v1/dev/businesses", json: new { name });
        Assert.True(reply.Code == 201, reply.Body);
        var session = reply.Json.GetProperty("session");
        return new Made(reply.Json.GetProperty("business").GetProperty("id").GetGuid(),
            session.GetProperty("accessToken").GetString()!, session.GetProperty("refreshToken").GetString()!);
    }

    private async Task Publish(Made made)
    {
        var reply = await App.Post("/v1/partner/program/versions", made.Token, Owners.Program(5, "Free latte"));
        Assert.True(reply.Code == 201, reply.Body);
    }

    private async Task<Guid[]> Search(string query, string extra = "&includeTest=1") =>
        [.. (await App.Get($"/v1/places?query={Uri.EscapeDataString(query)}{extra}")).Json.GetProperty("places").EnumerateArray().Select(place => place.GetProperty("id").GetGuid())];

    [Fact]
    public async Task ANameIsEnoughAndTheSessionWorksOnThePartnerRoutes()
    {
        var reply = await App.Post("/v1/dev/businesses", json: new { name = "  Otter Cafe " });
        Assert.Equal(201, reply.Code);
        Assert.Equal("no-store", reply.Header("Cache-Control"));
        var business = reply.Json.GetProperty("business");
        Assert.Equal(("Otter Cafe", "", "UTC"),
            (business.GetProperty("name").GetString(), business.GetProperty("location").GetString(), business.GetProperty("timeZone").GetString()));

        var session = reply.Json.GetProperty("session");
        var mine = await App.Get("/v1/partner/business", session.GetProperty("accessToken").GetString());
        Assert.Equal(business.GetRawText(), mine.Body);
        var refreshed = await App.Post("/v1/auth/refresh", json: new { refreshToken = session.GetProperty("refreshToken").GetString() });
        Assert.Equal(200, refreshed.Code);
        Assert.Equal(mine.Body, (await App.Get("/v1/partner/business", refreshed.Json.GetProperty("accessToken").GetString())).Body);
    }

    [Fact]
    public async Task EachBusinessHasItsOwnCardEvenWithTheSameName()
    {
        var (first, second) = (await Create("Twin Cafe"), await Create("Twin Cafe"));
        Assert.NotEqual(first.Id, second.Id);
        await Publish(first);
        Assert.Equal([first.Id], await Search("twin"));
        Assert.Equal("programNotFound", (await App.Get("/v1/partner/program", second.Token)).Error());
    }

    [Theory]
    [InlineData("""{"name":"   "}""", "missingName")]
    [InlineData("""{}""", "missingName")]
    [InlineData("""[]""", "invalidBody")]
    [InlineData("""{"name":"Cafe","timeZone":"Mars"}""", "invalidTimeZone")]
    [InlineData("""{"name":"Cafe","logoKey":"businesses/x"}""", "unknownImage")]
    public async Task UsesTheSameRulesAsARealBusiness(string body, string error)
    {
        var reply = await App.Send(HttpMethod.Post, "/v1/dev/businesses", rawBody: body);
        Assert.Equal((400, error), (reply.Code, reply.Error()));
    }

    [Fact]
    public async Task PlacesShowsThemOnlyWhenAsked()
    {
        var made = await Create("Walrus Cafe");
        Assert.Empty(await Search("walrus"));
        await Publish(made);
        await f.Db.Execute(
            """
            INSERT INTO readers (business_id, kind, tag_uid, status, credential_hash, activated_at)
            VALUES ($1, 'stand', 'dev-walrus', 'active', 'dev-walrus', now())
            """, made.Id);

        async Task<bool> Listed(string extra) =>
            (await App.Get($"/v1/places{extra}")).Json.GetProperty("places").EnumerateArray().Any(place => place.GetProperty("id").GetGuid() == made.Id);

        Assert.Equal([made.Id], await Search("walrus"));
        Assert.Equal([made.Id], await Search(made.Id.ToString()));
        Assert.True(await Listed("?includeTest=1"));
        Assert.Equal(200, (await App.Get($"/v1/places/{made.Id}?includeTest=1")).Code);

        foreach (var extra in new[] { "", "&includeTest=0", "&includeTest=true" })
        {
            Assert.Empty(await Search("walrus", extra));
            Assert.Empty(await Search(made.Id.ToString(), extra));
        }
        Assert.False(await Listed(""));
        Assert.Equal(404, (await App.Get($"/v1/places/{made.Id}")).Code);
    }

    [Fact]
    public async Task DeletingRemovesTheBusinessItsCardsAndItsSession()
    {
        var made = await Create("Heron Cafe");
        await Publish(made);
        var cover = await App.SendBytes("/v1/partner/images?kind=cover", made.Token, Pictures.Make(SkiaSharp.SKEncodedImageFormat.Jpeg), "image/jpeg");
        Assert.True(cover.Code == 201, cover.Body);
        var withCover = await App.Post("/v1/partner/program/versions", made.Token,
            Owners.Program(5, "Free latte", Owners.Theme(("coverKey", cover.Json.GetProperty("key").GetString()))));
        Assert.True(withCover.Code == 201, withCover.Body);
        var version = withCover.Json.GetProperty("versionId").GetGuid();
        // A customer with a full card and its reward, so every table that points at the business has a row.
        var customer = await Owners.Customer(f.Db, "heron-diner");
        var card = await Owners.Card(f.Db, made.Id, customer, version, 5, "completed", "2026-12-01T00:00:00Z");
        var reader = await f.Db.Scalar<Guid>("INSERT INTO readers (business_id, credential_hash) VALUES ($1, 'heron') RETURNING id", made.Id);
        await f.Db.Execute("INSERT INTO punches (business_id, card_id, event_id, occurred_at, reader_id) VALUES ($1, $2, 'heron-1', now(), $3)", made.Id, card, reader);
        await f.Db.Execute("INSERT INTO rewards (business_id, card_id, customer_id, earned_at) VALUES ($1, $2, $3, now())", made.Id, card, customer);

        Assert.Equal(204, (await App.Delete("/v1/dev/businesses/current", made.Token)).Code);
        Assert.Empty(await Search("heron"));
        Assert.Equal(0L, await f.Db.Scalar<long>("SELECT COUNT(*) FROM cards WHERE business_id = $1", made.Id));
        Assert.Equal(401, (await App.Post("/v1/auth/refresh", json: new { refreshToken = made.RefreshToken })).Code);
        // Deleting again changes nothing, so the app can safely retry.
        Assert.Equal(204, (await App.Delete("/v1/dev/businesses/current", made.Token)).Code);
    }

    [Fact]
    public async Task ARealBusinessCannotBeDeletedHere()
    {
        var (id, _) = await App.BusinessWithProgram("email:real-owner");
        var reply = await App.Delete("/v1/dev/businesses/current", App.PartnerToken("email:real-owner"));
        Assert.Equal((403, "notATestBusiness"), (reply.Code, reply.Error()));
        Assert.Equal(200, (await App.Get($"/v1/places/{id}")).Code);
        Assert.Equal(401, (await App.Delete("/v1/dev/businesses/current")).Code);
        Assert.Equal(401, (await App.Delete("/v1/dev/businesses/current", App.CustomerToken("test:diner"))).Code);
    }

    [Fact]
    public async Task IsLimitedPerClientAddress()
    {
        await using var app = await TestApp.Start(f.Db.Pool, null);
        // Refused for having no name, but still counted.
        for (var i = 0; i < SignInEndpoints.PostsPerIpPerHour; i++)
        {
            Assert.Equal(400, (await app.From("203.0.113.7", "POST", "/v1/dev/businesses", "{}")).Status);
        }
        var limited = await app.From("203.0.113.7", "POST", "/v1/dev/businesses", "{}");
        Assert.Equal(429, limited.Status);
        Assert.Contains("tooManyRequests", limited.Body, StringComparison.Ordinal);
        Assert.Equal(400, (await app.From("203.0.113.8", "POST", "/v1/dev/businesses", "{}")).Status);
    }
}

/// <summary>Which servers have the routes: guest (prototype) mode or AUTH_MODE=dev, and nothing else.</summary>
public sealed class TestBusinessModeTests(PrototypeFixture f) : IClassFixture<PrototypeFixture>
{
    /// <summary>
    /// Real sign-in, as on the hosted servers. Each app has its own key ID: the token library caches signers by it for
    /// the whole process, so a shared one would outlive the first app and fail in the second.
    /// </summary>
    private Task<TestApp> Live(NativeServices? native) => TestApp.Start(f.Db.Pool, native, settings: new Dictionary<string, string?>
    {
        ["Auth:Mode"] = "live", ["AUTH_ISSUER"] = "https://issuer.example.test", ["AUTH_SIGNING_KEY"] = TokenSigner.GeneratePrivateRsaJwkJson($"test-{Guid.NewGuid()}"),
        ["SIGN_IN_METHODS"] = "google", ["GOOGLE_CLIENT_IDS"] = "test.apps.googleusercontent.com",
    });

    [Fact]
    public async Task TheHostedDevServerHasThem()
    {
        await using var app = await Live(f.Services);
        Assert.Equal(201, (await app.Post("/v1/dev/businesses", json: new { name = "Hosted Cafe" })).Code);
        // The rest of /v1/dev stays off there.
        Assert.Equal(404, (await app.Post($"/v1/dev/places/{Guid.NewGuid()}/tap")).Code);
    }

    [Fact]
    public async Task AServerWithoutGuestModeDoesNotAndIgnoresIncludeTest()
    {
        await using var dev = await Live(f.Services);
        var made = (await dev.Post("/v1/dev/businesses", json: new { name = "Badger Cafe" })).Json;
        var token = made.GetProperty("session").GetProperty("accessToken").GetString();
        Assert.Equal(201, (await dev.Post("/v1/partner/program/versions", token, Owners.Program())).Code);
        Assert.Equal(1, (await dev.Get("/v1/places?query=badger&includeTest=1")).Json.GetProperty("places").GetArrayLength());

        foreach (var native in new[] { null, f.Services with { PrototypeMode = false } })
        {
            await using var app = await Live(native);
            Assert.Equal(404, (await app.Post("/v1/dev/businesses", json: new { name = "Nope" })).Code);
            Assert.Equal(404, (await app.Delete("/v1/dev/businesses/current", token)).Code);
            Assert.Equal(0, (await app.Get("/v1/places?query=badger&includeTest=1")).Json.GetProperty("places").GetArrayLength());
        }
    }
}
