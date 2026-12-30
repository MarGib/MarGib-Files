using System;
using System.Security.Cryptography;

namespace MarGibFiles.Services;

/// <summary>
/// The signature of a new version: ECDSA on the curve P-256 with SHA-256, in the X9.62 form, the same as on macOS and Ubuntu.
/// The private half of the key is not in the repository.
/// </summary>
public static class AuthorSignature
{
    private const string Key = "BO/UHpA3zQq5Cj11Z2KEImeP9E7VrfvXG/YB7ltEcgoWV2nc4gHgTtq3V0UT/VA1uPp/oyyK/7BzKbh2PXBSCLI=";

    /// <summary>Whether the author signed exactly these bytes.</summary>
    public static bool IsSigned(byte[] file, byte[] signature) => IsSignedWith(Convert.FromBase64String(Key), file, signature);

    /// <summary>For the tests, which have a key of their own.</summary>
    internal static bool IsSignedWith(byte[] point, byte[] file, byte[] signature)
    {
        byte[]? plain = ToPlain(signature);
        if (file.Length == 0 || plain == null || point.Length != 65 || point[0] != 4) return false;
        var key = new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = Part(point, 1), Y = Part(point, 33) } };
        try
        {
            using var ecdsa = ECDsa.Create(key);
            return ecdsa.VerifyData(file, plain, HashAlgorithmName.SHA256);
        }
        catch (CryptographicException) { return false; }
    }

    private static byte[] Part(byte[] from, int start)
    {
        var part = new byte[32];
        Buffer.BlockCopy(from, start, part, 0, 32);
        return part;
    }

    /// <summary>.NET Framework wants r and s as 32 bytes each; openssl writes them as two DER integers of any length.</summary>
    internal static byte[]? ToPlain(byte[] der)
    {
        // For P-256 the whole is shorter than 128 bytes, so every length takes one byte
        if (der.Length < 8 || der.Length > 72 || der[0] != 0x30 || der[1] != der.Length - 2) return null;
        var plain = new byte[64];
        int at = 2;
        for (int half = 0; half < 2; half++)
        {
            if (at + 2 > der.Length || der[at] != 0x02) return null;
            int length = der[at + 1], start = at + 2;
            at = start + length;
            if (length == 0 || at > der.Length) return null;
            while (length > 1 && der[start] == 0) { start++; length--; }
            if (length > 32) return null;
            Buffer.BlockCopy(der, start, plain, half * 32 + 32 - length, length);
        }
        return at == der.Length ? plain : null;
    }
}
