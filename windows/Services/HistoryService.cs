using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualBasic.FileIO;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

public enum UndoStepKind
{
    /// <summary>From has become To.</summary>
    Moved,
    /// <summary>To is new: a copy of From, or an empty file or folder when From is empty.</summary>
    Created,
    /// <summary>A folder made on the way while copying; undone only when nothing is left in it.</summary>
    CreatedFolder,
    /// <summary>From is in the Recycle Bin.</summary>
    Trashed,
    /// <summary>To was packed or unpacked. The Recycle Bin gives it back, which is quicker than doing it anew.</summary>
    Made,
    /// <summary>The archive To was written anew, and From leads to its other version.</summary>
    Swapped
}

public sealed class UndoStep
{
    public UndoStepKind Kind { get; set; }
    public string From { get; set; } = "";
    public string To { get; set; } = "";
    public bool IsDirectory { get; set; }

    /// <summary>To took the place of a file that is now in the Recycle Bin.</summary>
    public bool HasReplaced { get; set; }
}

public sealed class UndoAction
{
    /// <summary>Stays the same when it is undone and done again. Zero until it is recorded.</summary>
    public int Id { get; set; }
    public string Title { get; set; } = "";
    public List<UndoStep> Steps { get; } = new();
}

/// <summary>Undo and redo of file operations. Only paths are kept; nothing is overwritten, and whatever is removed goes to the Recycle Bin.</summary>
public static class HistoryService
{
    private const int MaxDepth = 40;
    private static readonly object Sync = new();
    private static readonly List<UndoAction> UndoStack = new();
    private static readonly List<UndoAction> RedoStack = new();
    private static int _lastId;

    /// <summary>What would be undone or done again now; zero when there is nothing.</summary>
    public static int Last(bool isUndo) { lock (Sync) return (isUndo ? UndoStack : RedoStack).LastOrDefault()?.Id ?? 0; }

    public static void Record(UndoAction action)
    {
        if (action.Steps.Count == 0) return;
        lock (Sync)
        {
            action.Id = ++_lastId;
            UndoStack.Add(action);
            if (UndoStack.Count > MaxDepth) UndoStack.RemoveAt(0);
            RedoStack.Clear();
        }
    }

    public static Task<(bool Ok, int Done, int Failed, string Message)> UndoAsync() => ExecuteAsync(isUndo: true);
    public static Task<(bool Ok, int Done, int Failed, string Message)> RedoAsync() => ExecuteAsync(isUndo: false);

    private static Task<(bool Ok, int Done, int Failed, string Message)> ExecuteAsync(bool isUndo)
    {
        UndoAction action;
        lock (Sync)
        {
            var stack = isUndo ? UndoStack : RedoStack;
            if (stack.Count == 0)
                return Task.FromResult((false, 0, 0, isUndo
                    ? T("Nothing to undo.")
                    : T("Nothing to redo.")));
            action = stack[stack.Count - 1];
            stack.RemoveAt(stack.Count - 1);
        }

        return Task.Run(() =>
        {
            var done = new UndoAction { Id = action.Id, Title = action.Title };
            string error = "";
            int failed = 0;
            using var doing = ProblemLog.Doing("undo");
            foreach (var step in isUndo ? Enumerable.Reverse(action.Steps) : action.Steps)
            {
                try
                {
                    if (isUndo) Undo(step); else Redo(step);
                    if (isUndo) done.Steps.Insert(0, step); else done.Steps.Add(step);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException or ArgumentException or NotSupportedException)
                {
                    ProblemLog.Error("undo", ex, step.From, step.To);
                    failed++;
                    if (error.Length == 0) error = ex.Message;
                }
            }
            if (done.Steps.Count > 0)
                lock (Sync) (isUndo ? RedoStack : UndoStack).Add(done);

            string verb = isUndo ? T("Undo") : T("Redo");
            return (done.Steps.Count > 0, done.Steps.Count, failed, failed == 0 ? $"{verb}: {action.Title}" : $"{verb}: {action.Title}\n{error}");
        });
    }

    private static void Undo(UndoStep s)
    {
        if (Places.Of(s.To) is ServerPlace server) { server.Repeat(s, isUndo: true); return; }
        switch (s.Kind)
        {
            case UndoStepKind.Moved: Move(s.To, s.From, s.IsDirectory); break;
            case UndoStepKind.Created: case UndoStepKind.Made: ToRecycleBin(s.To, s.IsDirectory); break;
            case UndoStepKind.CreatedFolder:
                if (Directory.Exists(s.To) && !Directory.EnumerateFileSystemEntries(s.To).Any()) Directory.Delete(s.To);
                break;
            case UndoStepKind.Trashed: RecycleBin.Restore(s.From); break;
            case UndoStepKind.Swapped: SwapBack(s); break;
        }
        // What was there before lies under the file that has just gone to the Recycle Bin
        if (s.HasReplaced) RecycleBin.Restore(s.To, s.Kind == UndoStepKind.Moved ? 0 : 1);
    }

    private static void Redo(UndoStep s)
    {
        if (Places.Of(s.To) is ServerPlace server) { server.Repeat(s, isUndo: false); return; }
        if (s.HasReplaced) ToRecycleBin(s.To, false);
        switch (s.Kind)
        {
            case UndoStepKind.Moved: Move(s.From, s.To, s.IsDirectory); break;
            case UndoStepKind.CreatedFolder: Directory.CreateDirectory(s.To); break;
            case UndoStepKind.Created when s.IsDirectory: Directory.CreateDirectory(s.To); break;
            case UndoStepKind.Created when s.From.Length > 0:
                Directory.CreateDirectory(Path.GetDirectoryName(s.To)!);
                SafeCopy.Copy(s.From, s.To, replace: false, verify: false, null, CancellationToken.None);
                break;
            case UndoStepKind.Created: using (new FileStream(s.To, FileMode.CreateNew)) { } break;
            case UndoStepKind.Trashed: ToRecycleBin(s.From, s.IsDirectory); break;
            case UndoStepKind.Made: RecycleBin.Restore(s.To, s.HasReplaced ? 1 : 0); break;
            case UndoStepKind.Swapped: SwapBack(s); break;
        }
    }

    private static void SwapBack(UndoStep s)
    {
        try { s.From = Archives.ArchiveVersions.GoBack(s.From); }
        catch (Archives.ArchiveException ex) { throw new IOException(ArchivePlace.Say(ex), ex); }
    }

    private static void Move(string from, string to, bool isFolder)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(to.TrimEnd('\\'))!);
        bool sameDisk = string.Equals(Path.GetPathRoot(from), Path.GetPathRoot(to), StringComparison.OrdinalIgnoreCase);
        if (isFolder || sameDisk) SafeCopy.Rename(from, to);
        else SafeCopy.Move(from, to, replace: false, null, CancellationToken.None);
        Naming.Moved(from, to);
    }

    private static void ToRecycleBin(string path, bool isFolder)
    {
        if (isFolder) FileSystem.DeleteDirectory(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        else FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
    }
}
