using SkiaSharp;
using Joeyy.Api.Partner;
using System.Diagnostics;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Joeyy.Api.Infrastructure;
using Joeyy.Api.Native;
using Joeyy.Api.Tests.Support;

namespace Joeyy.Api.Tests;

public sealed class ConfigAndSigningTests : IDisposable
{
    private readonly FixtureCertificates certificates = new();

    public void Dispose() => certificates.Dispose();

    private static void Rejects(Dictionary<string, string?> env, string pattern) =>
        Assert.Matches(pattern, Assert.Throws<ConfigurationException>(() => NativeConfig.FromEnvironment(env)).Message);

    [Fact]
    public void ConfigurationFailsExplicitlyAndFactoryKeysRequireTwoGates()
    {
        Assert.Null(NativeConfig.FromEnvironment(new Dictionary<string, string?>()));
        Assert.Null(NativeConfig.FromEnvironment(new Dictionary<string, string?> { ["NATIVE_NFC_ENABLED"] = "0" }));
        Rejects(new() { ["NATIVE_NFC_ENABLED"] = "yes" }, "0 or 1");
        Rejects(new() { ["NATIVE_NFC_ENABLED"] = "1" }, "PUBLIC_BASE_URL");
        Dictionary<string, string?> Base() => new()
        {
            ["NATIVE_NFC_ENABLED"] = "1", ["PUBLIC_BASE_URL"] = "https://native.example.test", ["SDM_BACKEND_URL"] = "http://127.0.0.1:5005",
        };
        Rejects(Base(), "NATIVE_NFC_KEY_MODE");
        Rejects(new(Base()) { ["NATIVE_NFC_KEY_MODE"] = "factory-test" }, "FACTORY_KEY_TEST");
        Rejects(new(Base()) { ["NATIVE_NFC_KEY_MODE"] = "provisioned", ["FACTORY_KEY_TEST"] = "1" }, "FACTORY_KEY_TEST");
        Rejects(new(Base()) { ["NATIVE_NFC_KEY_MODE"] = "provisioned" }, "PASS_TYPE_ID");
        Rejects(new(Base()) { ["SDM_BACKEND_URL"] = "http://public.example.com", ["NATIVE_NFC_KEY_MODE"] = "provisioned" }, "private HTTP");
        Rejects(new(Base()) { ["SDM_BACKEND_URL"] = "http://user:pw@127.0.0.1:5005", ["NATIVE_NFC_KEY_MODE"] = "provisioned" }, "private HTTP");
        Rejects(new(Base()) { ["SDM_BACKEND_URL"] = "http://127.0.0.1:5005/path", ["NATIVE_NFC_KEY_MODE"] = "provisioned" }, "private HTTP");
        Rejects(new(Base()) { ["PUBLIC_BASE_URL"] = "http://native.example.test" }, "HTTPS origin");
        Rejects(new(Base()) { ["PUBLIC_BASE_URL"] = "https://native.example.test/path" }, "HTTPS origin");
        // Private container service names and RFC 1918 addresses are accepted as plain HTTP verifiers.
        foreach (var verifier in new[] { "http://verifier:5005", "http://10.0.0.4:5005", "http://172.20.1.1", "http://localhost:5005", "http://sdm.internal" })
        {
            Rejects(new(Base()) { ["SDM_BACKEND_URL"] = verifier, ["NATIVE_NFC_KEY_MODE"] = "provisioned" }, "PASS_TYPE_ID");
        }
    }

    [Fact]
    public void PrototypeModeRequiresNativeSupportAndIsRejectedInProduction()
    {
        Assert.Null(NativeConfig.FromEnvironment(new Dictionary<string, string?> { ["NATIVE_PROTOTYPE_MODE"] = "0" }));
        Rejects(new() { ["NATIVE_PROTOTYPE_MODE"] = "yes" }, "must be 0 or 1");
        Rejects(new() { ["NATIVE_PROTOTYPE_MODE"] = "1" }, "requires NATIVE_NFC_ENABLED=1");
        Rejects(new() { ["NATIVE_NFC_ENABLED"] = "0", ["NATIVE_PROTOTYPE_MODE"] = "1" }, "requires NATIVE_NFC_ENABLED=1");
        Rejects(new() { ["NATIVE_NFC_ENABLED"] = "1", ["NATIVE_PROTOTYPE_MODE"] = "1", ["NODE_ENV"] = "production" }, "not allowed when NODE_ENV=production");
    }

    [Fact]
    public void RealSigningIdentityIsValidatedAndMismatchedKeysAreRejected()
    {
        var settings = certificates.Settings("http://127.0.0.1:5005");
        var config = NativeConfig.FromEnvironment(settings);
        Assert.NotNull(config);
        Assert.True(config.PrototypeMode);
        Assert.True(config.FactoryTest);
        Assert.False(NativeConfig.FromEnvironment(new Dictionary<string, string?>(settings) { ["NATIVE_PROTOTYPE_MODE"] = "0" })!.PrototypeMode);
        Rejects(new(settings) { ["SIGNER_KEY_PATH"] = certificates.RootKey }, "does not match");
        Rejects(new(settings) { ["SIGNER_CERT_PATH"] = Path.Combine(certificates.Directory, "missing.pem") }, "could not read SIGNER_CERT_PATH");
    }

    private static readonly NativeCard GoldenCard = new(Guid.Parse("6a2e3d81-7b49-4f12-a0c3-819d62e00101"), Guid.Parse("00000000-0000-4000-8000-000000000000"), "Hardware Test Cafe", 2, 8, 1, "", 1);

    [Fact]
    public async Task PassesCarryBothLooksAndAVerifiableDetachedSignature()
    {
        var config = NativeConfig.FromEnvironment(certificates.Settings("http://127.0.0.1:5005", "pass.com.example.native"))!;
        var signed = await new PassRenderer(config).Render(GoldenCard, "fixture-token-0123456789");
        Assert.Equal("PK", Encoding.ASCII.GetString(signed, 0, 2));
        using var zip = new ZipArchive(new MemoryStream(signed));
        var files = zip.Entries.ToDictionary(entry => entry.FullName, entry =>
        {
            using var stream = entry.Open();
            using var copy = new MemoryStream();
            stream.CopyTo(copy);
            return copy.ToArray();
        });
        Assert.Equal(
            ["artwork@2x.png", "artwork@3x.png", "icon.png", "icon@2x.png", "icon@3x.png", "logo.png", "logo@2x.png", "logo@3x.png", "manifest.json", "pass.json",
             "primaryLogo.png", "primaryLogo@2x.png", "primaryLogo@3x.png", "signature", "strip.png", "strip@2x.png", "strip@3x.png"],
            files.Keys.Order(StringComparer.Ordinal));

        // The full-picture look for iOS 27 and the store card for older iPhones, in one pass, in the cafe's colours.
        const string passJson = """
            {"formatVersion":1,"passTypeIdentifier":"pass.com.example.native","teamIdentifier":"TEAMTEST01",
             "serialNumber":"6a2e3d81-7b49-4f12-a0c3-819d62e00101","organizationName":"JOEYY",
             "description":"Hardware Test Cafe stamp card","backgroundColor":"rgb(91,38,11)",
             "foregroundColor":"rgb(255,255,255)","labelColor":"rgb(255,179,139)","footerBackgroundColor":"rgb(91,38,11)",
             "suppressHeaderDarkening":true,"webServiceURL":"https://native.example.test/wallet",
             "authenticationToken":"fixture-token-0123456789",
             "posterGeneric":{"headerFields":[{"key":"poster-stamps","label":"STAMPS","value":"2 of 8"}],
               "primaryFields":[{"key":"poster-progress","label":"","value":"6 more to a free drink"}],
               "footerFields":[{"key":"poster-rewards","label":"READY TO USE","value":"1 free drink ready to use"}],
               "backFields":[{"key":"poster-terms","label":"Prototype","value":"Cafe Wallet Prototype test pass. Not redeemable for real purchases."}]},
             "storeCard":{"headerFields":[{"key":"stamps","label":"STAMPS","value":"2 of 8"}],
               "secondaryFields":[{"key":"rewards","label":"READY TO USE","value":"1 free drink"},
                 {"key":"left","label":"TO GO","value":"6","textAlignment":"PKTextAlignmentRight"}],
               "backFields":[{"key":"terms","label":"Prototype","value":"Cafe Wallet Prototype test pass. Not redeemable for real purchases."}]}}
            """;
        JsonAssert.Equal(JsonDocument.Parse(passJson).RootElement, JsonDocument.Parse(files["pass.json"]).RootElement);

        var manifest = JsonDocument.Parse(files["manifest.json"]).RootElement;
        Assert.Equal(files.Keys.Except(["manifest.json", "signature"]).Order(StringComparer.Ordinal), JsonAssert.Keys(manifest));
        foreach (var property in manifest.EnumerateObject())
        {
            Assert.Equal(Convert.ToHexStringLower(SHA1.HashData(files[property.Name])), property.Value.GetString());
        }

        var cms = new SignedCms(new ContentInfo(files["manifest.json"]), detached: true);
        cms.Decode(files["signature"]);
        cms.CheckSignature(verifySignatureOnly: true);
        var signer = Assert.Single(cms.SignerInfos.Cast<SignerInfo>());
        Assert.Equal("1.3.14.3.2.26", signer.DigestAlgorithm.Value);
        Assert.Contains(signer.SignedAttributes.Cast<CryptographicAttributeObject>(), attribute => attribute.Oid.Value == "1.2.840.113549.1.9.5");
        Assert.Equal(2, cms.Certificates.Count);
        Assert.Contains(cms.Certificates.Cast<X509Certificate2>(), certificate => certificate.Thumbprint == certificates.Root.Thumbprint);
        using var chain = new X509Chain { ChainPolicy = { TrustMode = X509ChainTrustMode.CustomRootTrust, RevocationMode = X509RevocationMode.NoCheck } };
        chain.ChainPolicy.CustomTrustStore.Add(certificates.Root);
        Assert.True(chain.Build(signer.Certificate!), "the signer chains to the WWDR certificate in the pass");

        foreach (var (name, width, height) in new[] { ("icon.png", 38, 38), ("icon@2x.png", 76, 76), ("icon@3x.png", 114, 114),
            ("logo@3x.png", 480, 150), ("primaryLogo@3x.png", 378, 90), ("artwork@2x.png", 716, 896), ("artwork@3x.png", 1074, 1344),
            ("strip.png", 375, 144), ("strip@2x.png", 750, 288), ("strip@3x.png", 1125, 432) })
        {
            var png = files[name];
            Assert.Equal((width, height), (System.Buffers.Binary.BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(16)), System.Buffers.Binary.BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(20))));
        }
        VerifyWithOpenSsl(files);
    }

    [Fact]
    public void EveryCafeAndStampCountDrawsAPictureSmallEnoughToDownloadQuickly()
    {
        // WALLET_ART_DIR=<folder> keeps the pictures, to look at them.
        var folder = Environment.GetEnvironmentVariable("WALLET_ART_DIR");
        foreach (var (look, target) in new[] { (0, 8), (1, 6), (2, 10), (0, 3), (1, 12), (2, 12) })
        {
            // The last byte picks the look: 0x40 + 0x80 is a multiple of three.
            var cafe = Guid.Parse($"00000000-0000-4000-8000-00000000000{look}");
            foreach (var stamps in new[] { 0, target * 2 / 3, target })
            {
                var card = new NativeCard(Guid.NewGuid(), cafe, "Cafe", stamps, target, 0, "", 1);
                var pictures = new[] { ("artwork", WalletCardArt.Artwork(card, 3)), ("strip", WalletCardArt.Strip(card, 3)) };
                foreach (var (name, png) in pictures)
                {
                    Assert.InRange(png.Length, 1_000, 900_000);
                    if (folder is not null) File.WriteAllBytes(Path.Combine(folder, $"{name}-{look}-{target}-{stamps}.png"), png);
                }
            }
        }
    }

    [Fact]
    public void EveryPunchShapeHasItsOwnPicture()
    {
        var folder = Environment.GetEnvironmentVariable("WALLET_ART_DIR");
        var pictures = PunchShapes.All.Select(shape =>
        {
            var card = GoldenCard with { Stamps = 5, Target = 8, Punch = shape };
            if (folder is not null) File.WriteAllBytes(Path.Combine(folder, $"punch-{shape}.png"), WalletCardArt.Artwork(card, 2));
            return Convert.ToBase64String(WalletCardArt.Icon(card, 3));
        }).ToList();
        Assert.Equal(PunchShapes.All.Length, pictures.Distinct().Count());
        // A shape from a newer server still draws.
        Assert.Equal(pictures[0], Convert.ToBase64String(WalletCardArt.Icon(GoldenCard with { Punch = "surfboard" }, 3)));
    }

    private static ProgramInput Program(string paper, string mood, string reward, params string[] products) =>
        new(8, reward, new Theme(paper, "#3B2417", "#2A1C14", "#F4E6D8", "rounded", "rail", true, "star", null, mood, products.Length == 0 ? null : new ProductList(products)), null, null);

    [Fact]
    public void EveryProductHasAPictureAndCardsOfThemAreDrawn()
    {
        Assert.All(PartnerValidation.Products, product => Assert.NotNull(ProductCardArt.Picture(product)));
        var folder = Environment.GetEnvironmentVariable("WALLET_ART_DIR");
        foreach (var (name, program) in new[]
        {
            ("seals", Program("#C98B6B", "light", "Gift", "tokenStar", "tokenLeaf", "tokenCheck", "tokenSun")),
            ("lattes", Program("#DE5A47", "dark", "Latte", "latteHeart", "latteRosetta", "latteTulip", "americano")),
            ("boba", Program("#B484C4", "bright", "Boba tea", "bobaMilk", "bobaThai", "cookieChip")),
            ("logo", Program("#5FA8D8", "dark", "Free Visit", "tokenLogo")),
            ("doughnuts", Program("#5FA8D8", "dark", "Doughnut", "doughnutPink", "croissantPlain")),
            ("paper", Program("#6DB58A", "dark", "Book")),
        })
        {
            foreach (var (stamps, target) in new[] { (5, 8), (0, 3), (6, 10), (4, 7), (12, 12) })
            {
                var card = GoldenCard with { CafeName = program.Theme.Mood == "bright" ? "Yesake" : name == "lattes" ? "Seaside Latte House" : "Corner Shop", Stamps = stamps, Target = target, Punch = "star", Design = CardDesign.For(program) };
                foreach (var (kind, png) in new[] { ("artwork", WalletCardArt.Artwork(card, 3)), ("strip", WalletCardArt.Strip(card, 3)), ("logo", WalletCardArt.Logo(card, 160, 50, 3)), ("poster", WalletCardArt.Logo(card, 126, 30, 3)) })
                {
                    Assert.InRange(png.Length, 500, 2_500_000);
                    if (folder is not null) File.WriteAllBytes(Path.Combine(folder, $"{kind}-{name}-{target}.png"), png);
                }
            }
        }
    }

    [Fact]
    public void ProductsAreLaidOutLikeTheApp()
    {
        var layout = ProductCardArt.Layout(["a", "b", "c", "d"], 8, new SKRect(0, 0, 330, 282));
        Assert.Equal(1, layout.Scale, 3);
        // Three rows of 3, 2 and 3, and the second time round starts two further on.
        int[] RowsIn(float height) => [.. ProductCardArt.Layout(["a"], 10, new SKRect(0, 0, 330, height)).Spots.GroupBy(spot => spot.Center.Y).Select(row => row.Count())];
        Assert.Equal([3, 4, 3], RowsIn(282));
        Assert.Equal([2, 3, 3, 2], RowsIn(340));
        Assert.Equal([47, 47, 47, 141, 141, 235, 235, 235], layout.Spots.Select(spot => (int)spot.Center.Y));
        Assert.Equal(["a", "b", "c", "d", "c", "d", "a", "b"], layout.Spots.Select(spot => spot.Product));
    }

    [Fact]
    public async Task APassToTryHasTheBusinessesLookAndNeverCallsTheServer()
    {
        var config = NativeConfig.FromEnvironment(certificates.Settings("http://127.0.0.1:5005", "pass.com.example.native"))!;
        var card = GoldenCard with { Stamps = 5, RewardsAvailable = 0, Design = CardDesign.For(Program("#DE5A47", "dark", "Free Latte", "latteHeart")) };
        using var zip = new ZipArchive(new MemoryStream(await new PassRenderer(config).Render(card, "")));
        using var file = zip.GetEntry("pass.json")!.Open();
        var pass = System.Text.Json.JsonDocument.Parse(file).RootElement;
        Assert.False(pass.TryGetProperty("webServiceURL", out _));
        Assert.False(pass.TryGetProperty("authenticationToken", out _));
        Assert.Equal("3 more to a free latte", pass.GetProperty("posterGeneric").GetProperty("primaryFields")[0].GetProperty("value").GetString());
        Assert.Equal("Free latte", pass.GetProperty("storeCard").GetProperty("secondaryFields")[0].GetProperty("value").GetString());
    }

    [Fact]
    public void NamesTheFontCannotDrawFallBackToWalletsOwnText()
    {
        Assert.True(WalletCardArt.CanDrawName("Café 5 Stones & Co"));
        Assert.False(WalletCardArt.CanDrawName("珈琲"));
        Assert.False(WalletCardArt.CanDrawName(" "));
        // Long, one-word and undrawable names must still give a picture.
        foreach (var name in new[] { "X", "Internationalcoffeeroasters", "The Very Long Name Of A Neighbourhood Coffee Roasting Company", "珈琲" })
        {
            Assert.NotEmpty(WalletCardArt.Logo(GoldenCard with { CafeName = name }, 126, 30, 3));
        }
    }

    /// <summary>The same independent check the Node test ran: `openssl cms -verify`.</summary>
    private void VerifyWithOpenSsl(Dictionary<string, byte[]> files)
    {
        var directory = Directory.CreateTempSubdirectory("joeyy-pass-").FullName;
        try
        {
            File.WriteAllBytes(Path.Combine(directory, "signature"), files["signature"]);
            File.WriteAllBytes(Path.Combine(directory, "manifest.json"), files["manifest.json"]);
            Process process;
            try
            {
                process = Process.Start(new ProcessStartInfo("openssl",
                    ["cms", "-verify", "-inform", "DER", "-in", Path.Combine(directory, "signature"), "-content", Path.Combine(directory, "manifest.json"),
                     "-CAfile", certificates.RootCert, "-purpose", "any", "-out", Path.Combine(directory, "verified.json")])
                { RedirectStandardError = true, RedirectStandardOutput = true })!;
            }
            catch (System.ComponentModel.Win32Exception) { return; } // openssl not installed
            process.WaitForExit();
            Assert.True(process.ExitCode == 0, process.StandardError.ReadToEnd());
        }
        finally { Directory.Delete(directory, recursive: true); }
    }

    [Fact]
    public async Task PasswordHashesMatchNodeScryptSoExistingAccountsKeepWorking()
    {
        // node -e 'crypto.scrypt("ordinary-fixture-password","0123456789abcdef0123456789abcdef",64,…)'
        const string node = "45c4376c9a85142c11a2978ce694d3311c13d0898a91858106f0da9381dc30c9662a8267fcb4f9180ed40af5e4d4e5c62a7c07cc029d03733f821a3e6156a9f6";
        Assert.Equal(node, Convert.ToHexStringLower(await NativeStore.Scrypt("ordinary-fixture-password", "0123456789abcdef0123456789abcdef")));
    }

    [Fact]
    public void RateLimiterAllowsTheLimitPerWindowAndThenRefuses()
    {
        var time = new ManualTime();
        var limiter = new RateLimiter(2, TimeSpan.FromMinutes(1), time);
        limiter.Check("a");
        limiter.Check("a");
        Assert.Equal(429, Assert.Throws<HttpError>(() => limiter.Check("a")).Status);
        limiter.Check("b");
        time.Advance(TimeSpan.FromMinutes(1));
        limiter.Check("a");
    }

    private sealed class ManualTime : TimeProvider
    {
        private DateTimeOffset now = DateTimeOffset.UnixEpoch.AddYears(56);
        public override DateTimeOffset GetUtcNow() => now;
        public void Advance(TimeSpan by) => now += by;
    }
}
