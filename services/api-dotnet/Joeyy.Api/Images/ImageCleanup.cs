using System.Globalization;
using Joeyy.Api.Infrastructure;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;

namespace Joeyy.Api.Images;

/// <param name="Skipped">Another cleanup was already running against this database schema, so this one did nothing.</param>
/// <param name="Unused">Keys of images no longer in use, removed in this run.</param>
/// <param name="Deleted">Files deleted from storage.</param>
/// <param name="Failed">Files that couldn't be deleted. They stay queued and are retried on the next run.</param>
/// <param name="Pending">Files still queued for deletion after this run.</param>
public sealed record ImageCleanupResult(bool Skipped, string[] Unused, int Deleted, int Failed, int Pending);

/// <summary>
/// Image cleanup (docs/backend-spec.md section 3.2). Mirrors services/api/src/imageCleanup.ts, on the same tables and lock.
///
/// An image is in use while a business's logo_key or store_photo_key, or any program version's cover_key, points to it. Covers on older
/// versions stay in use, because version history shows them. Everything else is deleted once it's older than the
/// grace period: logos and store photos that were replaced, and uploads that were never saved (the apps upload first and attach the
/// key in a second request).
///
/// Deleting happens in two steps, so no file is ever forgotten:
///   1. Delete the unused images rows. The database refuses to delete a row that's in use (foreign keys), and a
///      trigger queues each deleted row's file in image_deletions. Rows deleted when a business is deleted are queued
///      the same way.
///   2. Delete each queued file from storage, then its queue row. A failure stays queued and is retried on the next run.
/// </summary>
/// <param name="unusedFor">How long an upload attached to nothing is kept, so an app can upload and then save.</param>
public sealed class ImageCleanup(NpgsqlDataSource pool, IImageStore store, TimeSpan unusedFor)
{
    /// <summary>The most images handled in each step of one run.</summary>
    private const int BatchSize = 200;

    private const string Unused = """
        i.created_at < $1
        AND NOT EXISTS (SELECT 1 FROM businesses b WHERE b.logo_key = i.storage_key OR b.store_photo_key = i.storage_key)
        AND NOT EXISTS (SELECT 1 FROM program_versions v WHERE v.cover_key = i.storage_key)
        """;

    /// <summary>One cleanup at a time per schema, even with several API instances, either backend, or developers running.</summary>
    private const string Lock = "hashtext('joeyy.image-cleanup'), hashtext(current_schema())";

    public ILogger Log { get; set; } = NullLogger.Instance;

    public async Task<ImageCleanupResult> Run()
    {
        await using var db = await pool.OpenConnectionAsync();
        if (!await db.QueryFirst($"SELECT pg_try_advisory_lock({Lock})", row => row.GetBoolean(0))) return new(true, [], 0, 0, 0);
        try { return await Run(db); }
        finally
        {
            try { await db.Execute($"SELECT pg_advisory_unlock({Lock})"); }
            // Closing the connection, instead of returning it to the pool, releases the lock.
            catch (NpgsqlException) { NpgsqlConnection.ClearPool(db); }
        }
    }

    private async Task<ImageCleanupResult> Run(NpgsqlConnection db)
    {
        var cutoff = DateTimeOffset.UtcNow - unusedFor;
        var candidates = await db.QueryAll(
            $"SELECT i.id, i.storage_key FROM images i WHERE {Unused} ORDER BY i.created_at LIMIT $2",
            row => (Id: row.GetGuid(0), Key: row.GetString(1)), cutoff, BatchSize);

        // Step 1: delete unused rows one at a time, checking again that each is still unused.
        List<string> unused = [];
        foreach (var (id, key) in candidates)
        {
            try
            {
                if (await db.Execute($"DELETE FROM images i WHERE i.id = $2 AND {Unused}", cutoff, id) == 1) unused.Add(key);
            }
            // A save attached it while this ran, so it's in use after all. Keep it.
            catch (PostgresException error) when (error.SqlState == PostgresErrorCodes.ForeignKeyViolation) { }
        }

        // Step 2: delete queued files, oldest first.
        var queued = await db.QueryAll("SELECT storage_key FROM image_deletions ORDER BY queued_at LIMIT $1", row => row.GetString(0), BatchSize);
        var (deleted, failed) = (0, 0);
        foreach (var key in queued)
        {
            try
            {
                // Only names this API issues are ever deleted from storage.
                if (!ImageStore.IsKey(key)) throw new InvalidOperationException("Not an image key; delete it by hand");
                await store.Remove(key);
                await db.Execute("DELETE FROM image_deletions WHERE storage_key = $1", key);
                deleted++;
            }
            catch (Exception error)
            {
                failed++;
                await db.Execute("UPDATE image_deletions SET attempts = attempts + 1, last_error = $2 WHERE storage_key = $1", key, error.Message[..Math.Min(error.Message.Length, 500)]);
                Log.LogWarning("Image file {Key} could not be deleted; it will be retried: {Error}", key, error.Message);
            }
        }
        var pending = await db.QueryFirst("SELECT COUNT(*)::int FROM image_deletions", row => row.GetInt32(0));
        return new(false, [.. unused], deleted, failed, pending);
    }

    /// <summary>
    /// How long uploads attached to nothing are kept, or null when this server doesn't run cleanup. IMAGE_CLEANUP=on
    /// or off; unless set, it's on for Azure and off for the local folder, so a developer's local store never deletes
    /// rows for files that actually live in Azure if it's pointed at a shared database. IMAGE_UNUSED_HOURS is 1 to
    /// 720, 24 unless set.
    /// </summary>
    public static TimeSpan? FromEnvironment(IReadOnlyDictionary<string, string?> env, IImageStore store)
    {
        switch (env.GetValueOrDefault("IMAGE_CLEANUP") ?? (store is LocalImageStore ? "off" : "on"))
        {
            case "off": return null;
            case "on": break;
            default: throw new ConfigurationException("IMAGE_CLEANUP must be \"on\" or \"off\".");
        }
        if (!int.TryParse(env.GetValueOrDefault("IMAGE_UNUSED_HOURS") ?? "24", NumberStyles.None, CultureInfo.InvariantCulture, out var hours) || hours is < 1 or > 720)
        {
            throw new ConfigurationException("IMAGE_UNUSED_HOURS must be a whole number from 1 to 720.");
        }
        return TimeSpan.FromHours(hours);
    }
}

/// <summary>Deletes images nothing uses anymore: a minute after start, then an hour after each run ends.</summary>
public sealed class ImageCleanupWorker(ImageCleanup cleanup, ILogger<ImageCleanupWorker> log) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stopping)
    {
        cleanup.Log = log;
        try
        {
            await Task.Delay(TimeSpan.FromMinutes(1), stopping);
            while (true)
            {
                // Not cancelled by shutdown: stopping waits for a run in progress to finish.
                try
                {
                    var result = await cleanup.Run();
                    if (result.Unused.Length > 0 || result.Deleted > 0 || result.Failed > 0)
                    {
                        log.LogInformation("Image cleanup: removed {Removed}, deleted {Deleted}, failed {Failed}, pending {Pending}.",
                            result.Unused.Length, result.Deleted, result.Failed, result.Pending);
                    }
                }
                catch (Exception error) { log.LogError(error, "Image cleanup failed."); }
                await Task.Delay(TimeSpan.FromHours(1), stopping);
            }
        }
        catch (OperationCanceledException) { /* shutting down */ }
    }
}
