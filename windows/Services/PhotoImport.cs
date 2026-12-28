using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Copies photos to a folder. Photos that are already there are skipped. When the cable comes loose or the phone
/// locks itself, it waits and goes on in the middle of the same file. A photo with the same name as another one
/// gets a number instead of replacing it.
/// </summary>
internal sealed class PhotoImport
{
    public sealed class Progress
    {
        public double Percent;
        public string Text = "";

        /// <summary>Set while the import waits for the user, with what to do.</summary>
        public string? Waiting;
    }

    public sealed class Result
    {
        public int Copied, Skipped;
        public List<(string Name, string Reason)> Missed = new();
        public bool IsCancelled;
    }

    private const int Attempts = 3;
    private const int DiskFull = unchecked((int)0x80070070);

    private readonly IPhotoSource _source;
    private readonly string _target;
    private readonly bool _byMonth;
    private readonly Action<Progress> _progress;
    private readonly CancellationToken _cancel;
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private readonly byte[] _buffer = new byte[1 << 20];
    private readonly Result _result = new();
    private List<Photo> _photos = new();
    private long _total = 1, _done, _lastReport = -1000, _moved;
    private int _index;

    /// <summary>How long to wait before a phone is asked again; shorter in tests.</summary>
    internal TimeSpan Pause = TimeSpan.FromSeconds(2);

    public PhotoImport(IPhotoSource source, string target, bool byMonth, Action<Progress> progress, CancellationToken cancel)
    {
        _source = source;
        _target = target;
        _byMonth = byMonth;
        _progress = progress;
        _cancel = cancel;
    }

    /// <exception cref="IOException">The target folder cannot be used, or its disk is full.</exception>
    public Result Run()
    {
        try
        {
            Directory.CreateDirectory(SafeCopy.Long(_target));
            _photos = ListPatiently();
            _total = Math.Max(1, _photos.Sum(p => p.Size));
            CheckSpace();
            _clock.Restart();
            for (_index = 0; _index < _photos.Count; _index++) CopyPatiently();
        }
        catch (OperationCanceledException) { _result.IsCancelled = true; }
        return _result;
    }

    private void CheckSpace()
    {
        string root = Path.GetPathRoot(Path.GetFullPath(_target)) ?? "";
        if (root.StartsWith(@"\\", StringComparison.Ordinal)) return;
        // What an earlier import has already copied needs no place
        long needed = _photos.Where(p => Find(p).IsPresent == false).Sum(p => p.Size), free = new DriveInfo(root).AvailableFreeSpace;
        if (needed > free) throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(needed), FileEntryItem.FormatBytes(free)));
    }

    // ── Waiting for the source ──

    private List<Photo> ListPatiently()
    {
        for (int attempt = 1; ; attempt++)
        {
            _cancel.ThrowIfCancellationRequested();
            try
            {
                Say(T("Reading the list of photos…"));
                var photos = _source.List(n => Say($"{T("Reading the list of photos…")} {n:N0}"), _cancel);
                // An empty list often means that the phone is locked
                if (photos.Count > 0 || _source.WhatIsMissing() is not { } missing) return photos;
                WaitForSource(missing);
            }
            catch (PhotoSourceException ex)
            {
                _cancel.ThrowIfCancellationRequested();
                if (_source.WhatIsMissing() is { } missing) WaitForSource(missing);
                else if (attempt >= Attempts) throw new IOException(ex.Message, ex);
                else _cancel.WaitHandle.WaitOne(Pause);
            }
        }
    }

    private void WaitForSource(string? missing)
    {
        while (missing != null)
        {
            _progress(new Progress { Percent = Percent(0), Waiting = missing });
            _cancel.WaitHandle.WaitOne(Pause);
            _cancel.ThrowIfCancellationRequested();
            missing = _source.WhatIsMissing();
        }
    }

    /// <summary>One photo, with as much patience as the cable needs.</summary>
    private void CopyPatiently()
    {
        for (int attempt = 1; ; attempt++)
        {
            _cancel.ThrowIfCancellationRequested();
            var photo = _photos[_index];
            try
            {
                if (Copy(photo, isLast: attempt >= Attempts)) _result.Copied++; else _result.Skipped++;
                _done += photo.Size;
                return;
            }
            catch (PhotoSourceException ex)
            {
                _cancel.ThrowIfCancellationRequested();
                if (_source.WhatIsMissing() is { } missing)
                {
                    WaitForSource(missing);
                    if (!FindAgain(photo)) { Miss(photo, T("The photo is no longer on the phone.")); return; }
                    attempt = 0; // the photo is not to blame
                }
                else if (attempt >= Attempts) { Miss(photo, ex.Message); return; }
                else
                {
                    _cancel.WaitHandle.WaitOne(Pause);
                    if (!FindAgain(photo)) { Miss(photo, T("The photo is no longer on the phone.")); return; }
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && ex.HResult != DiskFull) { Miss(photo, ex.Message); return; }
        }
    }

    private void Miss(Photo photo, string reason)
    {
        _result.Missed.Add((photo.Name, reason));
        _done += photo.Size;
    }

    /// <summary>A phone that comes back gives its files new numbers, so the list is read again.</summary>
    private bool FindAgain(Photo photo)
    {
        if (photo.Id.Length == 0) return File.Exists(SafeCopy.Long(photo.Path));
        var fresh = ListPatiently().GroupBy(p => p.Path).ToDictionary(g => g.Key, g => g.First());
        for (int i = _index; i < _photos.Count; i++)
            if (fresh.TryGetValue(_photos[i].Path, out var p)) _photos[i].Id = p.Id;
        return fresh.ContainsKey(photo.Path);
    }

    // ── One file ──

    /// <summary>Where the photo goes, and whether it is there already.</summary>
    private (string Path, bool IsPresent) Find(Photo photo)
    {
        string folder = _byMonth && photo.Modified > DateTime.MinValue ? Path.Combine(_target, photo.Modified.ToString("yyyy-MM")) : _target;
        // Cameras start numbering again, so another photo may already have this name
        string name = RemoteClientService.SafeName(photo.Name), stem = Path.Combine(folder, Path.GetFileNameWithoutExtension(name)), extension = Path.GetExtension(name), path = stem + extension;
        for (int n = 1; File.Exists(SafeCopy.Long(path)); n++)
        {
            var there = new FileInfo(SafeCopy.Long(path));
            bool sameTime = photo.Modified == DateTime.MinValue || Math.Abs((there.LastWriteTime - photo.Modified).TotalSeconds) <= 2;
            if (sameTime && (there.Length == photo.Size || _source.MayConvert && photo.Modified > DateTime.MinValue)) return (path, true);
            path = $"{stem} ({n}){extension}";
        }
        return (path, false);
    }

    /// <summary>False when the photo is already in the folder.</summary>
    private bool Copy(Photo photo, bool isLast)
    {
        var (target, isPresent) = Find(photo);
        if (isPresent) return false;
        Directory.CreateDirectory(SafeCopy.Long(Path.GetDirectoryName(target)!));

        // The size in the name keeps an interrupted photo from being continued with a different one
        string part = SafeCopy.Long($"{target}.{photo.Size}.part");
        long length;
        using (var to = new FileStream(part, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
        {
            long from = to.Length < photo.Size ? to.Length : 0;
            using var stream = _source.Open(photo, from, out long begins);
            to.SetLength(begins);
            to.Position = begins;
            while (true)
            {
                _cancel.ThrowIfCancellationRequested();
                int read;
                try { read = stream.Read(_buffer, 0, _buffer.Length); }
                catch (IOException ex) { throw new PhotoSourceException(ex.Message, ex); }
                if (read == 0) break;
                to.Write(_buffer, 0, read);
                _moved += read;
                Report(photo, to.Position);
            }
            length = to.Length;
        }

        if (length == 0 && photo.Size > 0)
        {
            File.Delete(part);
            throw new PhotoSourceException(T("The phone has no content for this file. The original is probably only in iCloud."), new EndOfStreamException());
        }
        if (length != photo.Size && !(_source.MayConvert && isLast && IsWholeWhenReadAgain(photo, length)))
        {
            if (length > photo.Size) File.Delete(part);
            throw new PhotoSourceException(T("The connection ended before the whole file arrived."), new EndOfStreamException());
        }
        if (photo.Modified > DateTime.MinValue) File.SetLastWriteTime(part, photo.Modified);
        SafeCopy.Rename($"{target}.{photo.Size}.part", target);
        return true;
    }

    /// <summary>
    /// An iPhone that converts photos for computers names the size before the conversion. Such a file is whole
    /// when a second reading from the beginning ends at the same place.
    /// </summary>
    private bool IsWholeWhenReadAgain(Photo photo, long length)
    {
        using var stream = _source.Open(photo, 0, out _);
        long again = 0;
        int read;
        try
        {
            while ((read = stream.Read(_buffer, 0, _buffer.Length)) > 0)
            {
                _cancel.ThrowIfCancellationRequested();
                again += read;
            }
        }
        catch (IOException ex) { throw new PhotoSourceException(ex.Message, ex); }
        return again == length;
    }

    // ── Progress ──

    private double Percent(long extra) => Math.Min(100, (_done + extra) * 100.0 / _total);

    private void Say(string text) => _progress(new Progress { Percent = Percent(0), Text = text });

    private void Report(Photo photo, long extra)
    {
        if (_clock.ElapsedMilliseconds - _lastReport < 150) return;
        _lastReport = _clock.ElapsedMilliseconds;
        double speed = _moved / Math.Max(0.5, _clock.Elapsed.TotalSeconds);
        var left = TimeSpan.FromSeconds(Math.Min(359_999, Math.Max(0, _total - _done - extra) / Math.Max(1, speed)));
        _progress(new Progress
        {
            Percent = Percent(extra),
            Text = $"{T("files: {0} of {1}", _index + 1, _photos.Count)}  •  {FileEntryItem.FormatBytes(_done + extra)} / {FileEntryItem.FormatBytes(_total)}  •  {speed / 1048576:0.0} MB/s  •  {(int)left.TotalHours}:{left:mm\\:ss}\n{photo.Name}"
        });
    }
}
