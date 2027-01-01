using System.Collections;
using Joeyy.Api;
using Joeyy.Api.Images;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Microsoft.Extensions.Options;
using Joeyy.Api.Web;

// JOEYY native NFC/Wallet API (the ASP.NET port of services/api/).
//   dotnet Joeyy.Api.dll            start the server
//   dotnet Joeyy.Api.dll migrate          apply services/api/db/migrations (MIGRATION_ROLE optional)
//   dotnet Joeyy.Api.dll migrate --check  list the ones not applied yet; exit code 3 if there are any
var env = Environment.GetEnvironmentVariables().Cast<DictionaryEntry>()
    .ToDictionary(entry => (string)entry.Key, entry => (string?)entry.Value);

try
{
    if (args.FirstOrDefault() == "migrate")
    {
        await using var migrationPool = Database.Create(env, maxPoolSize: 1);
        if (args.Skip(1).FirstOrDefault() == "--check")
        {
            var pending = await Migrator.Pending(migrationPool);
            Console.WriteLine(pending.Count == 0 ? "database is up to date" : $"{pending.Count} migration(s) not applied yet: {string.Join(", ", pending)}");
            return pending.Count == 0 ? 0 : 3;
        }
        await Migrator.Migrate(migrationPool, role: env.GetValueOrDefault("MIGRATION_ROLE") is { Length: > 0 } role ? role : null, log: Console.WriteLine);
        return 0;
    }

    // Validate the opt-in configuration before creating a pool or opening the listener.
    EnvironmentGuard.Check(env);
    var config = NativeConfig.FromEnvironment(env);
    var web = WebServices.FromEnvironment(env);
    var images = ImageStore.FromEnvironment(env);
    var unusedFor = ImageCleanup.FromEnvironment(env, images);
    var webWallet = web is null ? null : WebWalletConfig.FromEnvironment(env);
    await using var pool = Database.Create(env);
    if (config is not null) await NativeReadiness.Assert(pool);
    if (web is not null) await WebServices.AssertReady(pool, providerSignIn: new[] { AppleWebOptions.ServicesIdSetting, GoogleWebOptions.ClientIdSetting }.Any(name => !string.IsNullOrWhiteSpace(env.GetValueOrDefault(name))));

    using var verifierHttp = new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = false });
    using var push = config is null ? null : new ApplePush(config.Signer, config.Wwdr, config.PassType);
    var native = config is null ? null : NativeServices.Create(pool, config, verifierHttp, push!);

    // The website's passes can have their own Apple certificate, so they get their own push connection.
    using var webPush = webWallet is null ? null : new ApplePush(webWallet.Identity.Signer, webWallet.Identity.Wwdr, webWallet.PassType);
    if (webWallet is not null) web = web! with { Wallet = new WebWallet(pool, webWallet, webPush!.Send) };

    var builder = WebApplication.CreateBuilder(args);
    builder.Logging.ClearProviders();
    builder.Logging.AddJsonConsole();
    builder.WebHost.UseUrls($"http://{env.GetValueOrDefault("HOST") ?? "0.0.0.0"}:{env.GetValueOrDefault("PORT") ?? "8080"}");
    // Stop the workers before the pool closes; Container Apps sends SIGTERM on every revision change.
    builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = TimeSpan.FromSeconds(25));

    string? devKeyPath = null;
    if (env.GetValueOrDefault("NODE_ENV") != "test")
    {
        foreach (var relative in new[] { "../api", "../../api" })
        {
            var nodeApi = Path.GetFullPath(Path.Combine(builder.Environment.ContentRootPath, relative));
            if (File.Exists(Path.Combine(nodeApi, "package.json")))
            {
                devKeyPath = Path.Combine(nodeApi, ".dev", "signing-key.json");
                break;
            }
        }
    }

    var cleanup = unusedFor is { } keep ? new ImageCleanup(pool, images, keep) : null;
    var app = JoeyyApp.Build(builder, pool, native, images, runWorker: true, devKeyPath: devKeyPath, web: web, imageCleanup: cleanup);
    await app.RunAsync();
    return 0;
}
catch (Exception error) when (error is ConfigurationException or InvalidOperationException or OptionsValidationException)
{
    // Messages name settings or migrations, never secret values.
    Console.Error.WriteLine(error.Message);
    return 1;
}
catch (AggregateException errors) when (errors.Flatten().InnerExceptions.All(inner =>
    inner is ConfigurationException or InvalidOperationException or OptionsValidationException))
{
    // ValidateOnStart wraps multiple options errors in one AggregateException.
    foreach (var inner in errors.Flatten().InnerExceptions) Console.Error.WriteLine(inner.Message);
    return 1;
}
