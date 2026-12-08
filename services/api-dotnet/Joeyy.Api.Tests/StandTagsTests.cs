using Joeyy.Api.Infrastructure;
using Joeyy.Api.Web;

namespace Joeyy.Api.Tests;

/// <summary>Stand links, without a database. The same vectors as services/api/test/tags.test.ts.</summary>
public sealed class StandTagsTests
{
    private const string Picc = "EF963FF7828658A599F3041510671E88";
    private const string Cmac = "94EED9EE65337086";
    private static readonly string Zero = new('0', 32);
    private static readonly SunKeys FactoryKeys = new(new byte[16], new byte[16]);

    [Theory]
    [InlineData("", "bb1d6929e95937287fa37d129b756746")]
    [InlineData("6bc1bee22e409f96e93d7e117393172a", "070a16b46b4d4144f79bdd9dd04a287c")]
    [InlineData("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411", "dfa66747de9ae63030ca32611497c827")]
    [InlineData("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710", "51f0bebf7e3b9d92fc49741779363cfe")]
    public void AesCmacMatchesRfc4493(string message, string expected) =>
        Assert.Equal(expected, Convert.ToHexStringLower(StandTags.AesCmac(Convert.FromHexString("2b7e151628aed2a6abf7158809cf4f3c"), Convert.FromHexString(message))));

    [Fact]
    public void SunMatchesNxpExample()
    {
        Assert.Equal(new VerifiedTap("04DE5F1EACC040", 61), StandTags.VerifySun(FactoryKeys, Picc, Cmac));
        Assert.NotNull(StandTags.VerifySun(FactoryKeys, Picc.ToLowerInvariant(), Cmac.ToLowerInvariant()));
        Assert.Null(StandTags.VerifySun(FactoryKeys, Picc, "94EED9EE65337087"));
        Assert.Null(StandTags.VerifySun(FactoryKeys, "EF963FF7828658A599F3041510671E89", Cmac));
        Assert.Null(StandTags.VerifySun(FactoryKeys with { FileRead = [.. Enumerable.Repeat((byte)1, 16)] }, Picc, Cmac));
        Assert.Null(StandTags.VerifySun(FactoryKeys, "nothex", Cmac));
        Assert.Null(StandTags.VerifySun(FactoryKeys, Picc + "\n", Cmac));
    }

    /// <summary>A real tap from an NTAG 424 DNA written by the NFC Developer app with factory keys.</summary>
    [Fact]
    public void EncryptedFileDataIsSignedWithTheLink()
    {
        const string picc = "070757B8B8CF722A666F2C7F91B40512", enc = "823F22FAECA2207C1E98C3470238CFD5", cmac = "E8189BA3FA79FA6E";
        Assert.Equal(new VerifiedTap("04BD43C2A11690", 2), new StandTags(false, FactoryKeys).Verify(picc, cmac, enc));
        Assert.Null(StandTags.VerifySun(FactoryKeys, picc, cmac, enc.ToLowerInvariant()));
        Assert.Null(StandTags.VerifySun(FactoryKeys, picc, cmac));
        Assert.Null(StandTags.VerifySun(FactoryKeys, picc, cmac, "ABC"));
    }

    [Fact]
    public void DevLinksOnlyInDevMode()
    {
        Assert.Equal(new VerifiedTap("dev-abc", 42), new StandTags(true).Verify("dev-abc.42", "dev", null));
        Assert.Null(new StandTags(true).Verify("dev-abc.42", "", null));
        Assert.Null(new StandTags(true).Verify("dev abc.42", "dev", null));
        Assert.Null(new StandTags(false, FactoryKeys).Verify("dev-abc.42", "dev", null));
    }

    /// <summary>The hash services/api/src/routes/web.ts stores: SHA-256 of JSON.stringify([picc, cmac, enc ?? null]).</summary>
    [Fact]
    public void LinkHashIsTheNodeApis() => Assert.Equal(
        System.Security.Cryptography.SHA256.HashData("""["dev-a.1","a+b&c",null]"""u8),
        WebTaps.LinkHash("dev-a.1", "a+b&c", null));

    [Fact]
    public void Settings()
    {
        static Dictionary<string, string?> Env(params (string, string)[] values) => values.ToDictionary(v => v.Item1, v => (string?)v.Item2);
        static void Refused(string mentions, params (string, string)[] values) =>
            Assert.Contains(mentions, Assert.Throws<ConfigurationException>(() => WebServices.FromEnvironment(Env([("WEB_ROUTES", "1"), ("AZURE_STORAGE_ACCOUNT", "joeyytest"), .. values]))).Message);

        Assert.Null(WebServices.FromEnvironment(Env(("AUTH_MODE", "dev"))));
        Refused("SUN_META_READ_KEY", ("NODE_ENV", "production"));
        Refused("TAG_MODE=dev", ("NODE_ENV", "production"), ("TAG_MODE", "dev"));
        Refused("AUTH_MODE=dev", ("NODE_ENV", "production"), ("AUTH_MODE", "dev"));
        Refused("both", ("TAG_MODE", "sun"), ("SUN_META_READ_KEY", Zero));
        Refused("32 hex", ("SUN_META_READ_KEY", "short"), ("SUN_FILE_READ_KEY", Zero));
        Refused("TAG_MODE", ("TAG_MODE", "reader"));

        var live = WebServices.FromEnvironment(Env(("WEB_ROUTES", "1"), ("AZURE_STORAGE_ACCOUNT", "joeyytest"), ("NODE_ENV", "production"), ("SUN_META_READ_KEY", Zero), ("SUN_FILE_READ_KEY", Zero), ("WEB_ORIGINS", "https://a.test, https://b.test")))!;
        Assert.False(live.Tags.DevLinks);
        Assert.True(live.SecureCookie);
        Assert.False(live.ClaimUnknownStands);
        Assert.Equal(["https://a.test", "https://b.test"], live.Origins);
        var dev = WebServices.FromEnvironment(Env(("WEB_ROUTES", "1"), ("AZURE_STORAGE_ACCOUNT", "joeyytest"), ("AUTH_MODE", "dev")))!;
        Assert.True(dev is { SecureCookie: false, ClaimUnknownStands: true, Tags.DevLinks: true });
    }
}
