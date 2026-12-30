namespace MarGibFiles.Archives;

/// <summary>Why an archive, or one file of it, cannot be read. The first ones have the numbers of the program that reads.</summary>
public enum ArchiveTrouble { None, NoArchive, Damaged, NeedsPassword, WrongPassword, Unsupported, Disk, Memory, TooMany, PartMissing, CutZip, NoSpace, NoReader, OldWindows, NotMade, NotWhole, ChangedMeanwhile, NoOldVersion, Taken }

/// <summary>The words for the user are chosen where the windows are.</summary>
public sealed class ArchiveException : System.IO.IOException
{
    public ArchiveException(ArchiveTrouble trouble, string detail = "") : base(detail.Length > 0 ? $"{trouble}: {detail}" : trouble.ToString()) => (Trouble, Detail) = (trouble, detail);

    public ArchiveTrouble Trouble { get; }

    /// <summary>The name of a missing part or of a method, for example.</summary>
    public string Detail { get; }
    public bool IsAboutPassword => Trouble is ArchiveTrouble.NeedsPassword or ArchiveTrouble.WrongPassword;
}
