using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>Who changed the lines of the file, when Git keeps it.</summary>
internal sealed partial class EditorView
{
    /// <summary>The repository of the file, or null when there is nothing to tell.</summary>
    private GitPlace? _inGit;
    private readonly CancellationTokenSource _left = new();

    /// <summary>A file of a version is here only as a copy.</summary>
    private string? Origin => PastPlace.OriginOf(_path);

    private async Task OfferPeopleAsync()
    {
        bool isShown = _view.People != null;
        (_inGit, _view.People) = (null, null);
        if (_isCut || Text.Count > GitBlame.Longest || new FileInfo(_path) is not { Exists: true, Length: <= GitBlame.Largest }) return;
        string folder = Origin is { } origin ? GitPast.From(origin)!.Root : Path.GetDirectoryName(_path)!;
        _inGit = await Task.Run(() => GitPlace.Find(folder));
        if (isShown) await ShowPeopleAsync();
    }

    private async Task ShowPeopleAsync()
    {
        if (_inGit is not { } place) return;
        await GitService.FindProgramAsync();
        var state = GitService.StateOf(place);
        if (state.Repository is not { } repository) { GitService.ShowInstall(_window); return; }
        string? origin = Origin, commit = origin == null ? null : GitPast.From(origin)!.Id;
        while (!_left.IsCancellationRequested)
        {
            try
            {
                Notice(T("Reading…"));
                var people = await Task.Run(() => (origin == null ? place.Relative(_path) : GitPast.Inside(origin)) is { } file ? repository.Blame(commit, file, _left.Token) : null);
                Notice("");
                _view.People = people;
                return;
            }
            catch (OperationCanceledException) { return; }
            catch (GitException ex) when (ex.Reason == GitReason.NotTrusted)
            {
                Notice("");
                if (!GitService.AskToTrust(_window, state, ex.Found)) return;
            }
            catch (GitException ex)
            {
                // A new file has no history yet
                Notice(ex.Message.Contains("no such path") ? T("Not committed yet") : GitService.TextOf(state, ex));
                return;
            }
            catch (IOException ex) { Notice(ex.Message); return; }
        }
    }

    private void OpenCommit(string id)
    {
        if (_inGit is { } place) (System.Windows.Application.Current.MainWindow as MainWindow)?.OpenCommit(_window, GitService.StateOf(place), id);
    }
}
