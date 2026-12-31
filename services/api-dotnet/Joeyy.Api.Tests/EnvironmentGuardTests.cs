using Joeyy.Api.Infrastructure;

namespace Joeyy.Api.Tests;

/// <summary>Test and prod never start with each other's settings.</summary>
public sealed class EnvironmentGuardTests
{
    /// <summary>What joeyy-api runs with today (infra/dev.bicepparam).</summary>
    private static Dictionary<string, string?> TestApi() => new()
    {
        ["NODE_ENV"] = "development", ["PGHOST"] = "joeyy-dev-pg.postgres.database.azure.com", ["PGUSER"] = "joeyy-api-identity",
        ["AZURE_STORAGE_ACCOUNT"] = "joeyydevimages", ["PASS_TYPE_ID"] = "pass.com.cafewallet.prototype",
        ["PUBLIC_BASE_URL"] = "https://joeyy-api.happycoast-32e2d60b.westus.azurecontainerapps.io",
        ["AUTH_ISSUER"] = "https://joeyy-api-node.happycoast-32e2d60b.westus.azurecontainerapps.io",
        ["GOOGLE_CLIENT_IDS"] = "461007702405-0fe1j629n2a79j3n0ss2mkoso67l9gqq.apps.googleusercontent.com",
        ["ACS_EMAIL_ENDPOINT"] = "https://joeyy-dev-acs.unitedstates.communication.azure.com",
    };

    /// <summary>What joeyy-prod-api runs with (infra/prod.bicepparam).</summary>
    private static Dictionary<string, string?> ProdApi() => new()
    {
        ["NODE_ENV"] = "production", ["PGHOST"] = "joeyy-prod-pg.postgres.database.azure.com", ["PGUSER"] = "joeyy-prod-api-identity",
        ["AZURE_STORAGE_ACCOUNT"] = "joeyyprodimages", ["PASS_TYPE_ID"] = "pass.com.joeyy.customer",
        ["PUBLIC_BASE_URL"] = "https://api.thejoeyy.site", ["AUTH_ISSUER"] = "https://api.thejoeyy.site",
        ["ACS_EMAIL_ENDPOINT"] = "https://joeyy-prod-acs.unitedstates.communication.azure.com",
    };

    [Fact]
    public void EachEnvironmentStartsWithItsOwnSettings()
    {
        EnvironmentGuard.Check(new Dictionary<string, string?>());
        EnvironmentGuard.Check(TestApi());
        EnvironmentGuard.Check(new Dictionary<string, string?>(TestApi())
        {
            ["PUBLIC_BASE_URL"] = "https://try.thejoeyy.site",
            ["WEB_ORIGINS"] = "https://try.thejoeyy.site", ["WALLET_PASS_TYPE_ID"] = "pass.com.joeyy.card",
        });
        EnvironmentGuard.Check(new Dictionary<string, string?>(TestApi()) { ["PUBLIC_BASE_URL"] = "https://api-dev.thejoeyy.site" });
        EnvironmentGuard.Check(ProdApi());
        EnvironmentGuard.Check(new Dictionary<string, string?>(ProdApi()) { ["WEB_ORIGINS"] = "https://app.thejoeyy.site", ["APPLE_AUDIENCES"] = "com.joeyy.customer" });
    }

    [Fact]
    public void AnySingleSettingFromTheOtherEnvironmentStopsTheServer()
    {
        foreach (var (mine, theirs, whose) in new[] { (ProdApi(), TestApi(), "test"), (TestApi(), ProdApi(), "prod") })
        {
            foreach (var (name, value) in theirs.Where(setting => setting.Key is not "NODE_ENV" and not "PGUSER"))
            {
                Refuses(new(mine) { [name] = value }, $"belong to {whose}: {name}");
            }
        }
        Refuses(new(TestApi()) { ["PGUSER"] = "joeyy-prod-api-identity" }, "belong to prod: PGUSER");
        Refuses(new(ProdApi()) { ["PGUSER"] = "joeyy-devs" }, "belong to test: PGUSER");
        Refuses(new(ProdApi()) { ["WEB_ORIGINS"] = "https://app.thejoeyy.site,https://try.thejoeyy.site" }, "belong to test: WEB_ORIGINS");
        Refuses(new(TestApi()) { ["WEB_ORIGINS"] = "https://thejoeyy.site" }, "belong to prod: WEB_ORIGINS");
        Refuses(new(ProdApi()) { ["APPLE_AUDIENCES"] = "com.joeyy.customer,com.joeyy.customer.dev" }, "belong to test: APPLE_AUDIENCES");
        Refuses(new(ProdApi()) { ["GOOGLE_WEB_CLIENT_ID"] = "461007702405-web.apps.googleusercontent.com" }, "belong to test: GOOGLE_WEB_CLIENT_ID");
        // A laptop with no NODE_ENV is not prod either.
        Refuses(new() { ["PGHOST"] = "joeyy-prod-pg.postgres.database.azure.com" }, "belong to prod: PGHOST");
    }

    private static void Refuses(Dictionary<string, string?> env, string message) =>
        Assert.Contains(message, Assert.Throws<ConfigurationException>(() => EnvironmentGuard.Check(env)).Message);
}
