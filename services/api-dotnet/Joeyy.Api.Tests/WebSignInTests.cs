using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;
using Microsoft.AspNetCore.Http;

namespace Joeyy.Api.Tests;

/// <summary>Moving a browser and its guest stamps onto an account. The merge cases of services/api/test/web.test.ts, and more.</summary>
public sealed class WebSignInTests(WebFixture web) : IClassFixture<WebFixture>
{
    private static ProvenAccount NewAccount() => new($"email:{Guid.NewGuid():N}", "email", "sample@example.com");

    private async Task<WebSignInResult> SignIn(TestBrowser browser, ProvenAccount account)
    {
        var sessions = new WebSessions(web.Db.Pool, true, TimeProvider.System);
        var context = new DefaultHttpContext();
        context.Request.Headers.Cookie = $"joeyy_web={browser.Cookie}";
        var session = (await sessions.Load(context.Request))!;
        return await web.Db.Pool.Transaction(db => new WebSignIn(sessions, null, TimeProvider.System).Complete(db, session, account));
    }

    private async Task<TestBrowser> Tapped(TestCafe cafe, int from, int count)
    {
        var browser = new TestBrowser(web.App);
        for (var i = 0; i < count; i++) await browser.Tap(cafe.Tag, from + i);
        return browser;
    }

    private static string Summary(System.Text.Json.JsonElement card) =>
        $"{card.GetProperty("card").GetProperty("punches").GetInt32()} {card.GetProperty("card").GetProperty("status").GetString()}, {card.GetProperty("rewardsAvailable").GetArrayLength()} rewards";

    [Fact]
    public async Task AGuestNewToJoeyyBecomesTheAccount()
    {
        var cafe = await web.Cafe(3);
        var browser = await Tapped(cafe, 1, 2);
        var customer = await web.Db.Scalar<Guid>("SELECT customer_id FROM cards WHERE business_id = $1", cafe.Id);
        var account = NewAccount();
        var result = await SignIn(browser, account);
        Assert.Equal(new WebIdentity("account", "email", MaskedEmail: "s•••@example.com"), result.Identity);
        Assert.Equal((0, 0, 0), (result.Moved.Count, result.RestoredCards, result.RestoredRewards));
        Assert.Equal(customer, await web.Db.Scalar<Guid>("SELECT id FROM customers WHERE subject = $1", account.Subject));
        Assert.Equal("2 active, 0 rewards", Summary((await browser.Get($"/me/cards/{cafe.Id}")).Json));
    }

    /// <summary>However many stamps each side has, every one counts exactly once.</summary>
    [Fact]
    public async Task EveryStampCountsOnceWhateverEachSideHas()
    {
        const int needed = 3;
        for (var onAccount = 1; onAccount <= 7; onAccount++)
        {
            for (var asGuest = 1; asGuest <= 7; asGuest++)
            {
                var cafe = await web.Cafe(needed);
                var account = NewAccount();
                await SignIn(await Tapped(cafe, 1, onAccount), account);
                var guest = await Tapped(cafe, 100, asGuest);
                var result = await SignIn(guest, account);

                var total = onAccount + asGuest;
                var state = (await guest.Get($"/me/cards/{cafe.Id}")).Json;
                var expected = total % needed == 0 ? $"{needed} completed, {total / needed} rewards" : $"{total % needed} active, {total / needed} rewards";
                Assert.True(expected == Summary(state), $"{onAccount} + {asGuest}: expected {expected}, got {Summary(state)}");
                Assert.Equal((1, onAccount / needed), (result.RestoredCards, result.RestoredRewards));
                Assert.Equal(asGuest % needed, result.Moved.Sum(move => move.Stamps));
                Assert.Equal(total, await web.Db.Scalar<long>("SELECT COUNT(*) FROM punches WHERE business_id = $1", cafe.Id));
                // Each card's count matches its stamps, and the guest is gone.
                Assert.Equal(0, await web.Db.Scalar<long>("SELECT COUNT(*) FROM cards c WHERE business_id = $1 AND punches <> (SELECT COUNT(*) FROM punches p WHERE p.card_id = c.id)", cafe.Id));
                Assert.Equal(1, await web.Db.Scalar<long>("SELECT COUNT(DISTINCT customer_id) FROM cards WHERE business_id = $1", cafe.Id));
            }
        }
    }

    [Fact]
    public async Task CardsAtOtherCafesChangeHandsAndAnotherAccountsCardsStay()
    {
        var (shared, guestOnly) = (await web.Cafe(5), await web.Cafe(5));
        var account = NewAccount();
        var first = await Tapped(shared, 1, 1);
        await SignIn(first, account);
        var guest = await Tapped(shared, 10, 2);
        await guest.Tap(guestOnly.Tag, 1);
        await guest.Call(HttpMethod.Put, "/me/cards/order", new { businessIds = new[] { shared.Id, guestOnly.Id } });
        var result = await SignIn(guest, account);
        Assert.Equal(new[] { new MovedStamps(shared.Id, 2), new MovedStamps(guestOnly.Id, 1) }.OrderBy(move => move.Stamps), result.Moved.OrderBy(move => move.Stamps));
        // Both browsers now see one account, in the guest's order because the account had none.
        var cards = (await first.Get("/me/cards")).Json.GetProperty("cards");
        Assert.Equal([shared.Id, guestOnly.Id], cards.EnumerateArray().Select(card => card.GetProperty("business").GetProperty("id").GetGuid()));

        // Signing in to someone else's account moves the browser, never the first account's cards.
        var other = await SignIn(first, NewAccount());
        Assert.Empty(other.Moved);
        Assert.Equal(0, (await first.Get("/me/cards")).Json.GetProperty("cards").GetArrayLength());
        Assert.Equal(2, (await guest.Get("/me/cards")).Json.GetProperty("cards").GetArrayLength());
        // Signing in again to the same account changes nothing.
        var again = await SignIn(guest, account);
        Assert.Equal((0, 0), (again.Moved.Count, again.RestoredCards));
        Assert.Equal("3 active, 0 rewards", Summary((await guest.Get($"/me/cards/{shared.Id}")).Json));
    }

    [Fact]
    public async Task AnOpenRewardWindowStillWorksAfterSigningIn()
    {
        var cafe = await web.Cafe(3);
        var account = NewAccount();
        await SignIn(await Tapped(cafe, 1, 1), account);
        var guest = await Tapped(cafe, 10, 3);
        var rewardId = (await guest.Get("/me/cards")).Json.GetProperty("cards")[0].GetProperty("rewardsAvailable")[0].GetProperty("rewardId").GetGuid();
        Assert.Equal(200, (await guest.Post("/redeem-intents", new { rewardId })).Code);
        await SignIn(guest, account);
        Assert.Equal("redeemed", (await guest.Tap(cafe.Tag, 20)).GetProperty("outcome").GetString());
        Assert.Equal("1 active, 0 rewards", Summary((await guest.Get($"/me/cards/{cafe.Id}")).Json));
    }

    [Fact]
    public async Task AFailedSignInMovesNothing()
    {
        var cafe = await web.Cafe(5);
        var account = NewAccount();
        await SignIn(await Tapped(cafe, 1, 1), account);
        var guest = await Tapped(cafe, 10, 2);
        // The database refuses this method, after the stamps have moved.
        await Assert.ThrowsAsync<Npgsql.PostgresException>(() => SignIn(guest, account with { Method = "pigeon" }));
        Assert.Equal("2 active, 0 rewards", Summary((await guest.Get($"/me/cards/{cafe.Id}")).Json));
    }
}
