using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;
using Joeyy.Api.Auth;
using Joeyy.Api.Images;
using Joeyy.Api.Native;
using Joeyy.Api.Web;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Npgsql;

namespace Joeyy.Api.Tests.Support;

public sealed record Reply(HttpStatusCode Status, string Body, HttpResponseMessage Response)
{
    public int Code => (int)Status;
    public JsonElement Json => JsonDocument.Parse(Body).RootElement;
    public string? Header(string name) =>
        Response.Headers.TryGetValues(name, out var values) || Response.Content.Headers.TryGetValues(name, out values) ? string.Join(",", values) : null;
}

/// <summary>The real app on an in-memory test server, like Fastify's inject().</summary>
public sealed class TestApp : IAsyncDisposable
{
    private readonly WebApplication app;
    private readonly string? imageFolder;
    public HttpClient Client { get; }

    private TestApp(WebApplication app, string? imageFolder)
    {
        this.app = app;
        this.imageFolder = imageFolder;
        Client = app.GetTestClient();
    }

    /// <summary>Without <paramref name="images"/>, images go to a new folder that's deleted with the app.</summary>
    /// <param name="settings">Extra configuration (environment-variable names such as TRUST_PROXY or SIGN_IN_METHODS).</param>
    /// <param name="services">
    /// Extra registrations. They run before JoeyyApp.Build adds the app's own, so to override something the app also
    /// configures (such as an HttpClient's handler), use PostConfigure, which always runs last.
    /// </param>
    /// <param name="routes">Extra test-only endpoints, mapped after the app's own and before it starts.</param>
    public static async Task<TestApp> Start(NpgsqlDataSource pool, NativeServices? native, ILoggerProvider? logs = null, WebServices? web = null, TimeProvider? time = null,
        IImageStore? images = null, IReadOnlyDictionary<string, string?>? settings = null, Action<IServiceCollection>? services = null,
        Action<WebApplication>? routes = null)
    {
        var imageFolder = images is null ? Directory.CreateTempSubdirectory("joeyy-images-").FullName : null;
        images ??= new LocalImageStore(imageFolder!, "http://localhost", TimeSpan.FromMinutes(15));
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions { EnvironmentName = "Testing" });
        builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?> { ["Auth:Mode"] = "dev" });
        if (settings is not null) builder.Configuration.AddInMemoryCollection(settings);
        builder.WebHost.UseTestServer();
        builder.Logging.ClearProviders();
        if (logs is not null)
        {
            builder.Logging.AddProvider(logs);
            builder.Logging.SetMinimumLevel(LogLevel.Trace);
        }
        services?.Invoke(builder.Services);
        var app = JoeyyApp.Build(builder, pool, native, images, web: web, time: time);
        routes?.Invoke(app);
        await app.StartAsync();
        return new TestApp(app, imageFolder);
    }

    public async Task<Reply> Send(HttpMethod method, string path, string? token = null, object? json = null,
        Dictionary<string, string>? headers = null, string? rawBody = null, string contentType = "application/json")
    {
        using var request = new HttpRequestMessage(method, path);
        if (token is not null) request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        foreach (var (name, value) in headers ?? []) request.Headers.TryAddWithoutValidation(name, value);
        var body = rawBody ?? (json is null ? null : JsonSerializer.Serialize(json));
        if (body is not null) request.Content = new StringContent(body, Encoding.UTF8, contentType);
        var response = await Client.SendAsync(request);
        return new Reply(response.StatusCode, await response.Content.ReadAsStringAsync(), response);
    }

    /// <summary>Sends raw bytes, as the apps upload images.</summary>
    public async Task<Reply> SendBytes(string path, string? token, byte[] body, string? contentType)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, path) { Content = new ByteArrayContent(body) };
        if (contentType is not null) request.Content.Headers.TryAddWithoutValidation("Content-Type", contentType);
        if (token is not null) request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        var response = await Client.SendAsync(request);
        return new Reply(response.StatusCode, await response.Content.ReadAsStringAsync(), response);
    }

    /// <summary>An access token for a business owner, signed like the sign-in routes sign them.</summary>
    public string PartnerToken(string subject) => app.Services.GetRequiredService<TokenSigner>().Sign(AuthAudience.Partner, subject);

    public string CustomerToken(string subject) => app.Services.GetRequiredService<TokenSigner>().Sign(AuthAudience.Customer, subject);

    /// <summary>The app's services, to check how something was configured.</summary>
    public IServiceProvider Services => app.Services;

    /// <summary>Calls the API as the signed-in owner <paramref name="subject"/>, like asPartner in the Node tests.</summary>
    public Task<Reply> Partner(string subject, HttpMethod method, string path, object? json = null) => Send(method, path, PartnerToken(subject), json);

    /// <summary>Sends a request built directly on the server side, for headers HttpClient refuses to send (an empty Authorization).</summary>
    public async Task<(int Status, string Body)> SendRaw(string method, string path, Action<Microsoft.AspNetCore.Http.HttpContext> configure)
    {
        var context = await app.GetTestServer().SendAsync(context =>
        {
            context.Request.Method = method;
            context.Request.Path = path;
            configure(context);
        });
        return (context.Response.StatusCode, await new StreamReader(context.Response.Body).ReadToEndAsync());
    }

    /// <summary>
    /// A request from the given client address (the test server has none of its own), optionally through a proxy that
    /// sent X-Forwarded-For. For rate limits and TRUST_PROXY.
    /// </summary>
    public async Task<(int Status, string Body, Microsoft.AspNetCore.Http.IHeaderDictionary Headers)> From(
        string peer, string method, string path, string? json = null, string? forwardedFor = null)
    {
        var context = await app.GetTestServer().SendAsync(context =>
        {
            context.Connection.RemoteIpAddress = IPAddress.Parse(peer);
            context.Request.Method = method;
            context.Request.Path = path;
            if (forwardedFor is not null) context.Request.Headers["X-Forwarded-For"] = forwardedFor;
            if (json is not null)
            {
                var bytes = Encoding.UTF8.GetBytes(json);
                context.Request.ContentType = "application/json";
                context.Request.ContentLength = bytes.Length;
                context.Request.Body = new MemoryStream(bytes);
            }
        });
        return (context.Response.StatusCode, await new StreamReader(context.Response.Body).ReadToEndAsync(), context.Response.Headers);
    }

    public Task<Reply> Get(string path, string? token = null, Dictionary<string, string>? headers = null) => Send(HttpMethod.Get, path, token, headers: headers);
    public Task<Reply> Post(string path, string? token = null, object? json = null) => Send(HttpMethod.Post, path, token, json);
    public Task<Reply> Delete(string path, string? token = null) => Send(HttpMethod.Delete, path, token);

    public async ValueTask DisposeAsync()
    {
        Client.Dispose();
        await app.StopAsync();
        await app.DisposeAsync();
        if (imageFolder is not null) Directory.Delete(imageFolder, recursive: true);
    }
}

/// <summary>Captures every log line so tests can check nothing sensitive is written.</summary>
public sealed class CapturingLogs : ILoggerProvider
{
    public ConcurrentQueue<string> Lines { get; } = new();
    public ILogger CreateLogger(string categoryName) => new Logger(this, categoryName);
    public void Dispose() { }

    private sealed class Logger(CapturingLogs owner, string category) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            owner.Lines.Enqueue($"{category} {logLevel} {formatter(state, exception)} {exception}");
    }
}
