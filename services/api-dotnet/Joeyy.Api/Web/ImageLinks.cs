using System.Buffers.Text;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Azure.Core;
using Azure.Identity;
using Azure.Storage.Blobs;
using Azure.Storage.Blobs.Models;
using Azure.Storage.Sas;
using Joeyy.Api.Infrastructure;

namespace Joeyy.Api.Web;

/// <summary>Turns a stored image's key into a link that shows that one image for a few minutes. Mirrors url() in services/api/src/images.ts.</summary>
public interface IImageLinks
{
    Task<string> Url(string key);
}

/// <summary>
/// Azure Blob Storage links, signed with a key Microsoft Entra lends this server's identity, so no storage
/// password exists anywhere. One signing key lasts 2 hours and signs many links.
/// </summary>
public sealed class AzureImageLinks(string account, string container, TimeSpan lifetime, TokenCredential? credential = null, TimeProvider? time = null, BlobClientOptions? options = null) : IImageLinks
{
    private static readonly TimeSpan KeyLifetime = TimeSpan.FromHours(2);
    private static readonly TimeSpan ClockSkew = TimeSpan.FromMinutes(5);
    /// <summary>A slow storage service shouldn't hold up an answer for longer than this.</summary>
    private static readonly TimeSpan SigningTimeout = TimeSpan.FromSeconds(5);

    private readonly BlobServiceClient service = new(new Uri($"https://{account}.blob.core.windows.net"), credential ?? new DefaultAzureCredential(), options);
    private readonly TimeProvider clock = time ?? TimeProvider.System;
    private readonly SemaphoreSlim gate = new(1, 1);
    private UserDelegationKey? signingKey;

    public async Task<string> Url(string key)
    {
        var signer = await SigningKey();
        var now = clock.GetUtcNow();
        var sas = new BlobSasBuilder(BlobSasPermissions.Read, now + lifetime)
        {
            BlobContainerName = container,
            BlobName = key,
            Resource = "b",
            StartsOn = now - ClockSkew,
            Protocol = SasProtocol.Https,
        };
        return $"{service.Uri.GetLeftPart(UriPartial.Authority)}/{container}/{key}?{sas.ToSasQueryParameters(signer, account)}";
    }

    /// <summary>Replaced before a link could outlive it. Requests that arrive together share one fetch.</summary>
    private async Task<UserDelegationKey> SigningKey()
    {
        using var timeout = new CancellationTokenSource(SigningTimeout);
        await gate.WaitAsync(timeout.Token);
        try
        {
            var now = clock.GetUtcNow();
            if (signingKey is null || signingKey.SignedExpiresOn <= now + lifetime + ClockSkew)
            {
                signingKey = (await service.GetUserDelegationKeyAsync(now - ClockSkew, now + KeyLifetime, timeout.Token)).Value;
            }
            return signingKey;
        }
        finally { gate.Release(); }
    }
}

/// <summary>
/// Development only: images in a folder (the one the Node API's IMAGE_STORE=local writes), served by this API
/// through signed, expiring links that behave like Azure's.
/// </summary>
public sealed partial class LocalImageLinks(string directory, string baseUrl, TimeSpan lifetime, TimeProvider? time = null) : IImageLinks
{
    /// <summary>New on every start, so old links stop working when the server restarts.</summary>
    private readonly byte[] secret = RandomNumberGenerator.GetBytes(32);
    private readonly TimeProvider clock = time ?? TimeProvider.System;

    [GeneratedRegex(@"^businesses/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/(logo|cover)/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.(png|jpg)\z", RegexOptions.CultureInvariant)]
    private static partial Regex KeyPattern();

    public Task<string> Url(string key)
    {
        var expires = (clock.GetUtcNow() + lifetime).ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture);
        return Task.FromResult($"{baseUrl}/dev/images/{key}?expires={expires}&signature={Sign(key, expires)}");
    }

    private string Sign(string key, string expires) => Base64Url.EncodeToString(HMACSHA256.HashData(secret, Encoding.UTF8.GetBytes($"{key}\n{expires}")));

    public void Map(WebApplication app) => app.MapGet("/dev/images/{**key}", (HttpContext context, string key) =>
    {
        var expires = context.Request.Query["expires"].ToString();
        var signed = CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(context.Request.Query["signature"].ToString()), Encoding.UTF8.GetBytes(Sign(key, expires)));
        // The key check keeps a malformed one from leaving the folder.
        if (!signed || !KeyPattern().IsMatch(key) || long.Parse(expires, CultureInfo.InvariantCulture) <= clock.GetUtcNow().ToUnixTimeSeconds())
        {
            return Json.Send(new { error = "forbidden", message = "This image link is invalid or has expired." }, 403);
        }
        var file = Path.Combine(directory, key);
        if (!File.Exists(file)) return Json.Send(new { error = "notFound", message = "No such image." }, 404);
        context.Response.Headers.CacheControl = "private, max-age=86400, immutable";
        return Results.File(Path.GetFullPath(file), key.EndsWith(".png", StringComparison.Ordinal) ? "image/png" : "image/jpeg");
    });
}

/// <summary>
/// Swaps a card theme's coverKey for a fresh coverURL. Runs after the tap's transaction: a card without its photo
/// is fine, but a storage problem must never cost a diner their stamp. Saved tap answers hold the key, so a retry
/// gets a fresh link.
/// </summary>
public sealed class CoverLinks(IImageLinks links, ILogger log)
{
    public async Task Sign(JsonObject? theme)
    {
        if (theme is null || !theme.Remove("coverKey", out var key) || key is null) return;
        try { theme["coverURL"] = await links.Url(key.GetValue<string>()); }
        catch (Exception error) { log.LogError(error, "Cover link failed; the card was sent without its photo."); }
    }

    /// <summary>All at once, so a storage outage delays a page by one timeout, not one per card.</summary>
    public Task Sign(IEnumerable<WebCardState> states) => Task.WhenAll(states.Select(state => Sign(state.Program.Theme)));
}

public static partial class ImageLinks
{
    [GeneratedRegex(@"^[a-z0-9]{3,24}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AccountPattern();

    [GeneratedRegex(@"^[a-z0-9](?:[a-z0-9]|-(?=[a-z0-9])){2,62}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ContainerPattern();

    /// <summary>IMAGE_STORE and the AZURE_STORAGE_* settings, with the Node API's rules. Local also needs IMAGE_DIRECTORY.</summary>
    public static IImageLinks FromEnvironment(IReadOnlyDictionary<string, string?> env)
    {
        if (!int.TryParse(env.GetValueOrDefault("IMAGE_URL_TTL_SECONDS") ?? "900", NumberStyles.None, CultureInfo.InvariantCulture, out var seconds) || seconds is < 60 or > 3600)
        {
            throw new ConfigurationException("IMAGE_URL_TTL_SECONDS must be a whole number from 60 to 3600.");
        }
        var lifetime = TimeSpan.FromSeconds(seconds);
        switch (env.GetValueOrDefault("IMAGE_STORE") ?? "azure")
        {
            case "local":
                if (env.GetValueOrDefault("NODE_ENV") == "production") throw new ConfigurationException("IMAGE_STORE=local is not allowed when NODE_ENV=production.");
                if (env.GetValueOrDefault("IMAGE_DIRECTORY") is not { Length: > 0 } directory) throw new ConfigurationException("IMAGE_STORE=local needs IMAGE_DIRECTORY, for example services/api/.dev/images.");
                return new LocalImageLinks(directory, (env.GetValueOrDefault("PUBLIC_BASE_URL") ?? $"http://localhost:{env.GetValueOrDefault("PORT") ?? "8080"}").TrimEnd('/'), lifetime);
            case "azure":
                if (env.GetValueOrDefault("AZURE_STORAGE_ACCOUNT") is not { } account || !AccountPattern().IsMatch(account)) throw new ConfigurationException("IMAGE_STORE=azure needs AZURE_STORAGE_ACCOUNT, the storage account's name.");
                var container = env.GetValueOrDefault("AZURE_STORAGE_CONTAINER") ?? "images";
                if (!ContainerPattern().IsMatch(container)) throw new ConfigurationException("AZURE_STORAGE_CONTAINER is not a valid container name.");
                return new AzureImageLinks(account, container, lifetime);
            default:
                throw new ConfigurationException("IMAGE_STORE must be \"azure\" or \"local\".");
        }
    }
}
