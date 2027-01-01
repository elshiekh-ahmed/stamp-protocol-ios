using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using SkiaSharp;

namespace Joeyy.Api.Tests;

/// <summary>Mirrors services/api/test/imageCleanup.test.ts (except its dry run, which only the Node script uses).</summary>
public sealed class ImageCleanupTests : IAsyncLifetime
{
    private const string Theme = """{"lightPaper":"#F7EFD9","lightInk":"#2F241E","darkPaper":"#2F241E","darkInk":"#F7EFD9","typeface":"serif","artwork":"cloud","allowsMotion":true}""";

    private TestDatabase db = null!;
    private TestApp app = null!;
    private string folder = null!;
    private LocalImageStore store = null!;

    public async Task InitializeAsync()
    {
        db = await TestDatabase.Create();
        folder = Directory.CreateTempSubdirectory("joeyy-images-").FullName;
        store = new LocalImageStore(folder, "http://localhost", TimeSpan.FromMinutes(15));
        app = await TestApp.Start(db.Pool, null, images: store);
    }

    public async Task DisposeAsync()
    {
        await app.DisposeAsync();
        await db.DisposeAsync();
        Directory.Delete(folder, recursive: true);
    }

    private Task<ImageCleanupResult> Clean(IImageStore? with = null) => new ImageCleanup(db.Pool, with ?? store, TimeSpan.FromDays(1)).Run();

    private async Task<string> Upload(string subject, string kind)
    {
        var reply = kind == "logo"
            ? await PartnerImageTests.Upload(app, subject, kind, Pictures.Make(SKEncodedImageFormat.Png, 16, 16))
            : await PartnerImageTests.Upload(app, subject, kind, Pictures.Make(SKEncodedImageFormat.Jpeg, 16, 16), "image/jpeg");
        Assert.Equal(201, reply.Code);
        return reply.Json.GetProperty("key").GetString()!;
    }

    /// <summary>Makes uploads look older than the grace period.</summary>
    private Task Age(params string[] keys) => db.Execute("UPDATE images SET created_at = now() - interval '2 days' WHERE storage_key = ANY($1)", (object)keys);

    private bool Stored(string key) => File.Exists(Path.Combine(folder, key));

    private async Task<bool> Recorded(string key) => await db.Scalar<int?>("SELECT 1 FROM images WHERE storage_key = $1", key) == 1;

    private async Task<List<(string Key, int Attempts, string? Error)>> Queue()
    {
        await using var connection = await db.Pool.OpenConnectionAsync();
        return await connection.QueryAll("SELECT storage_key, attempts, last_error FROM image_deletions ORDER BY storage_key",
            row => (row.GetString(0), row.GetInt32(1), row.IsDBNull(2) ? null : row.GetString(2)));
    }

    private Task SetLogo(Guid business, string? key) => db.Execute("UPDATE businesses SET logo_key = $2 WHERE id = $1", business, key);

    /// <summary>Publishes the next version of the card, as POST /v1/partner/program/versions does.</summary>
    private Task Publish(Guid business, string? coverKey) => db.Execute(
        """
        INSERT INTO program_versions (business_id, version, required_punches, reward_description, theme, cover_key)
        VALUES ($1, (SELECT COALESCE(MAX(version), 0) + 1 FROM program_versions WHERE business_id = $1), 8, 'One pastry', $2::jsonb, $3)
        """, business, Theme, coverKey);

    private static void Same(ImageCleanupResult expected, ImageCleanupResult actual) =>
        Assert.Equal((expected.Skipped, string.Join(",", expected.Unused), expected.Deleted, expected.Failed, expected.Pending),
            (actual.Skipped, string.Join(",", actual.Unused), actual.Deleted, actual.Failed, actual.Pending));

    [Fact]
    public async Task RemovesOldUploadsNothingUsesAndKeepsLogosCoversOnAnyVersionAndRecentUploads()
    {
        var business = await PartnerImageTests.Business(db, "clean-a");
        var logo = await Upload("clean-a", "logo");
        await SetLogo(business, logo);
        var oldCover = await Upload("clean-a", "cover");
        await Publish(business, oldCover);
        // A newer version without the cover: the old version still shows it in history.
        await Publish(business, null);
        var abandoned = await Upload("clean-a", "logo");
        var recent = await Upload("clean-a", "cover");
        var store = await Upload("clean-a", "store");
        await db.Execute("UPDATE businesses SET store_photo_key = $2 WHERE id = $1", business, store);
        await Age(logo, oldCover, abandoned, store);

        Same(new(false, [abandoned], 1, 0, 0), await Clean());
        Assert.False(await Recorded(abandoned));
        Assert.False(Stored(abandoned));
        foreach (var key in new[] { logo, oldCover, recent, store })
        {
            Assert.True(await Recorded(key), key);
            Assert.True(Stored(key), key);
        }
        Assert.Empty(await Queue());

        // Nothing left to do on a second run.
        Same(new(false, [], 0, 0, 0), await Clean());
    }

    [Fact]
    public async Task AReplacedLogoIsRemovedAndTheCurrentOneKept()
    {
        var business = await PartnerImageTests.Business(db, "clean-logo");
        var first = await Upload("clean-logo", "logo");
        await SetLogo(business, first);
        var second = await Upload("clean-logo", "logo");
        await SetLogo(business, second);
        await Age(first, second);

        Assert.Equal([first], (await Clean()).Unused);
        Assert.False(Stored(first));
        Assert.True(Stored(second));
    }

    [Fact]
    public async Task DeletingABusinessQueuesEveryOneOfItsFilesAndCleanupDeletesThem()
    {
        var business = await PartnerImageTests.Business(db, "clean-gone");
        var logo = await Upload("clean-gone", "logo");
        await SetLogo(business, logo);
        var cover = await Upload("clean-gone", "cover");
        await Publish(business, cover);
        var unsaved = await Upload("clean-gone", "cover");

        // There's no delete route yet; account deletion will remove the business row like this.
        await db.Execute("DELETE FROM businesses WHERE id = $1", business);
        Assert.Equal(new[] { logo, cover, unsaved }.Order(StringComparer.Ordinal), (await Queue()).Select(row => row.Key));

        // Queued files are deleted right away: there's no grace period once the row is gone.
        Same(new(false, [], 3, 0, 0), await Clean());
        foreach (var key in new[] { logo, cover, unsaved }) Assert.False(Stored(key), key);
        Assert.Empty(await Queue());
    }

    [Fact]
    public async Task AFileStorageCantDeleteStaysQueuedAndIsRetried()
    {
        await PartnerImageTests.Business(db, "clean-retry");
        var abandoned = await Upload("clean-retry", "logo");
        await Age(abandoned);

        var failing = new HookedImages(store) { BeforeRemove = _ => throw new InvalidOperationException("storage is down") };
        Same(new(false, [abandoned], 0, 1, 1), await Clean(failing));
        Assert.Equal([(abandoned, 1, "storage is down")], await Queue());
        // The row is gone, so nothing can attach it, but the file waits in storage for the retry.
        Assert.False(await Recorded(abandoned));
        Assert.True(Stored(abandoned));

        Same(new(false, [], 1, 0, 0), await Clean());
        Assert.False(Stored(abandoned));
    }

    [Fact]
    public async Task NeverDeletesAQueuedNameThisApiDidntIssue()
    {
        await db.Execute("INSERT INTO image_deletions (storage_key) VALUES ('../package.json')");
        Same(new(false, [], 0, 1, 1), await Clean());
        Assert.Contains("Not an image key", Assert.Single(await Queue()).Error);
    }

    [Fact]
    public async Task OnlyOneCleanupRunsAtATimeAcrossBackends()
    {
        // The Node API takes the same lock, so the two never clean the same database at once.
        await using var holder = await db.Pool.OpenConnectionAsync();
        Assert.True(await holder.QueryFirst("SELECT pg_try_advisory_lock(hashtext('joeyy.image-cleanup'), hashtext(current_schema()))", row => row.GetBoolean(0)));
        Same(new(true, [], 0, 0, 0), await Clean());
        await holder.Execute("SELECT pg_advisory_unlock(hashtext('joeyy.image-cleanup'), hashtext(current_schema()))");
        Assert.False((await Clean()).Skipped);
    }

    [Fact]
    public void RunsByDefaultWithAzureNotWithTheLocalFolderAndCanBeSwitched()
    {
        var azure = new AzureImageStore("example", "images", TimeSpan.FromMinutes(15));
        static Dictionary<string, string?> Env(params (string, string)[] values) => values.ToDictionary(v => v.Item1, v => (string?)v.Item2);
        Assert.Equal(TimeSpan.FromDays(1), ImageCleanup.FromEnvironment(Env(), azure));
        Assert.Null(ImageCleanup.FromEnvironment(Env(), store));
        Assert.Equal(TimeSpan.FromDays(1), ImageCleanup.FromEnvironment(Env(("IMAGE_CLEANUP", "on")), store));
        Assert.Null(ImageCleanup.FromEnvironment(Env(("IMAGE_CLEANUP", "off")), azure));
        Assert.Contains("IMAGE_CLEANUP", Assert.Throws<ConfigurationException>(() => ImageCleanup.FromEnvironment(Env(("IMAGE_CLEANUP", "yes")), azure)).Message);

        // The grace period is 1 to 720 whole hours.
        Assert.Equal(TimeSpan.FromDays(2), ImageCleanup.FromEnvironment(Env(("IMAGE_UNUSED_HOURS", "48")), azure));
        foreach (var value in new[] { "0", "721", "1.5", "soon", "-1" })
        {
            Assert.Contains("IMAGE_UNUSED_HOURS", Assert.Throws<ConfigurationException>(() => ImageCleanup.FromEnvironment(Env(("IMAGE_UNUSED_HOURS", value)), azure)).Message);
        }
    }
}
