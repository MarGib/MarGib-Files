using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Microsoft.VisualBasic.FileIO;

namespace MarGibFiles.Services;

public enum UndoStepKind
{
    Moved,
    Created,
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

/// <summary>
/// Lightweight path-based Undo/Redo history stack.
/// Only file paths are stored — never duplicate copies of files.
/// </summary>
public static class HistoryService
{
    private const int MaxDepth = 40;
    private static readonly List<UndoAction> UndoStack = new();
    private static readonly List<UndoAction> RedoStack = new();

    public static bool CanUndo => UndoStack.Count > 0;
    public static bool CanRedo => RedoStack.Count > 0;
    public static string? UndoTitle => UndoStack.Count > 0 ? UndoStack[UndoStack.Count - 1].Title : null;
    public static string? RedoTitle => RedoStack.Count > 0 ? RedoStack[RedoStack.Count - 1].Title : null;

    public static event Action? Changed;

    public static void Record(UndoAction action)
    {
        if (action == null || action.Steps.Count == 0) return;
        UndoStack.Add(action);
        if (UndoStack.Count > MaxDepth) UndoStack.RemoveAt(0);
        RedoStack.Clear();
        Changed?.Invoke();
    }

    public static Task<(bool Ok, int Done, int Failed, string Message)> UndoAsync(bool pl)
        => ExecuteAsync(isUndo: true, pl);

    public static Task<(bool Ok, int Done, int Failed, string Message)> RedoAsync(bool pl)
        => ExecuteAsync(isUndo: false, pl);

    private static Task<(bool Ok, int Done, int Failed, string Message)> ExecuteAsync(bool isUndo, bool pl)
    {
        var sourceStack = isUndo ? UndoStack : RedoStack;
        var targetStack = isUndo ? RedoStack : UndoStack;

        if (sourceStack.Count == 0)
            return Task.FromResult((false, 0, 0, pl ? "Brak operacji do cofnięcia." : "Nothing to undo."));

        var action = sourceStack[sourceStack.Count - 1];
        sourceStack.RemoveAt(sourceStack.Count - 1);

        return Task.Run(() =>
        {
            int done = 0, failed = 0;
            var steps = isUndo ? Enumerable.Reverse(action.Steps) : action.Steps;

            foreach (var s in steps)
            {
                try
                {
                    if (isUndo)
                    {
                        switch (s.Kind)
                        {
                            case UndoStepKind.Moved:
                                MoveItem(s.To, s.From, s.IsDirectory);
                                done++;
                                break;
                            case UndoStepKind.Created:
                                SendToRecycleBin(s.To, s.IsDirectory);
                                done++;
                                break;
                            case UndoStepKind.Trashed:
                                // Items sent to the Windows Recycle Bin can be restored directly via Recycle Bin UI.
                                failed++;
                                break;
                        }
                    }
                    else
                    {
                        switch (s.Kind)
                        {
                            case UndoStepKind.Moved:
                                MoveItem(s.From, s.To, s.IsDirectory);
                                done++;
                                break;
                            case UndoStepKind.Created:
                                if (s.IsDirectory && !Directory.Exists(s.To))
                                {
                                    Directory.CreateDirectory(s.To);
                                    done++;
                                }
                                else if (!s.IsDirectory && !File.Exists(s.To))
                                {
                                    Directory.CreateDirectory(Path.GetDirectoryName(s.To)!);
                                    File.WriteAllText(s.To, "");
                                    done++;
                                }
                                break;
                            case UndoStepKind.Trashed:
                                SendToRecycleBin(s.From, s.IsDirectory);
                                done++;
                                break;
                        }
                    }
                }
                catch
                {
                    failed++;
                }
            }

            if (done > 0) targetStack.Add(action);
            Changed?.Invoke();

            string verb = isUndo ? (pl ? "Cofnięto" : "Undid") : (pl ? "Ponowiono" : "Redid");
            string msg = failed > 0
                ? $"{verb}: {action.Title} ({done} ok, {failed} {(pl ? "błędów" : "skipped")})"
                : $"{verb}: {action.Title} ({done})";
            return (done > 0, done, failed, msg);
        });
    }

    private static void MoveItem(string from, string to, bool isDir)
    {
        if (string.IsNullOrEmpty(from) || string.IsNullOrEmpty(to)) return;
        string? parent = Path.GetDirectoryName(to);
        if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
        if (isDir)
        {
            if (Directory.Exists(from) && !Directory.Exists(to)) Directory.Move(from, to);
        }
        else
        {
            if (File.Exists(from) && !File.Exists(to)) File.Move(from, to);
        }
    }

    private static void SendToRecycleBin(string path, bool isDir)
    {
        if (isDir)
        {
            if (Directory.Exists(path))
                FileSystem.DeleteDirectory(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        }
        else
        {
            if (File.Exists(path))
                FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        }
    }
}
