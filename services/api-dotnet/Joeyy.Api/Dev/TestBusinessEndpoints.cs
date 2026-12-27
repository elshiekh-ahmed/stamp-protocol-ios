using System.Security.Claims;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Partner;
using Microsoft.AspNetCore.Mvc;
using Npgsql;

namespace Joeyy.Api.Dev;

/// <summary>
/// Test businesses for the JOEYY Dev app: a name is enough, no sign-in. Each one gets its own throwaway owner, so the
/// one-business-per-owner rule and every /v1/partner route work on it unchanged. .NET only.
/// Mapped only in guest (prototype) mode or AUTH_MODE=dev (see JoeyyApp). The server refuses to start in production
/// with either, so prod never has these routes.
/// </summary>
public static class TestBusinessEndpoints
{
    /// <summary>
    /// What a throwaway owner's subject starts with. Real ones start with their sign-in method ("email:", "google:",
    /// "apple:"), so the two can't collide. Places leaves these businesses out (PlacesEndpoints, places.ts).
    /// </summary>
    public const string SubjectPrefix = "test:";

    public static void MapTestBusinesses(this WebApplication app, NpgsqlDataSource pool, IImageStore images)
    {
        var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.TestBusinesses");

        // Open to anyone who can reach the dev server, so it shares sign-in's limit per client address.
        app.MapPost("/v1/dev/businesses", async (HttpContext context, [FromServices] SignInStore store) =>
        {
            // The answer holds tokens.
            context.Response.Headers.CacheControl = "no-store";
            var input = PartnerValidation.ParseBusiness(await PartnerEndpoints.Body(context.Request));
            // There is no business to have uploaded an image yet.
            if (input.LogoKey is not null) throw PartnerValidation.UnknownImage();
            var subject = $"{SubjectPrefix}{Guid.NewGuid()}";
            var (business, session) = await pool.Transaction(async (db, cancellation) =>
            {
                // Creates the owner too.
                var session = await store.SignInAsync(db, AuthAudience.Partner, subject, null, cancellation);
                var business = await db.QueryFirst(
                    $"""
                    INSERT INTO businesses AS b (owner_id, name, location, time_zone)
                    SELECT o.id, $2, $3, $4 FROM business_owners o WHERE o.subject = $1
                    RETURNING {BusinessRow.Columns}
                    """, BusinessRow.Read, subject, input.Name, input.Location, input.TimeZone);
                return (business!, session);
            }, context.RequestAborted);
            return Json.Send(new { business = await PartnerEndpoints.BusinessJson(images, business), session }, 201);
        }).AllowAnonymous().RequireRateLimiting(SignInEndpoints.RateLimitPolicy).WithApiErrors(log);

        // Removes the caller's test business and everything in it. A real business is never deleted here.
        app.MapDelete("/v1/dev/businesses/current", async (HttpContext context, ClaimsPrincipal user) =>
        {
            var subject = user.GetRequiredSubject();
            if (!subject.StartsWith(SubjectPrefix, StringComparison.Ordinal))
            {
                throw new ApiError(403, "notATestBusiness", "Only test businesses can be deleted.");
            }
            await pool.Transaction(async (db, _) =>
            {
                await db.Execute("DELETE FROM auth_refresh_tokens WHERE audience = 'partner' AND subject = $1", subject);
                // Its business, card versions, customers' cards and images go with it (ON DELETE CASCADE).
                return await db.Execute("DELETE FROM business_owners WHERE subject = $1", subject);
            }, context.RequestAborted);
            return Results.StatusCode(StatusCodes.Status204NoContent);
        }).RequireAuthorization(AuthPolicies.Partner).WithApiErrors(log);
    }
}
