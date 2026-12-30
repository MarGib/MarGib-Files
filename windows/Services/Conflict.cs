using System;
using System.ComponentModel;
using MarGibFiles.Models;
using static MarGibFiles.Services.DialogsService;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>A file that arrives and the one that is already there.</summary>
public sealed class Conflict : INotifyPropertyChanged
{
    private ConflictResolution _choice;

    /// <param name="name">With the folders below the one that gets the files.</param>
    /// <param name="from">Where it comes from, when both can be looked at.</param>
    /// <param name="isMixed">A file and a folder: none of them can take the place of the other.</param>
    public Conflict(string name, string to, long size, long oldSize, DateTime time, DateTime oldTime, string from = "", bool isMixed = false, bool isFolder = false)
    {
        (To, From, Name, IsMixed) = (to, from, name, isMixed);
        // Memory cards and ZIP archives keep dates only to two seconds
        double newer = isMixed ? 0 : (time - oldTime).TotalSeconds;
        (IsNewer, IsOlder) = (newer > 2, newer < -2);
        string Words(long bytes, DateTime when, bool stands, bool folder) => (when == DateTime.MinValue ? "" : $"{when:yyyy-MM-dd HH:mm}  ") + (folder ? T("Folder") : FileEntryItem.FormatBytes(bytes))
            + (isMixed ? "" : stands ? " · " + T("Newer").ToLower() : IsNewer || IsOlder ? "" : " · " + T("same date"));
        (Arriving, There) = (Words(size, time, IsNewer, isFolder), Words(oldSize, oldTime, IsOlder, isMixed && !isFolder));
        _choice = IsNewer ? ConflictResolution.Replace : ConflictResolution.KeepBoth;
    }

    public string To { get; }
    public string From { get; }
    public string FileKind => FileEntryItem.KindOf(System.IO.Path.GetExtension(Name));
    public string Name { get; }
    public override string ToString() => Shown; // for screen readers
    public string Shown => IsMixed ? $"{Name} · {T("a file and a folder with the same name")}" : Name;
    public string Arriving { get; }
    public string There { get; }
    public bool IsNewer { get; }
    public bool IsOlder { get; }
    public bool IsMixed { get; }

    /// <summary>The answer for this file alone.</summary>
    public ConflictResolution Choice
    {
        get => _choice;
        set
        {
            _choice = Allowed(value);
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ChoiceText)));
        }
    }
    public string ChoiceText => TextOf(_choice);
    public static string TextOf(ConflictResolution choice) => T(choice switch { ConflictResolution.Replace => "Replace", ConflictResolution.Skip => "Skip", _ => "Keep both" });

    private ConflictResolution Allowed(ConflictResolution choice) => IsMixed && choice != ConflictResolution.Skip ? ConflictResolution.KeepBoth : choice;
    public bool Allows(ConflictResolution choice) => Allowed(choice) == choice;

    /// <summary>What an answer about all files means for this one: it is replaced, kept beside the new one, or the new one is left out.</summary>
    public ConflictResolution Means(ConflictResolution answer) => answer switch
    {
        ConflictResolution.Each => _choice,
        ConflictResolution.ReplaceOlder when !IsMixed => IsNewer ? ConflictResolution.Replace : ConflictResolution.Skip,
        _ => Allowed(answer)
    };

    public event PropertyChangedEventHandler? PropertyChanged;
}
