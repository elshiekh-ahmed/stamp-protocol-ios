using System.Security.Claims;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Microsoft.AspNetCore.Http.Features;
using Npgsql;

namespace Joeyy.Api.Partner;

/// <summary>
/// The business owner's routes under /v1/partner, with the same paths, status codes and bodies as
/// services/api/src/routes/partner.ts. So far only image uploads; the rest are still Node only.
/// </summary>
public static class PartnerEndpoints
{
    /// <summary>The business whose owner signed in. Partner routes resolve it from the token, never from the client.</summary>
    private static async Task<Guid> RequireBusiness(NpgsqlDataSource pool, string subject)
    {
        await using var db = await pool.OpenConnectionAsync();
        var id = await db.QueryFirst<Guid?>(
            "SELECT b.id FROM businesses b JOIN business_owners o ON o.id = b.owner_id WHERE o.subject = $1",
            row => row.GetGuid(0), subject);
        return id ?? throw new ApiError(404, "businessNotFound", "Set up your business first.");
    }

    public static void MapPartner(this WebApplication app, NpgsqlDataSource pool, IImageStore images)
    {
        var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Partner");

        async ValueTask<object?> Errors(EndpointFilterInvocationContext invocation, EndpointFilterDelegate next)
        {
            try { return await next(invocation); }
            catch (ApiError error) { return Json.Send(new { error = error.Code, message = error.Message }, error.Status); }
            catch (Exception error)
            {
                log.LogError(error, "Partner request failed.");
                return Json.Send(new { error = "internal", message = "Something went wrong. Try again." }, 500);
            }
        }

        // Signing in is checked before the body is read.
        var partner = app.MapGroup("/v1/partner").RequireAuthorization(AuthPolicies.Partner).AddEndpointFilter(Errors);

        // The body is the image itself (image/png or image/jpeg), not JSON or a form.
        partner.MapPost("/images", async (HttpContext context, ClaimsPrincipal user) =>
        {
            var image = await ReadImage(context);
            var kind = context.Request.Query["kind"].ToString();
            if (!ImageProcessing.Kinds.Contains(kind)) throw ApiError.Invalid("invalidImageKind", $"kind must be one of {string.Join(", ", ImageProcessing.Kinds)}.");
            if (image is null) throw ImageProcessing.UnsupportedType();
            var businessId = await RequireBusiness(pool, user.GetRequiredSubject());
            var processed = await ImageProcessing.Process(image, kind);
            var key = ImageStore.NewKey(businessId, kind, processed.Extension);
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
                    """, businessId, kind, key, processed.ContentType, processed.Data.Length, processed.Width, processed.Height);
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
    }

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
                415 => ImageProcessing.UnsupportedType(),
                _ => new ApiError(error.Status, "invalidBody", error.Message),
            };
        }
    }
}
