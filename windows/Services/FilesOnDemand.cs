using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Threading;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using DataFormats = System.Windows.DataFormats;
using DataObject = System.Windows.DataObject;
using IDataObject = System.Windows.IDataObject;

namespace MarGibFiles.Services;

/// <summary>
/// Files of an archive or a server for other programs. They are made only when a program takes them. While they are being
/// dragged, programs see empty files with the right names, because many look whether the files are there.
/// </summary>
internal sealed class FilesOnDemand : IDataObject
{
    /// <summary>What was given away stays until this program ends: nobody says when the other one has read it.</summary>
    private static readonly List<string> Given = new();

    private readonly DataObject _more;
    private readonly IReadOnlyList<FileEntryItem> _items;
    private readonly Func<string, Task<List<string>?>> _make;
    private readonly string _folder = Path.Combine(ServerFolders.Tools, Guid.NewGuid().ToString("N"));
    private string[]? _empty;
    private bool _isMaking;

    /// <param name="more">Everything else that is offered.</param>
    /// <param name="make">Puts the files into a folder, and tells their paths; null when the user gave up.</param>
    public FilesOnDemand(DataObject more, IReadOnlyList<FileEntryItem> items, Func<string, Task<List<string>?>> make) => (_more, _items, _make) = (more, items, make);

    /// <summary>Set while the mouse still holds the files.</summary>
    public bool IsDragged { get; set; }

    /// <summary>The files, once they are there.</summary>
    public string[]? Files { get; private set; }

    /// <summary>Makes the files and waits, while the window goes on working.</summary>
    public bool Make()
    {
        if (Files != null) return true;
        if (_isMaking) return false;
        _isMaking = true;
        try
        {
            if (_empty != null) ServerFolders.Remove(_folder);
            Keep();
            var frame = new DispatcherFrame();
            var work = _make(_folder);
            work.ContinueWith(_ => frame.Continue = false, TaskScheduler.FromCurrentSynchronizationContext());
            if (!work.IsCompleted) Dispatcher.PushFrame(frame);
            Files = work.Status == TaskStatus.RanToCompletion ? work.Result?.ToArray() : null;
            return Files != null;
        }
        finally { _isMaking = false; }
    }

    private void Keep() { if (!Given.Contains(_folder)) Given.Add(_folder); }

    private string[] Empty()
    {
        if (_empty != null) return _empty;
        Keep();
        Directory.CreateDirectory(_folder);
        var paths = new List<string>();
        foreach (var item in _items)
        {
            string path = Path.Combine(_folder, PhonePlace.SafeName(item.Name));
            if (item.IsDirectory) Directory.CreateDirectory(path);
            else File.WriteAllBytes(path, Array.Empty<byte>());
            paths.Add(path);
        }
        return _empty = paths.ToArray();
    }

    public static void Clear() => Given.ForEach(ServerFolders.Remove);

    // ── What programs ask for ──

    private static bool IsFiles(string format) => format == DataFormats.FileDrop;

    public object? GetData(string format, bool autoConvert)
    {
        if (!IsFiles(format)) return _more.GetData(format, autoConvert);
        try { return Files ?? (IsDragged ? Empty() : Make() ? Files : null); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    public object? GetData(string format) => GetData(format, true);
    public object? GetData(Type format) => GetData(format.FullName);
    public bool GetDataPresent(string format, bool autoConvert) => IsFiles(format) || _more.GetDataPresent(format, autoConvert);
    public bool GetDataPresent(string format) => GetDataPresent(format, true);
    public bool GetDataPresent(Type format) => GetDataPresent(format.FullName);
    public string[] GetFormats(bool autoConvert) => _more.GetFormats(autoConvert).Concat(new[] { DataFormats.FileDrop }).ToArray();
    public string[] GetFormats() => GetFormats(true);
    public void SetData(object data) => _more.SetData(data);
    public void SetData(string format, object data) => _more.SetData(format, data);
    public void SetData(string format, object data, bool autoConvert) => _more.SetData(format, data, autoConvert);
    public void SetData(Type format, object data) => _more.SetData(format, data);
}
