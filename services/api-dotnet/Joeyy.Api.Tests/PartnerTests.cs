using System.Text.Json;
using Joeyy.Api.Tests.Support;
using SkiaSharp;

namespace Joeyy.Api.Tests;

public sealed class PartnerFixture : IAsyncLifetime
{
    public TestDatabase Db { get; private set; } = null!;
    public TestApp App { get; private set; } = null!;

    public async Task InitializeAsync()
    {
        Db = await TestDatabase.Create();
        App = await TestApp.Start(Db.Pool, null);
    }

    public async Task DisposeAsync()
    {
        await App.DisposeAsync();
        await Db.DisposeAsync();
    }
}

/// <summary>Helpers shared by the partner, stand and place tests, like services/api/test/helpers.ts.</summary>
public static class Owners
{
    public static Dictionary<string, object?> Theme(params (string Name, object? Value)[] changes)
    {
        var theme = new Dictionary<string, object?>
        {
            ["lightPaper"] = "#F7EFD9", ["lightInk"] = "#2F241E", ["darkPaper"] = "#2F241E", ["darkInk"] = "#F7EFD9",
            ["typeface"] = "serif", ["artwork"] = "cloud", ["allowsMotion"] = true,
        };
        foreach (var (name, value) in changes) theme[name] = value;
        return theme;
    }

    public static Dictionary<string, object?> Program(int requiredPunches = 10, string reward = "One drink", Dictionary<string, object?>? theme = null) =>
        new() { ["requiredPunches"] = requiredPunches, ["rewardDescription"] = reward, ["theme"] = theme ?? Theme() };

    public static string Error(this Reply reply) => reply.Json.GetProperty("error").GetString()!;

    /// <summary>A business named "Cafe {subject}" with a published v1, made through the partner routes.</summary>
    public static async Task<(Guid BusinessId, Guid VersionId)> BusinessWithProgram(this TestApp app, string subject, int requiredPunches = 10)
    {
        var business = await app.Partner(subject, HttpMethod.Put, "/v1/partner/business", new { name = $"Cafe {subject}", location = "Seattle" });
        var version = await app.Partner(subject, HttpMethod.Post, "/v1/partner/program/versions", Program(requiredPunches));
        Assert.True(version.Code == 201, version.Body);
        return (business.Json.GetProperty("id").GetGuid(), version.Json.GetProperty("versionId").GetGuid());
    }

    public static async Task<string> Upload(this TestApp app, string subject, string kind, SKEncodedImageFormat format = SKEncodedImageFormat.Png)
    {
        var reply = await PartnerImageTests.Upload(app, subject, kind, Pictures.Make(format), format == SKEncodedImageFormat.Png ? "image/png" : "image/jpeg");
        Assert.True(reply.Code == 201, reply.Body);
        return reply.Json.GetProperty("key").GetString()!;
    }

    public static async Task<Guid> Customer(TestDatabase db, string subject) => await db.Scalar<Guid>("INSERT INTO customers (subject) VALUES ($1) RETURNING id", subject);

    public static async Task<Guid> Card(TestDatabase db, Guid businessId, Guid customerId, Guid versionId, int punches, string status = "active", string? completedAt = null) =>
        await db.Scalar<Guid>(
            """
            INSERT INTO cards (business_id, customer_id, program_version_id, punches, status, completed_at)
            VALUES ($1, $2, $3, $4, $5, $6::timestamptz) RETURNING id
            """, businessId, customerId, versionId, punches, status, completedAt);
}

/// <summary>The owner's business, card and dashboard routes. Ported from services/api/test/partner.test.ts and images.test.ts.</summary>
public sealed class PartnerTests(PartnerFixture f) : IClassFixture<PartnerFixture>
{
    private TestApp App => f.App;

    private Task<Reply> AsOwner(string subject, HttpMethod method, string path, object? json = null) => App.Partner(subject, method, path, json);

    [Fact]
    public async Task RejectsMissingMalformedAndCustomerTokens()
    {
        foreach (var authorization in new[] { null, "Bearer not-a-jwt", "Basic abc", $"Bearer {App.CustomerToken("owner-auth")}" })
        {
            var headers = authorization is null ? null : new Dictionary<string, string> { ["Authorization"] = authorization };
            var reply = await App.Get("/v1/partner/business", headers: headers);
            Assert.Equal(401, reply.Code);
            JsonAssert.Equal(new { error = "unauthorized", message = "Sign in again." }, reply.Json);
        }
    }

    [Fact]
    public async Task BusinessIs404BeforeSetupCreatedByPutThenUpdatedInPlace()
    {
        JsonAssert.Equal(new { error = "businessNotFound", message = "Set up your business first." }, (await AsOwner("owner-a", HttpMethod.Get, "/v1/partner/business")).Json);

        var created = await AsOwner("owner-a", HttpMethod.Put, "/v1/partner/business", new { name = "  Norema Cafe ", location = "Capitol Hill, Seattle", timeZone = "America/Los_Angeles" });
        Assert.Equal(201, created.Code);
        var id = created.Json.GetProperty("id").GetGuid();
        JsonAssert.Equal(new
        {
            id, clientId = id, name = "Norema Cafe", location = "Capitol Hill, Seattle", logoKey = (string?)null, logoURL = (string?)null, storePhotoKey = (string?)null, storePhotoURL = (string?)null,
            timeZone = "America/Los_Angeles", currentProgramVersionId = (Guid?)null,
        }, created.Json);
        Assert.Equal(["id", "clientId", "name", "location", "logoKey", "logoURL", "storePhotoKey", "storePhotoURL", "timeZone", "currentProgramVersionId"], created.Json.EnumerateObject().Select(p => p.Name));

        var updated = await AsOwner("owner-a", HttpMethod.Put, "/v1/partner/business", new { name = "Norema" });
        Assert.Equal(200, updated.Code);
        Assert.Equal(id, updated.Json.GetProperty("id").GetGuid());
        Assert.Equal(("", "UTC"), (updated.Json.GetProperty("location").GetString(), updated.Json.GetProperty("timeZone").GetString()));
        Assert.Equal(updated.Body, (await AsOwner("owner-a", HttpMethod.Get, "/v1/partner/business")).Body);
    }

    [Fact]
    public async Task IgnoresAClientSentBusinessIdAndScopesEveryOwnerToTheirOwnBusiness()
    {
        var a = (await AsOwner("owner-b1", HttpMethod.Put, "/v1/partner/business", new { name = "B1" })).Json.GetProperty("id").GetGuid();
        var b = await AsOwner("owner-b2", HttpMethod.Put, "/v1/partner/business", new { name = "B2", id = a, businessId = a });
        Assert.NotEqual(a, b.Json.GetProperty("id").GetGuid());
        Assert.Equal("B1", (await AsOwner("owner-b1", HttpMethod.Get, "/v1/partner/business")).Json.GetProperty("name").GetString());
    }

    [Fact]
    public async Task ValidatesTheBusinessAndTheBody()
    {
        var tooLong = await AsOwner("owner-c", HttpMethod.Put, "/v1/partner/business", new { name = new string('x', 41) });
        Assert.Equal(400, tooLong.Code);
        JsonAssert.Equal(new { error = "nameTooLong", message = "Use 40 characters or fewer for the business name." }, tooLong.Json);
        var token = App.PartnerToken("owner-c");
        foreach (var (raw, type, status, message) in new[]
        {
            ("{", "application/json", 400, "The request body couldn't be read."),
            ("", "application/json", 400, "The request body couldn't be read."),
            ("<a/>", "application/xml", 415, "The request body couldn't be read."),
            ("hello", "text/plain", 400, "Send a JSON object."),
            ("[1]", "application/json", 400, "Send a JSON object."),
        })
        {
            var reply = await App.Send(HttpMethod.Put, "/v1/partner/business", token, rawBody: raw, contentType: type);
            Assert.Equal(status, reply.Code);
            JsonAssert.Equal(new { error = "invalidBody", message }, reply.Json);
        }
        Assert.Equal(404, (await AsOwner("owner-c", HttpMethod.Get, "/v1/partner/business")).Code);
    }

    [Fact]
    public async Task PublishingNeedsABusiness()
    {
        var reply = await AsOwner("owner-none", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program());
        Assert.Equal((404, "businessNotFound"), (reply.Code, reply.Error()));
    }

    [Fact]
    public async Task PublishesImmutableVersionsRejectsUnchangedSettingsAndMovesTheLivePointer()
    {
        await AsOwner("owner-p", HttpMethod.Put, "/v1/partner/business", new { name = "Publisher" });
        JsonAssert.Equal(new { error = "programNotFound", message = "Publish your card first." }, (await AsOwner("owner-p", HttpMethod.Get, "/v1/partner/program")).Json);

        var draft = Owners.Program(10, "One handcrafted drink");
        var v1 = await AsOwner("owner-p", HttpMethod.Post, "/v1/partner/program/versions", draft);
        Assert.Equal(201, v1.Code);
        Assert.Equal(1, v1.Json.GetProperty("version").GetInt32());
        Assert.Equal(["versionId", "version", "requiredPunches", "rewardDescription", "theme", "publishedAt", "minMinutesBetweenStamps"], v1.Json.EnumerateObject().Select(p => p.Name));
        JsonAssert.Equal(Owners.Theme(("coverKey", null), ("coverURL", null)), v1.Json.GetProperty("theme"));
        Assert.Equal(JsonValueKind.Null, v1.Json.GetProperty("minMinutesBetweenStamps").ValueKind);
        Assert.Matches(@"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$", v1.Json.GetProperty("publishedAt").GetString());

        var same = await AsOwner("owner-p", HttpMethod.Post, "/v1/partner/program/versions",
            Owners.Program(10, "  One handcrafted drink ", Owners.Theme(("lightPaper", "#f7efd9"))));
        Assert.Equal(409, same.Code);
        JsonAssert.Equal(new { error = "unchangedProgram", message = "This matches the published card. Make a change before publishing." }, same.Json);

        var badTheme = await AsOwner("owner-p", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(theme: Owners.Theme(("lightInk", "#EFEFEF"))));
        Assert.Equal((400, "invalidTheme"), (badTheme.Code, badTheme.Error()));

        var v2 = await AsOwner("owner-p", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(8, "One handcrafted drink"));
        Assert.Equal(2, v2.Json.GetProperty("version").GetInt32());
        var v2Id = v2.Json.GetProperty("versionId").GetGuid();
        Assert.Equal(v2Id, (await AsOwner("owner-p", HttpMethod.Get, "/v1/partner/program")).Json.GetProperty("versionId").GetGuid());
        Assert.Equal(v2Id, (await AsOwner("owner-p", HttpMethod.Get, "/v1/partner/business")).Json.GetProperty("currentProgramVersionId").GetGuid());

        var error = await Assert.ThrowsAsync<Npgsql.PostgresException>(() =>
            f.Db.Execute("UPDATE program_versions SET required_punches = 5 WHERE id = $1", v1.Json.GetProperty("versionId").GetGuid()));
        Assert.Contains("immutable", error.Message);
    }

    [Fact]
    public async Task VersionUsageAndPublishImpactFollowTheRolloverRules()
    {
        var (businessId, v1) = await App.BusinessWithProgram("owner-u");
        var (alice, bob, cara) = (await Owners.Customer(f.Db, "u-alice"), await Owners.Customer(f.Db, "u-bob"), await Owners.Customer(f.Db, "u-cara"));
        // Alice: card A has 4 punches. Bob: a fresh card. Cara: a completed card.
        var cardA = await Owners.Card(f.Db, businessId, alice, v1, 4);
        var cardB = await Owners.Card(f.Db, businessId, bob, v1, 0);
        await Owners.Card(f.Db, businessId, cara, v1, 10, "completed", "2026-11-01T00:00:00Z");

        JsonAssert.Equal(new { keepRules = 1, switchToNew = 1 }, (await AsOwner("owner-u", HttpMethod.Get, "/v1/partner/program/publish-impact")).Json);

        var v2 = (await AsOwner("owner-u", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(8))).Json.GetProperty("versionId").GetGuid();
        Assert.Equal(v1, await f.Db.Scalar<Guid>("SELECT program_version_id FROM cards WHERE id = $1", cardA));
        Assert.Equal(v2, await f.Db.Scalar<Guid>("SELECT program_version_id FROM cards WHERE id = $1", cardB));

        var versions = (await AsOwner("owner-u", HttpMethod.Get, "/v1/partner/program/versions")).Json.GetProperty("versions");
        Assert.Equal([2, 1], versions.EnumerateArray().Select(v => v.GetProperty("version").GetInt32()));
        JsonAssert.Equal(new { status = "live", inProgress = 1, completed = 0 }, versions[0].GetProperty("usage"));
        JsonAssert.Equal(new { status = "finishing", inProgress = 1, completed = 1 }, versions[1].GetProperty("usage"));

        // A version with no cards left in progress is retired.
        await AsOwner("owner-u", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(9));
        Assert.Equal("retired", (await AsOwner("owner-u", HttpMethod.Get, "/v1/partner/program/versions")).Json.GetProperty("versions")[1].GetProperty("usage").GetProperty("status").GetString());
    }

    [Fact]
    public async Task DashboardCountsUniqueEnrollmentHalfOpenRangesAndAllTimeWaitingRewards()
    {
        var (businessId, versionId) = await App.BusinessWithProgram("owner-d", 3);
        var reader = await f.Db.Scalar<Guid>("INSERT INTO readers (business_id, credential_hash) VALUES ($1, $2) RETURNING id", businessId, Guid.NewGuid().ToString());
        var (erin, finn) = (await Owners.Customer(f.Db, "d-erin"), await Owners.Customer(f.Db, "d-finn"));

        // Erin filled two cards (rewards stack) and is on her third. Finn filled one and redeemed it.
        var e1 = await Owners.Card(f.Db, businessId, erin, versionId, 3, "completed", "2026-11-02T10:00:00Z");
        var e2 = await Owners.Card(f.Db, businessId, erin, versionId, 3, "completed", "2026-11-05T10:00:00Z");
        await Owners.Card(f.Db, businessId, erin, versionId, 1);
        var f1 = await Owners.Card(f.Db, businessId, finn, versionId, 3, "completed", "2026-11-03T10:00:00Z");
        foreach (var at in new[] { "2026-11-01T00:00:00Z", "2026-11-04T23:59:59Z", "2026-11-05T00:00:00Z", "2026-11-06T12:00:00Z" })
        {
            await f.Db.Execute("INSERT INTO punches (business_id, card_id, reader_id, event_id, occurred_at) VALUES ($1, $2, $3, $4, $5::timestamptz)", businessId, e1, reader, Guid.NewGuid().ToString(), at);
        }
        const string reward = "INSERT INTO rewards (business_id, card_id, customer_id, earned_at, redeemed_at) VALUES ($1, $2, $3, $4::timestamptz, $5::timestamptz)";
        await f.Db.Execute(reward, businessId, e1, erin, "2026-11-02T10:00:00Z", null);
        await f.Db.Execute(reward, businessId, e2, erin, "2026-11-05T10:00:00Z", null);
        await f.Db.Execute(reward, businessId, f1, finn, "2026-11-03T10:00:00Z", "2026-11-04T09:00:00Z");

        var range = await AsOwner("owner-d", HttpMethod.Get, "/v1/partner/dashboard?from=2026-11-01T00:00:00Z&to=2026-11-05T00:00:00Z");
        // The punch at exactly `to` is excluded.
        JsonAssert.Equal(new { enrolledCardholders = 2, punches = 2, rewardsEarned = 2, rewardsRedeemed = 1, rewardsWaiting = 2, customersWithStackedRewards = 1, returningCardholders = 1, oneStampAway = 0 }, range.Json);
        Assert.Equal(["enrolledCardholders", "punches", "rewardsEarned", "rewardsRedeemed", "rewardsWaiting", "customersWithStackedRewards", "returningCardholders", "oneStampAway"], range.Json.EnumerateObject().Select(p => p.Name));

        var allTime = (await AsOwner("owner-d", HttpMethod.Get, "/v1/partner/dashboard?to=2026-12-01T00:00:00-08:00")).Json;
        Assert.Equal((4, 3), (allTime.GetProperty("punches").GetInt32(), allTime.GetProperty("rewardsEarned").GetInt32()));
        // JavaScript's rules: 31 November rolls into 1 December, 24:00 is the next midnight, and digits past
        // milliseconds are dropped.
        async Task<int> Punches(string query) => (await AsOwner("owner-d", HttpMethod.Get, $"/v1/partner/dashboard?{query}")).Json.GetProperty("punches").GetInt32();
        Assert.Equal(4, await Punches("to=2026-11-31T00:00Z"));
        Assert.Equal(3, await Punches("to=2026-11-05T24:00Z"));
        Assert.Equal(2, await Punches("from=2026-10-31T24:00Z&to=2026-11-05T00:00:00.000999Z"));
        Assert.Equal(4, await Punches("from=0000-01-01T00:00Z&to=9999-12-31T23:59:59.999-23:59"));

        foreach (var (query, message) in new[]
        {
            ("", "to must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z."),
            ("?to=2026-11-05", "to must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z."),
            ("?to=x&to=y", "to must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z."),
            ("?to=2026-13-01T00:00Z", "to is not a valid date."),
            ("?to=2026-11-01T24:00:01Z", "to is not a valid date."),
            ("?from=2026-11-05T00:00:00Z&to=2026-11-01T00:00:00Z", "from must not be after to."),
            ("?from=&to=2026-11-01T00:00:00Z", "from must be an ISO 8601 instant, such as 2026-11-09T08:00:00Z."),
        })
        {
            var reply = await AsOwner("owner-d", HttpMethod.Get, $"/v1/partner/dashboard{query}");
            Assert.Equal(400, reply.Code);
            JsonAssert.Equal(new { error = "invalidRange", message }, reply.Json);
        }

        // Another owner sees none of this business's activity.
        await App.BusinessWithProgram("owner-d2");
        var other = (await AsOwner("owner-d2", HttpMethod.Get, "/v1/partner/dashboard?to=2026-12-01T00:00:00Z")).Json;
        Assert.Equal((0, 0), (other.GetProperty("enrolledCardholders").GetInt32(), other.GetProperty("rewardsWaiting").GetInt32()));
    }

    [Fact]
    public async Task NotificationsPageNewestFirstWithAnExactCursor()
    {
        var (businessId, _) = await App.BusinessWithProgram("owner-n");
        await f.Db.Execute(
            """
            INSERT INTO notifications (business_id, kind, payload, created_at)
            SELECT $1, CASE WHEN i % 2 = 0 THEN 'reward.waiting' ELSE 'card.rolledOver' END,
                   jsonb_build_object('n', i), timestamptz '2026-11-09 18:00:00.000001+00' + i * interval '1 microsecond'
            FROM generate_series(1, 5) AS i
            """, businessId);
        var seen = new List<int>();
        string? cursor = null;
        do
        {
            var page = (await AsOwner("owner-n", HttpMethod.Get, $"/v1/partner/notifications?limit=2{(cursor is null ? "" : $"&after={cursor}")}")).Json;
            seen.AddRange(page.GetProperty("notifications").EnumerateArray().Select(n => n.GetProperty("payload").GetProperty("n").GetInt32()));
            cursor = page.GetProperty("nextCursor").GetString();
        } while (cursor is not null);
        Assert.Equal([5, 4, 3, 2, 1], seen);

        var first = (await AsOwner("owner-n", HttpMethod.Get, "/v1/partner/notifications?limit= 1 ")).Json.GetProperty("notifications")[0];
        Assert.Equal(["id", "kind", "payload", "createdAt", "readAt"], first.EnumerateObject().Select(p => p.Name));
        Assert.Equal(("card.rolledOver", "2026-11-09T18:00:00.000Z"), (first.GetProperty("kind").GetString(), first.GetProperty("createdAt").GetString()));
        Assert.Equal(JsonValueKind.Null, first.GetProperty("readAt").ValueKind);
        // Like JavaScript's Number(): hexadecimal and exponents count.
        Assert.Equal(5, (await AsOwner("owner-n", HttpMethod.Get, "/v1/partner/notifications?limit=0x10")).Json.GetProperty("notifications").GetArrayLength());

        foreach (var query in new[] { "?limit=0", "?limit=101", "?limit=2.5", "?limit=abc", "?limit=", "?limit=1&limit=2" })
        {
            JsonAssert.Equal(new { error = "invalidLimit", message = "limit must be 1 to 100." }, (await AsOwner("owner-n", HttpMethod.Get, $"/v1/partner/notifications{query}")).Json);
        }
        foreach (var query in new[] { "?after=garbage", "?after=" })
        {
            var reply = await AsOwner("owner-n", HttpMethod.Get, $"/v1/partner/notifications{query}");
            Assert.Equal((400, "invalidCursor"), (reply.Code, reply.Error()));
        }
        Assert.Equal(201, (await AsOwner("owner-n2", HttpMethod.Put, "/v1/partner/business", new { name = "Other" })).Code);
        JsonAssert.Equal(new { notifications = Array.Empty<object>(), nextCursor = (string?)null }, (await AsOwner("owner-n2", HttpMethod.Get, "/v1/partner/notifications")).Json);
    }

    [Fact]
    public async Task LogoIsSetKeptReplacedAndRemovedThroughPutBusiness()
    {
        await App.BusinessWithProgram("logo-owner");
        var first = await App.Upload("logo-owner", "logo");
        var set = await AsOwner("logo-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Logo Cafe", location = "Seattle", logoKey = first });
        Assert.Equal(200, set.Code);
        Assert.Equal(first, set.Json.GetProperty("logoKey").GetString());
        Assert.Equal(200, (int)(await App.Client.GetAsync(set.Json.GetProperty("logoURL").GetString()!["http://localhost".Length..])).StatusCode);

        // Leaving logoKey out changes everything else and keeps the logo.
        var kept = (await AsOwner("logo-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Logo Cafe 2", location = "Seattle" })).Json;
        Assert.Equal(("Logo Cafe 2", first), (kept.GetProperty("name").GetString(), kept.GetProperty("logoKey").GetString()));

        var second = await App.Upload("logo-owner", "logo", SKEncodedImageFormat.Jpeg);
        Assert.Equal(second, (await AsOwner("logo-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Logo Cafe", logoKey = second })).Json.GetProperty("logoKey").GetString());
        var read = (await AsOwner("logo-owner", HttpMethod.Get, "/v1/partner/business")).Json;
        Assert.Equal(second, read.GetProperty("logoKey").GetString());
        using (var download = await App.Client.GetAsync(read.GetProperty("logoURL").GetString()!["http://localhost".Length..]))
        {
            Assert.Equal("image/jpeg", download.Content.Headers.ContentType?.MediaType);
        }

        var removed = (await AsOwner("logo-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Logo Cafe", logoKey = (string?)null })).Json;
        Assert.Equal((JsonValueKind.Null, JsonValueKind.Null), (removed.GetProperty("logoKey").ValueKind, removed.GetProperty("logoURL").ValueKind));
    }

    [Fact]
    public async Task AStorePhotoIsSetShownToCustomersKeptAndRemovedApartFromTheLogo()
    {
        var (id, _) = await App.BusinessWithProgram("store-owner");
        var logo = await App.Upload("store-owner", "logo");
        var photo = await App.Upload("store-owner", "store", SKEncodedImageFormat.Jpeg);
        var set = await AsOwner("store-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Store Cafe", logoKey = logo, storePhotoKey = photo });
        Assert.Equal((logo, photo), (set.Json.GetProperty("logoKey").GetString(), set.Json.GetProperty("storePhotoKey").GetString()));

        // Anyone who finds the place gets both, and its card's own version is untouched.
        var place = (await App.Get($"/v1/places/{id}")).Json;
        Assert.Equal((logo, photo), (place.GetProperty("logoKey").GetString(), place.GetProperty("storePhotoKey").GetString()));
        Assert.Equal(1, place.GetProperty("program").GetProperty("version").GetInt32());
        Assert.Equal(200, (int)(await App.Client.GetAsync(place.GetProperty("storePhotoURL").GetString()!["http://localhost".Length..])).StatusCode);

        // Leaving a key out keeps that picture, as an older app does.
        var kept = (await AsOwner("store-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Store Cafe", logoKey = (string?)null })).Json;
        Assert.Equal((null, photo), (kept.GetProperty("logoKey").GetString(), kept.GetProperty("storePhotoKey").GetString()));
        // A logo can't be used as the store photo.
        Assert.Equal(400, (await AsOwner("store-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Store Cafe", storePhotoKey = logo })).Code);
        var removed = (await AsOwner("store-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Store Cafe", storePhotoKey = (string?)null })).Json;
        Assert.Equal((JsonValueKind.Null, JsonValueKind.Null), (removed.GetProperty("storePhotoKey").ValueKind, removed.GetProperty("storePhotoURL").ValueKind));
    }

    [Fact]
    public async Task RefusesACoverAMadeUpKeyAndAnotherBusinesssLogoAndChangesNothing()
    {
        await App.BusinessWithProgram("logo-a");
        var (businessB, _) = await App.BusinessWithProgram("logo-b");
        var mine = await App.Upload("logo-a", "logo");
        var myCover = await App.Upload("logo-a", "cover", SKEncodedImageFormat.Jpeg);
        var theirs = await App.Upload("logo-b", "logo");
        await AsOwner("logo-a", HttpMethod.Put, "/v1/partner/business", new { name = "A", logoKey = mine });

        foreach (var logoKey in new object[] { myCover, theirs, $"businesses/{businessB}/logo/{Guid.NewGuid()}.png", "../../etc/passwd", 42, "" })
        {
            var reply = await AsOwner("logo-a", HttpMethod.Put, "/v1/partner/business", new { name = "Changed", logoKey });
            Assert.Equal(400, reply.Code);
            JsonAssert.Equal(new { error = "unknownImage", message = "Upload the image again, then save." }, reply.Json);
        }
        var after = (await AsOwner("logo-a", HttpMethod.Get, "/v1/partner/business")).Json;
        Assert.Equal(("A", mine), (after.GetProperty("name").GetString(), after.GetProperty("logoKey").GetString()));

        // A brand-new business has no uploads, so a first save with a logo fails and creates nothing.
        Assert.Equal(400, (await AsOwner("logo-new", HttpMethod.Put, "/v1/partner/business", new { name = "New", logoKey = theirs })).Code);
        Assert.Equal(404, (await AsOwner("logo-new", HttpMethod.Get, "/v1/partner/business")).Code);
    }

    [Fact]
    public async Task AnImageRemovedBetweenTheCheckAndTheSaveIsUnknownImage()
    {
        var (businessId, _) = await App.BusinessWithProgram("fk-owner");
        var logo = await App.Upload("fk-owner", "logo");
        var cover = await App.Upload("fk-owner", "cover");
        // Cleanup removing the upload right after the check: the database's foreign key refuses the save.
        await f.Db.Execute(
            $"""
            CREATE FUNCTION {f.Db.Schema}.vanish() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN DELETE FROM {f.Db.Schema}.images WHERE business_id = '{businessId}'; RETURN NEW; END $$;
            CREATE TRIGGER vanish_logo BEFORE UPDATE OF logo_key ON {f.Db.Schema}.businesses FOR EACH ROW EXECUTE FUNCTION {f.Db.Schema}.vanish();
            CREATE TRIGGER vanish_cover BEFORE INSERT ON {f.Db.Schema}.program_versions FOR EACH ROW EXECUTE FUNCTION {f.Db.Schema}.vanish();
            """);
        try
        {
            foreach (var reply in new[]
            {
                await AsOwner("fk-owner", HttpMethod.Put, "/v1/partner/business", new { name = "Gone", logoKey = logo }),
                await AsOwner("fk-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(theme: Owners.Theme(("coverKey", cover)))),
            })
            {
                Assert.Equal(400, reply.Code);
                JsonAssert.Equal(new { error = "unknownImage", message = "Upload the image again, then save." }, reply.Json);
            }
            Assert.Equal("Cafe fk-owner", (await AsOwner("fk-owner", HttpMethod.Get, "/v1/partner/business")).Json.GetProperty("name").GetString());
        }
        finally
        {
            await f.Db.Execute($"DROP TRIGGER vanish_logo ON {f.Db.Schema}.businesses; DROP TRIGGER vanish_cover ON {f.Db.Schema}.program_versions");
        }
    }

    [Fact]
    public async Task ACoverIsPublishedWithAVersionAndChangingOnlyTheCoverIsAChange()
    {
        await App.BusinessWithProgram("cover-owner");
        Task<Reply> Publish(params (string, object?)[] theme) =>
            AsOwner("cover-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(8, "One pastry", Owners.Theme(theme)));
        var none = await Publish();
        Assert.Equal(201, none.Code);

        var cover = await App.Upload("cover-owner", "cover", SKEncodedImageFormat.Jpeg);
        var withCover = await Publish(("coverKey", cover));
        Assert.Equal(201, withCover.Code);
        Assert.Equal(cover, withCover.Json.GetProperty("theme").GetProperty("coverKey").GetString());
        Assert.Equal(200, (int)(await App.Client.GetAsync(withCover.Json.GetProperty("theme").GetProperty("coverURL").GetString()!["http://localhost".Length..])).StatusCode);
        var same = await Publish(("coverKey", cover));
        Assert.Equal((409, "unchangedProgram"), (same.Code, same.Error()));
        Assert.Equal(cover, (await AsOwner("cover-owner", HttpMethod.Get, "/v1/partner/program")).Json.GetProperty("theme").GetProperty("coverKey").GetString());

        // Older versions keep the cover they were published with.
        Assert.Equal(201, (await Publish(("coverKey", null))).Code);
        var history = (await AsOwner("cover-owner", HttpMethod.Get, "/v1/partner/program/versions")).Json.GetProperty("versions");
        Assert.Equal([null, cover, null, null], history.EnumerateArray().Select(v => v.GetProperty("theme").GetProperty("coverKey").GetString()));
        Assert.NotNull(history[1].GetProperty("theme").GetProperty("coverURL").GetString());
    }

    [Fact]
    public async Task APunchShapeIsPublishedWithTheCard()
    {
        await App.BusinessWithProgram("punch-owner");
        Task<Reply> Publish(params (string, object?)[] theme) =>
            AsOwner("punch-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(9, "One paperback", Owners.Theme(theme)));
        var plain = await Publish();
        Assert.Equal(201, plain.Code);
        Assert.False(plain.Json.GetProperty("theme").TryGetProperty("punch", out _));
        // A bean is what a card without a shape already shows.
        Assert.Equal("unchangedProgram", (await Publish(("punch", "bean"))).Error());

        var book = await Publish(("punch", "book"));
        Assert.Equal(201, book.Code);
        Assert.Equal("book", book.Json.GetProperty("theme").GetProperty("punch").GetString());
        Assert.Equal("book", (await AsOwner("punch-owner", HttpMethod.Get, "/v1/partner/program")).Json.GetProperty("theme").GetProperty("punch").GetString());
        Assert.Equal("unchangedProgram", (await Publish(("punch", "book"))).Error());
        Assert.Equal((400, "invalidTheme"), ((await Publish(("punch", "surfboard"))).Code, (await Publish(("punch", "surfboard"))).Error()));
    }

    [Fact]
    public async Task ACardsLookAndMoodReachCustomersWhoSearchForIt()
    {
        var (businessId, _) = await App.BusinessWithProgram("look-owner");
        Task<Reply> Publish(params (string, object?)[] theme) =>
            AsOwner("look-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(9, "One paperback", Owners.Theme(theme)));
        Assert.Equal(201, (await Publish(("look", "cutOut"), ("mood", "light"), ("punch", "book"))).Code);
        Assert.Equal("unchangedProgram", (await Publish(("look", "cutOut"), ("mood", "light"), ("punch", "book"))).Error());

        var found = JsonDocument.Parse(await App.Client.GetStringAsync($"/v1/places?query={businessId}")).RootElement.GetProperty("places");
        var theme = Assert.Single(found.EnumerateArray()).GetProperty("program").GetProperty("theme");
        Assert.Equal(("cutOut", "light", "book"), (theme.GetProperty("look").GetString(), theme.GetProperty("mood").GetString(), theme.GetProperty("punch").GetString()));

        // Dark is what a card without a mood already is, so it is left out.
        var dark = await Publish(("look", "cutOut"), ("mood", "dark"), ("punch", "book"));
        Assert.Equal(201, dark.Code);
        Assert.False(dark.Json.GetProperty("theme").TryGetProperty("mood", out _));
    }

    [Fact]
    public async Task ACardsProductsReachCustomersInOrder()
    {
        var (businessId, _) = await App.BusinessWithProgram("product-owner");
        Task<Reply> Publish(params string[] products) =>
            AsOwner("product-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(9, "One latte", Owners.Theme(("products", products))));
        static string[] Products(JsonElement program) =>
            program.GetProperty("theme").GetProperty("products").EnumerateArray().Select(item => item.GetString()!).ToArray();
        string[] pair = ["latteHeart", "doughnutPink"];
        var first = await Publish(pair);
        Assert.Equal(201, first.Code);
        Assert.Equal(pair, Products(first.Json));
        Assert.Equal("unchangedProgram", (await Publish(pair)).Error());
        Assert.Equal(pair, Products((await AsOwner("product-owner", HttpMethod.Get, "/v1/partner/program")).Json));
        var found = JsonDocument.Parse(await App.Client.GetStringAsync($"/v1/places?query={businessId}")).RootElement.GetProperty("places");
        Assert.Equal(pair, Products(Assert.Single(found.EnumerateArray()).GetProperty("program")));
        // The order is the order they fill the card.
        Assert.Equal(201, (await Publish("doughnutPink", "latteHeart")).Code);
        Assert.Equal((400, "invalidTheme"), ((await Publish("pizza")).Code, (await Publish("pizza")).Error()));

        // Leaving them out goes back to a paper card.
        var paper = await AsOwner("product-owner", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(9, "One latte", Owners.Theme()));
        Assert.Equal(201, paper.Code);
        Assert.False(paper.Json.GetProperty("theme").TryGetProperty("products", out _));
    }

    [Fact]
    public async Task RefusesALogoAMadeUpKeyAnotherBusinesssCoverAndAClientSetCoverUrl()
    {
        await App.BusinessWithProgram("cover-a");
        var (businessB, _) = await App.BusinessWithProgram("cover-b");
        var myLogo = await App.Upload("cover-a", "logo");
        var theirs = await App.Upload("cover-b", "cover", SKEncodedImageFormat.Jpeg);
        foreach (var coverKey in new[] { myLogo, theirs, $"businesses/{businessB}/cover/{Guid.NewGuid()}.jpg", "nope" })
        {
            var reply = await AsOwner("cover-a", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(8, theme: Owners.Theme(("coverKey", coverKey))));
            Assert.Equal((400, "unknownImage"), (reply.Code, reply.Error()));
        }
        var withUrl = await AsOwner("cover-a", HttpMethod.Post, "/v1/partner/program/versions", Owners.Program(8, theme: Owners.Theme(("coverURL", "https://example.com/cover.jpg"))));
        Assert.Equal((400, "invalidTheme"), (withUrl.Code, withUrl.Error()));
        Assert.Equal(1, (await AsOwner("cover-a", HttpMethod.Get, "/v1/partner/program/versions")).Json.GetProperty("versions").GetArrayLength());
    }
}
