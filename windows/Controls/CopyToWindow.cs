using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Archives;
using MarGibFiles.Comfort;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using CheckBox = System.Windows.Controls.CheckBox;
using Conflicts = MarGibFiles.Services.DialogsService.ConflictResolution;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>Copying with a choice of the folder, the names, the files, and what happens to those that are there.</summary>
internal sealed class CopyToWindow
{
    /// <summary>What the user wants to be done.</summary>
    internal sealed class Order
    {
        public string Target = "";
        public List<FileEntryItem> Items = new();
        public CopyWish Wish = new();
        public bool IsMove;
    }

    private readonly Window _win;
    private readonly IReadOnlyList<FileEntryItem> _items;
    private readonly IPlace? _place;
    private readonly Func<string, string> _resolve;
    private readonly TextBox _target, _name, _only;
    private readonly TextBlock _aboutTarget = Ui.Note(""), _first = Ui.Text("", size: 13, bold: true), _sum = Ui.Note("");
    private readonly CheckBox _moves = Ui.Check(T("Move instead of copying"), false);
    private readonly System.Windows.Controls.Primitives.ToggleButton _ask, _older;
    private readonly System.Windows.Controls.Button _accept;
    private CancellationTokenSource _counting = new();
    private Conflicts? _answer;
    private Order? _result;

    /// <param name="start">The folder that is offered.</param>
    /// <param name="resolve">The whole path that a typed text means.</param>
    /// <returns>Null when cancelled.</returns>
    public static Order? Ask(Window owner, IReadOnlyList<FileEntryItem> items, string start, Func<string, string> resolve)
    {
        var window = new CopyToWindow(owner, items, start, resolve);
        window._win.ShowDialog();
        window._counting.Cancel();
        return window._result;
    }

    private CopyToWindow(Window owner, IReadOnlyList<FileEntryItem> items, string start, Func<string, string> resolve)
    {
        (_items, _resolve, _place) = (items, resolve, Places.Of(items[0].FullPath));
        _win = Ui.Dialog(owner, Bare("Copy To…"), 640);
        _target = Ui.Input(start);
        _ = new PathTyping(_target, resolve, takesAll: true);
        _aboutTarget.Margin = new Thickness(1, 4, 0, 0);
        bool isOne = items.Count == 1;
        _name = Ui.Input(isOne ? NameOf(items[0]) : "");
        _only = Ui.Input();

        var pair = new Grid { ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = new GridLength(12) }, new ColumnDefinition() } };
        var name = Ui.Field(T(isOne ? "New name" : "New name (optional)"), isOne ? _name : Ui.Hinted(_name, T("for example: Summer [C]")));
        var only = Ui.Field(T("Only files"), PatternField.With(_win, _only));
        AutomationProperties.SetName(_name, T(isOne ? "New name" : "New name (optional)"));
        AutomationProperties.SetName(_only, T("Only files"));
        _only.ToolTip = PatternField.Examples;
        Grid.SetColumn(only, 2);
        pair.Children.Add(name);
        pair.Children.Add(only);

        var ways = Ui.Segments(_win, T("When a file already exists"), new (Conflicts?, string)[] { (null, T("Ask|existing file")), (Conflicts.ReplaceOlder, T("Replace older")), (Conflicts.KeepBoth, T("Keep both")), (Conflicts.Skip, T("Skip")) }, null, v => _answer = v, isWide: true);
        (_ask, _older) = ((System.Windows.Controls.Primitives.ToggleButton)ways.Children[0], (System.Windows.Controls.Primitives.ToggleButton)ways.Children[1]);
        ToolTipService.SetShowOnDisabled(_older, true);

        _first.TextWrapping = TextWrapping.NoWrap;
        _first.TextTrimming = TextTrimming.CharacterEllipsis;
        _sum.Margin = new Thickness(0, 3, 0, 0);
        AutomationProperties.SetLiveSetting(_first, AutomationLiveSetting.Polite);
        var result = Ui.Card(new StackPanel { Children = { _first, _sum }, MinHeight = 38 });
        result.Margin = new Thickness(0, 14, 0, 0);

        _accept = Ui.Button(_win, T("Copy"), Accept, main: true);
        _moves.Margin = new Thickness(0, 6, 0, 0);
        if ((_place as ServerPlace)?.Refusal is { } refusal)
        {
            _moves.IsEnabled = false;
            _moves.ToolTip = refusal;
            ToolTipService.SetShowOnDisabled(_moves, true);
        }
        _moves.Click += (_, _) =>
        {
            _win.Title = Bare(IsMove ? "Move To…" : "Copy To…");
            _accept.Content = T(IsMove ? "Move" : "Copy");
            Check();
        };
        foreach (var field in new[] { _target, _name, _only }) field.TextChanged += (_, _) => Check();
        _win.Content = Ui.Rows(null, Ui.Field(T("Where to"), _target, 0), _aboutTarget, pair, Ui.Field(T("When a file already exists"), ways), result, Ui.Bottom(_moves, Ui.Cancel(_win), _accept));
        if (isOne) _name.GotKeyboardFocus += SelectStem;
        _win.Loaded += (_, _) => { _target.Focus(); _target.SelectAll(); };
        Check();
    }

    private bool IsMove => _moves.IsChecked == true;
    private static string Bare(string text) => T(text).TrimEnd('…');
    private static string NameOf(FileEntryItem item) => item.FullPath.TrimEnd('\\', '/') is var path ? path.Substring(path.LastIndexOfAny(new[] { '\\', '/' }) + 1) : "";

    /// <summary>The ending is seldom what is to change.</summary>
    private void SelectStem(object sender, RoutedEventArgs e)
    {
        _name.GotKeyboardFocus -= SelectStem;
        _name.Dispatcher.BeginInvoke(new Action(() => _name.Select(0, _items[0].IsDirectory ? _name.Text.Length : NewNames.Parts(_name.Text).Stem.Length)));
    }

    private static void Say(TextBlock line, string text, bool isProblem = false)
    {
        line.Text = text;
        line.SetResourceReference(TextBlock.ForegroundProperty, isProblem ? "AccentRed" : line.FontWeight == FontWeights.SemiBold ? "TextPrimary" : "TextSecondary");
    }

    private Order? Wrong(string text)
    {
        Say(_first, text, true);
        Say(_sum, "");
        return null;
    }

    private Order? WrongTarget(string text)
    {
        Say(_aboutTarget, text, true);
        return null;
    }

    /// <summary>What was typed, checked without asking a disk. A mistake is told where it was made.</summary>
    private Order? Read()
    {
        Say(_aboutTarget, "");
        if (_target.Text.Trim().Length == 0) return null;
        string target = _resolve(_target.Text);
        var to = Places.Of(target);
        if (to?.WhyNot(PlaceAction.Write) is { } refusal) return WrongTarget(refusal);
        if (to is { TakesWishes: false }) return WrongTarget(T("This works on local folders only."));
        if (to == null && (!Path.IsPathRooted(target) || target.IndexOfAny(Path.GetInvalidPathChars()) >= 0 || target.LastIndexOf(':') > 1)) return WrongTarget(T("A name cannot contain \\ / : * ? \" < > | or end with a dot."));

        bool isRough = new[] { _place, to }.Any(p => p is ServerPlace { IsServer: true, Server.IsSftp: false });
        _older.IsEnabled = !isRough;
        _older.ToolTip = isRough ? T("Servers of this kind do not tell exact dates.") : null;
        if (isRough && _older.IsChecked == true) _ask.IsChecked = true;

        Pattern? only = null;
        if (_only.Text.Trim().Length > 0)
        {
            only = new Pattern(_only.Text);
            if (only.Mistake is { } piece) return Wrong(PatternField.NotUnderstood(piece));
        }
        // A folder without such files is left out, and its number would be missing. So folders come last
        var items = only == null ? _items.ToList() : _items.Where(i => i.IsDirectory || CopyWish.Fits(only, NameOf(i), i.SizeBytes, i.Modified)).OrderBy(i => i.IsDirectory).ToList();
        if (items.Count == 0) return Wrong(T("No file fits the pattern"));
        var old = items.ConvertAll(NameOf);
        if (NewNames.Of(_name.Text, old, items.ConvertAll(i => i.IsDirectory), isOne: _items.Count == 1) is not { } names) return Wrong(T("Add [C] so that the names differ"));
        var taken = new HashSet<string>(to == null ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        for (int i = 0; i < names.Count; i++)
        {
            string name = names[i];
            if (Problem(name, to == null) is { } bad) return Wrong(bad);
            if (!taken.Add(name) && _name.Text.Trim().Length > 0) return Wrong(T("Two files would be named {0}.", name));
        }
        string inside = DirectoryReader.Slashed(target);
        if (items.Exists(i => i.IsDirectory && inside.StartsWith(DirectoryReader.Slashed(i.FullPath), DirectoryReader.IsAddress(target) ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase))) return WrongTarget(T("A folder cannot be put inside itself."));
        Say(_first, old[0] == names[0] ? names[0] : $"{old[0]}  →  {names[0]}");
        return new Order { Target = target, Items = items, IsMove = IsMove, Wish = new CopyWish { Names = names, Only = only } };
    }

    /// <summary>A server takes every name that is no path.</summary>
    private static string? Problem(string name, bool isOnDisk)
    {
        if (!isOnDisk) return name.Length == 0 ? T("Type a name.") : name is "." or ".." || name.Contains("/") ? T("A name cannot contain “/”.") : null;
        if (name.EndsWith(".", StringComparison.Ordinal) || name.EndsWith(" ", StringComparison.Ordinal)) return T("A name cannot contain \\ / : * ? \" < > | or end with a dot.");
        string ending = Path.GetExtension(name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 ? name : "");
        return Naming.ProblemOf(name.Substring(0, name.Length - ending.Length) is { Length: > 0 } stem ? stem : name, "");
    }

    // ── Counting ──

    private async void Check()
    {
        _counting.Cancel();
        var order = Read();
        _accept.IsEnabled = order != null;
        if (order == null) return;
        Say(_sum, "");
        var cancel = (_counting = new CancellationTokenSource()).Token;
        await Task.Delay(150);
        if (cancel.IsCancellationRequested) return;
        try
        {
            var (missing, isFile, free) = await Task.Run(() => Look(order.Target));
            if (cancel.IsCancellationRequested) return;
            if (isFile) { WrongTarget(T("This is a file, not a folder.")); _accept.IsEnabled = false; return; }
            if (missing.Length > 0) Say(_aboutTarget, T("The folder “{0}” will be created", missing));
            var (files, bytes) = await Task.Run(() => Count(order, cancel));
            if (cancel.IsCancellationRequested) return;
            bool hasPattern = order.Wish.Only != null;
            if (hasPattern && files == 0) { Wrong(T("No file fits the pattern")); _accept.IsEnabled = false; return; }
            int count = hasPattern ? files : order.Items.Count;
            bool isOnlyNewPath = order.IsMove && !order.Target.StartsWith(@"\\", StringComparison.Ordinal) && string.Equals(RootOf(order.Items[0].FullPath), RootOf(order.Target), StringComparison.OrdinalIgnoreCase);
            bool fits = free < 0 || isOnlyNewPath || bytes <= free;
            Say(_sum, string.Join("  ·  ", new[] { count > 1 ? T("+ {0} more", count - 1) : "", FileEntryItem.FormatBytes(bytes), free < 0 ? "" : T(Services.Clouds.Of(order.Target) != null ? "On this computer {0} are free." : "Free {0}", FileEntryItem.FormatBytes(free)) }.Where(t => t.Length > 0)), !fits);
            _accept.IsEnabled = fits;
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception) { if (!cancel.IsCancellationRequested) WrongTarget(ex.Message); }
    }

    private static string RootOf(string path) => Places.Of(path) is ServerPlace server ? server.PathOf("/") : Path.GetPathRoot(path) ?? "";

    /// <summary>What the target still needs, whether a file is there, and the free space.</summary>
    private static (string Missing, bool IsFile, long Free) Look(string target)
    {
        if (Places.Of(target) is ServerPlace place)
            try
            {
                return place.Server.Do(f =>
                {
                    string inside = place.Inside(target).TrimEnd('/'), at = inside;
                    ServerEntry? there = null;
                    while (at.Length > 0 && (there = f.Look(at)) == null) at = at.Substring(0, at.LastIndexOf('/'));
                    return (inside.Substring(at.Length).Trim('/'), there is { IsFolder: false }, f.FreeSpace(at.Length == 0 ? "/" : at));
                });
            }
            catch (ServerException ex) { throw new IOException(place.Server.Say(ex), ex); }
        string whole = target.TrimEnd('\\'), found = whole;
        while (!Directory.Exists(SafeCopy.Long(DirectoryReader.Slashed(found))))
        {
            if (File.Exists(SafeCopy.Long(found))) return ("", true, -1);
            if (Path.GetDirectoryName(found)?.TrimEnd('\\') is not { Length: > 0 } above) throw new DirectoryNotFoundException(T("The disk is not connected"));
            found = above;
        }
        return (whole.Substring(found.Length).Trim('\\'), false, SafePath.FreeSpace(found));
    }

    /// <summary>All files that would come, and their size.</summary>
    private static (int Files, long Bytes) Count(Order order, CancellationToken cancel)
    {
        int files = 0;
        long bytes = 0;
        var folders = new Stack<string>();
        foreach (var item in order.Items)
            if (item.IsDirectory) folders.Push(item.FullPath);
            else (files, bytes) = (files + 1, bytes + Math.Max(0, item.SizeBytes));
        while (folders.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            string folder = folders.Pop();
            foreach (var e in DirectoryReader.TryRead(folder))
                if (e.IsDirectory) { if (!e.IsLink) folders.Push(DirectoryReader.Slashed(folder) + e.Name); }
                else if (order.Wish.Takes(e.Name, e.Size, e.Modified)) (files, bytes) = (files + 1, bytes + Math.Max(0, e.Size));
        }
        return (files, bytes);
    }

    private void Accept()
    {
        if (Read() is not { } order) { _accept.IsEnabled = false; return; }
        order.Wish.Answer = _answer;
        PatternField.Remember(_only.Text);
        _result = order;
        _win.Close();
    }
}
