using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>A new website, or the settings of one.</summary>
internal static class SiteDialog
{
    /// <param name="state">When it is open already, for what is remembered about it.</param>
    /// <returns>Null when cancelled.</returns>
    public static Website? Ask(Window owner, Website site, bool isNew, SiteState? state = null)
    {
        Website? result = null;
        var place = ServerPlace.SiteOf(site.Server + "/")!;
        var win = Ui.Dialog(owner, T(isNew ? "New Website" : "Settings of the Website"), 660);
        var name = Ui.Input(site.Name);
        var address = Ui.Input(site.Address);
        var here = Ui.Input(site.Here);
        var there = Ui.Input(site.There);

        var both = new Grid();
        both.ColumnDefinitions.Add(new ColumnDefinition());
        both.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
        both.ColumnDefinitions.Add(new ColumnDefinition());
        var hereLine = new DockPanel();
        var browse = Ui.Button(win, "…", () => { if (Ui.AskFolder(here.Text) is { } folder) here.Text = folder; });
        (browse.MinWidth, browse.Padding, browse.Margin) = (0, new Thickness(10, 3, 10, 5), new Thickness(6, 0, 0, 0));
        AutomationProperties.SetName(browse, T("Choose…"));
        DockPanel.SetDock(browse, Dock.Right);
        hereLine.Children.Add(browse);
        hereLine.Children.Add(here);
        AutomationProperties.SetName(here, T("On this computer"));
        var hereField = Ui.Field(T("On this computer"), hereLine);
        var thereField = Ui.Field(T("On the server {0}", place.Host), there);
        Grid.SetColumn(thereField, 2);
        both.Children.Add(hereField);
        both.Children.Add(thereField);

        // ── Files that are never sent ──

        var rules = site.Skip.Rules.ToList();
        var chips = new WrapPanel();
        void ShowRules()
        {
            chips.Children.Clear();
            foreach (string rule in rules.ToList())
            {
                var chip = new Button { Content = rule + "  ✕", Style = (Style)win.FindResource("ActionButton"), Padding = new Thickness(9, 2, 8, 3), Margin = new Thickness(0, 0, 6, 6), FontSize = 12, ToolTip = T("Remove “{0}”", rule) };
                AutomationProperties.SetName(chip, T("Remove “{0}”", rule));
                chip.Click += (_, _) =>
                {
                    if (Skip.IsAboutPasswords(rule) && !DialogsService.ShowConfirm(win, T("Send “{0}” too?", rule), T("These files usually hold passwords. On the server everybody who knows the address could download them."), isDanger: true, yes: T("Remove from List"), enterCancels: true)) return;
                    rules.Remove(rule);
                    ShowRules();
                };
                chips.Children.Add(chip);
            }
            var add = Ui.Quiet(win, T("Add…"), () =>
            {
                if (DialogsService.PromptText(win, T("Never send these files"), T("A name, also with * and ?, fits in every folder: *.log. With a slash in front it fits only at the top: /stats.")) is not { } text) return;
                rules = new Skip(rules.Append(text)).Rules.ToList();
                ShowRules();
            });
            add.Margin = new Thickness(0, 0, 0, 6);
            chips.Children.Add(add);
        }
        ShowRules();
        var scroll = new ScrollViewer { Content = chips, MaxHeight = 116, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        // ── Sending ──

        var atOnce = new CheckBox { Style = (Style)win.FindResource("SwitchStyle"), IsChecked = site.AtOnce, VerticalAlignment = VerticalAlignment.Top };
        AutomationProperties.SetName(atOnce, T("Send changes at once after saving"));
        var words = new StackPanel { Margin = new Thickness(10, 1, 0, 0) };
        words.Children.Add(Ui.Text(T("Send changes at once after saving"), bold: true));
        words.Children.Add(Ui.Note(T("It begins after the first comparison. The program stops and asks when somebody has changed the same file on the server, when more than 20 files change at a time, and when something would have to be deleted on the server.")));
        var sending = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
        sending.Children.Add(atOnce);
        sending.Children.Add(words);

        var parts = new List<UIElement> { Ui.Field(T("Name"), name, 0), Ui.Field(T("Address for visitors, for “Open Website”"), address), both, Ui.Field(T("Never send these files"), scroll), sending };
        if (place.Protocol == "FTP")
        {
            var warning = Ui.Text(T("Not encrypted") + ". " + T("This connection sends the password and the files without encryption. Ask the hosting company about SFTP or FTPS."), "AccentAmber", 12);
            warning.Margin = new Thickness(0, 12, 0, 0);
            parts.Add(warning);
        }
        var problem = Ui.Text("", "AccentRed", 12);
        problem.Visibility = Visibility.Collapsed;
        problem.Margin = new Thickness(0, 12, 0, 0);
        parts.Add(problem);

        void Accept()
        {
            string? page = address.Text.Trim().Length == 0 ? "" : Website.AddressIn(address.Text);
            string folder = here.Text.Trim(), wrong =
                name.Text.Trim().Length == 0 ? "Enter a name." : page == null ? "Enter an address that begins with http:// or https://."
                : folder.Length < 3 || !Path.IsPathRooted(folder) ? "Enter the folder of the website." : !there.Text.Trim().StartsWith("/", StringComparison.Ordinal) ? "Enter the folder on the server. It begins with a slash."
                : !folder.Equals(site.Here, StringComparison.OrdinalIgnoreCase) && !Directory.Exists(folder) ? "This folder is not there now." : "";
            if (wrong.Length > 0) { (problem.Text, problem.Visibility) = (T(wrong), Visibility.Visible); return; }
            result = site.With(name.Text.Trim(), folder, there.Text.Trim(), page, new Skip(rules), atOnce.IsChecked == true);
            win.Close();
        }

        FrameworkElement left = isNew ? Ui.Note(T("Nothing is sent or deleted now.")) : Ui.Quiet(win, T("Clear Earlier Versions…"), () =>
        {
            if (!DialogsService.ShowConfirm(win, T("Clear the earlier versions of this website?"), T("Files on both sides stay as they are, but replaced and deleted versions from the server cannot be brought back any more."), isDanger: true, yes: T("Clear"), enterCancels: true)) return;
            state?.Books.Tidy(everything: true);
            DialogsService.ShowInfo(win, site.Name, T("The earlier versions were cleared."));
        });
        parts.Add(Ui.Bottom(left, Ui.Cancel(win), Ui.Button(win, T(isNew ? "Save and Compare" : "Save"), Accept, main: true)));
        win.Content = Ui.Rows(null, parts.ToArray());
        win.Loaded += (_, _) => { name.Focus(); name.SelectAll(); };
        win.ShowDialog();
        return result;
    }
}
