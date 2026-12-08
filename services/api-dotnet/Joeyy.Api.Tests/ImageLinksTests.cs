using System.Net;
using System.Text;
using System.Web;
using Azure.Core;
using Azure.Core.Pipeline;
using Azure.Storage.Blobs;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Tests.Support;
using Joeyy.Api.Web;

namespace Joeyy.Api.Tests;

/// <summary>Signed image links, without a database or Azure.</summary>
public sealed class ImageLinksTests
{
    private const string Key = "businesses/11111111-1111-1111-1111-111111111111/cover/22222222-2222-2222-2222-222222222222.png";

    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now { get; set; } = new(2026, 12, 8, 12, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }

    private sealed class FakeCredential : TokenCredential
    {
        public override AccessToken GetToken(TokenRequestContext context, CancellationToken cancellation) => new("token", DateTimeOffset.MaxValue);
        public override ValueTask<AccessToken> GetTokenAsync(TokenRequestContext context, CancellationToken cancellation) => new(GetToken(context, cancellation));
    }

    /// <summary>Stands in for Azure's "lend me a signing key" call.</summary>
    private sealed class FakeStorage(Clock clock) : HttpMessageHandler
    {
        public int KeysLent;

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellation)
        {
            Assert.Equal("https://joeyytest.blob.core.windows.net/?restype=service&comp=userdelegationkey", request.RequestUri!.AbsoluteUri);
            Interlocked.Increment(ref KeysLent);
            await Task.Delay(20, cancellation);
            var xml = $"""
                <?xml version="1.0" encoding="utf-8"?><UserDelegationKey><SignedOid>oid</SignedOid><SignedTid>tid</SignedTid>
                <SignedStart>{clock.Now.AddMinutes(-5):yyyy-MM-ddTHH:mm:ssZ}</SignedStart><SignedExpiry>{clock.Now.AddHours(2):yyyy-MM-ddTHH:mm:ssZ}</SignedExpiry>
                <SignedService>b</SignedService><SignedVersion>2024-11-04</SignedVersion><Value>{Convert.ToBase64String(new byte[32])}</Value></UserDelegationKey>
                """;
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(xml, Encoding.UTF8, "application/xml") };
        }
    }

    [Fact]
    public async Task AzureLinksShowOneImageForAFewMinutesAndShareASigningKey()
    {
        var clock = new Clock();
        var storage = new FakeStorage(clock);
        var links = new AzureImageLinks("joeyytest", "images", TimeSpan.FromMinutes(15), new FakeCredential(), clock, new BlobClientOptions { Transport = new HttpClientTransport(storage) });
        var made = await Task.WhenAll(Enumerable.Range(0, 5).Select(_ => links.Url(Key)));
        Assert.Equal(1, storage.KeysLent);

        var url = new Uri(made[0]);
        Assert.Equal($"https://joeyytest.blob.core.windows.net/images/{Key}", url.GetLeftPart(UriPartial.Path));
        var query = HttpUtility.ParseQueryString(url.Query);
        // Read only, this blob only, HTTPS only, from 5 minutes ago (clock differences) to 15 minutes from now.
        Assert.Equal(("r", "b", "https", "2026-12-08T11:55:00Z", "2026-12-08T12:15:00Z"), (query["sp"], query["sr"], query["spr"], query["st"], query["se"]));
        Assert.NotEqual(query["sig"], HttpUtility.ParseQueryString(new Uri(await links.Url(Key.Replace("2222.png", "2223.png"))).Query)["sig"]);

        clock.Now = clock.Now.AddMinutes(99);
        await links.Url(Key);
        Assert.Equal(1, storage.KeysLent);
        // A link made now could outlive the signing key, so it's replaced.
        clock.Now = clock.Now.AddMinutes(2);
        await links.Url(Key);
        Assert.Equal(2, storage.KeysLent);
    }

    [Fact]
    public async Task LocalLinksOpenOneImageUntilTheyExpire()
    {
        var folder = Directory.CreateTempSubdirectory("joeyy-images-").FullName;
        var file = Path.Combine(folder, Key);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        await File.WriteAllTextAsync(file, "photo");
        await using var db = await TestDatabase.Create();
        var clock = new Clock();
        var links = new LocalImageLinks(folder, "http://localhost", TimeSpan.FromMinutes(15), clock);
        await using var app = await TestApp.Start(db.Pool, null, web: new WebServices { Tags = new StandTags(true), Images = links });
        var url = (await links.Url(Key))["http://localhost".Length..];
        var shown = await app.Get(url);
        Assert.Equal((200, "photo", "image/png"), (shown.Code, shown.Body, shown.Header("Content-Type")));
        Assert.Equal(404, (await app.Get((await links.Url(Key.Replace("2222.png", "2223.png")))["http://localhost".Length..])).Code);
        foreach (var bad in new[] { url.Replace("2222.png", "2223.png"), url.Replace("expires=1", "expires=2"), url[..^1], $"/dev/images/{Key}", (await links.Url("../secret.png"))["http://localhost".Length..].Replace("..", "%2e%2e") })
        {
            Assert.Contains((await app.Get(bad)).Code, new[] { 403, 404 });
        }
        Assert.Equal(403, (await app.Get(url.Replace("expires=1", "expires=2"))).Code);
        clock.Now = clock.Now.AddMinutes(15);
        Assert.Equal(403, (await app.Get(url)).Code);
        Directory.Delete(folder, recursive: true);
    }

    [Fact]
    public void Settings()
    {
        static IImageLinks From(params (string, string)[] values) => ImageLinks.FromEnvironment(values.ToDictionary(v => v.Item1, v => (string?)v.Item2));
        static void Refused(string mentions, params (string, string)[] values) => Assert.Contains(mentions, Assert.Throws<ConfigurationException>(() => From(values)).Message);
        Assert.IsType<AzureImageLinks>(From(("AZURE_STORAGE_ACCOUNT", "joeyytest")));
        Assert.IsType<LocalImageLinks>(From(("IMAGE_STORE", "local"), ("IMAGE_DIRECTORY", "images")));
        Refused("AZURE_STORAGE_ACCOUNT");
        Refused("AZURE_STORAGE_ACCOUNT", ("AZURE_STORAGE_ACCOUNT", "evil.example/"));
        Refused("AZURE_STORAGE_CONTAINER", ("AZURE_STORAGE_ACCOUNT", "joeyytest"), ("AZURE_STORAGE_CONTAINER", "a/b"));
        Refused("IMAGE_DIRECTORY", ("IMAGE_STORE", "local"));
        Refused("production", ("IMAGE_STORE", "local"), ("IMAGE_DIRECTORY", "images"), ("NODE_ENV", "production"));
        Refused("IMAGE_STORE", ("IMAGE_STORE", "s3"));
        Refused("IMAGE_URL_TTL_SECONDS", ("AZURE_STORAGE_ACCOUNT", "joeyytest"), ("IMAGE_URL_TTL_SECONDS", "30"));
    }
}
