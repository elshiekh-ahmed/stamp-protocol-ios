using Npgsql;

namespace Joeyy.Api.Auth;

/// <summary>
/// Prunes old refresh tokens and code rows: a minute after start (deploys restart the app, so an hourly-only timer
/// might rarely fire), then every hour. Node's server.ts does the same with setInterval. A failed run is logged and
/// tried again next time, so a database blip never stops the server.
/// </summary>
internal sealed partial class AuthCleanupService(NpgsqlDataSource pool, TimeProvider clock, ILogger<AuthCleanupService> log) : BackgroundService
{
    internal static readonly TimeSpan FirstRun = TimeSpan.FromMinutes(1);
    internal static readonly TimeSpan Interval = TimeSpan.FromHours(1);

    private readonly ILogger<AuthCleanupService> log = log;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await Task.Delay(FirstRun, clock, stoppingToken);
            await RunOnce(stoppingToken);
            using var timer = new PeriodicTimer(Interval, clock);
            while (await timer.WaitForNextTickAsync(stoppingToken)) await RunOnce(stoppingToken);
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
        {
            // Shutting down.
        }
    }

    internal async Task RunOnce(CancellationToken stoppingToken)
    {
        try
        {
            var (tokens, codes) = await SignInStore.PruneExpiredRecordsAsync(pool, clock.GetUtcNow(), stoppingToken);
            if (tokens + codes > 0) LogPruned(tokens, codes);
        }
        catch (Exception error) when (!stoppingToken.IsCancellationRequested)
        {
            // The type only: database messages can quote values.
            LogFailed(error.GetType().Name);
        }
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Sign-in cleanup removed {RefreshTokens} refresh tokens and {Codes} code rows.")]
    private partial void LogPruned(int refreshTokens, int codes);

    [LoggerMessage(Level = LogLevel.Error, Message = "Sign-in cleanup failed: {Reason}. Trying again in an hour.")]
    private partial void LogFailed(string reason);
}
