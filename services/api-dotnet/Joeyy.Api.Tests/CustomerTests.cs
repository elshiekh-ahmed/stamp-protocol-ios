using System.Text.Json;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;

namespace Joeyy.Api.Tests;

/// <summary>/v1/customer: the iPhone app's cards, which are the website's cards for the same account.</summary>
public sealed class CustomerTests(SignInFixture fixture) : IClassFixture<SignInFixture>
{
    private const string Cards = "/v1/customer/cards";
    private const string Taps = "/v1/customer/taps";

    private TestApp App => fixture.Web.App;

    /// <summary>A signed-in account, as the app's sign-in leaves it: a customers row and a token naming it.</summary>
    private async Task<string> Account()
    {
        var subject = $"apple:{Guid.NewGuid():N}";
        await fixture.Db.Execute("INSERT INTO customers (subject) VALUES ($1)", subject);
        return App.CustomerToken(subject);
    }

    /// <summary>The link an app-era chip gives the phone, with a dev tag's name and counter as its message.</summary>
    private static string Link(string tag, long counter) => $"https://try.thejoeyy.site/tagtt?picc_data={tag}.{counter}&cmac=dev";

    private async Task<JsonElement> Tap(string token, string url, TestApp? app = null)
    {
        var reply = await (app ?? App).Post(Taps, token, new { url });
        Assert.True(reply.Code == 200, reply.Body);
        return reply.Json;
    }

    private static string Outcome(JsonElement tap) => tap.GetProperty("outcome").GetString()!;
    private static int Punches(JsonElement state) => state.GetProperty("card").GetProperty("punches").GetInt32();

    [Fact]
    public async Task OnlyASignedInCustomerGetsIn()
    {
        var owner = App.PartnerToken("owner-1");
        var deleted = App.CustomerToken($"apple:{Guid.NewGuid():N}");
        foreach (var token in new[] { null, "nonsense", owner, deleted })
        {
            var cards = await App.Get(Cards, token);
            Assert.Equal(401, cards.Code);
            JsonAssert.Equal(new { error = "unauthorized", message = "Sign in again." }, cards.Json);
            Assert.Equal(401, (await App.Post(Taps, token, new { url = Link("dev-x", 1) })).Code);
            Assert.Equal(401, (await App.Post($"/v1/customer/cards/{Guid.NewGuid()}/pass", token)).Code);
        }
    }

    [Fact]
    public async Task ATapStampsTheAccountsCardAndTheCardsListShowsIt()
    {
        var cafe = await fixture.Web.Cafe(3);
        var token = await Account();
        JsonAssert.Equal(new { cards = Array.Empty<object>() }, (await App.Get(Cards, token)).Json);

        var tapped = await Tap(token, Link(cafe.Tag, 1));
        Assert.Equal("stamped", Outcome(tapped));
        Assert.Equal("account", tapped.GetProperty("identity").GetProperty("kind").GetString());
        Assert.Equal(1, Punches(tapped.GetProperty("state")));

        // The website's own spelling of the link works too.
        Assert.Equal(2, Punches((await Tap(token, $"https://try.thejoeyy.site/t?picc={cafe.Tag}.2&cmac=dev")).GetProperty("state")));

        var listed = await App.Get(Cards, token);
        Assert.Equal("no-store", listed.Header("Cache-Control"));
        var card = Assert.Single(listed.Json.GetProperty("cards").EnumerateArray());
        Assert.Equal(["business", "card", "program", "recentVisits", "rewardsAvailable"], JsonAssert.Keys(card));
        Assert.Equal(cafe.Name, card.GetProperty("business").GetProperty("name").GetString());
        Assert.Equal(2, Punches(card));

        // The third stamp fills the card and earns its reward.
        var filled = await Tap(token, Link(cafe.Tag, 3));
        Assert.Equal("completed", Outcome(filled));
        Assert.Equal("One drink", filled.GetProperty("reward").GetProperty("rewardDescription").GetString());
    }

    [Fact]
    public async Task TheSameLinkAgainNeverStampsTwice()
    {
        var cafe = await fixture.Web.Cafe(5);
        var (mine, theirs) = (await Account(), await Account());
        Assert.Equal("stamped", Outcome(await Tap(mine, Link(cafe.Tag, 7))));

        // The app's retry after a lost answer: the stamp is theirs, and there is still only one.
        var again = await Tap(mine, Link(cafe.Tag, 7));
        Assert.Equal("replayed", Outcome(again));
        Assert.True(again.GetProperty("alreadyStamped").GetBoolean());
        Assert.Equal(1, Punches(again.GetProperty("state")));

        // Someone else with the same link gets nothing.
        var stolen = await Tap(theirs, Link(cafe.Tag, 7));
        Assert.Equal("replayed", Outcome(stolen));
        Assert.False(stolen.TryGetProperty("alreadyStamped", out _));
        Assert.Equal(1L, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM punches WHERE business_id = $1", cafe.Id));
    }

    [Theory]
    [InlineData("not a link")]
    [InlineData("http://try.thejoeyy.site/tagtt?picc_data=dev-a.1&cmac=dev")]
    [InlineData("https://try.thejoeyy.site/tagtt?picc_data=dev-a.1")]
    [InlineData("https://try.thejoeyy.site/tagtt?picc_data=dev-a.1&picc_data=dev-a.2&cmac=dev")]
    [InlineData("https://try.thejoeyy.site/tagtt?e=00112233445566778899AABBCCDDEEFF")]
    public async Task ALinkThatIsNotAChipsStampsNothing(string url)
    {
        JsonAssert.Equal(new { outcome = "invalidTag" }, await Tap(await Account(), url));
    }

    [Fact]
    public async Task ABodyWithoutALinkIsRefused()
    {
        var token = await Account();
        foreach (var body in new object[] { new { }, new { url = 5 }, new { picc = "dev-a.1", cmac = "dev" } })
        {
            var reply = await App.Post(Taps, token, body);
            Assert.Equal(400, reply.Code);
            Assert.Equal("invalidBody", reply.Json.GetProperty("error").GetString());
        }
        Assert.Equal(400, (await App.Post(Taps, token)).Code);
    }

    [Fact]
    public async Task TapsAreLimitedPerAccount()
    {
        var cafe = await fixture.Web.Cafe();
        await using var app = await fixture.Web.Start(new WebServices { Tags = new StandTags(true), TapLimits = new TapLimits(perDiner: 2) });
        var token = await Account(app);
        Assert.Equal("stamped", Outcome(await Tap(token, Link(cafe.Tag, 1), app)));
        Assert.Equal("stamped", Outcome(await Tap(token, Link(cafe.Tag, 2), app)));
        var refused = await app.Post(Taps, token, new { url = Link(cafe.Tag, 3) });
        Assert.Equal(429, refused.Code);
        JsonAssert.Equal(new { error = "tooManyRequests", message = "Too many tries. Wait a bit and try again." }, refused.Json);
        Assert.InRange(int.Parse(refused.Header("Retry-After")!, System.Globalization.CultureInfo.InvariantCulture), 1, 60);
        Assert.Equal(2, await fixture.Db.Scalar<long>("SELECT count(*) FROM punches WHERE business_id = $1", cafe.Id));

        // Another account isn't held up by the first.
        Assert.Equal("stamped", Outcome(await Tap(await Account(app), Link(cafe.Tag, 4), app)));
    }

    private async Task<string> Account(TestApp app)
    {
        var subject = $"apple:{Guid.NewGuid():N}";
        await fixture.Db.Execute("INSERT INTO customers (subject) VALUES ($1)", subject);
        return app.CustomerToken(subject);
    }

    [Fact]
    public async Task ARealChipLinkIsCheckedWithTheStandKeys()
    {
        // NXP AN12196's worked example, as StandTagsTests uses it: factory (all zero) keys.
        var keys = new SunKeys(new byte[16], new byte[16]);
        await using var app = await fixture.Web.Start(new WebServices { Tags = new StandTags(false, keys), Origins = [WebFixture.Origin] });
        var cafe = await fixture.Web.Cafe(5, tag: "04DE5F1EACC040");
        var subject = $"apple:{Guid.NewGuid():N}";
        await fixture.Db.Execute("INSERT INTO customers (subject) VALUES ($1)", subject);
        var token = app.CustomerToken(subject);

        var tapped = await Tap(token, "https://try.thejoeyy.site/tagtt?picc_data=EF963FF7828658A599F3041510671E88&cmac=94EED9EE65337086", app);
        Assert.Equal("stamped", Outcome(tapped));
        Assert.Equal(cafe.Name, tapped.GetProperty("state").GetProperty("business").GetProperty("name").GetString());
        // A changed signature is not the chip's.
        JsonAssert.Equal(new { outcome = "invalidTag" }, await Tap(token, "https://try.thejoeyy.site/tagtt?picc_data=EF963FF7828658A599F3041510671E88&cmac=94EED9EE65337087", app));
    }

    [Fact]
    public void AReadCapturedFromAnAppChipPassesTheStandCheck()
    {
        // The read apps/ios/JOEYYTests/TapStoreTests.swift keeps, from a chip programmed for the app with factory keys
        // (its link has the trial programmer's extra parameter and tamper data in enc).
        const string link = "https://try.thejoeyy.site/tagtt?_____TRIAL_VERSION______NOT_FOR_PRODUCTION_____&picc_data=04B1AAAE4E989DE9B6EAB9183EA242CC&enc=96C603DCA30C128FB51E24BF1D4CA196&cmac=A8D3EDBC1FD9800A";
        var tap = CustomerEndpoints.Read(new StandTags(false, new SunKeys(new byte[16], new byte[16])), link);
        Assert.NotNull(tap);
        Assert.Matches("^04[0-9A-F]{12}$", tap.TagUid);
    }

    [Fact]
    public async Task TheWebsiteAndTheAppShareOneAccountsCards()
    {
        var (app, email) = await fixture.Start();
        await using var _ = app;
        var cafe = await fixture.Web.Cafe(5);
        var address = $"diner-{Guid.NewGuid():N}@example.com";

        // On the website: two stamps as a guest, then sign in with an emailed code.
        var browser = new TestBrowser(app);
        await browser.Tap(cafe.Tag, 1);
        await browser.Tap(cafe.Tag, 2);
        Assert.Equal(200, (await browser.Post("/email/start", new { email = address })).Code);
        Assert.Equal(200, (await browser.Post("/email/verify", new { code = email.LastCode(address) })).Code);

        // In the app: sign in to the same address, the way the app does.
        await fixture.Db.Execute("UPDATE auth_codes SET sent_at = sent_at - interval '1 minute'");
        Assert.Equal(202, (await app.Post("/v1/auth/email/start", json: new { email = address })).Code);
        var signedIn = await app.Post("/v1/auth/email/verify", json: new { role = "customer", email = address, code = email.LastCode(address) });
        Assert.True(signedIn.Code == 200, signedIn.Body);
        var token = signedIn.Json.GetProperty("accessToken").GetString()!;

        // The app sees the website's stamps, and adds one.
        var card = Assert.Single((await app.Get(Cards, token)).Json.GetProperty("cards").EnumerateArray());
        Assert.Equal(2, Punches(card));
        Assert.Equal(3, Punches((await Tap(token, Link(cafe.Tag, 3), app)).GetProperty("state")));

        // The website sees the app's stamp, and adds one more to the same card.
        var onSite = (await browser.Get($"/me/cards/{cafe.Id}")).Json;
        Assert.Equal(3, Punches(onSite));
        Assert.Equal(card.GetProperty("card").GetProperty("cardId").GetGuid(), onSite.GetProperty("card").GetProperty("cardId").GetGuid());
        Assert.Equal(4, Punches((await browser.Tap(cafe.Tag, 4)).GetProperty("state")));
        Assert.Equal(4, Punches(Assert.Single((await app.Get(Cards, token)).Json.GetProperty("cards").EnumerateArray())));
        Assert.Equal(1L, await fixture.Db.Scalar<long>("SELECT COUNT(*) FROM cards WHERE business_id = $1", cafe.Id));
    }

    [Fact]
    public async Task TheRoutesAreOffWithTheWebsiteRoutes()
    {
        await using var app = await TestApp.Start(fixture.Db.Pool, null);
        var reply = await app.Get(Cards, app.CustomerToken("apple:someone"));
        Assert.Equal(404, reply.Code);
        Assert.Equal("notFound", reply.Json.GetProperty("error").GetString());
    }

    [Fact]
    public async Task WithoutWalletThePassRouteSaysSo()
    {
        var cafe = await fixture.Web.Cafe(5);
        var token = await Account();
        var cardId = (await Tap(token, Link(cafe.Tag, 1))).GetProperty("state").GetProperty("card").GetProperty("cardId").GetGuid();
        var reply = await App.Post($"/v1/customer/cards/{cardId}/pass", token);
        Assert.Equal(503, reply.Code);
        Assert.Equal("walletUnavailable", reply.Json.GetProperty("error").GetString());
    }
}
