using System;
using System.Collections.Generic;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>The website that a folder of a server belongs to: whether changes go at once, and how many wait in which direction.</summary>
internal sealed class SiteBadge : PathBadge
{
    private SiteState? _state;

    /// <summary>The switch was clicked.</summary>
    public event Action? SwitchWanted;

    public void Show(SiteState? state)
    {
        _state = state;
        if (state == null) { Visibility = System.Windows.Visibility.Collapsed; return; }
        string about = state.About();
        Appear(about, $"{T("Website")}: {state.Site.Name}, {about}");
    }

    protected override void Switched() => SwitchWanted?.Invoke();
    protected override bool? IsSwitchedOn => _state?.Site.AtOnce;

    /// <param name="level">First go the words that all is sent, then "At once", then what is newer on the server, then what is to be sent.</param>
    protected override List<Part> PartsOf(int level)
    {
        var parts = new List<Part> { new() { Switch = _state?.Site.AtOnce == true } };
        if (_state == null) return parts;
        string main = IsActive ? "AccentBlue" : "TextSecondary";
        var notice = _state.Notice(out bool isBad);
        if (_state.Host?.Pause is not (null or WebPause.None))
        {
            parts.Add(new Part { Text = "❚❚", Color = "AccentAmber" });
            if (level < 3) parts.Add(new Part { Text = T("Paused"), IsBold = true, Color = "AccentAmber" });
        }
        else if (notice != null && isBad)
        {
            parts.Add(new Part { IsDot = true, Color = "AccentRed" });
            if (level < 3) parts.Add(new Part { Text = T("No connection"), IsBold = true, Color = "AccentRed" });
        }
        else if (level < 2) parts.Add(new Part { Text = T("At once"), Color = _state.Site.AtOnce ? "TextPrimary" : "TextSecondary" });
        int up = _state.ToSend, down = _state.Newer, both = _state.ToDecide;
        if (both > 0) parts.Add(new Part { Text = level < 4 ? "! " + both : "!", IsBold = true, Color = "AccentRed" });
        if (up > 0 && level < 4) parts.Add(new Part { Text = "↑ " + up, IsBold = true, Color = "AccentAmber" });
        if (down > 0 && level < 3) parts.Add(new Part { Text = "↓ " + down, IsBold = true, Color = main });
        if (up + down + both == 0 && notice == null && level == 0) parts.Add(new Part { Text = _state.IsLooking ? "…" : _state.IsKnown ? T("all sent") : "", Color = "TextSecondary" });
        parts.RemoveAll(p => p.Text == "");
        return parts;
    }
}
