using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Joeyy.Api.Native;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.Logging;

namespace Joeyy.Api.Tests;

/// <summary>Pushes against a stand-in for APNs that, like the real one, only speaks HTTP/2.</summary>
public sealed class ApplePushTests
{
    private const string PassType = "pass.com.example.card";

    [Fact]
    public async Task APushIsSentOverHttp2WithThePassTypeAsTopic()
    {
        (string Protocol, string Path, string? Topic) seen = default;
        await using var apns = await Apns(context =>
        {
            seen = (context.Request.Protocol, context.Request.Path, context.Request.Headers["apns-topic"]);
            return Task.CompletedTask;
        });
        using var push = Push(apns);

        Assert.False(await push.Send("abc123"));
        Assert.Equal(("HTTP/2", "/3/device/abc123", PassType), seen);
    }

    [Theory]
    [InlineData(410, "Unregistered")]
    [InlineData(400, "BadDeviceToken")]
    [InlineData(400, "DeviceTokenNotForTopic")]
    public async Task ATokenAppleNoLongerKnowsIsReportedAsGone(int status, string reason)
    {
        await using var apns = await Apns(context => Answer(context, status, reason));
        using var push = Push(apns);

        Assert.True(await push.Send("abc123"));
    }

    [Fact]
    public async Task ARefusalIsRetriedAndSaysWhyWithoutTheToken()
    {
        await using var apns = await Apns(context => Answer(context, 403, "BadCertificate"));
        using var push = Push(apns);

        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => push.Send("abc123"));
        Assert.Contains("403 BadCertificate", error.Message);
        Assert.DoesNotContain("abc123", error.Message);
    }

    private static Task Answer(HttpContext context, int status, string reason)
    {
        context.Response.StatusCode = status;
        return context.Response.WriteAsJsonAsync(new { reason });
    }

    private static async Task<WebApplication> Apns(RequestDelegate answer)
    {
        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(kestrel => kestrel.Listen(IPAddress.Loopback, 0, listen => listen.Protocols = HttpProtocols.Http2));
        var app = builder.Build();
        app.Run(answer);
        await app.StartAsync();
        return app;
    }

    private static ApplePush Push(WebApplication apns)
    {
        using var key = RSA.Create(2048);
        var request = new CertificateRequest("CN=test", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        return new ApplePush(certificate, certificate, PassType, new Uri(apns.Urls.First()));
    }
}
