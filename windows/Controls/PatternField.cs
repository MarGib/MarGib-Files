using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Comfort;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>A field for a pattern such as "*.jpg; !copy*", with the last ones behind a button.</summary>
internal static class PatternField
{
    private const string Recent = "patterns.ini";
    private const int Kept = 10;
    public const string Examples = "*.jpg; *.png    !copy*    >10MB    <7d";

    public static DockPanel With(Window window, TextBox field)
    {
        string[] recent = OwnFiles.Read(Recent);
        var more = new System.Windows.Controls.Button { Content = "\uE70D", FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets"), FontSize = 11, Width = 34, Margin = new Thickness(6, 0, 0, 0), Style = (Style)window.FindResource("ActionButton"), ToolTip = T("Recent patterns"), IsEnabled = recent.Length > 0 };
        System.Windows.Automation.AutomationProperties.SetName(more, T("Recent patterns"));
        more.Click += (_, _) =>
        {
            var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = field, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom, MinWidth = field.ActualWidth };
            foreach (string pattern in recent) menu.Items.Add(GitMenu.Item(pattern, () => { field.Text = pattern; field.Focus(); field.CaretIndex = pattern.Length; }));
            menu.IsOpen = true;
        };
        var line = new DockPanel();
        DockPanel.SetDock(more, Dock.Right);
        line.Children.Add(more);
        line.Children.Add(field);
        return line;
    }

    public static void Remember(string text)
    {
        text = text.Trim();
        if (text.Length > 0 && text != StartValues.Pattern) OwnFiles.Write(Recent, OwnFiles.Read(Recent).Where(l => l != text).Prepend(text).Take(Kept));
    }

    public static string NotUnderstood(string piece) => T("I do not understand: {0}", piece);

    /// <summary>Asks which files are meant, and tells while it is typed how many there are.</summary>
    public static Pattern? Ask(Window owner, bool select, IReadOnlyList<FileEntryItem> items)
    {
        var win = Ui.Dialog(owner, T(select ? "Select by pattern" : "Deselect by pattern"), 480);
        var field = Ui.Input(StartValues.Pattern);
        System.Windows.Automation.AutomationProperties.SetName(field, win.Title);
        var files = items.Where(x => !x.IsParentEntry).ToList();
        var count = Ui.Text("", "TextSecondary", 12);
        System.Windows.Automation.AutomationProperties.SetLiveSetting(count, System.Windows.Automation.AutomationLiveSetting.Polite);
        count.Margin = new Thickness(0, 4, 0, 0);
        var examples = Ui.Note(Examples);
        examples.Margin = new Thickness(0, 8, 0, 0);
        Pattern? result = null;
        void Tell(string text, string color)
        {
            count.Text = text;
            count.SetResourceReference(TextBlock.ForegroundProperty, color);
        }
        void Count()
        {
            var pattern = new Pattern(field.Text);
            Tell(pattern.Mistake != null ? "" : T("{0} of {1} fit", files.Count(x => MainWindow.Fits(pattern, x)), files.Count), "TextSecondary");
        }
        field.TextChanged += (_, _) => Count();
        Count();
        var ok = Ui.Button(win, T(select ? "Select" : "Deselect"), () =>
        {
            var pattern = new Pattern(field.Text);
            if (pattern.Mistake is { } piece) { Tell(NotUnderstood(piece), "AccentRed"); return; }
            Remember(field.Text);
            result = pattern;
            win.Close();
        }, main: true);
        win.Content = Ui.Rows(null, With(win, field), examples, count, Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) => { field.Focus(); field.SelectAll(); };
        win.ShowDialog();
        return result;
    }
}
