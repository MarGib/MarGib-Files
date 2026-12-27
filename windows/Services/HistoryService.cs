using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualBasic.FileIO;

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
    Trashed
}

public sealed class UndoStep
{
    public UndoStepKind Kind { get; set; }
    public string From { get; set; } = "";
    public string To { get; set; } = "";
    public bool IsDirectory { get; set; }
}

public sealed class UndoAction
{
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

    public static void Record(UndoAction action)
    {
        if (action.Steps.Count == 0) return;
        lock (Sync)
        {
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
                    ? UiStrings.Pick("Nothing to undo.", "Nie ma czego cofnąć.", "Nichts rückgängig zu machen.", "Rien à annuler.", "Niente da annullare.", "Nada que deshacer.", "Niets om ongedaan te maken.", "Nada para desfazer.", "Není co vrátit.", "Немає що скасовувати.")
                    : UiStrings.Pick("Nothing to redo.", "Nie ma czego ponowić.", "Nichts zu wiederholen.", "Rien à rétablir.", "Niente da ripetere.", "Nada que rehacer.", "Niets om opnieuw te doen.", "Nada para refazer.", "Není co opakovat.", "Немає що повторювати.")));
            action = stack[stack.Count - 1];
            stack.RemoveAt(stack.Count - 1);
        }

        return Task.Run(() =>
        {
            var done = new UndoAction { Title = action.Title };
            string error = "";
            int failed = 0;
            foreach (var step in isUndo ? Enumerable.Reverse(action.Steps) : action.Steps)
            {
                try
                {
                    if (isUndo) Undo(step); else Redo(step);
                    if (isUndo) done.Steps.Insert(0, step); else done.Steps.Add(step);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException or ArgumentException or NotSupportedException)
                {
                    failed++;
                    if (error.Length == 0) error = ex.Message;
                }
            }
            if (done.Steps.Count > 0)
                lock (Sync) (isUndo ? RedoStack : UndoStack).Add(done);

            string verb = isUndo ? UiStrings.Undo : UiStrings.Redo;
            return (done.Steps.Count > 0, done.Steps.Count, failed, failed == 0 ? $"{verb}: {action.Title}" : $"{verb}: {action.Title}\n{error}");
        });
    }

    private static void Undo(UndoStep s)
    {
        switch (s.Kind)
        {
            case UndoStepKind.Moved: Move(s.To, s.From, s.IsDirectory); break;
            case UndoStepKind.Created: ToRecycleBin(s.To, s.IsDirectory); break;
            case UndoStepKind.CreatedFolder:
                if (Directory.Exists(s.To) && !Directory.EnumerateFileSystemEntries(s.To).Any()) Directory.Delete(s.To);
                break;
            case UndoStepKind.Trashed: RecycleBin.Restore(s.From); break;
        }
    }

    private static void Redo(UndoStep s)
    {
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
        }
    }

    private static void Move(string from, string to, bool isFolder)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(to.TrimEnd('\\'))!);
        bool sameDisk = string.Equals(Path.GetPathRoot(from), Path.GetPathRoot(to), StringComparison.OrdinalIgnoreCase);
        if (isFolder || sameDisk) SafeCopy.Rename(from, to);
        else SafeCopy.Move(from, to, replace: false, null, CancellationToken.None);
    }

    private static void ToRecycleBin(string path, bool isFolder)
    {
        if (isFolder) FileSystem.DeleteDirectory(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        else FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
    }
}
