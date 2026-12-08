using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Joeyy.Api.Passes;

/// <summary>An Apple Pass Type ID certificate with its private key, and Apple's WWDR certificate.</summary>
public sealed record SigningIdentity(X509Certificate2 Signer, X509Certificate2 Wwdr)
{
    /// <summary>Throws when a certificate can't be read, the key or passphrase doesn't match, or the certificate has expired.</summary>
    public static SigningIdentity Load(byte[] signerCertificate, byte[] signerKey, string? passphrase, byte[] wwdrCertificate)
    {
        var certificate = LoadCertificate(signerCertificate);
        var wwdr = LoadCertificate(wwdrCertificate);
        var key = RSA.Create();
        var keyText = Encoding.ASCII.GetString(signerKey);
        if (string.IsNullOrEmpty(passphrase)) key.ImportFromPem(keyText);
        else key.ImportFromEncryptedPem(keyText, passphrase);
        var publicKey = certificate.GetRSAPublicKey()?.ExportSubjectPublicKeyInfo();
        if (publicKey is null || !publicKey.AsSpan().SequenceEqual(key.ExportSubjectPublicKeyInfo()) ||
            certificate.NotAfter.ToUniversalTime() <= DateTime.UtcNow)
        {
            throw new CryptographicException("Invalid signing identity");
        }
        return new SigningIdentity(certificate.CopyWithPrivateKey(key), wwdr);
    }

    /// <summary>Accepts PEM or DER, like Node's X509Certificate.</summary>
    private static X509Certificate2 LoadCertificate(byte[] bytes)
    {
        var text = Encoding.ASCII.GetString(bytes);
        return text.Contains("-----BEGIN CERTIFICATE-----", StringComparison.Ordinal)
            ? X509Certificate2.CreateFromPem(text)
            : X509CertificateLoader.LoadCertificate(bytes);
    }
}
