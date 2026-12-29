using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Git;
using static MarGibFiles.Services.LocalizationService;
using CheckBox = System.Windows.Controls.CheckBox;

namespace MarGibFiles.Services;

/// <summary>Joining branches, moving commits, taking them back and removing what is not needed any more: the questions before, and what is said after.</summary>
public static partial class GitService
{
    /// <summary>So many names are shown before the rest is only counted.</summary>
    private const int Shown = 5;

    private static string Subjects(IReadOnlyCollection<GitCommit> commits) =>
        string.Join("\n", commits.Take(Shown).Select(c => "• " + c.Subject)) + (commits.Count > Shown ? "\n" + T("and {0} more", commits.Count - Shown) : "");

    private static string Paragraphs(params string[] all) => string.Join("\n\n", all.Where(p => p.Length > 0));

    private static string AboutAside(bool isClean) => isClean ? "" : T("Your changes that are not committed are put aside for this time and come back at the end.");

    /// <summary>Whether it will fit, and what becomes of changes that are not recorded.</summary>
    /// <param name="conflicts">Null when this Git cannot tell.</param>
    private static string Outlook(List<string>? conflicts, bool isClean, bool onTop)
    {
        string words = conflicts == null ? "" : conflicts.Count == 0 ? T("There will be no conflicts.")
            : (onTop ? T("Probably files with a conflict: {0}", conflicts.Count) : T("Files with a conflict: {0}. You will choose what stays.", conflicts.Count))
              + "\n" + string.Join("\n", conflicts.Take(Shown).Select(f => "• " + f)) + (conflicts.Count > Shown ? "\n" + T("and {0} more", conflicts.Count - Shown) : "");
        return Paragraphs(words, AboutAside(isClean));
    }

    private static void Tell(Window owner, string words)
    {
        if (owner is GitWindow window) window.Say(words); else (owner as MainWindow)?.ShowToast(words);
    }

    private static void TellDone(Window owner, string words)
    {
        if (owner is GitWindow window) window.SayDone(words); else Tell(owner, words);
    }

    /// <summary>The place where a decision about files is waited for.</summary>
    public static void ShowConflicts(Window owner, GitState state) => (owner as GitWindow ?? (owner as MainWindow)?.OpenGitWindow(state))?.ShowConflicts();

    /// <summary>Tells how it went, and what became of changes that were waiting aside.</summary>
    internal static void TellAfter(Window owner, GitState state, GitReturn back, string words, bool canUndo)
    {
        if (back == GitReturn.Conflict)
        {
            ShowConflicts(owner, state);
            Tell(owner, T("Your own changes do not fit any more. Choose what stays."));
        }
        else if (back == GitReturn.Waits) DialogsService.ShowInfo(owner, "Git", Paragraphs(words, T("Your own changes could not come back. They are still put aside in the Git window.")));
        else if (canUndo) TellDone(owner, words);
        else Tell(owner, words);
    }

    // ── Joining ──

    /// <param name="onTop">The commits of the present branch are written anew on top of the other one, instead of joining both.</param>
    public static async Task JoinAsync(Window owner, GitState state, GitReference branch, bool onTop)
    {
        string title = T(onTop ? "Move onto a Branch" : "Merge Branch"), present = state.BranchName;
        List<GitCommit> commits = new();
        List<string>? conflicts = null;
        bool isClean = true;
        if (!await WorkAsync(owner, state, (r, _, _) =>
        {
            if (onTop) r.CheckRebase(branch.Full);
            commits = onTop ? r.CommitsBetween(branch.Full, "HEAD") : r.CommitsBetween("HEAD", branch.Full);
            conflicts = r.WouldConflict(branch.Full);
            isClean = r.IsClean();
        })) return;
        if (commits.Count == 0) { Tell(owner, onTop ? T("{0} has no commits of its own.", present) : T("{0} has everything from {1} already.", present, branch.Shown)); return; }
        string first = onTop ? T("Commits of {0} that are written anew on top of {1}: {2}", present, branch.Shown, commits.Count) : T("From {0} into {1} come commits: {2}", branch.Shown, present, commits.Count);
        if (!DialogsService.ShowConfirm(owner, title, Paragraphs(first + "\n" + Subjects(commits), Outlook(conflicts, isClean, onTop)), yes: onTop ? T("Move") : T("Merge"))) return;
        await JoinNowAsync(owner, state, branch.Shown, branch.Full, onTop, !isClean);
    }

    private static async Task<bool> JoinNowAsync(Window owner, GitState state, string name, string exact, bool onTop, bool aside)
    {
        var back = GitReturn.Whole;
        if (!await WorkAsync(owner, state, (r, _, _) => back = onTop ? r.Rebase(name, exact, aside) : r.Merge(name, aside))) return false;
        TellAfter(owner, state, back, onTop ? T("Moved onto {0}.", name) : T("Merged: {0}", name), true);
        return true;
    }

    /// <summary>The server and this computer both have something new.</summary>
    private static async Task JoinBothSidesAsync(Window owner, GitState state)
    {
        string name = "", exact = "";
        var (ahead, behind) = (0, 0);
        List<string>? conflicts = null;
        bool isClean = true, canMove = true, likesTop = false;
        if (!await WorkAsync(owner, state, (r, _, _) =>
        {
            var own = r.References().All.Find(b => b.IsCurrent);
            if (own is not { Upstream.Length: > 0 }) throw new GitException(GitReason.NoServer);
            (exact, name) = (own.Upstream, own.Upstream.Substring("refs/remotes/".Length));
            (behind, ahead) = r.Distance(exact, "HEAD");
            (conflicts, isClean, likesTop) = (r.WouldConflict(exact), r.IsClean(), r.LikesRebase());
            try { r.CheckRebase(exact); }
            catch (GitException ex) when (ex.Reason is GitReason.HasMerges or GitReason.Sent) { canMove = false; }
        })) return;
        likesTop &= canMove;
        bool? onTop = null;
        var win = Ui.Dialog(owner, T("Pull from the Server"), 540);
        var merge = Ui.Button(win, T("Merge"), () => { onTop = false; win.Close(); }, main: !likesTop);
        var top = Ui.Button(win, T("Mine on Top"), () => { onTop = true; win.Close(); }, main: likesTop);
        var about = Ui.Note(T("Merge keeps both histories. Mine on Top writes your commits that are not sent yet anew, and the history stays straight."));
        about.Margin = new Thickness(48, 12, 0, 0);
        top.Visibility = about.Visibility = canMove ? Visibility.Visible : Visibility.Collapsed;
        win.Content = Ui.Rows(null,
            DialogsService.MessageRow(win, "?", "AccentBlue", Paragraphs(T("There are different changes on the server and here. Commits there: {0}, here: {1}.", behind, ahead), Outlook(conflicts, isClean, false))),
            about, Ui.Bottom(null, likesTop ? new[] { Ui.Cancel(win), merge, top } : new[] { Ui.Cancel(win), top, merge }));
        win.ShowDialog();
        if (onTop is { } chosen) await JoinNowAsync(owner, state, name, exact, chosen, !isClean);
    }

    // ── Commits that are recorded once more, or taken back ──

    private static async Task RecordAsync(Window owner, GitState state, string title, string question, string yes, string done, Func<GitRepository, bool, GitReturn> run)
    {
        bool isClean = true, isNew = true;
        if (!await WorkAsync(owner, state, (r, _, _) => isClean = r.IsClean())) return;
        if (!DialogsService.ShowConfirm(owner, title, Paragraphs(question, AboutAside(isClean)), yes: yes)) return;
        var back = GitReturn.Whole;
        if (!await WorkAsync(owner, state, (r, _, _) =>
        {
            string? before = r.CommitOf("HEAD");
            back = run(r, !isClean);
            isNew = r.CommitOf("HEAD") != before;
        })) return;
        // Undo would take back what was done before it
        TellAfter(owner, state, back, isNew ? done : T("The files have these changes already, so nothing was recorded."), isNew);
    }

    /// <param name="commits">The oldest first.</param>
    public static Task TakeOverAsync(Window owner, GitState state, List<GitCommit> commits) =>
        RecordAsync(owner, state, T("Take Over to the Current Branch…"), T("These commits are recorded once more on the branch {0}:", state.BranchName) + "\n" + Subjects(commits), T("Take Over"), T("The commits were taken over."), (r, aside) => r.Pick(commits, aside));

    public static Task RevertAsync(Window owner, GitState state, GitCommit commit) =>
        RecordAsync(owner, state, T("Revert Safely…"), Paragraphs(T("A new commit takes back everything that “{0}” has changed. The history keeps both.", commit.Subject),
            commit.Parents.Length > 1 ? T("This commit joins branches: everything that came with it will be gone from the files.") : ""), T("Revert"), T("Reverted with a new commit."), (r, aside) => r.Revert(commit, aside));

    // ── What is not needed any more ──

    public static async Task DeleteBranchAsync(Window owner, GitState state, GitReference branch)
    {
        List<GitCommit> only = new();
        if (!await WorkAsync(owner, state, (r, _, _) => only = r.OnlyIn(branch))) return;
        string question = only.Count == 0
            ? T("The branch {0} goes away from this computer. All of its commits are on other branches as well.", branch.Name)
            : Paragraphs(T("The branch {0} has commits that are nowhere else: {1}", branch.Name, only.Count) + "\n" + Subjects(only), T("They go away with it. Undo brings the branch back."));
        // Commits that nobody else has are not deleted by a mere Enter
        if (!DialogsService.ShowConfirm(owner, T("Delete Branch…"), question, isDanger: true, enterCancels: only.Count > 0)) return;
        if (await WorkAsync(owner, state, (r, _, _) => r.DeleteBranch(branch))) TellDone(owner, T("Deleted: {0}", branch.Name));
    }

    public static async Task DeleteOnServerAsync(Window owner, GitState state, string remote, string name)
    {
        string title = T("Delete Branch on the Server…");
        if (!DialogsService.ShowConfirm(owner, title, T("The branch {0} goes away from the server {1}, for everybody who works with it.", name, remote), isDanger: true, yes: T("Delete on the Server"), enterCancels: true)) return;
        if (await WorkAsync(owner, state, (r, cancel, tell) => r.DeleteOnServer(remote, name, cancel, tell), title.TrimEnd('…'))) Tell(owner, T("Deleted: {0}", remote + "/" + name));
    }

    /// <summary>A list of branches whose work is done.</summary>
    public static async Task CleanBranchesAsync(Window owner, GitState state)
    {
        List<(GitReference Branch, bool IsMerged)> old = new();
        if (!await WorkAsync(owner, state, (r, _, _) => old = r.OldBranches(r.References()))) return;
        if (old.Count == 0) { Tell(owner, T("There are no branches to clean up.")); return; }
        var win = Ui.Dialog(owner, T("Clean Up Merged Branches…").TrimEnd('…'), 500);
        var list = new StackPanel();
        var boxes = new List<(CheckBox Box, GitReference Branch)>();
        foreach (var (branch, isMerged) in old)
        {
            var box = Ui.Check(branch.Name.Replace("_", "__"), isMerged);
            list.Children.Add(box);
            boxes.Add((box, branch));
            if (isMerged) continue;
            var note = Ui.Note(T("Gone from the server, but Git does not find its work in the main branch. It may have been joined into one commit there."));
            note.Margin = new Thickness(24, 2, 0, 0);
            list.Children.Add(note);
        }
        bool isAgreed = false;
        var delete = Ui.Danger(Ui.Button(win, T("Delete Checked"), () => { isAgreed = true; win.Close(); }, main: true));
        void Look() => delete.IsEnabled = boxes.Any(b => b.Box.IsChecked == true);
        foreach (var (box, _) in boxes) box.Click += (_, _) => Look();
        Look();
        win.Content = Ui.Rows(null, Ui.Text(T("Their work is in the main branch already. They go away only from this computer.")),
            new ScrollViewer { Content = list, MaxHeight = 320, Margin = new Thickness(0, 6, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, Ui.Bottom(null, Ui.Cancel(win), delete));
        win.ShowDialog();
        var chosen = boxes.Where(b => b.Box.IsChecked == true).Select(b => b.Branch).ToList();
        if (isAgreed && await WorkAsync(owner, state, (r, _, _) => chosen.ForEach(r.DeleteBranch))) TellDone(owner, T("Deleted branches: {0}", chosen.Count));
    }

    public static async Task SendTagAsync(Window owner, GitState state, GitReference tag)
    {
        if (await WorkAsync(owner, state, (r, cancel, tell) => r.SendTag(tag.Name, cancel, tell), T("Push Tag"))) Tell(owner, T("The tag {0} is on the server.", tag.Name));
    }

    public static async Task DeleteTagAsync(Window owner, GitState state, GitReference tag)
    {
        if (await WorkAsync(owner, state, (r, _, _) => r.DeleteTag(tag))) TellDone(owner, T("Deleted: {0}", tag.Name));
    }

    // ── In order ──

    /// <summary>Whether there is something to put in order: two commits at least, no joined branches among them and not too many.</summary>
    internal static bool CanTidy(List<GitCommit> unsent) => unsent.Count is >= 2 and <= GitRepository.MostInOrder && unsent.All(c => c.Parents.Length < 2);

    public static async Task TidyAsync(Window owner, GitState state)
    {
        List<GitTidyItem> items = new();
        (string, string)? below = null;
        bool can = false;
        if (!await WorkAsync(owner, state, (r, _, _) =>
        {
            var unsent = r.UnsentHere();
            if (!(can = CanTidy(unsent))) return;
            foreach (var commit in unsent)
            {
                var (words, files) = r.Details(commit);
                items.Add(new GitTidyItem(commit, words, files.Select(f => f.Path).ToList()));
            }
            if (unsent[unsent.Count - 1].Parents.FirstOrDefault() is { } id) below = (r.SubjectOf(id), r.TitleOf(id));
        })) return;
        if (!can) { Tell(owner, T("There are no unsent commits that can be put in order.")); return; }
        if (new GitTidyWindow(owner, state.BranchName, items, below, state.Address.Kind != ServerKind.OnlyHere).Ask() is not { } entries) return;
        var (isSame, back) = (true, GitReturn.Whole);
        if (await WorkAsync(owner, state, (r, _, _) => (isSame, back) = r.Tidy(entries, !r.IsClean())))
            TellAfter(owner, state, back, isSame ? T("The commits are in order.") : T("The commits are in order, but the files are not the same as before. Undo brings everything back."), true);
    }
}
