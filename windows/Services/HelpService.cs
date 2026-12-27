using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Button = System.Windows.Controls.Button;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Services;

/// <summary>
/// Full built-in User Guide (F1 / Help menu) and About dialog with clickable author links.
/// </summary>
public static class HelpService
{
    public static void ShowUserGuide(Window owner)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var bgPanel = (System.Windows.Media.Brush)owner.FindResource("BgPopup");
        var bgCard = (System.Windows.Media.Brush)owner.FindResource("BgCard");
        var border = (System.Windows.Media.Brush)owner.FindResource("BorderSubtle");
        var textPri = (System.Windows.Media.Brush)owner.FindResource("TextPrimary");
        var textSec = (System.Windows.Media.Brush)owner.FindResource("TextSecondary");
        var accent = (System.Windows.Media.Brush)owner.FindResource("AccentBlue");

        var win = new Window
        {
            Title = UiStrings.Pick(
                "Full User Guide — MarGib Files",
                "Pełna instrukcja obsługi — MarGib Files",
                "Vollständige Anleitung — MarGib Files",
                "Guide d’utilisation complet — MarGib Files",
                "Guida completa — MarGib Files",
                "Guía completa — MarGib Files"),
            Width = 860, Height = 680,
            MinWidth = 620, MinHeight = 460,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            Background = bgPanel,
            Foreground = textPri,
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new Grid { Margin = new Thickness(16) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var hdr = new StackPanel { Margin = new Thickness(0, 0, 0, 12) };
        hdr.Children.Add(new TextBlock
        {
            Text = UiStrings.Pick(
                "📘 MarGib Files v3.0 — Full User Guide",
                "📘 MarGib Files v3.0 — Pełna instrukcja obsługi",
                "📘 MarGib Files v3.0 — Vollständige Anleitung",
                "📘 MarGib Files v3.0 — Guide complet",
                "📘 MarGib Files v3.0 — Guida completa",
                "📘 MarGib Files v3.0 — Guía completa"),
            FontSize = 18, FontWeight = FontWeights.Bold, Foreground = textPri
        });
        hdr.Children.Add(new TextBlock
        {
            Text = UiStrings.Pick(
                "Complete guide to the interface, every feature, and keyboard shortcuts.",
                "Kompletny przewodnik po interfejsie, wszystkich funkcjach i skrótach klawiaturowych.",
                "Vollständige Anleitung zur Oberfläche, allen Funktionen und Tastenkürzeln.",
                "Guide complet de l’interface, des fonctions et des raccourcis clavier.",
                "Guida completa all’interfaccia, alle funzioni e alle scorciatoie da tastiera.",
                "Guía completa de la interfaz, todas las funciones y atajos de teclado."),
            FontSize = 12, Foreground = textSec, Margin = new Thickness(0, 2, 0, 0)
        });
        Grid.SetRow(hdr, 0);
        root.Children.Add(hdr);

        var bodyStack = new StackPanel();
        void AddSection(string title, string content)
        {
            var card = new Border
            {
                Background = bgCard, BorderBrush = border, BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 10, 14, 10),
                Margin = new Thickness(0, 0, 0, 10)
            };
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock { Text = title, FontSize = 13.5, FontWeight = FontWeights.Bold, Foreground = accent, Margin = new Thickness(0, 0, 0, 5) });
            sp.Children.Add(new TextBlock { Text = content, FontSize = 12, Foreground = textPri, TextWrapping = TextWrapping.Wrap, LineHeight = 19 });
            card.Child = sp;
            bodyStack.Children.Add(card);
        }

        if (pl)
        {
            AddSection("1. Układ interfejsu",
                "• Pasek boczny (lewy, Ctrl+Shift+L) — szybki dostęp do sekcji: Miejsca (Pulpit, Pobrane, Dokumenty, Obrazy, Muzyka, Wideo, Dom), Chmura (OneDrive, Google Drive, Dropbox, iCloud), Dyski (z ilością wolnego miejsca) i Narzędzia (Import zdjęć).\n" +
                "• Kliknięcie na miejscu lub dysku otwiera go w aktywnym panelu; Alt+klik otwiera go od razu w drugim panelu.\n" +
                "• Dwa niezależne panele (Lewy / Prawy) z kartami (+ / Ctrl+T, zamknięcie Ctrl+W), historią Wstecz/Dalej (Alt+← / Alt+→), klikalną ścieżką (breadcrumbs) i paskiem filtru.\n" +
                "• Pasek poleceń (>_) pod panelami — szybkie uruchamianie komend w bieżącym katalogu.\n" +
                "• Boczny podgląd na żywo (Ctrl+Q) — natychmiastowy podgląd zaznaczonego pliku bez otwierania osobnego okna.");

            AddSection("2. Nawigacja i pełna tabela skrótów",
                "Enter — otwórz folder / uruchom plik\n" +
                "Backspace — wróć do katalogu nadrzędnego (ponownie zaznacza opuszczony folder)\n" +
                "Tab — przełącz aktywny panel (Lewy ↔ Prawy)\n" +
                "Insert — zaznacz plik i przejdź wiersz niżej\n" +
                "Spacja / F3 — otwórz Quick Look (obrazy, PDF, tekst, foldery, audio, wideo)\n" +
                "F1 — otwórz tę pełną instrukcję\n" +
                "F2 — zmień nazwę elementu\n" +
                "F4 / Shift+F4 — edytuj plik wbudowanym edytorem / utwórz nowy plik\n" +
                "F5 / F6 — kopiuj / przenieś w tle do drugiego panelu\n" +
                "F7 — utwórz nowy folder (fokus zostaje na nowym folderze)\n" +
                "F8 / Delete — przenieś do Kosza (Shift+Del: trwałe usunięcie)\n" +
                "Ctrl+Z / Ctrl+Shift+Z — Cofnij / Ponów ostatnią operację na plikach\n" +
                "Ctrl+B — Widok płaski (wszystkie pliki z podfolderów na jednej liście)\n" +
                "Ctrl+F — ustaw filtr w panelu (pisanie liter też filtruje od razu; Esc czyści)\n" +
                "Ctrl+Shift+F — rekurencyjna wyszukiwarka plików (z opcją Wyślij do panelu)\n" +
                "Ctrl+Shift+I — odporny import zdjęć i filmów z telefonu / karty SD\n" +
                "Ctrl+Shift+L — pokaż / ukryj pasek boczny\n" +
                "Ctrl+Q — pokaż / ukryj boczny podgląd na żywo\n" +
                "Ctrl+H — pokaż / ukryj pliki ukryte\n" +
                "Ctrl+D — duplikuj zaznaczony plik\n" +
                "Ctrl+R — odśwież aktywny panel\n" +
                "Ctrl+T / Ctrl+W / Ctrl+Tab — nowa karta / zamknij kartę / przełącz kartę\n" +
                "+ / * — zaznacz według wzorca / odwróć zaznaczenie\n" +
                "Alt+← / Alt+→ — Wstecz / Dalej w historii panelu");

            AddSection("3. Operacje na plikach, Cofnij/Ponów i konflikty",
                "• Kolejka transferów w tle: pokazuje prędkość (MB/s), liczbę plików (gotowe/razem), czas do końca (ETA), pauzę/wznawianie i anulowanie. Ukończone zadania znikają automatycznie po 15 s.\n" +
                "• Blokada usypiania: Windows nie uśnie, dopóki trwa kopiowanie.\n" +
                "• Kolejkowanie nośników USB/sieciowych: równoległe zadania na tym samym wolnym dysku czekają w kolejce.\n" +
                "• Okno konfliktów „obok siebie”: pokazuje źródło i cel (rozmiar + data, wyróżnia nowszy plik) z 4 wyborami: Zastąp (stary trafia do Kosza), Zachowaj oba, Zastąp starsze, Pomiń (+ Zastosuj do wszystkich).\n" +
                "• Cofnij / Ponów (Ctrl+Z / Ctrl+Shift+Z): pamięta same ścieżki (zero duplikatów plików) dla kopiowania, przenoszenia, zmiany nazwy, nowych plików/folderów i Kosza.");

            AddSection("4. Quick Look, odtwarzacz audio i wideo",
                "• Silnik Media Foundation: automatycznie odtwarza nagrania .mov / .m4v / .3gp (w tym HEVC/hvc1 z iPhone'a) oraz pliki ze ścieżek ze znakami macOS (np. U+F028 na pendrivach exFAT).\n" +
                "• Automatyczne obracanie filmów z telefonu (MP4/MOV): odczytuje macierz rotacji tkhd; ręczny obrót klawiszem R / Shift+R lub przyciskiem ↻.\n" +
                "• Napisy (.srt / .vtt): wykrywane automatycznie w tym samym katalogu (przycisk CC / klawisz C).\n" +
                "• Pełny ekran: F / ⛶ / podwójne kliknięcie (górny pasek z przyciskiem ✕ zawsze pozostaje widoczny; okno nie chowa się pod pasek zadań Windows).\n" +
                "• Sterowanie: Spacja/P/K = Play/Pause, ←/→ = ±10 s (Shift = ±60 s), prędkość 0.5×–2×, wyciszenie i głośność.\n" +
                "• Odtwarzacz audio: żywy 56-słupkowy tęczowy analizator FFT (WASAPI) z przełączaniem na oscyloskop liniowy (Wave / Both).");

            AddSection("5. Pendrive'y USB i bezpieczne wysuwanie",
                "• Program na żywo wykrywa podłączenie i odłączenie dysków USB / kart SD (WM_DEVICECHANGE) i odświeża pasek boczny oraz paski dysków z powiadomieniem.\n" +
                "• Dyski wymienne mają ikonę 💾 oraz przycisk bezpiecznego wysuwania ⏏ w pasku bocznym.");

            AddSection("6. Odporny import zdjęć i filmów (Ctrl+Shift+I)",
                "• Automatycznie wykrywa karty SD / nośniki USB i katalog DCIM.\n" +
                "• Pomija pliki już obecne w folderze docelowym (zgodna nazwa i pełny rozmiar).\n" +
                "• Wznawia przerwane kopiowanie dzięki plikom tymczasowym .part i weryfikuje rozmiar po zapisie.\n" +
                "• Opcjonalnie sortuje multimedia do podfolderów YYYY-MM i wyświetla listę ewentualnych błędów.");

            AddSection("7. Narzędzia zaawansowane i sieć",
                "• Szukaj (Ctrl+Shift+F) z funkcją Wyślij do panelu, Porównaj panele, Synchronizuj foldery, Auto-Sync (60 s), Porównaj pliki tekstowe (Diff), Szukaj duplikatów (L+R).\n" +
                "• Zmiana wielu nazw z podglądem, licznikiem i usuwaniem polskich znaków.\n" +
                "• Sumy kontrolne SHA-256 / MD5, tworzenie i weryfikacja manifestów .sha256, metadane / EXIF.\n" +
                "• Archiwa ZIP (z ochroną przed Zip-Slip i przeglądaniem wnętrza bez rozpakowania).\n" +
                "• Szyfrowanie AES-256 (.ncenc — zgodne z wersją macOS!), dzielenie i łączenie dużych plików (.001), eksport listy plików (CSV/MD/TXT), własne makra i etykiety kolorów.\n" +
                "• Sieć: Menedżer serwerów FTP / FTPS, natywne SFTP (OpenSSH BSD wbudowany w Windows) oraz udziały sieciowe SMB / NAS (\\\\server\\share).");
        }
        else
        {
            AddSection("1. Interface Layout",
                "• Left Sidebar (Ctrl+Shift+L) — quick access to Places (Desktop, Downloads, Documents, Pictures, Music, Videos, Home), Cloud (OneDrive, Google Drive, Dropbox, iCloud), Drives (with free space), and Tools (Photo Import).\n" +
                "• Click opens in the active panel; Alt+click opens directly in the opposite panel.\n" +
                "• Dual independent panels with tabs (+ / Ctrl+T, close Ctrl+W), Back/Forward history (Alt+← / Alt+→), clickable breadcrumbs, and live filter.\n" +
                "• Command bar (>_) below the panels for quick commands in the active folder.\n" +
                "• Live inline preview pane (Ctrl+Q) for instant file inspection.");

            AddSection("2. Navigation & Full Keyboard Shortcuts",
                "Enter — open folder / launch file\n" +
                "Backspace — parent folder (re-selects the folder you left)\n" +
                "Tab — switch active panel (Left ↔ Right)\n" +
                "Insert — toggle selection & move down\n" +
                "Space / F3 — Quick Look (images, PDF, text, folders, audio, video)\n" +
                "F1 — open this full User Guide\n" +
                "F2 — rename item\n" +
                "F4 / Shift+F4 — built-in editor / create new file\n" +
                "F5 / F6 — copy / move in background to opposite panel\n" +
                "F7 — new folder (focus stays on the new folder)\n" +
                "F8 / Delete — move to Recycle Bin (Shift+Del: permanent delete)\n" +
                "Ctrl+Z / Ctrl+Shift+Z — Undo / Redo last file operation\n" +
                "Ctrl+B — Flat view (all files from subfolders in one list)\n" +
                "Ctrl+F — focus panel filter (typing letters also filters instantly; Esc clears)\n" +
                "Ctrl+Shift+F — recursive file search (with Feed to Panel)\n" +
                "Ctrl+Shift+I — resilient photo & video import from phone / SD card\n" +
                "Ctrl+Shift+L — toggle left sidebar\n" +
                "Ctrl+Q — toggle live inline preview pane\n" +
                "Ctrl+H — toggle hidden files\n" +
                "Ctrl+D — duplicate selected file\n" +
                "Ctrl+R — refresh active panel\n" +
                "Ctrl+T / Ctrl+W / Ctrl+Tab — new tab / close tab / next tab\n" +
                "+ / * — select by pattern / invert selection\n" +
                "Alt+← / Alt+→ — Back / Forward history");

            AddSection("3. File Operations, Undo/Redo & Conflicts",
                "• Background transfer queue shows MB/s, file counter (done/total), ETA, pause/resume, and cancel. Finished jobs auto-dismiss after 15 s.\n" +
                "• Sleep guard keeps Windows awake until transfers finish.\n" +
                "• Per-drive queue serializes jobs on removable/network drives.\n" +
                "• Side-by-side Conflict dialog shows source and destination with size, date, and newer badge: Replace (old to Recycle Bin), Keep both, Replace older, Skip (+ Apply to all).\n" +
                "• Undo / Redo (Ctrl+Z / Ctrl+Shift+Z) tracks paths only (zero duplicate copies) across Copy, Move, Rename, New folder/file, Duplicate, and Trash.");

            AddSection("4. Quick Look, Audio & Video Player",
                "• Media Foundation engine automatically plays .mov / .m4v / .3gp (including iPhone HEVC/hvc1) and paths containing macOS special characters (e.g. U+F028 on exFAT USB drives).\n" +
                "• Auto-rotation for phone videos (MP4/MOV tkhd matrix) plus manual rotate (R / Shift+R / ↻).\n" +
                "• Subtitles (.srt / .vtt) auto-detected in the same folder (CC button / C key).\n" +
                "• Fullscreen via F / ⛶ / double-click (top bar with ✕ stays visible and respects the Windows taskbar).\n" +
                "• Audio player includes a live 56-bar rainbow FFT spectrum analyzer (WASAPI) with Wave / Both modes.");

            AddSection("5. USB Drives & Safe Eject",
                "• Live detection of USB drive plug/unplug events (WM_DEVICECHANGE) with instant Sidebar & Drive Bar updates and toast alerts.\n" +
                "• Removable drives show the 💾 icon and a one-click ⏏ Safe Eject button in the Sidebar.");

            AddSection("6. Resilient Photo & Video Import (Ctrl+Shift+I)",
                "• Automatically detects removable drives, SD cards, and DCIM folders.\n" +
                "• Skips existing exact-size files, resumes interrupted copies via .part files, verifies full byte size after copying, optionally sorts into YYYY-MM subfolders, and reports failed files.");

            AddSection("7. Power Tools & Network",
                "• Search (Ctrl+Shift+F) + Feed to Panel, Compare Panels, Sync Directories, Auto-Sync (60s), Text Diff, Duplicate Finder (L+R), Multi-Rename, SHA-256/MD5 & .sha256 manifests, Metadata/EXIF, ZIP (with Zip-Slip protection & inner browser), AES-256 encryption (.ncenc — cross-platform with macOS), Split/Join (.001), Export File List (CSV/MD/TXT), Custom Macros, and Color Tags.\n" +
                "• Network: FTP/FTPS Site Manager, native BSD OpenSSH SFTP, and SMB/NAS shares (\\\\server\\share).");
        }

        var scroll = new ScrollViewer { Content = bodyStack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetRow(scroll, 1);
        root.Children.Add(scroll);

        var footer = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
        string onlineUrl = pl
            ? "https://github.com/MarGib/MarGib-Files/blob/main/docs/guide.pl.md"
            : "https://github.com/MarGib/MarGib-Files/blob/main/docs/guide.md";
        var bOnline = new Button { Content = UiStrings.DocsOnline, Style = (Style)owner.FindResource("ActionButton"), Padding = new Thickness(12, 6, 12, 6) };
        bOnline.Click += (_, _) => OpenUrl(onlineUrl);
        DockPanel.SetDock(bOnline, Dock.Left);
        footer.Children.Add(bOnline);

        var bClose = new Button { Content = UiStrings.Close, IsCancel = true, Style = (Style)owner.FindResource("PrimaryButton"), Padding = new Thickness(18, 6, 18, 6), HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        bClose.Click += (_, _) => win.Close();
        footer.Children.Add(bClose);
        Grid.SetRow(footer, 2);
        root.Children.Add(footer);

        win.Content = root;
        win.ShowDialog();
    }

    public static void ShowAbout(Window owner)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var bgPanel = (System.Windows.Media.Brush)owner.FindResource("BgPopup");
        var bgCard = (System.Windows.Media.Brush)owner.FindResource("BgCard");
        var border = (System.Windows.Media.Brush)owner.FindResource("BorderSubtle");
        var textPri = (System.Windows.Media.Brush)owner.FindResource("TextPrimary");
        var textSec = (System.Windows.Media.Brush)owner.FindResource("TextSecondary");
        var accent = (System.Windows.Media.Brush)owner.FindResource("AccentBlue");

        var win = new Window
        {
            Title = UiStrings.About.TrimEnd('.'),
            Width = 500, SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            Background = bgPanel,
            Foreground = textPri,
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new StackPanel { Margin = new Thickness(22) };
        root.Children.Add(new TextBlock
        {
            Text = "MarGib Files v3.0",
            FontSize = 20, FontWeight = FontWeights.Bold, Foreground = textPri
        });
        root.Children.Add(new TextBlock
        {
            Text = UiStrings.Pick(
                "Small, fast, free dual-pane file manager\nPortable edition for Windows 10/11 (.NET Framework 4.8)",
                "Mały, szybki, darmowy dwupanelowy menedżer plików\nWersja portable dla Windows 10/11 (.NET Framework 4.8)",
                "Kleiner, schneller, kostenloser Dateimanager\nPortable Version für Windows 10/11 (.NET Framework 4.8)",
                "Gestionnaire de fichiers léger, rapide et gratuit\nÉdition portable pour Windows 10/11 (.NET Framework 4.8)",
                "File manager leggero, veloce e gratuito\nEdizione portatile per Windows 10/11 (.NET Framework 4.8)",
                "Gestor de archivos ligero, rápido y gratuito\nEdición portátil para Windows 10/11 (.NET Framework 4.8)"),
            FontSize = 12, Foreground = textSec, Margin = new Thickness(0, 4, 0, 14)
        });

        var card = new Border
        {
            Background = bgCard, BorderBrush = border, BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 12, 14, 12),
            Margin = new Thickness(0, 0, 0, 14)
        };
        var info = new StackPanel();
        info.Children.Add(new TextBlock
        {
            Text = UiStrings.Pick(
                "Author: Mariusz Gibki (MarGib)",
                "Autor: Mariusz Gibki (MarGib)",
                "Autor: Mariusz Gibki (MarGib)",
                "Auteur : Mariusz Gibki (MarGib)",
                "Autore: Mariusz Gibki (MarGib)",
                "Autor: Mariusz Gibki (MarGib)"),
            FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = textPri,
            Margin = new Thickness(0, 0, 0, 10)
        });

        void AddLinkRow(string icon, string label, string url)
        {
            var tb = new TextBlock { FontSize = 12.5, Margin = new Thickness(0, 3, 0, 3) };
            tb.Inlines.Add(new Run($"{icon}  {label}: ") { Foreground = textSec });
            var link = new Hyperlink(new Run(url)) { Foreground = accent, TextDecorations = TextDecorations.Underline };
            link.Cursor = System.Windows.Input.Cursors.Hand;
            link.Click += (_, _) => OpenUrl(url);
            tb.Inlines.Add(link);
            info.Children.Add(tb);
        }

        AddLinkRow("📝", pl ? "Blog" : "Blog", "https://margib.blogspot.com");
        AddLinkRow("💻", "GitHub", "https://github.com/MarGib/MarGib-Files");
        AddLinkRow("🔗", "LinkedIn", "https://www.linkedin.com/in/mariuszgibki");

        card.Child = info;
        root.Children.Add(card);

        root.Children.Add(new TextBlock
        {
            Text = UiStrings.Pick(
                "License: GPL-3.0 • 100% free & open source • Zero paid libraries",
                "Licencja: GPL-3.0 • 100% za darmo i open source • Zero płatnych bibliotek",
                "Lizenz: GPL-3.0 • 100% kostenlos & Open Source • Keine bezahlten Bibliotheken",
                "Licence : GPL-3.0 • 100% gratuit & open source • Zéro bibliothèque payante",
                "Licenza: GPL-3.0 • 100% gratuito e open source • Zero librerie a pagamento",
                "Licencia: GPL-3.0 • 100% gratis y código abierto • Sin librerías de pago"),
            FontSize = 11, Foreground = textSec, Margin = new Thickness(0, 0, 0, 14)
        });

        var bClose = new Button
        {
            Content = UiStrings.Close,
            IsCancel = true, IsDefault = true,
            Style = (Style)owner.FindResource("PrimaryButton"),
            Padding = new Thickness(20, 6, 20, 6),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Right
        };
        bClose.Click += (_, _) => win.Close();
        root.Children.Add(bClose);

        win.Content = root;
        win.ShowDialog();
    }

    private static void OpenUrl(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }
}
