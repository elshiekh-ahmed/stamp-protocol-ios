using System.Buffers.Binary;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Joeyy.Api.Infrastructure;

namespace Joeyy.Api.Web;

/// <summary>What a tap link proves: the chip's UID (uppercase hex) or a dev tag's name, and its read counter.</summary>
public sealed record VerifiedTap(string TagUid, long Counter);

/// <summary>AES-128 keys shared by every stand: MetaRead decrypts PICCData, FileRead derives the session MAC key.</summary>
public sealed record SunKeys(byte[] MetaRead, byte[] FileRead);

/// <summary>
/// Checks the website's stand links: NTAG 424 DNA SUN messages (NXP AN12196). Mirrors services/api/src/tags.ts,
/// which explains the steps. With <paramref name="devLinks"/>, "&lt;tag&gt;.&lt;counter&gt;" links are accepted too.
/// </summary>
public sealed partial class StandTags(bool devLinks, SunKeys? keys = null)
{
    public bool DevLinks { get; } = devLinks;

    [GeneratedRegex(@"^([A-Za-z0-9-]{1,64})\.([0-9]{1,15})\z", RegexOptions.CultureInvariant)]
    private static partial Regex DevPicc();

    [GeneratedRegex(@"^[0-9a-fA-F]{32}\z", RegexOptions.CultureInvariant)]
    private static partial Regex Hex16Bytes();

    [GeneratedRegex(@"^[0-9a-fA-F]{16}\z", RegexOptions.CultureInvariant)]
    private static partial Regex Hex8Bytes();

    [GeneratedRegex(@"^(?:[0-9a-fA-F]{32}){1,8}\z", RegexOptions.CultureInvariant)]
    private static partial Regex EncData();

    public VerifiedTap? Verify(string? picc, string? cmac, string? enc)
    {
        if (picc is null || string.IsNullOrEmpty(cmac)) return null;
        if (DevLinks && DevPicc().Match(picc) is { Success: true } dev)
        {
            return new VerifiedTap(dev.Groups[1].Value, long.Parse(dev.Groups[2].Value, CultureInfo.InvariantCulture));
        }
        // Dev mode also accepts real stands when keys are set, so hardware can be tried locally.
        return keys is null ? null : VerifySun(keys, picc, cmac, string.IsNullOrEmpty(enc) ? null : enc);
    }

    public static VerifiedTap? VerifySun(SunKeys keys, string piccHex, string cmacHex, string? encHex = null)
    {
        if (!Hex16Bytes().IsMatch(piccHex) || !Hex8Bytes().IsMatch(cmacHex)) return null;
        if (encHex is not null && !EncData().IsMatch(encHex)) return null;
        byte[] picc;
        using (var aes = Aes.Create())
        {
            aes.Key = keys.MetaRead;
            picc = aes.DecryptCbc(Convert.FromHexString(piccHex), new byte[16], PaddingMode.None);
        }
        // UID and counter both mirrored, and a 7-byte UID: the only layout a JOEYY stand is set up with.
        if ((picc[0] & 0xc0) != 0xc0 || (picc[0] & 0x0f) != 7) return null;
        var uid = picc[1..8];
        byte[] sv2 = [0x3c, 0xc3, 0x00, 0x01, 0x00, 0x80, .. uid, .. picc[8..11]];
        // The MAC covers the enc text exactly as the chip wrote it into the link, then "&cmac=".
        var full = AesCmac(AesCmac(keys.FileRead, sv2), encHex is null ? [] : Encoding.ASCII.GetBytes($"{encHex}&cmac="));
        var expected = full.Where((_, index) => index % 2 == 1).ToArray();
        if (!CryptographicOperations.FixedTimeEquals(expected, Convert.FromHexString(cmacHex))) return null;
        return new VerifiedTap(Convert.ToHexString(uid), BinaryPrimitives.ReadInt32LittleEndian([.. picc[8..11], 0]));
    }

    /// <summary>AES-128-CMAC (RFC 4493).</summary>
    public static byte[] AesCmac(byte[] key, byte[] message)
    {
        using var aes = Aes.Create();
        aes.Key = key;
        var k1 = Double(aes.EncryptEcb(new byte[16], PaddingMode.None));
        var complete = message.Length > 0 && message.Length % 16 == 0;
        var subkey = complete ? k1 : Double(k1);
        // Pad an incomplete last block with 0x80 00…, mix in the subkey, then the MAC is CBC's last block.
        var padded = new byte[Math.Max(1, (message.Length + 15) / 16) * 16];
        message.CopyTo(padded, 0);
        if (!complete) padded[message.Length] = 0x80;
        for (var i = 0; i < 16; i++) padded[padded.Length - 16 + i] ^= subkey[i];
        return aes.EncryptCbc(padded, new byte[16], PaddingMode.None)[^16..];
    }

    private static byte[] Double(byte[] block)
    {
        var result = new byte[16];
        for (var i = 0; i < 16; i++) result[i] = (byte)((block[i] << 1) | (i < 15 ? block[i + 1] >> 7 : 0));
        if ((block[0] & 0x80) != 0) result[15] ^= 0x87;
        return result;
    }

    /// <summary>
    /// TAG_MODE and the SUN_* keys, with the same rules as tagsFromEnv in services/api/src/tags.ts, except that Node
    /// allows the factory keys: its image always runs with NODE_ENV=production, even on the test site.
    /// </summary>
    public static StandTags FromEnvironment(IReadOnlyDictionary<string, string?> env)
    {
        var production = env.GetValueOrDefault("NODE_ENV") == "production";
        var mode = env.GetValueOrDefault("TAG_MODE") ?? (production ? "sun" : "dev");
        if (mode is not ("dev" or "sun")) throw new ConfigurationException("TAG_MODE must be \"dev\" or \"sun\".");
        if (mode == "dev" && production) throw new ConfigurationException("TAG_MODE=dev is not allowed when NODE_ENV=production.");
        var metaRead = HexKey(env, "SUN_META_READ_KEY");
        var fileRead = HexKey(env, "SUN_FILE_READ_KEY");
        if (metaRead is null != fileRead is null) throw new ConfigurationException("Set both SUN_META_READ_KEY and SUN_FILE_READ_KEY, or neither.");
        if (mode == "sun" && metaRead is null) throw new ConfigurationException("TAG_MODE=sun needs SUN_META_READ_KEY and SUN_FILE_READ_KEY.");
        if (production && (metaRead!.All(b => b == 0) || fileRead!.All(b => b == 0)))
        {
            throw new ConfigurationException("SUN_META_READ_KEY and SUN_FILE_READ_KEY must not be the chips' factory keys (all zeros) when NODE_ENV=production: anyone could forge a tap.");
        }
        return new StandTags(mode == "dev", metaRead is null ? null : new SunKeys(metaRead, fileRead!));
    }

    private static byte[]? HexKey(IReadOnlyDictionary<string, string?> env, string name)
    {
        if (env.GetValueOrDefault(name) is not { Length: > 0 } value) return null;
        if (!Hex16Bytes().IsMatch(value)) throw new ConfigurationException($"{name} must be 32 hex characters (an AES-128 key).");
        return Convert.FromHexString(value);
    }
}
