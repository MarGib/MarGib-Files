using System;
using System.Runtime.InteropServices;
using System.Text;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>
/// Passwords of servers in the Credential Manager of Windows, where they are encrypted for this user.
/// MarGib Files keeps one there only when asked to, and never writes a password to its own files.
/// </summary>
public static class CredentialStore
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Credential
    {
        public int Flags, Type;
        public string TargetName;
        public string? Comment;
        public long LastWritten;
        public int BlobSize;
        public IntPtr Blob;
        public int Persist, AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredWriteW(ref Credential credential, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredReadW(string target, int type, int flags, out IntPtr credential);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredDeleteW(string target, int type, int flags);
    [DllImport("advapi32.dll")]
    private static extern void CredFree(IntPtr buffer);

    private const int Generic = 1, LocalMachine = 2;

    private static string Target(RemoteSite s) => $"MarGib Files: {s.Protocol.ToLowerInvariant()}://{s.Username}@{s.Host}:{s.Port}";

    public static bool Write(RemoteSite site, string password) => Write(Target(site), site.Username, password);
    public static string? Read(RemoteSite site) => Read(Target(site));
    public static void Delete(RemoteSite site) => Delete(Target(site));

    /// <summary>The password of a backup, by its number.</summary>
    public static string TargetOf(string backup) => "MarGib Files: backup " + backup;

    public static bool Write(string target, string user, string password)
    {
        byte[] bytes = Encoding.Unicode.GetBytes(password);
        IntPtr blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var c = new Credential { Type = Generic, TargetName = target, UserName = user, Blob = blob, BlobSize = bytes.Length, Persist = LocalMachine };
            return CredWriteW(ref c, 0);
        }
        finally
        {
            Marshal.Copy(new byte[bytes.Length], 0, blob, bytes.Length);
            Marshal.FreeHGlobal(blob);
        }
    }

    public static string? Read(string target)
    {
        if (!CredReadW(target, Generic, 0, out IntPtr found)) return null;
        try
        {
            var c = Marshal.PtrToStructure<Credential>(found);
            return c.BlobSize == 0 ? "" : Marshal.PtrToStringUni(c.Blob, c.BlobSize / 2);
        }
        finally { CredFree(found); }
    }

    public static void Delete(string target) => CredDeleteW(target, Generic, 0);
}
