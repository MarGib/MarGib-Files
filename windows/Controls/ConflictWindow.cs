using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.DialogsService;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Button = System.Windows.Controls.Button;
using DataGrid = System.Windows.Controls.DataGrid;

namespace MarGibFiles.Controls;

/// <summary>Shows all files that would land on others: one answer for all of them, or one for each.</summary>
internal static class ConflictWindow
{
    // More rows would help nobody
    private const int Most = 10_000;
    private static readonly ConflictResolution[] Ways = { ConflictResolution.Replace, ConflictResolution.KeepBoth, ConflictResolution.Skip };

    /// <param name="isRough">The dates of the server are not exact enough to compare them.</param>
    public static ConflictResolution Ask(Window owner, string folder, List<Conflict> list, bool isOnServer = false, bool isRough = false)
    {
        var win = Ui.Dialog(owner, T("Files that already exist: {0}", list.Count), 840);
        var table = Ui.Table((T("Name"), nameof(Conflict.Shown), 0), (T("Arriving"), nameof(Conflict.Arriving), 220), (T("Already there"), nameof(Conflict.There), 220));
        Ui.AddIcons(table);
        table.MaxHeight = 320;
        table.ItemsSource = list.Count > Most ? list.Take(Most).ToList() : list;
        foreach (var (column, newer) in new[] { (1, nameof(Conflict.IsNewer)), (2, nameof(Conflict.IsOlder)) })
        {
            // Green cannot be read on the color of a selected row
            var stands = new MultiDataTrigger { Conditions = { new System.Windows.Condition(new Binding(newer), true), new System.Windows.Condition(new Binding("IsSelected") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(DataGridRow), 1) }, false) } };
            stands.Setters.Add(new Setter(TextBlock.ForegroundProperty, new DynamicResourceExtension("AccentGreen")));
            var look = new Style(typeof(TextBlock), ((DataGridTextColumn)table.Columns[column]).ElementStyle);
            look.Triggers.Add(stands);
            ((DataGridTextColumn)table.Columns[column]).ElementStyle = look;
        }
        if (isRough) foreach (var c in list) c.Choice = ConflictResolution.KeepBoth;
        var more = Ui.Note(list.Count > Most ? T("+ {0} more", list.Count - Most) : "");
        more.Visibility = list.Count > Most ? Visibility.Visible : Visibility.Collapsed;

        var older = Ui.Check(T("Replace only files that are older"), false);
        older.Margin = new Thickness(0, 14, 0, 0);
        if (isRough)
        {
            older.IsEnabled = false;
            older.ToolTip = T("Servers of this kind do not tell exact dates.");
            ToolTipService.SetShowOnDisabled(older, true);
        }
        var note = Ui.Note(T(Places.Of(list[0].To) is ArchivePlace ? "Ctrl+Z brings replaced files back as long as the archive is open." : isOnServer ? "A server has no Recycle Bin. Replaced files cannot be brought back." : FileSystemService.HasRecycleBin(list[0].To) ? "Replaced files go to the Recycle Bin, and Ctrl+Z brings them back." : "This disk has no Recycle Bin. Replaced files cannot be brought back."));
        note.Margin = new Thickness(0, 10, 0, 0);

        var chosen = ConflictResolution.Cancel;
        Button Choose(string text, ConflictResolution r, bool main = false) => Ui.Button(win, text, () => { chosen = r; win.DialogResult = true; }, main);
        var (skip, replace, both) = (Choose(T("Skip these"), ConflictResolution.Skip), Choose(T("Replace"), ConflictResolution.Replace), Choose(T("Keep both"), ConflictResolution.KeepBoth, main: true));
        var goOn = Choose(T("Continue"), ConflictResolution.Each);
        goOn.Style = both.Style;
        goOn.Visibility = Visibility.Collapsed;
        bool isEach = false;
        Button one = null!;
        one = Ui.Button(win, T("Decide one by one"), () =>
        {
            isEach = true;
            win.Width = Math.Min(win.ActualWidth + 150, SystemParameters.WorkArea.Width);
            win.Left = Math.Max(SystemParameters.WorkArea.Left, win.Left - 75);
            table.Columns.Add(Choices(win, table));
            foreach (UIElement b in new UIElement[] { skip, replace, both, older }) b.Visibility = Visibility.Collapsed;
            // It keeps its place, so that the other buttons stay on the right
            one.Visibility = Visibility.Hidden;
            goOn.Visibility = Visibility.Visible;
            (both.IsDefault, goOn.IsDefault) = (false, true);
            table.SelectedIndex = 0;
            table.UpdateLayout();
            FocusRow(table);
        });
        one.Margin = new Thickness();
        if (list.Count > Most)
        {
            one.IsEnabled = false;
            one.ToolTip = T("The first {0} are shown.", Most);
            ToolTipService.SetShowOnDisabled(one, true);
        }
        table.PreviewKeyDown += (_, e) =>
        {
            if (table.SelectedItem is not Conflict now || Keyboard.Modifiers != ModifierKeys.None) return;
            if (e.Key == Key.F3) Look(win, now);
            else if (e.Key == Key.Space && isEach) Decide(table, now, Ways.Concat(Ways).SkipWhile(w => w != now.Choice).Skip(1).First(now.Allows));
            else if (e.Key == Key.Enter) (isEach ? goOn : both).RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            else return;
            e.Handled = true;
        };
        win.Content = Ui.Rows(null, Ui.Text(T("“{0}” already contains:", Path.GetFileName(ArchivePlace.Shown(folder).TrimEnd('\\', '/')) is { Length: > 0 } name ? name : folder)), table, more, older, note,
            Ui.Bottom(one, Ui.Cancel(win), skip, replace, both, goOn));
        win.Loaded += (_, _) => both.Focus();
        win.ShowDialog();
        return chosen == ConflictResolution.Replace && older.IsChecked == true ? ConflictResolution.ReplaceOlder : chosen;
    }

    private static void FocusRow(DataGrid table)
    {
        table.Focus();
        if (table.ItemContainerGenerator.ContainerFromIndex(table.SelectedIndex) is DataGridRow row) row.MoveFocus(new TraversalRequest(FocusNavigationDirection.First));
    }

    /// <summary>All selected rows change together.</summary>
    private static void Decide(DataGrid table, Conflict row, ConflictResolution way)
    {
        foreach (var c in table.SelectedItems.Contains(row) ? table.SelectedItems.Cast<Conflict>().ToList() : new List<Conflict> { row }) c.Choice = way;
    }

    private static DataGridTemplateColumn Choices(Window win, DataGrid table)
    {
        var button = new FrameworkElementFactory(typeof(Button));
        button.SetValue(FrameworkElement.StyleProperty, win.FindResource("ActionButton"));
        button.SetValue(FrameworkElement.HorizontalAlignmentProperty, System.Windows.HorizontalAlignment.Left);
        button.SetBinding(ContentControl.ContentProperty, new Binding(nameof(Conflict.ChoiceText)));
        button.SetValue(ContentControl.ContentStringFormatProperty, "{0}  ▾");
        button.SetValue(UIElement.FocusableProperty, false);
        button.SetValue(System.Windows.Controls.Control.PaddingProperty, new Thickness(8, 1, 8, 2));
        button.AddHandler(System.Windows.Controls.Primitives.ButtonBase.ClickEvent, new RoutedEventHandler((sender, _) =>
        {
            var at = (Button)sender;
            var now = (Conflict)at.DataContext;
            var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = at, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
            foreach (var way in Ways.Where(now.Allows)) menu.Items.Add(GitMenu.Item(Conflict.TextOf(way), () => Decide(table, now, way)));
            menu.IsOpen = true;
        }));
        return new DataGridTemplateColumn { Header = T("What to do"), Width = 150, CellTemplate = new DataTemplate { VisualTree = button } };
    }

    /// <summary>Two texts line by line, other files one after the other.</summary>
    private static void Look(Window win, Conflict c)
    {
        if (c.IsMixed || !File.Exists(c.From) || !File.Exists(c.To)) return;
        if (c.FileKind is "text" or "code") { DiffWindow.Open(c.From, c.To, c.From, c.To, win); return; }
        var both = new[] { c.From, c.To }.Select(p => new FileInfo(p)).Select(f => new FileEntryItem { Name = f.Name, FullPath = f.FullName, Extension = f.Extension.TrimStart('.'), SizeBytes = f.Length, Modified = f.LastWriteTime }).ToList();
        QuickLookWindow.Show(win, c.From, files: new PreviewFiles { Folder = Path.GetDirectoryName(c.From)!, IsFlat = true, Rows = both, All = both, Selected = both, Current = both[0] });
    }
}
