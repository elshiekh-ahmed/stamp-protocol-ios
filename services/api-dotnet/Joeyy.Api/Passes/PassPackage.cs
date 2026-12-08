using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;

namespace Joeyy.Api.Passes;

/// <summary>
/// Turns a pass's files into a signed .pkpass, the way passkit-generator does: a SHA-1 manifest, and a detached CMS
/// signature with a SHA-1 digest and signing time that carries the signer and Apple WWDR certificates.
/// </summary>
public static class PassPackage
{
    public static byte[] Sign(IReadOnlyList<(string Name, byte[] Bytes)> files, SigningIdentity identity)
    {
        var manifest = Manifest(files);
        using var output = new MemoryStream();
        using (var zip = new ZipArchive(output, ZipArchiveMode.Create, leaveOpen: true))
        {
            foreach (var (name, bytes) in files.Concat([("manifest.json", manifest), ("signature", Signature(manifest, identity))]))
            {
                using var entry = zip.CreateEntry(name, CompressionLevel.Optimal).Open();
                entry.Write(bytes);
            }
        }
        return output.ToArray();
    }

    private static byte[] Manifest(IReadOnlyList<(string Name, byte[] Bytes)> files)
    {
        using var buffer = new MemoryStream();
        using (var json = new Utf8JsonWriter(buffer))
        {
            json.WriteStartObject();
            foreach (var (name, bytes) in files) json.WriteString(name, Convert.ToHexStringLower(SHA1.HashData(bytes)));
            json.WriteEndObject();
        }
        return buffer.ToArray();
    }

    private static byte[] Signature(byte[] manifest, SigningIdentity identity)
    {
        var cms = new SignedCms(new ContentInfo(manifest), detached: true);
        var signer = new CmsSigner(SubjectIdentifierType.IssuerAndSerialNumber, identity.Signer)
        {
            DigestAlgorithm = new Oid("1.3.14.3.2.26"), // SHA-1, as passkit-generator uses
            IncludeOption = X509IncludeOption.EndCertOnly,
        };
        signer.Certificates.Add(identity.Wwdr);
        signer.SignedAttributes.Add(new Pkcs9SigningTime(DateTime.UtcNow));
        cms.ComputeSignature(signer, silent: true);
        return cms.Encode();
    }
}
