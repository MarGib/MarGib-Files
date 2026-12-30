using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>
/// Files encrypted with a password (.mgenc), the same on Windows and macOS.
///
///   "MGFILES2" | 16 B salt | 16 B IV | AES-256-CBC, PKCS#7 | 32 B HMAC-SHA256 of everything before it
///
/// PBKDF2-HMAC-SHA256 makes 64 bytes from the password (Unicode NFC, UTF-8) in 600 000 rounds: 32 for AES and 32 for the HMAC.
/// The HMAC is checked before anything is decrypted, so a wrong password or a changed file is always noticed.
/// Files of the first format, without the name at the beginning and without the HMAC (100 000 rounds), still open.
/// </summary>
public static class Encryption
{
    public const string Extension = ".mgenc";

    /// <summary>Files made before version 3.2 have the second one.</summary>
    public static readonly string[] Extensions = { Extension, ".ncenc" };

    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MGFILES2");
    private const int SaltSize = 16, IvSize = 16, TagSize = 32, Rounds = 600_000, OldRounds = 100_000, Chunk = 1 << 18;

    /// <summary>What a password and a salt give. Making it takes a quarter of a second, so many files can share one; each still gets its own IV.</summary>
    public sealed class Key
    {
        internal readonly byte[] Salt, Bytes;
        private Key(byte[] salt, byte[] bytes) => (Salt, Bytes) = (salt, bytes);

        /// <param name="salt">In hexadecimal digits; a new one without it.</param>
        public static Key Of(string password, string salt = "")
        {
            var bytes = salt.Length == SaltSize * 2 ? Enumerable.Range(0, SaltSize).Select(i => Convert.ToByte(salt.Substring(i * 2, 2), 16)).ToArray() : Random(SaltSize);
            // The same letter can be written as one character or as two; both systems use the first way
            return new Key(bytes, DeriveKey(password.Normalize(NormalizationForm.FormC), bytes, Rounds, 64));
        }

        public string SaltText => BitConverter.ToString(Salt).Replace("-", "").ToLowerInvariant();
    }

    private static byte[] Random(int size)
    {
        var bytes = new byte[size];
        using var random = RandomNumberGenerator.Create();
        random.GetBytes(bytes);
        return bytes;
    }

    /// <summary>The size of a file of this many bytes after it was encrypted.</summary>
    public static long SizeOf(long plain) => Magic.Length + SaltSize + IvSize + (plain / 16 + 1) * 16 + TagSize;

    /// <returns>The last bytes that were written. They are different for every other content.</returns>
    public static byte[] Encrypt(Stream input, Stream output, Key key)
    {
        var iv = Random(IvSize);
        using var hmac = new HMACSHA256(key.Bytes.Skip(32).ToArray());
        using var aes = MakeAes(key.Bytes, iv);
        using (var signed = new CryptoStream(new KeepOpen(output), hmac, CryptoStreamMode.Write))
        {
            signed.Write(Magic, 0, Magic.Length);
            signed.Write(key.Salt, 0, SaltSize);
            signed.Write(iv, 0, IvSize);
            using var encrypted = new CryptoStream(signed, aes.CreateEncryptor(), CryptoStreamMode.Write);
            input.CopyTo(encrypted, Chunk);
        }
        output.Write(hmac.Hash, 0, TagSize);
        return hmac.Hash;
    }

    public static Task EncryptAsync(string source, string target, string password) => Task.Run(() => WriteWhole(target, output =>
    {
        using var input = Open(source);
        Encrypt(input, output, Key.Of(password));
    }));

    public static Task DecryptAsync(string source, string target, string password) => Task.Run(() => Decrypt(source, target, password));

    /// <exception cref="CryptographicException">The password is another one, or the file was changed.</exception>
    /// <summary>Tells files of different passwords apart without any of them.</summary>
    /// <returns>Null when the file is not one of this kind.</returns>
    public static string? SaltOf(string file)
    {
        using var input = Open(file);
        byte[] start = new byte[Magic.Length], salt = new byte[SaltSize];
        return Fill(input, start) && start.SequenceEqual(Magic) && Fill(input, salt) ? BitConverter.ToString(salt).Replace("-", "").ToLowerInvariant() : null;
    }

    public static void Decrypt(string source, string target, string password)
    {
        try
        {
            using var input = Open(source);
            var start = new byte[Magic.Length];
            bool current = input.Length >= Magic.Length + SaltSize + IvSize + 16 + TagSize && Fill(input, start) && start.SequenceEqual(Magic);
            input.Position = current ? Magic.Length : 0;
            byte[] salt = new byte[SaltSize], iv = new byte[IvSize];
            if (!Fill(input, salt) || !Fill(input, iv)) throw new CryptographicException();
            long begin = input.Position, end = current ? input.Length - TagSize : input.Length;

            string usual = password.Normalize(NormalizationForm.FormC);
            void With(string secret)
            {
                var keys = DeriveKey(secret, salt, current ? Rounds : OldRounds, current ? 64 : 32);
                if (current) CheckTag(input, end, keys.Skip(32).ToArray());
                using var aes = MakeAes(keys, iv);
                Array.Clear(keys, 0, keys.Length);
                input.Position = begin;
                WriteWhole(target, output =>
                {
                    using var decrypted = new CryptoStream(new KeepOpen(output), aes.CreateDecryptor(), CryptoStreamMode.Write);
                    CopyPart(input, end - begin, (buffer, n) => decrypted.Write(buffer, 0, n));
                    decrypted.FlushFinalBlock();
                });
            }
            try { With(usual); }
            catch (CryptographicException) when (!current && usual != password) { With(password); } // older versions used it as it was typed
        }
        catch (CryptographicException) { throw new CryptographicException(LocalizationService.T("Wrong password or damaged file.")); }
    }

    private static void CheckTag(Stream input, long end, byte[] key)
    {
        using var hmac = new HMACSHA256(key);
        input.Position = 0;
        CopyPart(input, end, (buffer, n) => hmac.TransformBlock(buffer, 0, n, null, 0));
        hmac.TransformFinalBlock(Array.Empty<byte>(), 0, 0);
        var tag = new byte[TagSize];
        if (!Fill(input, tag)) throw new CryptographicException();
        int difference = 0;
        for (int i = 0; i < TagSize; i++) difference |= tag[i] ^ hmac.Hash[i];
        if (difference != 0) throw new CryptographicException();
    }

    private static Aes MakeAes(byte[] keys, byte[] iv)
    {
        var aes = Aes.Create();
        aes.KeySize = 256;
        aes.Mode = CipherMode.CBC;
        aes.Padding = PaddingMode.PKCS7;
        aes.Key = keys.Take(32).ToArray();
        aes.IV = iv;
        return aes;
    }

    private static FileStream Open(string path) => new(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, FileOptions.SequentialScan);

    private static bool Fill(Stream s, byte[] buffer)
    {
        int total = 0, n;
        while (total < buffer.Length && (n = s.Read(buffer, total, buffer.Length - total)) > 0) total += n;
        return total == buffer.Length;
    }

    private static void CopyPart(Stream from, long count, Action<byte[], int> to)
    {
        var buffer = new byte[Chunk];
        while (count > 0)
        {
            int n = from.Read(buffer, 0, (int)Math.Min(buffer.Length, count));
            if (n == 0) throw new CryptographicException();
            to(buffer, n);
            count -= n;
        }
    }

    /// <summary>The result gets its name only when it is complete; an error leaves nothing behind.</summary>
    internal static void WriteWhole(string path, Action<Stream> write)
    {
        string part = SafeCopy.Long(path + SafeCopy.PartSuffix);
        try
        {
            using (var output = new FileStream(part, FileMode.Create, FileAccess.Write)) write(output);
            File.Move(part, SafeCopy.Long(path));
        }
        catch
        {
            File.Delete(part);
            throw;
        }
    }

    // ── PBKDF2 of Windows, many times faster than the class of .NET 4.8 ──

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
    private static extern int BCryptOpenAlgorithmProvider(out IntPtr algorithm, string id, string? implementation, int flags);
    [DllImport("bcrypt.dll")]
    private static extern int BCryptDeriveKeyPBKDF2(IntPtr algorithm, byte[] password, int passwordSize, byte[] salt, int saltSize, long rounds, byte[] key, int keySize, int flags);
    [DllImport("bcrypt.dll")]
    private static extern int BCryptCloseAlgorithmProvider(IntPtr algorithm, int flags);

    private static byte[] DeriveKey(string password, byte[] salt, int rounds, int size)
    {
        const int hmacFlag = 8;
        byte[] secret = Encoding.UTF8.GetBytes(password), key = new byte[size];
        if (BCryptOpenAlgorithmProvider(out IntPtr sha, "SHA256", null, hmacFlag) != 0) throw new InvalidOperationException("SHA-256");
        try
        {
            if (BCryptDeriveKeyPBKDF2(sha, secret, secret.Length, salt, salt.Length, rounds, key, size, 0) != 0) throw new InvalidOperationException("PBKDF2");
            return key;
        }
        finally
        {
            BCryptCloseAlgorithmProvider(sha, 0);
            Array.Clear(secret, 0, secret.Length);
        }
    }

    /// <summary>Lets a CryptoStream finish without closing the file, to which something is still added.</summary>
    private sealed class KeepOpen : Stream
    {
        private readonly Stream _inner;
        public KeepOpen(Stream inner) => _inner = inner;
        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() => _inner.Flush();
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => _inner.Write(buffer, offset, count);
    }
}
