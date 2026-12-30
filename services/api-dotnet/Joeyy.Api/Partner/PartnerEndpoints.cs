using System.Buffers.Text;
using System.Globalization;
using System.Security.Claims;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Web;
using Microsoft.AspNetCore.Http.Features;
using Npgsql;
using NpgsqlTypes;

namespace Joeyy.Api.Partner;

public sealed record BusinessRow(Guid Id, string Name, string Location, string? LogoKey, string? StorePhotoKey, string TimeZone, Guid? CurrentVersionId)
{
    public const string Columns = "b.id, b.name, b.location, b.logo_key, b.store_photo_key, b.time_zone, b.current_version_id";

    public static BusinessRow Read(NpgsqlDataReader row) => new(row.GetGuid(0), row.GetString(1), row.GetString(2),
        row.IsDBNull(3) ? null : row.GetString(3), row.IsDBNull(4) ? null : row.GetString(4), row.GetString(5), row.IsDBNull(6) ? null : row.GetGuid(6));
}

public sealed record VersionRow(Guid Id, int Version, int RequiredPunches, string RewardDescription, string Theme, string? CoverKey, DateTimeOffset PublishedAt, int? MinMinutesBetweenStamps)
{
    public const string Columns = "id, version, required_punches, reward_description, theme::text, cover_key, published_at, min_minutes_between_stamps";

    /// <summary>Reads the version's columns, starting at <paramref name="at"/>.</summary>
    public static VersionRow Read(NpgsqlDataReader row, int at = 0) => new(row.GetGuid(at), row.GetInt32(at + 1), row.GetInt32(at + 2), row.GetString(at + 3),
        row.GetString(at + 4), row.IsDBNull(at + 5) ? null : row.GetString(at + 5), row.GetFieldValue<DateTimeOffset>(at + 6), row.IsDBNull(at + 7) ? null : row.GetInt32(at + 7));

    public ProgramInput Program()
    {
        var theme = JsonSerializer.Deserialize<Theme>(Theme, ThemeOptions)!;
        return new ProgramInput(RequiredPunches, RewardDescription, theme, CoverKey, MinMinutesBetweenStamps);
    }

    /// <summary>A theme's JSON, as the Node API writes it: camelCase names, and no punch for a bean.</summary>
    internal static readonly JsonSerializerOptions ThemeOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };
}

/// <summary>
/// The business owner's routes under /v1/partner, with the same paths, status codes, bodies, SQL and locks as
/// services/api/src/routes/partner.ts. Every route resolves the business from the owner's token, never from the client.
/// </summary>
public static partial class PartnerEndpoints
{
    private const int BodyLimit = 64 * 1024;

    private const string BusinessForSubject =
        $"SELECT {BusinessRow.Columns} FROM businesses b JOIN business_owners o ON o.id = b.owner_id WHERE o.subject = $1";

    /// <summary>The business whose owner signed in. <paramref name="lockRow"/> holds it until the transaction ends.</summary>
    internal static async Task<BusinessRow> RequireBusiness(NpgsqlConnection db, string subject, bool lockRow = false) =>
        await db.QueryFirst(BusinessForSubject + (lockRow ? " FOR UPDATE OF b" : ""), BusinessRow.Read, subject)
        ?? throw new ApiError(404, "businessNotFound", "Set up your business first.");

    internal static async Task<BusinessRow> RequireBusiness(NpgsqlDataSource pool, ClaimsPrincipal user)
    {
        await using var db = await pool.OpenConnectionAsync();
        return await RequireBusiness(db, user.GetRequiredSubject());
    }

    // Image URLs are short-lived, so apps should cache images by key and use the URL only to download.

    public static async Task<JsonObject> BusinessJson(IImageStore images, BusinessRow row) => new()
    {
        ["id"] = row.Id,
        // The business ID doubles as the client ID that customers can search by.
        ["clientId"] = row.Id,
        ["name"] = row.Name,
        ["location"] = row.Location,
        ["logoKey"] = row.LogoKey,
        ["logoURL"] = row.LogoKey is { } key ? await images.Url(key) : null,
        ["storePhotoKey"] = row.StorePhotoKey,
        ["storePhotoURL"] = row.StorePhotoKey is { } store ? await images.Url(store) : null,
        ["timeZone"] = row.TimeZone,
        ["currentProgramVersionId"] = row.CurrentVersionId,
    };

    /// <summary>The card configuration contract (spec section 3.1).</summary>
    public static async Task<JsonObject> VersionJson(IImageStore images, VersionRow row)
    {
        var theme = JsonNode.Parse(row.Theme)!.AsObject();
        theme["coverKey"] = row.CoverKey;
        theme["coverURL"] = row.CoverKey is { } key ? await images.Url(key) : null;
        return new JsonObject
        {
            ["versionId"] = row.Id,
            ["version"] = row.Version,
            ["requiredPunches"] = row.RequiredPunches,
            ["rewardDescription"] = row.RewardDescription,
            ["theme"] = theme,
            ["publishedAt"] = WebJson.Iso(row.PublishedAt),
            ["minMinutesBetweenStamps"] = row.MinMinutesBetweenStamps,
        };
    }

    /// <summary>
    /// The JSON body as Fastify reads it: no body is null, malformed or empty JSON is 400, a type that isn't JSON or
    /// text is 415.
    /// </summary>
    internal static async Task<JsonElement?> Body(HttpRequest request)
    {
        var body = await Json.ReadBody(request, BodyLimit);
        if (body is null && Json.MediaType(request) == "application/json") throw new BodyError(400);
        return body;
    }

    /// <summary>
    /// Turns the database refusing an image into unknownImage. RequireImage checks first, but cleanup can remove an
    /// old unused upload between that check and the save; the foreign key then catches it.
    /// </summary>
    private static bool IsImageForeignKey(PostgresException error) =>
        error.SqlState == PostgresErrorCodes.ForeignKeyViolation && error.ConstraintName is "businesses_logo_key_fkey" or "businesses_store_photo_key_fkey" or "program_versions_cover_key_fkey";

    /// <summary>Throws unless <paramref name="key"/> is an image of this kind that this business uploaded.</summary>
    private static async Task RequireImage(NpgsqlConnection db, Guid businessId, string kind, string key)
    {
        // Another business's key gets the same answer as a key that doesn't exist.
        if (!await db.QueryFirst("SELECT 1 FROM images WHERE storage_key = $1 AND business_id = $2 AND kind = $3", _ => true, key, businessId, kind))
        {
            throw PartnerValidation.UnknownImage();
        }
    }

    /// <summary>The query value, or null when it's missing or repeated (Fastify reads a repeated one as a list).</summary>
    internal static string? Query(HttpRequest request, string name) => request.Query[name] is { Count: 1 } values ? values[0] : null;

    public static void MapPartner(this WebApplication app, NpgsqlDataSource pool, IImageStore images, WebWallet? wallet)
    {
        var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Partner");

        // Signing in is checked before the body is read.
        var partner = app.MapGroup("/v1/partner").RequireAuthorization(AuthPolicies.Partner).WithApiErrors(log);

        // 1. Set up / edit business ---------------------------------------------------------------

        partner.MapGet("/business", async (ClaimsPrincipal user) => Json.Send(await BusinessJson(images, await RequireBusiness(pool, user))));

        partner.MapPut("/business", async (HttpContext context, ClaimsPrincipal user) =>
        {
            var input = PartnerValidation.ParseBusiness(await Body(context.Request));
            var subject = user.GetRequiredSubject();
            BusinessRow row;
            bool created;
            try
            {
                (row, created) = await pool.Transaction(async db =>
                {
                    var owner = await db.QueryFirst(
                        """
                        INSERT INTO business_owners (subject) VALUES ($1)
                        ON CONFLICT (subject) DO UPDATE SET subject = EXCLUDED.subject
                        RETURNING id
                        """, row => row.GetGuid(0), subject);
                    var (saved, isNew) = await db.QueryFirst(
                        """
                        INSERT INTO businesses (owner_id, name, location, time_zone) VALUES ($1, $2, $3, $4)
                        ON CONFLICT (owner_id) DO UPDATE
                            SET name = EXCLUDED.name, location = EXCLUDED.location, time_zone = EXCLUDED.time_zone
                        RETURNING id, name, location, logo_key, store_photo_key, time_zone, current_version_id, (xmax = 0) AS created
                        """, row => (BusinessRow.Read(row), row.GetBoolean(7)), owner, input.Name, input.Location, input.TimeZone);
                    if (input.HasLogoKey && input.LogoKey != saved.LogoKey)
                    {
                        // A new business has no uploads yet, so its first save can't carry a logo.
                        if (input.LogoKey is not null) await RequireImage(db, saved.Id, "logo", input.LogoKey);
                        await db.Execute("UPDATE businesses SET logo_key = $1 WHERE id = $2", (object?)input.LogoKey ?? DBNull.Value, saved.Id);
                        saved = saved with { LogoKey = input.LogoKey };
                    }
                    if (input.HasStorePhotoKey && input.StorePhotoKey != saved.StorePhotoKey)
                    {
                        if (input.StorePhotoKey is not null) await RequireImage(db, saved.Id, "store", input.StorePhotoKey);
                        await db.Execute("UPDATE businesses SET store_photo_key = $1 WHERE id = $2", (object?)input.StorePhotoKey ?? DBNull.Value, saved.Id);
                        saved = saved with { StorePhotoKey = input.StorePhotoKey };
                    }
                    // A new name or place shows on diners' Wallet passes.
                    if (!isNew && wallet is not null) await wallet.MarkBusinessChanged(db, saved.Id);
                    return (saved, isNew);
                });
            }
            catch (PostgresException error) when (IsImageForeignKey(error)) { throw PartnerValidation.UnknownImage(); }
            _ = wallet?.Kick();
            return Json.Send(await BusinessJson(images, row), created ? 201 : 200);
        });

        // Images (logo, cover and store photo) --------------------------------------------------------------

        // The body is the image itself (image/png or image/jpeg), not JSON or a form.
        partner.MapPost("/images", async (HttpContext context, ClaimsPrincipal user) =>
        {
            var image = await ReadImage(context);
            var kind = context.Request.Query["kind"].ToString();
            if (!ImageProcessing.Kinds.Contains(kind)) throw ApiError.Invalid("invalidImageKind", $"kind must be one of {string.Join(", ", ImageProcessing.Kinds)}.");
            if (image is null) throw ImageProcessing.UnsupportedType();
            var business = await RequireBusiness(pool, user);
            var processed = await ImageProcessing.Process(image, kind);
            var key = ImageStore.NewKey(business.Id, kind, processed.Extension);
            try { await images.Put(key, processed.Data, processed.ContentType); }
            catch (Exception error)
            {
                log.LogError(error, "Image upload to storage failed.");
                throw new ApiError(503, "imageStorageUnavailable", "Images can't be saved right now. Try again.");
            }
            try
            {
                await using var db = await pool.OpenConnectionAsync();
                await db.Execute(
                    """
                    INSERT INTO images (business_id, kind, storage_key, content_type, byte_size, width, height)
                    VALUES ($1, $2, $3, $4, $5, $6, $7)
                    """, business.Id, kind, key, processed.ContentType, processed.Data.Length, processed.Width, processed.Height);
            }
            catch
            {
                // Don't leave a stored file that no record points to.
                try { await images.Remove(key); } catch { /* the original error matters more */ }
                throw;
            }
            return Json.Send(new
            {
                key,
                kind,
                url = await images.Url(key),
                contentType = processed.ContentType,
                width = processed.Width,
                height = processed.Height,
                byteSize = processed.Data.Length,
            }, 201);
        });

        // 2. Read / publish card rules --------------------------------------------------------------

        partner.MapGet("/program", async (ClaimsPrincipal user) =>
        {
            var version = await pool.With(null, async db =>
            {
                var business = await RequireBusiness(db, user.GetRequiredSubject());
                if (business.CurrentVersionId is not { } id) throw new ApiError(404, "programNotFound", "Publish your card first.");
                return (await db.QueryFirst($"SELECT {VersionRow.Columns} FROM program_versions WHERE id = $1", row => VersionRow.Read(row), id))!;
            });
            return Json.Send(await VersionJson(images, version));
        });

        partner.MapGet("/program/versions", async (ClaimsPrincipal user) =>
        {
            var (business, rows) = await pool.With(null, async db =>
            {
                var business = await RequireBusiness(db, user.GetRequiredSubject());
                var rows = await db.QueryAll(
                    """
                    SELECT v.id, v.version, v.required_punches, v.reward_description, v.theme::text, v.cover_key, v.published_at,
                           v.min_minutes_between_stamps,
                           COUNT(c.id) FILTER (WHERE c.status = 'active')::int AS in_progress,
                           COUNT(c.id) FILTER (WHERE c.status IN ('completed', 'closed'))::int AS completed
                    FROM program_versions v
                    LEFT JOIN cards c ON c.program_version_id = v.id AND c.business_id = v.business_id
                    WHERE v.business_id = $1
                    GROUP BY v.id
                    ORDER BY v.version DESC
                    """, row => (Version: VersionRow.Read(row), InProgress: row.GetInt32(8), Completed: row.GetInt32(9)), business.Id);
                return (business, rows);
            });
            var versions = await Task.WhenAll(rows.Select(async row =>
            {
                var json = await VersionJson(images, row.Version);
                json["usage"] = new JsonObject
                {
                    // Live: issued to new cards. Finishing: older, cards still in progress. Retired: older, none.
                    ["status"] = row.Version.Id == business.CurrentVersionId ? "live" : row.InProgress > 0 ? "finishing" : "retired",
                    ["inProgress"] = row.InProgress,
                    ["completed"] = row.Completed,
                };
                return json;
            }));
            return Json.Send(new { versions });
        });

        partner.MapGet("/program/publish-impact", async (ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await RequireBusiness(db, user.GetRequiredSubject());
            var (keepRules, switchToNew) = await db.QueryFirst(
                """
                SELECT COUNT(*) FILTER (WHERE punches > 0)::int AS keep_rules,
                       COUNT(*) FILTER (WHERE punches = 0)::int AS switch_to_new
                FROM cards WHERE business_id = $1 AND status = 'active'
                """, row => (row.GetInt32(0), row.GetInt32(1)), business.Id);
            return Json.Send(new { keepRules, switchToNew });
        });

        partner.MapPost("/program/versions", async (HttpContext context, ClaimsPrincipal user) =>
        {
            var body = await Body(context.Request);
            var asked = PartnerValidation.ParseProgram(body);
            VersionRow version;
            try
            {
                version = await pool.Transaction(async db =>
                {
                    // Locking the business row serializes publishes, so version numbers never collide.
                    var business = await RequireBusiness(db, user.GetRequiredSubject(), lockRow: true);
                    var input = asked;
                    if (business.CurrentVersionId is { } liveId)
                    {
                        var live = await db.QueryFirst($"SELECT {VersionRow.Columns} FROM program_versions WHERE id = $1", row => VersionRow.Read(row), liveId);
                        if (PartnerValidation.KeepsWait(body)) input = input with { MinMinutesBetweenStamps = live!.MinMinutesBetweenStamps };
                        if (live!.Program() == input) throw new ApiError(409, "unchangedProgram", "This matches the published card. Make a change before publishing.");
                    }
                    if (input.CoverKey is { } cover) await RequireImage(db, business.Id, "cover", cover);
                    var theme = JsonSerializer.Serialize(input.Theme, VersionRow.ThemeOptions);
                    var row = (await db.QueryFirst(
                        $"""
                        INSERT INTO program_versions
                            (business_id, version, required_punches, reward_description, theme, cover_key, min_minutes_between_stamps)
                        SELECT $1, COALESCE(MAX(version), 0) + 1, $2, $3, $4::jsonb, $5, $6 FROM program_versions WHERE business_id = $1
                        RETURNING {VersionRow.Columns}
                        """, row => VersionRow.Read(row), business.Id, input.RequiredPunches, input.RewardDescription, theme,
                        new NpgsqlParameter { NpgsqlDbType = NpgsqlDbType.Text, Value = (object?)input.CoverKey ?? DBNull.Value },
                        new NpgsqlParameter { NpgsqlDbType = NpgsqlDbType.Integer, Value = (object?)input.MinMinutesBetweenStamps ?? DBNull.Value }))!;
                    await db.Execute("UPDATE businesses SET current_version_id = $1 WHERE id = $2", row.Id, business.Id);
                    // Cards with no punches move to the new version, since no progress is lost (spec section 4).
                    await db.Execute(
                        """
                        UPDATE cards SET program_version_id = $1
                        WHERE business_id = $2 AND status = 'active' AND punches = 0
                        """, row.Id, business.Id);
                    // Moved cards show the new reward and look on diners' Wallet passes.
                    if (wallet is not null) await wallet.MarkBusinessChanged(db, business.Id);
                    return row;
                });
            }
            catch (PostgresException error) when (IsImageForeignKey(error)) { throw PartnerValidation.UnknownImage(); }
            _ = wallet?.Kick();
            return Json.Send(await VersionJson(images, version), 201);
        });

        // 3. View dashboard -------------------------------------------------------------------------

        partner.MapGet("/dashboard", async (HttpContext context, ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await RequireBusiness(db, user.GetRequiredSubject());
            var (from, to) = Range(context.Request);
            // Activity uses the half-open range from <= timestamp < to; the rest is all-time (section 8.4).
            var counts = await db.QueryFirst(
                """
                SELECT
                    (SELECT COUNT(DISTINCT customer_id) FROM cards WHERE business_id = $1)::int AS "enrolledCardholders",
                    (SELECT COUNT(*) FROM punches WHERE business_id = $1
                        AND ($2::timestamptz IS NULL OR occurred_at >= $2) AND occurred_at < $3)::int AS "punches",
                    (SELECT COUNT(*) FROM rewards WHERE business_id = $1
                        AND ($2::timestamptz IS NULL OR earned_at >= $2) AND earned_at < $3)::int AS "rewardsEarned",
                    (SELECT COUNT(*) FROM rewards WHERE business_id = $1
                        AND ($2::timestamptz IS NULL OR redeemed_at >= $2) AND redeemed_at < $3)::int AS "rewardsRedeemed",
                    (SELECT COUNT(*) FROM rewards WHERE business_id = $1 AND redeemed_at IS NULL)::int AS "rewardsWaiting",
                    (SELECT COUNT(*) FROM (
                        SELECT customer_id FROM rewards WHERE business_id = $1 AND redeemed_at IS NULL
                        GROUP BY customer_id HAVING COUNT(*) > 1
                    ) stacked)::int AS "customersWithStackedRewards",
                    (SELECT COUNT(*) FROM (
                        SELECT c.customer_id FROM punches p
                        JOIN cards c ON c.id = p.card_id
                        JOIN businesses b ON b.id = p.business_id
                        WHERE p.business_id = $1
                        GROUP BY c.customer_id HAVING COUNT(DISTINCT (p.occurred_at AT TIME ZONE b.time_zone)::date) > 1
                    ) returned)::int AS "returningCardholders",
                    (SELECT COUNT(*) FROM cards c JOIN program_versions v ON v.id = c.program_version_id
                        WHERE c.business_id = $1 AND c.status = 'active' AND c.punches = v.required_punches - 1)::int AS "oneStampAway"
                """, row => new
                {
                    enrolledCardholders = row.GetInt32(0),
                    punches = row.GetInt32(1),
                    rewardsEarned = row.GetInt32(2),
                    rewardsRedeemed = row.GetInt32(3),
                    rewardsWaiting = row.GetInt32(4),
                    customersWithStackedRewards = row.GetInt32(5),
                    // People with stamps on more than one day, by the business's own clock.
                    returningCardholders = row.GetInt32(6),
                    oneStampAway = row.GetInt32(7),
                }, business.Id, Instant(from), Instant(to));
            return Json.Send(counts!);
        });

        // Notifications (section 7) -----------------------------------------------------------------

        partner.MapGet("/notifications", async (HttpContext context, ClaimsPrincipal user) =>
        {
            await using var db = await pool.OpenConnectionAsync();
            var business = await RequireBusiness(db, user.GetRequiredSubject());
            var query = context.Request.Query;
            var limit = query.ContainsKey("limit") ? JsNumber(Query(context.Request, "limit")) : 50;
            if (double.IsNaN(limit) || Math.Floor(limit) != limit || limit < 1 || limit > 100) throw ApiError.Invalid("invalidLimit", "limit must be 1 to 100.");
            var after = query.ContainsKey("after") ? DecodeCursor(Query(context.Request, "after")) : ((string Micros, Guid Id)?)null;
            var rows = await db.QueryAll(
                """
                SELECT id, kind, payload::text, created_at, read_at,
                       (EXTRACT(EPOCH FROM created_at) * 1000000)::bigint::text AS micros
                FROM notifications
                WHERE business_id = $1
                  AND ($2::bigint IS NULL OR (created_at, id) < (timestamptz 'epoch' + $2::bigint * interval '1 microsecond', $3::uuid))
                ORDER BY created_at DESC, id DESC
                LIMIT $4
                """, row => (Id: row.GetGuid(0), Kind: row.GetString(1), Payload: row.GetString(2), CreatedAt: row.GetFieldValue<DateTimeOffset>(3),
                    ReadAt: row.IsDBNull(4) ? (DateTimeOffset?)null : row.GetFieldValue<DateTimeOffset>(4), Micros: row.GetString(5)),
                business.Id, new NpgsqlParameter { NpgsqlDbType = NpgsqlDbType.Text, Value = (object?)after?.Micros ?? DBNull.Value },
                Database.NullableUuid(after?.Id), (int)limit + 1);
            var page = rows.Take((int)limit).ToList();
            return Json.Send(new
            {
                notifications = page.Select(row => new
                {
                    id = row.Id,
                    kind = row.Kind,
                    payload = JsonNode.Parse(row.Payload),
                    createdAt = WebJson.Iso(row.CreatedAt),
                    readAt = row.ReadAt is { } read ? WebJson.Iso(read) : null,
                }),
                nextCursor = rows.Count > limit && page.Count > 0 ? EncodeCursor(page[^1].Micros, page[^1].Id) : null,
            });
        });

        // Stands and activity (docs/web-connect.md), behind the same owner token check.
        partner.MapStands(pool);
    }

    /// <summary>The ?from= (optional) and ?to= (required) instants of a half-open range, as the Node API checks them.</summary>
    internal static (DateTimeOffset? From, DateTimeOffset To) Range(HttpRequest request)
    {
        var from = request.Query.ContainsKey("from") ? PartnerValidation.ParseInstant(Query(request, "from"), "from") : (DateTimeOffset?)null;
        var to = PartnerValidation.ParseInstant(Query(request, "to"), "to");
        if (from > to) throw ApiError.Invalid("invalidRange", "from must not be after to.");
        return (from, to);
    }

    /// <summary>A timestamptz parameter that may be null, for `$n::timestamptz IS NULL OR …`.</summary>
    internal static NpgsqlParameter Instant(DateTimeOffset? value) =>
        new() { NpgsqlDbType = NpgsqlDbType.TimestampTz, Value = value is { } at ? at.ToUniversalTime() : DBNull.Value };

    /// <summary>
    /// JavaScript's Number(text), which the Node API uses for ?limit=: surrounding spaces are ignored, an empty value is
    /// 0, and 0x/0o/0b prefixes count. NaN for anything else that isn't a number.
    /// </summary>
    private static double JsNumber(string? text)
    {
        if (text is null) return double.NaN;
        var value = PartnerValidation.JsTrim(text);
        if (value.Length == 0) return 0;
        if (value.Length > 2 && value[0] == '0' && char.ToLowerInvariant(value[1]) is 'x' or 'o' or 'b' && RadixPattern().IsMatch(value))
        {
            try { return Convert.ToInt64(value[2..], char.ToLowerInvariant(value[1]) switch { 'x' => 16, 'o' => 8, _ => 2 }); }
            catch (OverflowException) { return double.PositiveInfinity; }
        }
        return DecimalPattern().IsMatch(value) ? double.Parse(value, NumberStyles.Float, CultureInfo.InvariantCulture) : double.NaN;
    }

    [GeneratedRegex(@"^0(?:[xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)\z", RegexOptions.CultureInvariant)]
    private static partial Regex RadixPattern();

    [GeneratedRegex(@"^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z", RegexOptions.CultureInvariant)]
    private static partial Regex DecimalPattern();

    /// <summary>Notification cursors encode (created_at in microseconds since the epoch, id) so paging is exact.</summary>
    private static string EncodeCursor(string micros, Guid id) => Base64Url.EncodeToString(Encoding.UTF8.GetBytes($"{micros}.{id}"));

    private static (string Micros, Guid Id) DecodeCursor(string? cursor)
    {
        string? text;
        try { text = cursor is null ? null : Encoding.UTF8.GetString(Base64Url.DecodeFromChars(cursor)); }
        catch (FormatException) { text = null; }
        var match = text is null ? Match.Empty : CursorPattern().Match(text);
        if (!match.Success) throw ApiError.Invalid("invalidCursor", "Use the nextCursor from a previous response.");
        return (match.Groups[1].Value, Guid.Parse(match.Groups[2].Value));
    }

    [GeneratedRegex(@"^([0-9]{1,20})\.([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\z", RegexOptions.CultureInvariant)]
    private static partial Regex CursorPattern();

    /// <summary>
    /// The uploaded bytes, or null when the body isn't an image. Like the Node API, a JSON or text body is read (and
    /// must be well formed) and then refused; any other type, or a body with no type, is refused before its size or
    /// anything else is checked.
    /// </summary>
    private static async Task<byte[]?> ReadImage(HttpContext context)
    {
        var type = Json.MediaType(context.Request);
        if (type is not ("image/png" or "image/jpeg" or "application/json" or "text/plain"))
        {
            if (type is not null || context.Features.Get<IHttpRequestBodyDetectionFeature>()?.CanHaveBody == true) throw ImageProcessing.UnsupportedType();
            return null;
        }
        // Every other route keeps the server's 64 KB limit.
        if (context.Features.Get<IHttpMaxRequestBodySizeFeature>() is { IsReadOnly: false } size) size.MaxRequestBodySize = ImageProcessing.MaxUploadBytes;
        try
        {
            if (type is "image/png" or "image/jpeg") return await Json.ReadBytes(context.Request, ImageProcessing.MaxUploadBytes);
            if (await Json.ReadBody(context.Request, ImageProcessing.MaxUploadBytes) is null && type == "application/json") throw new BodyError(400);
            return null;
        }
        catch (BodyError error)
        {
            throw error.Status switch
            {
                413 => ImageProcessing.TooLarge(),
                _ => new ApiError(error.Status, "invalidBody", error.Message),
            };
        }
    }
}
