using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Archives;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>Asks how to pack the chosen files. Enter packs at once, in the format used last.</summary>
internal static class PackWindow
{
    /// <summary>The format used last.</summary>
    public static PackFormat Last;

    /// <param name="stem">The name of the archive without its ending.</param>
    /// <returns>Null when cancelled.</returns>
    public static (string Name, PackWish Wish)? Ask(Window owner, IReadOnlyList<FileEntryItem> items, string stem)
    {
        var win = Ui.Dialog(owner, T("Pack"), 520);
        var wish = new PackWish { Format = Last };
        (string, PackWish)? result = null;

        string names = string.Join(", ", items.Take(6).Select(i => i.Name)) + (items.Count > 6 ? $", … +{items.Count - 6}" : "");
        var what = Ui.Text(names, size: 13, bold: true);
        (what.TextWrapping, what.TextTrimming, what.ToolTip) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, names);
        // The size of a folder is known only when it was counted
        var size = Ui.Note(items.All(i => i.SizeBytes >= 0 && !(i.IsDirectory && i.SizeBytes == 0)) ? FileEntryItem.FormatBytes(items.Sum(i => i.SizeBytes)) : "");
        size.FontSize = 13;

        var name = Ui.Input(stem + ArchivePack.Endings[(int)Last]);
        var about = Ui.Note("");
        about.Margin = new Thickness(1, 7, 0, 0);
        var problem = Ui.Text("", "AccentRed", 12);
        var (secret, password) = Ui.Password(win, T("Password"), T("no password"));
        var (secondLine, second) = Ui.Password(win, T("Repeat the password"));
        var again = Ui.Field(T("Repeat the password"), secondLine);
        var note = Ui.Note("");
        note.Margin = new Thickness(1, 7, 0, 0);
        var secrets = new StackPanel { Children = { Ui.Field(T("Password"), secret, 0), again, note } };
        password.Changed += Show;
        second.Changed += Show;
        void Show()
        {
            problem.Text = "";
            problem.Margin = new Thickness();
            secrets.Visibility = ArchivePack.CanHide(wish.Format) ? Visibility.Visible : Visibility.Collapsed;
            // What can be seen does not have to be written twice
            again.Visibility = password.Text.Length > 0 && !password.IsShown ? Visibility.Visible : Visibility.Collapsed;
            note.Text = T(wish.Format == PackFormat.SevenZip ? "The names of the files are hidden as well. A lost password cannot be recovered."
                : "The names of the files stay visible. The other person may need another program to open it. A lost password cannot be recovered.");
            note.Visibility = password.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            about.Text = T(wish.Format switch
            {
                PackFormat.Zip => "Opens on every computer.",
                PackFormat.SevenZip => "Usually the smallest file.",
                PackFormat.TarGz => "For Linux and servers.",
                PackFormat.TarXz => "Smaller than TAR.GZ, but slower.",
                _ => "Very fast, but needs newer programs."
            });
        }

        // An ending that somebody writes chooses the format, and the other way round
        var formats = Ui.Segments(win, T("Format"), ArchivePack.Endings.Select((e, i) => ((PackFormat)i, e.Substring(1).ToUpperInvariant())).ToList(), Last, format =>
        {
            wish.Format = format;
            var (written, bare) = ArchivePack.FormatOf(name.Text);
            if (written != format) name.Text = bare + ArchivePack.Endings[(int)format];
            Show();
        }, isWide: true);
        name.TextChanged += (_, _) =>
        {
            problem.Text = "";
            if (ArchivePack.FormatOf(name.Text).Format is { } format && format != wish.Format) ((System.Windows.Controls.Primitives.ToggleButton)formats.Children[(int)format]).IsChecked = true;
        };
        var format = Ui.Field(T("Format"), formats, 14);
        format.Children.Add(about);

        var speed = Ui.Segments(win, T("Packing|speed"), new[] { (PackStrength.Fast, T("Fast|packing")), (PackStrength.Normal, T("Normal|packing")), (PackStrength.Strong, T("Strong|packing")) }, wish.Strength, s => wish.Strength = s, isWide: true);
        var speeds = Ui.Field(T("Packing|speed"), speed);
        var more = new StackPanel { Children = { secrets, speeds }, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 8, 0, 0) };
        System.Windows.Controls.Button? opener = null;
        opener = Ui.Quiet(win, "›  " + T("Password and speed"), () =>
        {
            bool isOpen = more.Visibility != Visibility.Visible;
            more.Visibility = isOpen ? Visibility.Visible : Visibility.Collapsed;
            opener!.Content = (isOpen ? "⌄  " : "›  ") + T("Password and speed");
        });
        System.Windows.Automation.AutomationProperties.SetName(opener, T("Password and speed"));
        opener.Margin = new Thickness(-6, 12, 0, 0);

        void Refuse(string text, UIElement field) { (problem.Text, problem.Margin) = (text, new Thickness(0, 10, 0, 0)); field.Focus(); }
        var ok = Ui.Button(win, T("Pack"), () =>
        {
            string title = name.Text.Trim(), ending = ArchivePack.Endings[(int)wish.Format];
            if (ArchivePack.FormatOf(title).Format == null) title += ending;
            if (title.Length == ending.Length || PhonePlace.SafeName(title) != title) { Refuse(T("Enter a name."), name); return; }
            if (ArchivePack.CanHide(wish.Format) && password.Text.Length > 0)
            {
                if (!password.IsShown && second.Text != password.Text) { Refuse(T("The passwords differ."), secondLine); second.Focus(); return; }
                wish.Password = password.Text;
            }
            Last = wish.Format;
            result = (title, wish);
            win.DialogResult = true;
        }, main: true);
        win.Content = Ui.Rows(null, Ui.NameAndNumbers(what, size), Ui.Field(T("Name"), name, 14), format, opener, more, problem, Ui.Bottom(null, Ui.Cancel(win), ok));
        Show();
        win.Loaded += (_, _) =>
        {
            name.Focus();
            name.Select(0, stem.Length);
        };
        win.ShowDialog();
        return result;
    }
}
