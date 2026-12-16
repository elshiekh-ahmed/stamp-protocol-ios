using System.Collections;
using Joeyy.Api.Infrastructure;
using Npgsql;

namespace Joeyy.Api.Tests.Support;

/// <summary>
/// A fresh schema with every migration applied, dropped afterwards. Uses PG* settings from the environment: a
/// local PostgreSQL (CI's service, or 127.0.0.1:55432 by default), or a remote one such as the Azure dev server
/// only when JOEYY_TEST_REMOTE_DB=1 says so. Every test touches only its own test_… schema.
/// </summary>
public sealed class TestDatabase : IAsyncDisposable
{
    public const string RemoteOptIn = "JOEYY_TEST_REMOTE_DB";

    public static IReadOnlyDictionary<string, string?> Env { get; } = LoadEnv();

    private static Dictionary<string, string?> LoadEnv()
    {
        var env = new Dictionary<string, string?>();
        foreach (DictionaryEntry entry in Environment.GetEnvironmentVariables())
        {
            if (entry.Key is string key && key.StartsWith("PG", StringComparison.Ordinal)) env[key] = entry.Value as string;
        }

        var host = env.GetValueOrDefault("PGHOST");
        if (string.IsNullOrEmpty(host) || host is "127.0.0.1" or "localhost")
        {
            // Local: the throwaway server's defaults fill in anything not set.
            var local = new Dictionary<string, string?>
            {
                ["PGHOST"] = "127.0.0.1", ["PGPORT"] = "55432", ["PGDATABASE"] = "joeyy",
                ["PGUSER"] = "joeyy", ["PGPASSWORD"] = "joeyy", ["PGSSLMODE"] = "disable",
            };
            foreach (var (key, value) in local)
            {
                if (string.IsNullOrEmpty(env.GetValueOrDefault(key))) env[key] = value;
            }
            return env;
        }

        if (Environment.GetEnvironmentVariable(RemoteOptIn) != "1")
        {
            throw new InvalidOperationException(
                $"PGHOST={host} isn't local. To run the tests there (in throwaway test_… schemas), also set {RemoteOptIn}=1.");
        }
        // Remote: no local defaults. Without PGPASSWORD, Database.Create signs in with Entra (az login) over verified TLS.
        foreach (var key in new[] { "PGDATABASE", "PGUSER" })
        {
            if (string.IsNullOrEmpty(env.GetValueOrDefault(key))) throw new InvalidOperationException($"{key} must be set to test against {host}.");
        }
        return env;
    }

    public string Schema { get; }
    public NpgsqlDataSource Pool { get; }

    private TestDatabase(string schema)
    {
        Schema = schema;
        Pool = Database.Create(Env, searchPath: schema, maxPoolSize: 8);
    }

    public static async Task<TestDatabase> Create()
    {
        var schema = $"test_{DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()}_{Random.Shared.Next(1_000_000)}";
        await using (var admin = Database.Create(Env, maxPoolSize: 1))
        await using (var connection = await admin.OpenConnectionAsync())
        {
            await connection.Execute($"CREATE SCHEMA {schema}");
        }
        var database = new TestDatabase(schema);
        await Migrator.Migrate(database.Pool);
        return database;
    }

    /// <summary>A genuinely separate pool on the same schema, like a second server process.</summary>
    public NpgsqlDataSource NewPool(int maxPoolSize = 4) => Database.Create(Env, searchPath: Schema, maxPoolSize: maxPoolSize);

    public async Task<int> Execute(string sql, params object?[] args)
    {
        await using var connection = await Pool.OpenConnectionAsync();
        return await connection.Execute(sql, args);
    }

    public async Task<T?> Scalar<T>(string sql, params object?[] args)
    {
        await using var connection = await Pool.OpenConnectionAsync();
        await using var command = connection.Command(sql, args);
        var value = await command.ExecuteScalarAsync();
        return value is null or DBNull ? default : (T)value;
    }

    public async ValueTask DisposeAsync()
    {
        await Pool.DisposeAsync();
        await using var admin = Database.Create(Env, maxPoolSize: 1);
        await using var connection = await admin.OpenConnectionAsync();
        await connection.Execute($"DROP SCHEMA {Schema} CASCADE");
    }
}
