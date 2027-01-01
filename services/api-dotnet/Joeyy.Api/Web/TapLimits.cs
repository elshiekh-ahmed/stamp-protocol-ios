using System.Globalization;
using Joeyy.Api.Infrastructure;

namespace Joeyy.Api.Web;

/// <summary>
/// Limits on the routes that stamp or redeem (taps and redeem windows), which each check a chip and write in a
/// transaction. Per diner it is tight: nobody taps more than a few times a minute. Per address it is generous, because a
/// café's Wi-Fi puts every phone at the counter behind one address. Same limits as services/api/src/routes/web.ts.
/// One instance is shared by /v1/web and /v1/customer, which stamp the same customers' cards.
/// </summary>
public sealed class TapLimits(int perDiner = TapLimits.PerDinerPerMinute, int perAddress = TapLimits.PerAddressPerMinute, TimeProvider? time = null)
{
    public const int PerDinerPerMinute = 30;
    public const int PerAddressPerMinute = 300;

    private readonly RateLimiter diners = new(perDiner, TimeSpan.FromMinutes(1), time);
    private readonly RateLimiter addresses = new(perAddress, TimeSpan.FromMinutes(1), time);

    public void Address(HttpContext context) => Refuse(context, addresses.TryHit(context.Connection.RemoteIpAddress?.ToString() ?? "unknown"));

    public void Diner(HttpContext context, Guid customerId) => Refuse(context, diners.TryHit(customerId.ToString()));

    private static void Refuse(HttpContext context, int? wait)
    {
        if (wait is null) return;
        context.Response.Headers.RetryAfter = wait.Value.ToString(CultureInfo.InvariantCulture);
        throw new ApiError(429, "tooManyRequests", "Too many tries. Wait a bit and try again.");
    }
}
