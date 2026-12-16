using System.Globalization;
using System.Net;
using Microsoft.AspNetCore.HttpOverrides;

namespace Joeyy.Api.Infrastructure;

/// <summary>
/// TRUST_PROXY: whether to believe the X-Forwarded-For header, so rate limits see each phone's address instead of the
/// address of Azure's front door. Same setting name as the Node API, but stricter in two places (see the README):
/// "true" uses the address the proxy added (the rightmost), never a client-supplied one, and a whole number really
/// means a number of proxy hops.
/// </summary>
public static class ProxyForwarding
{
    public const string Setting = "TRUST_PROXY";
    private const int MaxHops = 10;

    /// <summary>
    /// The middleware settings for <paramref name="value"/>, or null when forwarded headers must be ignored.
    /// Throws <see cref="ConfigurationException"/> for a value it can't read, so the server never starts with a typo.
    /// </summary>
    public static ForwardedHeadersOptions? Parse(string? value)
    {
        var text = value?.Trim();
        if (string.IsNullOrEmpty(text) || text == "false") return null;

        var hops = -1;
        if (text.All(char.IsAsciiDigit))
        {
            if (!int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out hops) || hops > MaxHops) throw Invalid();
            // "0", "00" and so on: no proxies to trust.
            if (hops == 0) return null;
        }

        var options = new ForwardedHeadersOptions { ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto };
        // The defaults trust loopback only. Every mode below says exactly whom to trust instead.
        options.KnownProxies.Clear();
        options.KnownIPNetworks.Clear();

        if (text == "true")
        {
            // Any peer, one hop: the rightmost X-Forwarded-For entry, which the proxy itself appended.
            // Safe only because Container Apps' ingress is the only way to reach the container.
            options.ForwardLimit = 1;
            return options;
        }

        if (hops > 0)
        {
            options.ForwardLimit = hops;
            return options;
        }

        foreach (var entry in text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            if (entry.Contains('/'))
            {
                if (!System.Net.IPNetwork.TryParse(entry, out var network)) throw Invalid();
                options.KnownIPNetworks.Add(network);
            }
            else
            {
                if (!IPAddress.TryParse(entry, out var address)) throw Invalid();
                options.KnownProxies.Add(address);
            }
        }
        if (options.KnownProxies.Count == 0 && options.KnownIPNetworks.Count == 0) throw Invalid();
        // Walk back through up to MaxHops listed proxies; the first address that isn't one of them is the client.
        options.ForwardLimit = MaxHops;
        return options;
    }

    private static ConfigurationException Invalid() => new(
        $"{Setting} must be true, false, a number of proxy hops (1-{MaxHops}), or comma-separated IP addresses and CIDR ranges.");

    /// <summary>
    /// Adds the forwarded-headers middleware when TRUST_PROXY asks for it. Call it before routing, rate limiting and
    /// anything else that reads the client's address.
    /// </summary>
    public static WebApplication UseProxyForwarding(this WebApplication app)
    {
        var options = Parse(app.Configuration[Setting]);
        if (options is not null) app.UseForwardedHeaders(options);
        return app;
    }
}
