using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using MarGibFiles.Controls;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Services;

/// <summary>
/// The manual. Its text is one file per language in the Help folder of the source, in the same format as on macOS:
/// "== Group", "# id Title", "- point", "1. step", "&gt; tip", "| keys | meaning", and "^command: | meaning",
/// where the name and the keys of the command are filled in by the program and are therefore always right.
/// Inside a line `keys`, **bold**, [text of the program] and {command:} for the keys of a command are possible.
/// </summary>
public static class HelpService
{
    private sealed class Topic
    {
        public string Id = "", Title = "", Group = "";
        public List<string> Lines = new();
        public string Searchable = "";
    }

    public static void ShowUserGuide(MainWindow owner, string? topic = null)
    {
        var topics = Load(owner);
        var win = Ui.Dialog(owner, T("MarGib Files Help"), 1040, 720);
        var root = new Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(270) });
        root.ColumnDefinitions.Add(new ColumnDefinition());

        var search = new TextBox { MinHeight = 30, Margin = new Thickness(0, 0, 0, 8) };
        var searchBox = Ui.Search(search);

        var contents = new StackPanel();
        var side = new DockPanel { Margin = new Thickness(12, 14, 8, 10) };
        DockPanel.SetDock(searchBox, Dock.Top);
        side.Children.Add(searchBox);
        side.Children.Add(new ScrollViewer { Content = contents, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        var sideBorder = new Border { Child = side, BorderThickness = new Thickness(0, 0, 1, 0) };
        sideBorder.SetResourceReference(Border.BackgroundProperty, "BgCard");
        sideBorder.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        root.Children.Add(sideBorder);

        var page = new StackPanel { Margin = new Thickness(34, 24, 34, 30), MaxWidth = 760, HorizontalAlignment = System.Windows.HorizontalAlignment.Left };
        var scroll = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        Grid.SetColumn(scroll, 1);
        root.Children.Add(scroll);

        var rows = new Dictionary<Topic, Button>();
        Topic shown = topics.FirstOrDefault(t => t.Id == topic) ?? topics[0];

        void Open(Topic t)
        {
            shown = t;
            foreach (var (other, row) in rows.Select(x => (x.Key, x.Value)))
                if (other == t) row.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "SelectionIdleBg");
                else row.ClearValue(System.Windows.Controls.Control.BackgroundProperty);
            Render(owner, win, page, t);
            scroll.ScrollToTop();
        }

        void ShowContents()
        {
            string[] words = search.Text.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            contents.Children.Clear();
            rows.Clear();
            string group = "";
            foreach (var t in topics.Where(t => words.All(w => t.Searchable.IndexOf(w, StringComparison.CurrentCultureIgnoreCase) >= 0)))
            {
                if (t.Group != group)
                {
                    group = t.Group;
                    var heading = Ui.Text(group, "TextSecondary", 11.5, bold: true);
                    heading.Margin = new Thickness(8, contents.Children.Count == 0 ? 4 : 14, 0, 4);
                    contents.Children.Add(heading);
                }
                var name = Ui.Text(t.Title, size: 12.5);
                name.TextWrapping = TextWrapping.NoWrap;
                name.TextTrimming = TextTrimming.CharacterEllipsis;
                var row = new Button { Content = name, Style = (Style)win.FindResource("SidebarRow") };
                System.Windows.Automation.AutomationProperties.SetName(row, t.Title);
                row.Click += (_, _) => Open(t);
                rows[t] = row;
                contents.Children.Add(row);
            }
            if (rows.Count == 0) contents.Children.Add(Ui.Note(T("Nothing found")));
            else Open(rows.ContainsKey(shown) ? shown : rows.Keys.First());
        }

        search.TextChanged += (_, _) => ShowContents();
        win.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control) { e.Handled = true; search.Focus(); search.SelectAll(); }
            else if (e.Key is Key.Down or Key.Up && rows.Count > 0)
            {
                var list = rows.Keys.ToList();
                e.Handled = true;
                Open(list[Math.Max(0, Math.Min(list.Count - 1, list.IndexOf(shown) + (e.Key == Key.Down ? 1 : -1)))]);
                rows[shown].BringIntoView();
            }
            else if (e.Key == Key.PageDown) { e.Handled = true; scroll.PageDown(); }
            else if (e.Key == Key.PageUp) { e.Handled = true; scroll.PageUp(); }
        };
        ShowContents();
        win.Content = root;
        win.Loaded += (_, _) => search.Focus();
        win.ShowDialog();
    }

    // ── Reading ──

    /// <summary>In front of a line for a program that changes phones, or that only copies from them.</summary>
    private const string MarkOn = "@changes ", MarkOff = "@copies ";

    /// <summary>In front of a line only for the program from the Microsoft Store, or only for the one from the page of the author.</summary>
    private const string MarkStore = "@store ", MarkPage = "@page ";

    /// <summary>The line without its mark; null when it is not for this program.</summary>
    private static string? ForThis(string line)
    {
        foreach (var (mark, isWanted) in new[] { (MarkOn, Phone.PhoneRules.ChangesPhones), (MarkOff, !Phone.PhoneRules.ChangesPhones), (MarkStore, StorePackage.IsUsed), (MarkPage, !StorePackage.IsUsed) })
            if (line.StartsWith(mark, StringComparison.Ordinal)) return isWanted ? line.Substring(mark.Length) : null;
        return line;
    }

    private static List<Topic> Load(MainWindow owner)
    {
        string text = ReadPacked($"help-{CurrentCode}.txt") ?? ReadPacked("help-en.txt") ?? "# start Help";
        var topics = new List<Topic>();
        string group = "";
        foreach (string raw in text.Replace("\r", "").Split('\n'))
        {
            if (raw.StartsWith("== ", StringComparison.Ordinal)) group = raw.Substring(3);
            else if (raw.StartsWith("# ", StringComparison.Ordinal))
            {
                var parts = raw.Split(new[] { ' ' }, 3);
                topics.Add(new Topic { Id = parts[1], Title = parts[2], Group = group });
            }
            else if (raw.Length > 0 && topics.Count > 0 && ForThis(raw) is { } line) topics[topics.Count - 1].Lines.Add(line);
        }
        foreach (var t in topics)
        {
            if (t.Lines.Remove("@keys")) t.Lines.AddRange(AllShortcuts(owner));
            t.Searchable = t.Title + "\n" + string.Join("\n", t.Lines.Select(l => Plain(owner, l)));
        }
        return topics;
    }

    /// <summary>Every command that has keys, in the order of the menus.</summary>
    private static IEnumerable<string> AllShortcuts(MainWindow owner)
    {
        foreach (var (menu, ids) in owner.CommandsByMenu())
        {
            var withKeys = ids.Where(id => owner.FindCommand(id)!.KeyText.Length > 0).ToList();
            if (withKeys.Count == 0) continue;
            yield return "**" + menu + "**";
            foreach (string id in withKeys) yield return $"^{id}*";
        }
    }

    private static string Plain(MainWindow owner, string line)
    {
        if (line.StartsWith("^", StringComparison.Ordinal))
        {
            int colon = line.IndexOfAny(new[] { ':', '*' });
            var c = colon > 0 ? owner.FindCommand(line.Substring(1, colon - 1)) : null;
            return (c == null ? "" : $"{c.Title()} {MainWindow.ShowKeys(string.Join(" ", c.AllKeys.DefaultIfEmpty(c.Sign)))} ") + line.Substring(colon + 1);
        }
        return Marks.Replace(line, m => m.Value.Trim('`', '*', '[', ']'));
    }

    // ── Showing ──

    private static void Render(MainWindow owner, Window win, StackPanel page, Topic topic)
    {
        page.Children.Clear();
        var title = Ui.Text(topic.Title, size: 24, bold: true);
        title.Margin = new Thickness(0, 0, 0, 12);
        page.Children.Add(title);

        Grid? table = null;
        void Row(IEnumerable<Inline> keys, string meaning)
        {
            if (table == null)
            {
                table = new Grid { Margin = new Thickness(0, 6, 0, 10) };
                table.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(270) });
                table.ColumnDefinitions.Add(new ColumnDefinition());
                page.Children.Add(table);
            }
            int row = table.RowDefinitions.Count;
            table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            if (row > 0)
            {
                var line = new Border { Height = 1, VerticalAlignment = VerticalAlignment.Top };
                line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
                Grid.SetRow(line, row);
                Grid.SetColumnSpan(line, 2);
                table.Children.Add(line);
            }
            var left = Ui.Text("", size: 13);
            left.Margin = new Thickness(0, 8, 14, 8);
            left.Inlines.AddRange(keys);
            var right = Ui.Text("", "TextSecondary", 13);
            right.Margin = new Thickness(0, 8, 0, 8);
            right.Inlines.AddRange(Inlines(owner, meaning));
            Grid.SetRow(left, row);
            Grid.SetRow(right, row);
            Grid.SetColumn(right, 1);
            table.Children.Add(left);
            table.Children.Add(right);
        }

        foreach (string line in topic.Lines)
        {
            if (line.StartsWith("^", StringComparison.Ordinal))
            {
                bool all = line.EndsWith("*", StringComparison.Ordinal);
                int colon = line.IndexOfAny(new[] { ':', '*' });
                var c = owner.FindCommand(line.Substring(1, colon - 1));
                if (c == null) continue; // a command that this version does not have
                var name = new List<Inline> { new Run(all ? c.WholeTitle : c.Title().TrimEnd('…')) { FontWeight = FontWeights.SemiBold } };
                if (all) Row(name, string.Join("   ", c.AllKeys.DefaultIfEmpty(c.KeyText).Select(k => "`" + MainWindow.ShowKeys(k) + "`")));
                else
                {
                    if (c.KeyText.Length > 0) { name.Add(new Run("  ")); name.Add(KeyCap(MainWindow.ShowKeys(c.KeyText))); }
                    Row(name, line.Substring(colon + 1).TrimStart(' ', '|'));
                }
                continue;
            }
            if (line.StartsWith("| ", StringComparison.Ordinal))
            {
                int middle = line.IndexOf(" | ", 2, StringComparison.Ordinal);
                if (middle > 0) Row(Inlines(owner, line.Substring(2, middle - 2)), line.Substring(middle + 3));
                continue;
            }
            table = null;
            if (line == "@about") { page.Children.Add(AboutCard()); continue; }
            if (line.StartsWith("> ", StringComparison.Ordinal))
            {
                var tip = Ui.Text("", size: 13);
                tip.LineHeight = 20;
                tip.Inlines.AddRange(Inlines(owner, line.Substring(2)));
                var box = new Border { Child = tip, CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 10, 14, 11), Margin = new Thickness(0, 8, 0, 10), BorderThickness = new Thickness(3, 0, 0, 0) };
                box.SetResourceReference(Border.BackgroundProperty, "BgSurface");
                box.SetResourceReference(Border.BorderBrushProperty, "AccentBlue");
                page.Children.Add(box);
                continue;
            }
            var step = Regex.Match(line, @"^(-|\d+\.) ");
            var text = Ui.Text("", size: 13);
            text.LineHeight = 21;
            text.Margin = new Thickness(0, 3, 0, step.Success ? 3 : 7);
            text.Inlines.AddRange(Inlines(owner, line.Substring(step.Length)));
            if (!step.Success) { page.Children.Add(text); continue; }
            var item = new DockPanel { Margin = new Thickness(4, 0, 0, 0) };
            var mark = Ui.Text(step.Groups[1].Value == "-" ? "•" : step.Groups[1].Value, "AccentBlue", 13, bold: true);
            mark.Width = 22;
            mark.LineHeight = 21;
            mark.Margin = text.Margin;
            item.Children.Add(mark);
            item.Children.Add(text);
            page.Children.Add(item);
        }
    }

    private static readonly Regex Marks = new(@"`[^`]+`|\*\*[^*]+\*\*|\[[^\]]+\]|\{\w+:?\}", RegexOptions.Compiled);

    private static List<Inline> Inlines(MainWindow owner, string text)
    {
        var result = new List<Inline>();
        int at = 0;
        foreach (Match m in Marks.Matches(text))
        {
            if (m.Index > at) result.Add(new Run(text.Substring(at, m.Index - at)));
            at = m.Index + m.Length;
            string inner = m.Value.Trim('`', '*', '[', ']', '{', '}', ':');
            switch (m.Value[0])
            {
                case '`': result.Add(KeyCap(m.Value.Trim('`'))); break;
                case '*': result.Add(new Run(m.Value.Substring(2, m.Value.Length - 4)) { FontWeight = FontWeights.SemiBold }); break;
                case '[': result.Add(new Run(Bare(T(inner))) { FontWeight = FontWeights.SemiBold }); break;
                default: result.Add(KeyCap(MainWindow.ShowKeys(inner switch { "mark" => "Insert", "space" => "Space", _ => owner.FindCommand(inner)?.KeyText ?? "" }))); break;
            }
        }
        if (at < text.Length) result.Add(new Run(text.Substring(at)));
        return result;
    }

    private static Inline KeyCap(string keys)
    {
        var text = Ui.Text(keys, size: 12);
        text.TextWrapping = TextWrapping.NoWrap;
        var cap = new Border { Child = text, CornerRadius = new CornerRadius(4), Padding = new Thickness(6, 0, 6, 1), BorderThickness = new Thickness(1), Margin = new Thickness(1, 0, 1, -4) };
        cap.SetResourceReference(Border.BackgroundProperty, "BgSurface");
        cap.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        return new InlineUIContainer(cap);
    }

    // ── Author ──

    public const string Page = "https://files.margib.smallhost.pl", License = "https://www.gnu.org/licenses/gpl-3.0.html";

    private static Border AboutCard()
    {
        var card = new StackPanel();
        card.Children.Add(Ui.Text($"MarGib Files {UpdateService.CurrentVersion}", size: 17, bold: true));
        var author = Ui.Text($"{T("Author")}: Mariusz Gibki (MarGib)");
        author.Margin = new Thickness(0, 6, 0, 8);
        card.Children.Add(author);
        foreach (var (label, address) in new[]
        {
            ("MarGib Files", Page), ("Blog", "https://margib.blogspot.com"),
            ("LinkedIn", "https://www.linkedin.com/in/mariuszgibki"), (T("GPL-3.0 License"), License), (T("Included libraries"), "libarchive, zlib, bzip2, xz, Zstandard")
        })
        {
            var link = new Hyperlink(new Run(address.Replace("https://", "").Replace("www.", ""))) { TextDecorations = null, Cursor = System.Windows.Input.Cursors.Hand };
            link.SetResourceReference(TextElement.ForegroundProperty, "AccentBlue");
            link.Click += (_, _) => { if (!address.StartsWith("https:")) ShowLibraries(Window.GetWindow(link)); else try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); } catch (System.ComponentModel.Win32Exception) { } };
            var line = Ui.Text("", size: 13);
            line.Margin = new Thickness(0, 3, 0, 3);
            line.Inlines.Add(new Run(label + ":  "));
            line.Inlines.Add(link);
            card.Children.Add(line);
        }
        var box = new Border { Child = card, CornerRadius = new CornerRadius(10), Padding = new Thickness(18, 14, 18, 14), Margin = new Thickness(0, 2, 0, 12) };
        box.SetResourceReference(Border.BackgroundProperty, "BgSurface");
        return box;
    }

    /// <summary>Their licences ask to be shown with the program.</summary>
    private static void ShowLibraries(Window owner)
    {
        var win = Ui.Dialog(owner, T("Included libraries"), 720, 560);
        var text = new TextBox { Text = LocalizationService.ReadPacked("licences.txt"), IsReadOnly = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(8) };
        win.Content = Ui.Rows(text, Ui.NamedAsWindow(text), Ui.Bottom(null, Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
    }

    public static void ShowAbout(MainWindow owner)
    {
        var win = Ui.Dialog(owner, T("Author and License"), 560);
        var text = Ui.Note(T("Free software: you may use it for any purpose, look into its code, change it and pass it on under the same license. There is no warranty."));
        win.Content = Ui.Rows(null, AboutCard(), text, Ui.Bottom(null, Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
    }
}
