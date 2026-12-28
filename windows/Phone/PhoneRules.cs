using System;

namespace MarGibFiles.Phone;

/// <summary>What is known about a file before it may be deleted from the phone. Null means that nobody knows.</summary>
public sealed class DeleteFacts
{
    public bool? RouteAllows, SystemAllows, CloudIsOff, TargetIsLocalDisk, TargetIsConnected, SumIsOfPhoneBytes, CopyWasReadFromDisk, SumsAreEqual, CopyIsUnchanged,
        SizeOnPhoneIsSame, DateOnPhoneIsSame, IsOnlyOneWithPath, UnitIsWhole, IsConfirmedNow;
}

public static class PhoneRules
{
    public const string Allowed = "wolno";

    /// <summary>
    /// Whether this version may delete or change anything on a phone. Off until that was tried on a real one; then only this
    /// line changes, and the windows and the Help follow it.
    /// </summary>
    public static readonly bool ChangesPhones = false;

    /// <summary>
    /// The only place that decides whether a file may disappear from a phone. The same order and codes are used by the
    /// programs for all systems. Whatever is not known to be true is a refusal.
    /// </summary>
    public static string MayDelete(DeleteFacts f) =>
        f.RouteAllows != true ? "droga" :
        f.SystemAllows != true ? "system" :
        f.CloudIsOff != true ? "icloud" :
        f.TargetIsLocalDisk != true ? "cel" :
        f.TargetIsConnected != true ? "dysk-odlaczony" :
        f.SumIsOfPhoneBytes != true ? "brak-sumy-z-telefonu" :
        f.CopyWasReadFromDisk != true ? "kopia-niesprawdzona" :
        f.SumsAreEqual != true ? "kopia-inna" :
        f.CopyIsUnchanged != true ? "kopia-zmieniona" :
        f.SizeOnPhoneIsSame != true || f.DateOnPhoneIsSame != true ? "telefon-zmieniony" :
        f.IsOnlyOneWithPath != true ? "niejednoznaczny" :
        f.UnitIsWhole != true ? "para" :
        f.IsConfirmedNow != true ? "brak-zgody" : Allowed;
}

/// <summary>Why a file was not copied. The window shows them as sentences; other texts come from Windows and are shown as they are.</summary>
public static class PhoneReason
{
    public const string Silent = "@silent", Busy = "@busy", Ended = "@ended", Size = "@size", Cloud = "@cloud", Gone = "@gone", Changed = "@changed", Away = "@away", Different = "@different",
        Taken = "@taken", Full = "@full", Refused = "@refused", NotEmpty = "@notempty";
}
