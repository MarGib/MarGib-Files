using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Threading;

namespace MarGibFiles.Models;

public sealed class FileEntryItem : INotifyPropertyChanged
{
    public string Name { get; set; } = string.Empty;
    public string FullPath { get; set; } = string.Empty;
    public string Folder => Services.DirectoryReader.IsAddress(FullPath) ? Services.DirectoryReader.ParentOf(FullPath) : System.IO.Path.GetDirectoryName(FullPath) ?? "";
    public string Extension { get; set; } = string.Empty;
    public bool IsDirectory { get; set; }
    public bool IsParentEntry { get; set; }
    public bool IsRemote { get; set; }

    /// <summary>Stands above all others in every order.</summary>
    public bool IsFirst { get; set; }
    public bool IsHidden { get; set; }

    /// <summary>What the place that made this item needs to find it again. Panels only give it back.</summary>
    public object? Handle { get; set; }

    /// <summary>The content is only in the cloud; reading it would download the file.</summary>
    public bool IsCloudOnly { get; set; }
    public DateTime Modified { get; set; }
    public string AttributesText { get; set; } = string.Empty;
    public string CompareTag { get; set; } = string.Empty; // "", "unique", "newer", "older", "diff"
    public string TagColor { get; set; } = string.Empty; // "", "Red", "Orange", "Green", "Blue", "Purple"

    private string? _cachedFileKind;
    private string? _cachedModifiedDisplay;

    private long _sizeBytes;
    /// <summary>Below zero for a folder whose size is not counted yet.</summary>
    public long SizeBytes
    {
        get => _sizeBytes;
        set
        {
            if (_sizeBytes == value) return;
            _sizeBytes = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(SizeDisplay));
        }
    }

    private double _sizeRatio;
    public double SizeRatio
    {
        get => _sizeRatio;
        set
        {
            if (Math.Abs(_sizeRatio - value) < 0.01) return;
            _sizeRatio = value;
            OnPropertyChanged();
        }
    }

    public string FileKind => _cachedFileKind ??= ComputeFileKind();

    private string ComputeFileKind()
    {
        if (IsParentEntry) return "parent";
        return IsDirectory ? IsRemote ? "remote" : "dir" : KindOf(Extension);
    }

    /// <param name="extension">With a dot or without it.</param>
    public static string KindOf(string extension)
    {
        return extension.TrimStart('.').ToLowerInvariant() switch
        {
            "exe" or "msi" or "bat" or "cmd" or "ps1" or "com" or "scr" or "vbs" or "sh" or "bash" or "run" or "appimage" or "deb" or "rpm" or "snap" or "flatpak" or "flatpakref" or "bin" or "apk" => "exe",
            "jpg" or "jpeg" or "png" or "bmp" or "gif" or "webp" or "ico" or "svg" or "tif" or "tiff" or "heic" or "heif" or "avif" or "jfif" or "xcf" or "raw" or "cr2" or "cr3" or "nef" or "arw" or "dng" or "orf" or "rw2" or "raf" or "psd" or "icns" => "img",
            "pdf" => "pdf",
            "doc" or "docx" or "odt" or "rtf" => "doc",
            "epub" or "mobi" or "prc" or "azw" or "azw3" => "book",
            "xls" or "xlsx" or "csv" or "ods" or "ppt" or "pptx" or "odp" => "sheet",
            "zip" or "rar" or "7z" or "tar" or "gz" or "bz2" or "xz" or "zst" or "tgz" or "txz" or "iso" or "dmg" => "zip",
            "mp3" or "flac" or "wav" or "ogg" or "oga" or "opus" or "m4a" or "aac" or "wma" or "aiff" or "aif" or "caf" => "audio",
            "mp4" or "mkv" or "avi" or "mov" or "webm" or "wmv" or "m4v" or "3gp" or "mts" or "m2ts" or "mpg" or "mpeg" or "ogv" => "video",
            "c" or "cc" or "cs" or "py" or "js" or "ts" or "jsx" or "tsx" or "json" or "xml" or "html" or "css" or "sql" or "yml" or "yaml" or "cpp" or "h" or "hpp" or "java" or "go" or "rs" or "rb" or "php" or "lua" or "pl" or "vue" or "kt" or "swift" or "m" => "code",
            "txt" or "srt" or "vtt" or "ass" or "ssa" or "sub" or "md" or "ini" or "log" or "cfg" or "conf" or "env" or "toml" => "text",
            "lnk" or "url" or "desktop" => "lnk",
            _ => "other"
        };
    }

    public string SizeDisplay => IsParentEntry || SizeBytes < 0 ? "" : FormatBytes(SizeBytes);

    public string ModifiedDisplay => _cachedModifiedDisplay ??= IsParentEntry ? "" : Modified == DateTime.MinValue ? "—" : Modified.ToString("yyyy-MM-dd HH:mm");

    public static string FormatBytes(long bytes)
    {
        if (bytes >= 1024L * 1024 * 1024 * 1024) return $"{bytes / (1024.0 * 1024.0 * 1024.0 * 1024.0):0.00} TB";
        if (bytes >= 1024L * 1024 * 1024) return $"{bytes / (1024.0 * 1024.0 * 1024.0):0.00} GB";
        if (bytes >= 1024L * 1024) return $"{bytes / (1024.0 * 1024.0):0.0} MB";
        if (bytes >= 1024L) return $"{bytes / 1024.0:0.0} KB";
        return $"{bytes} B";
    }

    /// <summary>Room on a disk in at most three digits. With <paramref name="whole"/> the number alone, in the unit of the whole disk.</summary>
    public static string FormatSpace(long bytes, long whole = 0)
    {
        int unit = 0;
        double size = (whole > 0 ? whole : bytes) / 1024.0, n = bytes / 1024.0;
        for (; size >= 1000 && unit < 4; unit++) (size, n) = (size / 1024, n / 1024);
        string text = n.ToString(size < 99.5 ? "0.0" : "0");
        return whole > 0 ? text : $"{text} {new[] { "KB", "MB", "GB", "TB", "PB" }[unit]}";
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? prop = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(prop));
}

public sealed class RemoteSite
{
    public string Name { get; set; } = string.Empty;
    public string Protocol { get; set; } = "FTP"; // FTP, FTPS, SFTP
    public string Host { get; set; } = string.Empty;
    public int Port { get; set; } = 21;
    public string Username { get; set; } = string.Empty;
    public string RemotePath { get; set; } = "/";
    public bool PassiveMode { get; set; } = true;
    public string Address => $"{Protocol}  {Host}";
    public override string ToString() => Name; // for screen readers and for finding by typing
}

public sealed class TransferJob : INotifyPropertyChanged
{
    public string Id { get; } = Guid.NewGuid().ToString("N").Substring(0, 8);
    public string Operation { get; set; } = "Copy"; // Copy, Move, Delete, Upload, Download
    public string Title { get; set; } = string.Empty;
    public CancellationTokenSource Cts { get; } = new();
    /// <summary>What it takes files from, so that nothing else changes them meanwhile.</summary>
    public IReadOnlyCollection<string> Sources { get; set; } = Array.Empty<string>();
    /// <summary>Its number in the history, or zero when there is nothing to undo.</summary>
    public int UndoId { get; set; }
    /// <summary>How many files arrived.</summary>
    public int Finished { get; set; }
    /// <summary>Why the connection does not come back.</summary>
    public string LastProblem { get; set; } = "";
    /// <summary>Files that could not be transferred, each with the reason.</summary>
    public List<string> Errors { get; } = new();
    public ManualResetEventSlim PauseEvent { get; } = new(true);

    private bool _isPaused;
    public bool IsPaused { get => _isPaused; set { _isPaused = value; if (value) PauseEvent.Reset(); else PauseEvent.Set(); OnPropertyChanged(); OnPropertyChanged(nameof(PauseGlyph)); OnPropertyChanged(nameof(PauseName)); } }
    public string PauseName => Services.LocalizationService.T(IsPaused ? "Continue" : "Pause");
    public string CancelName => Services.LocalizationService.T("Cancel");
    public string PauseGlyph => IsPaused ? "\uE768" : "\uE769"; // in Segoe MDL2 Assets

    private double _percent;
    public double Percent { get => _percent; set { _percent = value; OnPropertyChanged(); OnPropertyChanged(nameof(PercentText)); } }

    private string _speedText = "0 MB/s";
    public string SpeedText { get => _speedText; set { _speedText = value; OnPropertyChanged(); } }

    private string _detailText = "…";
    public string DetailText { get => _detailText; set { _detailText = value; OnPropertyChanged(); } }

    private bool _isDone;
    public bool IsDone { get => _isDone; set { _isDone = value; OnPropertyChanged(); } }

    private bool _isFailed;
    public bool IsFailed { get => _isFailed; set { _isFailed = value; OnPropertyChanged(); } }

    public string PercentText => $"{Percent / 100:P0}";

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? prop = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(prop));
}

public sealed class PanelTabState
{
    private string _path = string.Empty;
    public string Path { get => _path; set { _path = value; Place = Services.Places.Of(value); } }

    /// <summary>Set when the tab shows something else than a folder of a disk.</summary>
    public Services.IPlace? Place { get; private set; }
    /// <summary>What was selected before the last work, for the way back to it; only in the same folder.</summary>
    public (string Folder, System.Collections.Generic.List<string> Files)? LastSelection { get; set; }
    public System.Collections.Generic.Stack<string> BackStack { get; } = new();
    public System.Collections.Generic.Stack<string> ForwardStack { get; } = new();
    public string Label => Place != null ? Place.Parts(Path)[Place.Parts(Path).Count - 1].Name : string.IsNullOrWhiteSpace(Path)
        ? "Home"
        : System.IO.Path.GetFileName(Path.TrimEnd('\\', '/')) is string n && n.Length > 0
            ? n
            : Path;
    public bool IsRemote => Place != null;
}
