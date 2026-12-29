using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>The question before a typed command takes something away.</summary>
internal static class GitLossDialog
{
    /// <param name="usesBin">The files go to the Recycle Bin and the command does not run.</param>
    public static bool Ask(Window owner, GitState state, GitOrder order, GitLosses losses, out bool usesBin)
    {
        int count = losses.Files.Count;
        var (title, yes) = losses.Danger switch
        {
            GitDanger.Discard => (T("Discard Changes?"), T("Discard Changes")),
            GitDanger.Clean => (T("Delete Files?"), count == 0 ? T("Delete") : T("Delete {0}", count)),
            GitDanger.Remove => (T("Delete Files?"), T("Delete {0}", count)),
            GitDanger.Force => (T("Write Over the Server?"), T("Write Over")),
            GitDanger.ServerDelete => (T("Delete on the Server?"), T("Delete on the Server")),
            GitDanger.Branch => (T("Delete or Move Branches?"), T("Go On Anyway")),
            GitDanger.Tag => (T("Delete or Move Tags?"), T("Go On Anyway")),
            GitDanger.Stash => (T("Delete Changes Put Aside?"), T("Delete")),
            GitDanger.Rewrite => (T("Change Commits That Were Sent?"), T("Change Anyway")),
            _ => (T("Run This Command?"), T("Run Anyway"))
        };
        var win = Ui.Dialog(owner, title, 580);
        var words = order.Words.ToList();
        var command = Ui.Text(GitAddress.Clean("git " + string.Join(" ", words)), size: 13, bold: true);
        command.FontFamily = ProgramFonts.Code;
        var content = new StackPanel();
        content.Children.Add(command);

        void Part(string text, List<(string Name, string About)> rows, bool hasMore = false)
        {
            var about = Ui.Text(text, size: 13);
            about.Margin = new Thickness(0, 12, 0, 6);
            content.Children.Add(about);
            var list = new StackPanel();
            foreach (var (name, note) in rows.Take(GitLosses.Most))
            {
                var line = new DockPanel { Margin = new Thickness(0, 1, 0, 1) };
                var right = Ui.Note(note);
                right.Margin = new Thickness(12, 0, 0, 0);
                DockPanel.SetDock(right, Dock.Right);
                if (note.Length > 0) line.Children.Add(right);
                var left = Ui.Text(name);
                (left.TextWrapping, left.TextTrimming, left.ToolTip) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, name);
                line.Children.Add(left);
                list.Children.Add(line);
            }
            if (hasMore || rows.Count > GitLosses.Most) list.Children.Add(Ui.Note(rows.Count > GitLosses.Most ? T("and {0} more", rows.Count - GitLosses.Most) : "…"));
            content.Children.Add(Ui.Card(new ScrollViewer { Content = list, MaxHeight = 130, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = true }));
        }
        static List<(string, string)> Names(IEnumerable<string> names) => names.Select(n => (n, "")).ToList();

        if (count > 0) Part(losses.Danger switch
        {
            GitDanger.Clean => T("These files are deleted: {0}", count),
            GitDanger.Remove => T("These files go to the Recycle Bin and out of Git: {0}", count),
            _ => T("These files lose their changes: {0}", count)
        }, Names(losses.Files));
        if (losses.Covered.Count > 0) Part(T("These files are not in Git and are written over. They go to the Recycle Bin first: {0}", losses.Covered.Count), Names(losses.Covered));
        if (losses.Names.Count > 0) Part(losses.Danger switch
        {
            GitDanger.ServerDelete => T("These branches and tags disappear from the server:"),
            GitDanger.Force => T("These branches of the server are written over:"),
            GitDanger.Tag => T("Tags:"),
            GitDanger.Stash => T("These changes put aside are deleted:"),
            _ => T("Branches:")
        }, Names(losses.Names));
        if (losses.Commits.Count > 0)
        {
            bool isFull = losses.Commits.Count == GitLosses.Most;
            string many = losses.Commits.Count + (isFull ? "+" : "");
            Part(losses.Danger switch
            {
                GitDanger.Force or GitDanger.ServerDelete => T("These commits disappear from the server: {0}", many),
                GitDanger.Rewrite => T("These commits are written anew: {0}", many),
                GitDanger.Discard => T("These commits leave the branch: {0}", many),
                _ => T("These commits are found nowhere else: {0}", many)
            }, losses.Commits.ConvertAll(c => (c.Subject, $"{c.Author}, {Ui.When(c.Date)}")), isFull);
        }

        var notes = new List<string>();
        if (losses.Sent > 0) notes.Add(T("So many of these commits are on the server already: {0}. Afterwards they can only be sent by force.", losses.Sent));
        if (losses.Danger == GitDanger.Rescue) notes.Add(T("This removes the data from which Git finds lost commits. The points to go back to of this program stay."));
        if (losses.IsUnknown) notes.Add(T("It is not known what will disappear."));
        if (losses.Danger is GitDanger.Force or GitDanger.ServerDelete)
        {
            if (state.Place.LastFetch is { } last) notes.Add(T("This is what was there at the last look at the server: {0}.", Ui.When(last)));
            if (losses.Danger == GitDanger.Force && !words.Exists(w => w.StartsWith("--force-w", StringComparison.Ordinal))) notes.Add(T("Safer: --force-with-lease refuses when somebody has sent something new in the meantime."));
            if (words.Contains("--mirror")) notes.Add(T("The points to go back to of this program are sent as well."));
            notes.Add(losses.Ends.Count == 0 ? T("Undo does not change the server.")
                : T("Undo does not change the server. What was there stays on this computer under {0}.", string.Join(", ", losses.Ends.Take(3).Select(e => e.Substring(0, Math.Min(10, e.Length))))));
        }
        else if (losses.CanUndo) notes.Add(losses.Danger == GitDanger.Remove ? T("They can be brought back from the Recycle Bin.") : T("You can bring everything back with Undo."));
        else notes.Add(T("This cannot be undone."));
        foreach (string note in notes)
        {
            var text = Ui.Text(note, size: 13);
            text.Margin = new Thickness(0, 10, 0, 0);
            content.Children.Add(text);
        }

        bool? isBin = null;
        var cancel = Ui.Cancel(win);
        cancel.IsDefault = true;
        var buttons = new List<System.Windows.Controls.Button> { cancel, Ui.Danger(Ui.Button(win, yes, () => { isBin = false; win.Close(); })) };
        // Files that are only gone from their place are the better way
        if (losses.Danger == GitDanger.Clean && !losses.IsUnknown)
        {
            var bin = Ui.Button(win, T("Move to Recycle Bin"), () => { isBin = true; win.Close(); }, main: true);
            bin.IsDefault = false;
            buttons.Add(bin);
        }
        var all = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        win.Content = Ui.Rows(all, all, Ui.Bottom(null, buttons.ToArray()));
        win.Loaded += (_, _) => cancel.Focus();
        win.ShowDialog();
        usesBin = isBin == true;
        return isBin != null;
    }
}
