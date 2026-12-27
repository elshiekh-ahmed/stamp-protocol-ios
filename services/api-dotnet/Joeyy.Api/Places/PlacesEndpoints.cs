using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Joeyy.Api.Dev;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Partner;
using Joeyy.Api.Web;
using Npgsql;

namespace Joeyy.Api.Places;

/// <summary>
/// Places (spec section 8.2), ported from services/api/src/routes/places.ts: find a business by name or client ID,
/// then read it with its live card. Open to anyone, no sign-in: a place's name, location and card are public, like a
/// menu in the window, and the website's Discover page shows them before anyone signs in. Nothing here is about a
/// customer. Only businesses with a published card are places; one still being set up reads the same as an ID that
/// doesn't exist.
/// </summary>
public static partial class PlacesEndpoints
{
    private const int SearchLimit = 20;
    private const int ListLimit = 50;

    private const string PlaceColumns = $"""
        {BusinessRow.Columns},
        v.id, v.version, v.required_punches, v.reward_description, v.theme::text, v.cover_key, v.published_at, v.min_minutes_between_stamps
        """;

    private const string PlaceFrom = "FROM businesses b JOIN program_versions v ON v.id = b.current_version_id AND v.business_id = b.id";

    /// <summary>
    /// Leaves out the JOEYY Dev app's test businesses, so the test website, which shares the dev database, never shows
    /// them. Only that app asks for them, with ?includeTest=1.
    /// </summary>
    private const string NotTest = $"NOT EXISTS (SELECT 1 FROM business_owners o WHERE o.id = b.owner_id AND o.subject LIKE '{TestBusinessEndpoints.SubjectPrefix}%')";

    private static (BusinessRow Business, VersionRow Version) ReadPlace(NpgsqlDataReader row) => (BusinessRow.Read(row), VersionRow.Read(row, 6));

    /// <summary>A place is its business (the same fields the partner app sees) and its live card (section 3.1).</summary>
    private static async Task<JsonObject> PlaceJson(IImageStore images, (BusinessRow Business, VersionRow Version) place)
    {
        var json = await PartnerEndpoints.BusinessJson(images, place.Business);
        json["program"] = await PartnerEndpoints.VersionJson(images, place.Version);
        return json;
    }

    private static ApiError PlaceNotFound() => new(404, "placeNotFound", "This place isn't on JOEYY.");

    /// <summary>Escapes LIKE wildcards so a search for "100%" means the text, not a pattern.</summary>
    private static string LikeText(string text) => LikeWildcards().Replace(text, @"\$0");

    [GeneratedRegex(@"[\\%_]", RegexOptions.CultureInvariant)]
    private static partial Regex LikeWildcards();

    private static string ParseQuery(string? value)
    {
        var query = value is null ? "" : PartnerValidation.JsTrim(value);
        if (query.Length == 0) throw ApiError.Invalid("invalidQuery", "Type a place's name to search.");
        // A client ID is 36 characters; names are at most NameLimit.
        if (PartnerValidation.CharacterCount(query) > Math.Max(PartnerValidation.NameLimit, 36)) throw ApiError.Invalid("invalidQuery", "Use a shorter search.");
        return query;
    }

    /// <param name="testBusinesses">Whether this server has test businesses. Without it, ?includeTest is ignored.</param>
    public static void MapPlaces(this WebApplication app, NpgsqlDataSource pool, IImageStore images, bool testBusinesses)
    {
        // A fixed piece of SQL either way; nothing from the request is put into it.
        string Listed(HttpRequest request) => testBusinesses && PartnerEndpoints.Query(request, "includeTest") == "1" ? "TRUE" : NotTest;

        var places = app.MapGroup("/v1/places").WithApiErrors(app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Places"));

        places.MapGet("/", async (HttpRequest request) =>
        {
            List<(BusinessRow, VersionRow)> rows;
            // The connection goes back to the pool before image links are signed.
            await using (var db = await pool.OpenConnectionAsync())
            {
                if (!request.Query.ContainsKey("query"))
                {
                    // No query: the Discover list. Live places only, meaning a published card and at least one linked
                    // stand, since a diner can't collect anything at a place with no stand yet.
                    rows = await db.QueryAll(
                        $"""
                        SELECT {PlaceColumns} {PlaceFrom}
                        WHERE EXISTS (SELECT 1 FROM readers r WHERE r.business_id = b.id AND r.kind = 'stand' AND r.status = 'active')
                          AND {Listed(request)}
                        ORDER BY b.created_at DESC, b.id
                        LIMIT $1
                        """, ReadPlace, ListLimit);
                }
                else
                {
                    var query = ParseQuery(PartnerEndpoints.Query(request, "query"));
                    // An exact client ID first, then names that start with the query, then names that contain it.
                    rows = await db.QueryAll(
                        $"""
                        SELECT {PlaceColumns} {PlaceFrom}
                        WHERE (b.name ILIKE '%' || $1 || '%' OR b.id = $2::uuid) AND {Listed(request)}
                        ORDER BY b.id = $2::uuid IS TRUE DESC, b.name ILIKE $1 || '%' DESC, lower(b.name), b.id
                        LIMIT $3
                        """, ReadPlace, LikeText(query), Database.NullableUuid(WebEndpoints.Uuid(query)), SearchLimit);
                }
            }
            return Json.Send(new { places = await Task.WhenAll(rows.Select(row => PlaceJson(images, row))) });
        });

        places.MapGet("/{placeId}", async (HttpRequest request, string placeId) =>
        {
            if (WebEndpoints.Uuid(placeId) is not { } id) throw PlaceNotFound();
            var place = await pool.With(null, db => db.QueryFirst($"SELECT {PlaceColumns} {PlaceFrom} WHERE b.id = $1 AND {Listed(request)}", row => (Found: true, Place: ReadPlace(row)), id));
            if (!place.Found) throw PlaceNotFound();
            return Json.Send(await PlaceJson(images, place.Place));
        });
    }
}
