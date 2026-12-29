using System.Globalization;
using System.Text;

namespace MarGibFiles.Git;

/// <summary>How a piece of an output looks.</summary>
public struct GitLook : IEquatable<GitLook>
{
    /// <summary>1 to 8 as in a terminal: black, red, green, yellow, blue, magenta, cyan, white; 0 for none.</summary>
    public int Color;
    public bool IsBold, IsDim, IsReversed;

    public bool Equals(GitLook other) => (Color, IsBold, IsDim, IsReversed) == (other.Color, other.IsBold, other.IsDim, other.IsReversed);
    public override bool Equals(object? other) => other is GitLook look && Equals(look);
    public override int GetHashCode() => Color + (IsBold ? 16 : 0) + (IsDim ? 32 : 0) + (IsReversed ? 64 : 0);
}

/// <summary>One line of an output, with the places at which another look begins.</summary>
public sealed class GitPrinted
{
    public readonly string Text;
    public readonly (int Start, GitLook Look)[] Looks;

    internal GitPrinted(string text, (int, GitLook)[] looks) => (Text, Looks) = (text, looks);

    public GitLook At(int column)
    {
        var look = default(GitLook);
        foreach (var (start, next) in Looks)
            if (start > column) break;
            else look = next;
        return look;
    }
}

/// <summary>
/// What Git prints for a terminal, as text with colors. Only the signs for colors are read. All others are left out, so
/// that the words of a commit can neither pretend to be a part of the window nor change anything in it.
/// </summary>
public sealed class GitScreen
{
    /// <summary>So many letters of an output are kept, the last ones.</summary>
    public const int Most = 5 << 20;

    /// <summary>Longer lines stop here, because nobody reads them.</summary>
    private const int Longest = 4000;

    // Only the thread that reads the output uses these
    private readonly List<byte> _line = new();
    private GitLook _look;

    // Shared with the window. Nothing slow happens while it is held.
    private readonly Queue<GitPrinted> _waiting = new();
    private int _size;
    private bool _isCut;

    public void Add(byte[] bytes, int count)
    {
        var lines = new List<GitPrinted>();
        for (int at = 0; at < count;)
        {
            int end = Array.IndexOf(bytes, (byte)'\n', at, count - at), to = end < 0 ? count : end;
            int room = Math.Min(to - at, Longest * 8 - _line.Count);
            if (room > 0) _line.AddRange(new ArraySegment<byte>(bytes, at, room));
            if (end < 0) break;
            lines.Add(Read());
            at = end + 1;
        }
        Add(lines);
    }

    /// <summary>The last line may have no end.</summary>
    public void Finish()
    {
        if (_line.Count > 0) Add(new() { Read() });
    }

    private void Add(List<GitPrinted> lines)
    {
        lock (_waiting)
            foreach (var line in lines)
            {
                _waiting.Enqueue(line);
                _size += line.Text.Length + 1;
                while (_size > Most)
                {
                    _size -= _waiting.Dequeue().Text.Length + 1;
                    _isCut = true;
                }
            }
    }

    /// <summary>So many letters wait to be taken.</summary>
    public int Size { get { lock (_waiting) return _size; } }

    /// <summary>About so many letters, and whether everything before them was lost.</summary>
    public (List<GitPrinted> Lines, bool IsCut) Take(int most)
    {
        lock (_waiting)
        {
            var lines = new List<GitPrinted>();
            for (int size = 0; size < most && _waiting.Count > 0; size += lines[lines.Count - 1].Text.Length + 1) lines.Add(_waiting.Dequeue());
            _size -= lines.Sum(l => l.Text.Length + 1);
            bool isCut = _isCut;
            _isCut = false;
            return (lines, isCut);
        }
    }

    private GitPrinted Read()
    {
        string line = Encoding.UTF8.GetString(_line.ToArray()).TrimEnd('\r');
        _line.Clear();
        // Only what a terminal would show in the end
        line = GitAddress.Clean(line.Substring(line.LastIndexOf('\r') + 1));
        var looks = new List<(int, GitLook)>();
        if (!_look.Equals(default)) looks.Add((0, _look));
        // Most lines have nothing to read
        if (line.Length < Longest && IsPlain(line)) return new GitPrinted(line, looks.ToArray());
        var text = new StringBuilder();
        for (int i = 0; i < line.Length; i++)
        {
            char c = line[i];
            if (c is '\x1b' or '\x9b')
            {
                char kind = c == '\x9b' ? '[' : ++i < line.Length ? line[i] : '\0';
                if (kind == '[')
                {
                    int from = ++i;
                    while (i < line.Length && line[i] is >= ' ' and <= '?') i++;
                    if (i >= line.Length || line[i] != 'm') continue;
                    SetLook(line.Substring(from, i - from));
                    if (looks.Count > 0 && looks[looks.Count - 1].Item1 == text.Length) looks.RemoveAt(looks.Count - 1);
                    looks.Add((text.Length, _look));
                }
                // Titles, links and whole programs for a terminal, up to their end
                else if (kind is ']' or 'P' or 'X' or '^' or '_')
                    for (i++; i < line.Length && line[i] is not ('\a' or '\x9c'); i++)
                    {
                        if (line[i] != '\x1b' || i + 1 >= line.Length || line[i + 1] != '\\') continue;
                        i++;
                        break;
                    }
                // One more letter belongs to these
                else if (kind is >= ' ' and <= '/') i++;
                continue;
            }
            if (IsHidden(c)) continue;
            text.Append(c);
            if (text.Length < Longest) continue;
            if (char.IsHighSurrogate(c)) text.Length--;
            text.Append('…');
            // Signs for colors behind it still count for the next line
            foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(line.Substring(i), "\x1b\\[([0-9;:]*)m")) SetLook(m.Groups[1].Value);
            break;
        }
        return new GitPrinted(text.ToString(), looks.ToArray());
    }

    /// <summary>Signs that turn the direction of the text or cannot be seen.</summary>
    private static bool IsHidden(char c) => c != '\t' && char.IsControl(c) || c is >= '\u202a' and <= '\u202e' or >= '\u2066' and <= '\u2069';

    private static bool IsPlain(string line)
    {
        foreach (char c in line) if (IsHidden(c)) return false;
        return true;
    }

    private void SetLook(string signs)
    {
        var numbers = signs.Split(';', ':').Select(n => n.Length == 0 ? 0 : int.TryParse(n, NumberStyles.None, CultureInfo.InvariantCulture, out int v) ? v : -1).ToArray();
        for (int i = 0; i < numbers.Length; i++)
            switch (numbers[i])
            {
                case 0: _look = default; break;
                case 1: _look.IsBold = true; break;
                case 2: _look.IsDim = true; break;
                case 7: _look.IsReversed = true; break;
                case 22: _look.IsBold = _look.IsDim = false; break;
                case 27: _look.IsReversed = false; break;
                case 39: _look.Color = 0; break;
                case >= 30 and <= 37: _look.Color = numbers[i] - 29; break;
                case >= 90 and <= 97: _look.Color = numbers[i] - 89; break;
                case 38 or 48:
                    bool isText = numbers[i] == 38;
                    int Next() => ++i < numbers.Length ? Math.Max(0, Math.Min(255, numbers[i])) : 0;
                    int color = Next() switch { 5 => Nearest(Next()), 2 => OfLight(Next(), Next(), Next()), _ => 0 };
                    if (isText) _look.Color = color;
                    break;
            }
    }

    /// <summary>One of the 256 colors as one of the eight, so that it fits every theme.</summary>
    private static int Nearest(int number) => number < 16 ? number % 8 + 1 : number > 231 ? 0 : OfLight((number - 16) / 36 * 51, (number - 16) / 6 % 6 * 51, (number - 16) % 6 * 51);

    private static int OfLight(int red, int green, int blue)
    {
        int most = Math.Max(red, Math.Max(green, blue)), least = Math.Min(red, Math.Min(green, blue));
        // Grey is written as any other text
        if (most - least < 40) return 0;
        int Is(int part) => (part - least) * 2 > most - least ? 1 : 0;
        return 1 + Is(red) + 2 * Is(green) + 4 * Is(blue);
    }
}
