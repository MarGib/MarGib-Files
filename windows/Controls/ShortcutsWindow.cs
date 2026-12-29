using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>All keyboard shortcuts in one table with a search. The rows come from the menus, so nothing can be missing.</summary>
internal static class ShortcutsWindow
{
    private sealed class Row
    {
        public Row(string name, IEnumerable<string> keys)
        {
            (Name, Keys) = (name, string.Join("   ", keys.Select(MainWindow.ShowKeys)));
            Searched = Small(Name + "\n" + Keys);
        }

        public string Name { get; }
        public string Keys { get; }
        public string Searched { get; }
    }

    private static string Small(string text) => ProToolsService.StripDiacritics(text.ToLower());

    public static void Show(MainWindow owner, bool typingFilters)
    {
        // Keys that work only in the list and are in no menu
        var rows = new[] { ("Open", "Enter"), ("Mark and go down", "Insert Shift+Space"), ("Select by Pattern…", "+"), ("Deselect by Pattern…", "−"), ("Invert Selection", "*") }
            .Select(k => new Row(T(k.Item1).TrimEnd('…'), k.Item2.Split(' '))).ToList();
        rows.Add(new Row(T(typingFilters ? "Filter the list" : "Jump to a name"), new[] { T("letters") }));
        rows.AddRange(owner.CommandsByMenu().SelectMany(m => m.Ids).Select(id => owner.FindCommand(id)!).Where(c => c.AllKeys.Length > 0).Select(c => new Row(c.WholeTitle, c.AllKeys)));

        var win = Ui.Dialog(owner, T("Keyboard Shortcuts"), 600, 560);
        var search = new System.Windows.Controls.TextBox { MinHeight = 30 };
        var table = Ui.Table((T("Command"), nameof(Row.Name), 0), (T("Keys"), nameof(Row.Keys), 220));
        table.ItemsSource = rows;
        var nothing = Ui.Text(T("Nothing found"), "TextSecondary");
        nothing.HorizontalAlignment = System.Windows.HorizontalAlignment.Center;
        nothing.VerticalAlignment = VerticalAlignment.Center;
        nothing.Visibility = Visibility.Collapsed;
        var found = new Grid();
        found.Children.Add(table);
        found.Children.Add(nothing);
        search.TextChanged += (_, _) =>
        {
            // "ctrl f" finds Ctrl+F too
            string[] words = Small(search.Text).Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            var fitting = rows.Where(r => words.All(r.Searched.Contains)).ToList();
            table.ItemsSource = fitting;
            nothing.Visibility = fitting.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        };
        win.Content = Ui.Rows(found, Ui.Search(search), found, Ui.Bottom(Ui.Note(T("Dragging copies; hold Shift to move.")), Ui.Close(win)));
        win.Loaded += (_, _) => search.Focus();
        win.ShowDialog();
    }
}
