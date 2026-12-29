using System.Text.RegularExpressions;

namespace MarGibFiles.Servers;

public enum SshQuestion { HostKey, Passphrase, Password, Other }

/// <summary>What ssh asks while it connects, and why it gave up. The words are checked against shared/ssh-prompts.json.</summary>
public static class SshTalk
{
    /// <summary>The order matters: a password is never the answer to a question about the key of a server.</summary>
    public static SshQuestion KindOf(string question)
    {
        string end = question.TrimEnd();
        return question.Contains("(yes/no") ? SshQuestion.HostKey
            : question.StartsWith("Enter passphrase", StringComparison.Ordinal) ? SshQuestion.Passphrase // the end is cut when the path of the key is long
            : end.EndsWith("password:", StringComparison.OrdinalIgnoreCase) && !end.EndsWith("new password:", StringComparison.OrdinalIgnoreCase) ? SshQuestion.Password
            : SshQuestion.Other;
    }

    public static string FingerprintIn(string question) => Regex.Match(question, "SHA256:[A-Za-z0-9+/=]+").Value;

    /// <summary>The key that a passphrase opens, as far as ssh writes it.</summary>
    public static string KeyIn(string question) => Regex.Match(question, "^Enter passphrase for key '([^']*)").Groups[1].Value;

    public static ServerTrouble WhyEnded(string said)
    {
        bool Has(string words) => said.IndexOf(words, StringComparison.OrdinalIgnoreCase) >= 0;
        return Has("REMOTE HOST IDENTIFICATION HAS CHANGED") ? ServerTrouble.ChangedKey
            : Has("Host key verification failed") ? ServerTrouble.RefusedKey
            : Has("Permission denied") || Has("Too many authentication failures") ? ServerTrouble.WrongLogin
            : Has("subsystem request failed") ? ServerTrouble.NoSftp
            : ServerTrouble.NoAnswer;
    }
}
