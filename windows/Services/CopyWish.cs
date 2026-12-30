using System;
using System.Collections.Generic;
using MarGibFiles.Comfort;

namespace MarGibFiles.Services;

/// <summary>What is to be different from a plain copy.</summary>
public sealed class CopyWish
{
    /// <summary>For the chosen files and folders, in their order. What is inside folders keeps its names.</summary>
    public IReadOnlyList<string>? Names;

    /// <summary>Given before, so nothing is asked.</summary>
    public DialogsService.ConflictResolution? Answer;

    /// <summary>Only these files, also inside folders. Folders without such files are left out.</summary>
    public Pattern? Only;

    internal bool Takes(string name, long size, DateTime time) => Fits(Only, name, size, time);
    internal static bool Fits(Pattern? only, string name, long size, DateTime time) => only == null || only.Fits(name, size >= 0 ? size : null, time == DateTime.MinValue ? null : (DateTime.Now - time).TotalSeconds);
}
