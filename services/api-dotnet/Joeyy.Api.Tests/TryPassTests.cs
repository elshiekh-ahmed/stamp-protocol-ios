using Joeyy.Api.Native;
using Joeyy.Api.Tests.Support;

namespace Joeyy.Api.Tests;

/// <summary>POST /v1/dev/places/{id}/pass: the Wallet card of a published place, with demo stamps.</summary>
public sealed class TryPassTests : IAsyncLifetime
{
    private TestDatabase db = null!;
    private TestApp app = null!;
    private NativeCard? drawn;
    private string? token;

    public async Task InitializeAsync()
    {
        db = await TestDatabase.Create();
        app = await Start(prototype: true);
    }

    private Task<TestApp> Start(bool prototype)
    {
        var store = new NativeStore(db.Pool, prototype);
        return TestApp.Start(db.Pool, new NativeServices
        {
            Store = store, FactoryTest = true, PrototypeMode = prototype, Verify = _ => throw new InvalidOperationException(),
            Wallet = new NativeWallet(store, new WalletOptions("https://native.example.test", "pass.com.example.native", (card, pass) =>
            {
                (drawn, token) = (card, pass);
                return Task.FromResult("signed"u8.ToArray());
            }, _ => Task.FromResult(false))),
        });
    }

    public async Task DisposeAsync()
    {
        await app.DisposeAsync();
        await db.DisposeAsync();
    }

    private Task<Reply> Pass(object id, object body) => app.Send(HttpMethod.Post, $"/v1/dev/places/{id}/pass", json: body);

    [Fact]
    public async Task DoesNotExistWithoutPrototypeMode()
    {
        await using var ordinary = await Start(prototype: false);
        var reply = await ordinary.Send(HttpMethod.Post, $"/v1/dev/places/{Guid.NewGuid()}/pass", json: new { stamps = 1, rewards = 0 });
        Assert.Equal((404, "notFound"), (reply.Code, reply.Error()));
    }

    [Fact]
    public async Task GivesThePublishedCardWithTheAskedForStampsAndStoresNothing()
    {
        var business = (await app.Partner("owner-try", HttpMethod.Put, "/v1/partner/business", new { name = "Corner Shop", location = "Seattle" })).Json.GetProperty("id").GetGuid();
        Assert.Equal("placeNotFound", (await Pass(business, new { stamps = 1, rewards = 0 })).Error());
        var published = await app.Partner("owner-try", HttpMethod.Post, "/v1/partner/program/versions", new
        {
            requiredPunches = 6, rewardDescription = "Free Gift",
            theme = new
            {
                lightPaper = "#C98B6B", lightInk = "#3B2417", darkPaper = "#2A1C14", darkInk = "#F4E6D8", typeface = "rounded", artwork = "rail",
                allowsMotion = true, punch = "star", mood = "light", products = new[] { "tokenStar", "tokenSun" },
            },
        });
        Assert.True(published.Code == 201, published.Body);

        var reply = await Pass(business, new { stamps = 4, rewards = 1 });
        Assert.Equal(200, reply.Code);
        Assert.Equal("application/vnd.apple.pkpass", reply.Header("Content-Type"));
        Assert.Equal("", token);
        Assert.Equal((business, "Corner Shop", 4, 6, 1, "star"), (drawn!.Id, drawn.CafeName, drawn.Stamps, drawn.Target, drawn.RewardsAvailable, drawn.Punch));
        Assert.Equal(["tokenStar", "tokenSun"], drawn.Design!.Products);
        Assert.Equal("Free Gift", drawn.Design.Reward);
        Assert.Equal(0, await db.Scalar<long>("SELECT (SELECT count(*) FROM native_cards) + (SELECT count(*) FROM native_wallet_passes) + (SELECT count(*) FROM cards)"));

        foreach (var body in new object[] { new { stamps = 7, rewards = 0 }, new { stamps = -1, rewards = 0 }, new { stamps = "4", rewards = 0 }, new { stamps = 4 } })
        {
            Assert.Equal("invalidCount", (await Pass(business, body)).Error());
        }
        Assert.Equal(404, (await Pass(Guid.NewGuid(), new { stamps = 0, rewards = 0 })).Code);
        Assert.Equal(404, (await Pass("nope", new { stamps = 0, rewards = 0 })).Code);
    }
}
