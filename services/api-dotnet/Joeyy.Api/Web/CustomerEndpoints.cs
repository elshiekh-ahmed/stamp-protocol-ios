using System.Security.Claims;
using System.Text.Json;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Microsoft.AspNetCore.WebUtilities;
using Npgsql;

namespace Joeyy.Api.Web;

/// <summary>
/// The iPhone app's cards, under /v1/customer with a customer token (docs/backend-spec.md, section 8.2). They are the
/// website's cards: the same tables, card rules and Wallet passes as /v1/web, for the account the token names. A stamp
/// from the app shows on the website and the other way round, because both find the same customers row by its subject.
/// </summary>
public static class CustomerEndpoints
{
    private const int LinkLimit = 4096;

    public static void MapCustomer(this WebApplication app, NpgsqlDataSource pool, WebServices services, IImageStore images, TimeProvider? time = null)
    {
        var clock = time ?? TimeProvider.System;
        var wallet = services.Wallet;
        var taps = new WebTaps(pool, new WebSessions(pool, services.SecureCookie, clock), services.ClaimUnknownStands, wallet, clock);
        var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Joeyy.Customer");
        var covers = new CoverLinks(images, log);

        var customer = app.MapGroup("/v1/customer").RequireAuthorization(AuthPolicies.Customer).WithApiErrors(log)
            .AddEndpointFilter(async (invocation, next) =>
            {
                invocation.HttpContext.Response.Headers.CacheControl = "no-store";
                return await next(invocation);
            });

        customer.MapGet("/cards", async (ClaimsPrincipal user) =>
        {
            var diner = await Diner(pool, user);
            // The connection goes back to the pool before covers are signed.
            var cards = await pool.With(null, async db =>
            {
                var states = await WebCards.Ordered(db, diner.CustomerId);
                if (wallet is not null) await wallet.Status(db, diner.CustomerId, states);
                return states;
            });
            await covers.Sign(cards);
            return WebJson.Send(new { cards });
        });

        // { url }: the link the chip gave the phone, from a scan in the app or from a tap that opened the app.
        // Answers like POST /v1/web/taps. Sending the same link again is safe: it answers replayed, with
        // alreadyStamped when the stamp it made is this account's.
        customer.MapPost("/taps", async (HttpContext context, ClaimsPrincipal user) =>
        {
            services.TapLimits.Address(context);
            var body = await Json.ReadBody(context.Request);
            var url = (body is { ValueKind: JsonValueKind.Object } value ? WebEndpoints.Text(value, "url") : null)
                ?? throw ApiError.Invalid("invalidBody", "Send the chip's link as url.");
            var diner = await Diner(pool, user);
            services.TapLimits.Diner(context, diner.CustomerId);
            if (Read(services.Tags, url) is not { } tap) return WebJson.Send(new WebTapResult("invalidTag"));
            var (answer, _, stamped) = await taps.Tap(tap, diner);
            // Not awaited: the worker works out the pushes, and Apple's answer mustn't slow the diner's.
            if (stamped is not null) _ = wallet?.Kick();
            // Signed after the stamp is saved, so a storage problem never costs a stamp.
            await covers.Sign(answer.State?.Program.Theme);
            return WebJson.Send(answer);
        });

        // The signed pass itself. It is the pass the website gives for the same card, so Wallet keeps one per café.
        customer.MapPost("/cards/{cardId}/pass", async (ClaimsPrincipal user, string cardId) =>
        {
            var diner = await Diner(pool, user);
            if (wallet is null) throw new ApiError(503, "walletUnavailable", "Apple Wallet isn't set up here yet.");
            var serial = WebEndpoints.Uuid(cardId) is { } id ? await wallet.PassFor(diner.CustomerId, id) : null;
            var bytes = serial is { } found ? await wallet.Render(found, diner.CustomerId) : null;
            return Results.Bytes(bytes ?? throw ApiError.NotFound("No card here yet."), WebWallet.MediaType);
        });
    }

    /// <summary>
    /// The signed-in account, in the shape the website's tap code takes. Sign-in creates the customers row, so a token
    /// without one belongs to an account that has since been deleted.
    /// </summary>
    private static async Task<WebSession> Diner(NpgsqlDataSource pool, ClaimsPrincipal user)
    {
        var subject = user.GetRequiredSubject();
        await using var db = await pool.OpenConnectionAsync();
        return await db.QueryFirst(
            "SELECT id, email, display_name FROM customers WHERE subject = $1",
            row => new WebSession(Guid.Empty, row.GetGuid(0), subject, row.IsDBNull(1) ? null : row.GetString(1), row.IsDBNull(2) ? null : row.GetString(2), null, null, default),
            subject) ?? throw new ApiError(401, "unauthorized", "Sign in again.");
    }

    /// <summary>
    /// The chip's message from its link. Chips made for the app spell it picc_data, the website's stands picc; both are
    /// the same NTAG 424 DNA message and are checked the same way. Null for anything that isn't a valid chip link.
    /// </summary>
    internal static VerifiedTap? Read(StandTags tags, string url)
    {
        if (url.Length > LinkLimit || !Uri.TryCreate(url, UriKind.Absolute, out var link) || link.Scheme != Uri.UriSchemeHttps) return null;
        var query = QueryHelpers.ParseQuery(link.Query);
        string? One(string name) => query.TryGetValue(name, out var values) && values.Count == 1 ? values[0] : null;
        return tags.Verify(One("picc_data") ?? One("picc"), One("cmac"), One("enc"));
    }
}
