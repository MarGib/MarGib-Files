using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Button = System.Windows.Controls.Button;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Services;

/// <summary>
/// Split-pane, searchable Help Center modeled directly after the macOS NCHelp manual:
/// left topic sidebar + live search, right reading pane with styled keyboard keycaps,
/// accented tip callout blocks, and clickable author/project links.
/// </summary>
public static class HelpService
{
    private sealed class HelpTopic
    {
        public string Id { get; set; } = "";
        public string Icon { get; set; } = "";
        public string Title { get; set; } = "";
        public string Intro { get; set; } = "";
        public string[] Bullets { get; set; } = Array.Empty<string>();
        public string? Tip { get; set; }
        public (string Keys, string Desc)[] Shortcuts { get; set; } = Array.Empty<(string, string)>();
        public bool ShowLinks { get; set; }
    }

    public static void ShowUserGuide(Window owner, Action? onCheckUpdates = null)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var bgPopup = (System.Windows.Media.Brush)owner.FindResource("BgPopup");
        var bgCard = (System.Windows.Media.Brush)owner.FindResource("BgCard");
        var bgInput = (System.Windows.Media.Brush)owner.FindResource("BgInput");
        var border = (System.Windows.Media.Brush)owner.FindResource("BorderSubtle");
        var textPri = (System.Windows.Media.Brush)owner.FindResource("TextPrimary");
        var textSec = (System.Windows.Media.Brush)owner.FindResource("TextSecondary");
        var accent = (System.Windows.Media.Brush)owner.FindResource("AccentBlue");

        var topics = BuildTopics(pl);

        var win = new Window
        {
            Title = UiStrings.Pick(
                "MarGib Files Help",
                "Pomoc — MarGib Files",
                "MarGib Files Hilfe",
                "Aide MarGib Files",
                "Aiuto MarGib Files",
                "Ayuda de MarGib Files"),
            Width = 980, Height = 680,
            MinWidth = 720, MinHeight = 480,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            Background = bgPopup,
            Foreground = textPri,
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(245) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // ── LEFT SIDEBAR (Search + Topics) ──
        var sideBorder = new Border { Background = bgCard, Padding = new Thickness(10, 12, 10, 12) };
        var sideDock = new DockPanel();

        var sideTitle = new TextBlock
        {
            Text = "📘 MarGib Files",
            FontSize = 14, FontWeight = FontWeights.Bold, Foreground = textPri,
            Margin = new Thickness(4, 0, 4, 10)
        };
        DockPanel.SetDock(sideTitle, Dock.Top);
        sideDock.Children.Add(sideTitle);

        var searchWrap = new Border
        {
            Background = bgInput, BorderBrush = border, BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(7), Padding = new Thickness(8, 5, 6, 5),
            Margin = new Thickness(0, 0, 0, 10)
        };
        var searchDock = new DockPanel();
        var btnClear = new Button
        {
            Content = "✕", Background = System.Windows.Media.Brushes.Transparent,
            BorderThickness = new Thickness(0), Foreground = textSec,
            FontSize = 10, Cursor = System.Windows.Input.Cursors.Hand,
            Visibility = Visibility.Collapsed, Padding = new Thickness(4, 0, 2, 0)
        };
        DockPanel.SetDock(btnClear, Dock.Right);
        searchDock.Children.Add(btnClear);

        var searchIcon = new TextBlock { Text = "🔍 ", FontSize = 11, Foreground = textSec, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(searchIcon, Dock.Left);
        searchDock.Children.Add(searchIcon);

        var txtSearch = new System.Windows.Controls.TextBox
        {
            Background = System.Windows.Media.Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Foreground = textPri, CaretBrush = textPri,
            FontSize = 12, VerticalAlignment = VerticalAlignment.Center,
            ToolTip = UiStrings.Pick("Search help topics & shortcuts", "Szukaj w tematach i skrótach", "Hilfe durchsuchen", "Rechercher dans l’aide", "Cerca nella guida", "Buscar en la ayuda")
        };
        searchDock.Children.Add(txtSearch);
        searchWrap.Child = searchDock;
        DockPanel.SetDock(searchWrap, Dock.Top);
        sideDock.Children.Add(searchWrap);

        var tocList = new StackPanel();
        var tocScroll = new ScrollViewer { Content = tocList, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        sideDock.Children.Add(tocScroll);
        sideBorder.Child = sideDock;
        Grid.SetColumn(sideBorder, 0);
        root.Children.Add(sideBorder);

        var sep = new Border { Background = border };
        Grid.SetColumn(sep, 1);
        root.Children.Add(sep);

        // ── RIGHT READING PANE ──
        var rightDock = new DockPanel { Margin = new Thickness(0) };

        var bottomBar = new Border
        {
            BorderBrush = border, BorderThickness = new Thickness(0, 1, 0, 0),
            Background = bgCard, Padding = new Thickness(20, 10, 20, 10)
        };
        var footerDock = new DockPanel();
        string onlineUrl = pl
            ? "https://github.com/MarGib/MarGib-Files/blob/main/docs/guide.pl.md"
            : "https://github.com/MarGib/MarGib-Files/blob/main/docs/guide.md";
        var bOnline = new Button { Content = UiStrings.DocsOnline, Style = (Style)owner.FindResource("ActionButton"), Padding = new Thickness(12, 5, 12, 5), Margin = new Thickness(0, 0, 8, 0) };
        bOnline.Click += (_, _) => OpenUrl(onlineUrl);
        DockPanel.SetDock(bOnline, Dock.Left);
        footerDock.Children.Add(bOnline);

        if (onCheckUpdates != null)
        {
            var bCheckUpd = new Button
            {
                Content = UiStrings.Pick("⬆ Check for Updates", "⬆ Sprawdź aktualizacje", "⬆ Nach Updates suchen", "⬆ Vérifier les mises à jour", "⬆ Controlla aggiornamenti", "⬆ Buscar actualizaciones"),
                Style = (Style)owner.FindResource("ActionButton"),
                Padding = new Thickness(12, 5, 12, 5)
            };
            bCheckUpd.Click += (_, _) => { win.Close(); onCheckUpdates(); };
            DockPanel.SetDock(bCheckUpd, Dock.Left);
            footerDock.Children.Add(bCheckUpd);
        }

        var bClose = new Button { Content = UiStrings.Close, IsCancel = true, Style = (Style)owner.FindResource("PrimaryButton"), Padding = new Thickness(18, 5, 18, 5), HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        bClose.Click += (_, _) => win.Close();
        footerDock.Children.Add(bClose);
        bottomBar.Child = footerDock;
        DockPanel.SetDock(bottomBar, Dock.Bottom);
        rightDock.Children.Add(bottomBar);

        var readingHost = new StackPanel { MaxWidth = 720, Margin = new Thickness(32, 24, 32, 28), HorizontalAlignment = System.Windows.HorizontalAlignment.Stretch };
        var readingScroll = new ScrollViewer { Content = readingHost, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        rightDock.Children.Add(readingScroll);

        Grid.SetColumn(rightDock, 2);
        root.Children.Add(rightDock);

        HelpTopic selected = topics[0];
        var tocButtons = new Dictionary<string, Button>();

        UIElement MakeKeycap(string keyText)
        {
            var outerKey = new Border
            {
                Background = bgInput,
                BorderBrush = border,
                BorderThickness = new Thickness(1, 1, 1, 2.5),
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(7, 2, 7, 2),
                Margin = new Thickness(0, 0, 4, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            outerKey.Child = new TextBlock
            {
                Text = keyText,
                FontSize = 11, FontWeight = FontWeights.SemiBold,
                FontFamily = new System.Windows.Media.FontFamily("Consolas, Segoe UI"),
                Foreground = textPri
            };
            return outerKey;
        }

        void RenderTip(string tip)
        {
            var tipBox = new Border
            {
                Background = bgCard,
                BorderBrush = accent,
                BorderThickness = new Thickness(4, 0, 0, 0),
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(14, 10, 14, 10),
                Margin = new Thickness(0, 10, 0, 12)
            };
            tipBox.Child = new TextBlock
            {
                Text = tip, FontSize = 12, Foreground = textPri,
                TextWrapping = TextWrapping.Wrap, LineHeight = 19
            };
            readingHost.Children.Add(tipBox);
        }

        void RenderTopic(HelpTopic t, bool isSearchResult = false)
        {
            if (!isSearchResult) readingHost.Children.Clear();

            var hdrRow = new StackPanel { Margin = new Thickness(0, isSearchResult ? 12 : 0, 0, 8) };
            hdrRow.Children.Add(new TextBlock
            {
                Text = $"{t.Icon}  {t.Title}",
                FontSize = isSearchResult ? 17 : 22, FontWeight = FontWeights.Bold,
                Foreground = textPri
            });
            if (!string.IsNullOrEmpty(t.Intro))
                hdrRow.Children.Add(new TextBlock
                {
                    Text = t.Intro, FontSize = 13, Foreground = textSec,
                    TextWrapping = TextWrapping.Wrap, LineHeight = 20,
                    Margin = new Thickness(0, 6, 0, 8)
                });
            readingHost.Children.Add(hdrRow);

            foreach (var b in t.Bullets)
            {
                var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
                var dot = new TextBlock { Text = "•  ", FontSize = 13, FontWeight = FontWeights.Bold, Foreground = accent };
                DockPanel.SetDock(dot, Dock.Left);
                row.Children.Add(dot);
                row.Children.Add(new TextBlock { Text = b, FontSize = 12.5, Foreground = textPri, TextWrapping = TextWrapping.Wrap, LineHeight = 19 });
                readingHost.Children.Add(row);
            }

            if (t.Shortcuts.Length > 0)
            {
                var tbl = new StackPanel { Margin = new Thickness(0, 10, 0, 6) };
                foreach (var (keys, desc) in t.Shortcuts)
                {
                    var card = new Border
                    {
                        Background = bgCard, BorderBrush = border, BorderThickness = new Thickness(1),
                        CornerRadius = new CornerRadius(6), Padding = new Thickness(10, 6, 10, 6),
                        Margin = new Thickness(0, 0, 0, 5)
                    };
                    var dock = new DockPanel();
                    var keysWrap = new WrapPanel { MinWidth = 175, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0) };
                    foreach (var part in keys.Split(new[] { " / " }, StringSplitOptions.None))
                        keysWrap.Children.Add(MakeKeycap(part.Trim()));
                    DockPanel.SetDock(keysWrap, Dock.Left);
                    dock.Children.Add(keysWrap);
                    dock.Children.Add(new TextBlock { Text = desc, FontSize = 12.5, Foreground = textPri, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap });
                    card.Child = dock;
                    tbl.Children.Add(card);
                }
                readingHost.Children.Add(tbl);
            }

            if (!string.IsNullOrEmpty(t.Tip)) RenderTip(t.Tip!);

            if (t.ShowLinks)
            {
                var card = new Border
                {
                    Background = bgCard, BorderBrush = border, BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(8), Padding = new Thickness(16, 14, 16, 14),
                    Margin = new Thickness(0, 12, 0, 4)
                };
                var sp = new StackPanel();
                sp.Children.Add(new TextBlock { Text = "Mariusz Gibki (MarGib)", FontSize = 14, FontWeight = FontWeights.Bold, Foreground = textPri, Margin = new Thickness(0, 0, 0, 8) });

                void AddLink(string icon, string label, string url)
                {
                    var tb = new TextBlock { FontSize = 12.5, Margin = new Thickness(0, 3, 0, 3) };
                    tb.Inlines.Add(new Run($"{icon}  {label}: ") { Foreground = textSec });
                    var hl = new Hyperlink(new Run(url)) { Foreground = accent, TextDecorations = TextDecorations.Underline, Cursor = System.Windows.Input.Cursors.Hand };
                    hl.Click += (_, _) => OpenUrl(url);
                    tb.Inlines.Add(hl);
                    sp.Children.Add(tb);
                }
                AddLink("📝", "Blog", "https://margib.blogspot.com");
                AddLink("💻", "GitHub", "https://github.com/MarGib/MarGib-Files");
                AddLink("🔗", "LinkedIn", "https://www.linkedin.com/in/mariuszgibki");
                AddLink("📄", UiStrings.Pick("License", "Licencja", "Lizenz", "Licence", "Licenza", "Licencia"), "https://github.com/MarGib/MarGib-Files/blob/main/LICENSE");
                card.Child = sp;
                readingHost.Children.Add(card);
            }

            if (!isSearchResult) readingScroll.ScrollToTop();
        }

        var bgBadge = (System.Windows.Media.Brush)owner.FindResource("BgBadge");

        void HighlightToc(string activeId)
        {
            foreach (var kv in tocButtons)
            {
                bool active = kv.Key == activeId;
                kv.Value.Background = active ? bgBadge : System.Windows.Media.Brushes.Transparent;
                kv.Value.Foreground = active ? accent : textPri;
                kv.Value.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                kv.Value.BorderBrush = active ? accent : System.Windows.Media.Brushes.Transparent;
            }
        }

        // Custom flat ControlTemplate so WPF's default bright Aero hover brush never washes out text in Dark Mode.
        var tocTemplate = new ControlTemplate(typeof(Button));
        var bdFactory = new FrameworkElementFactory(typeof(Border), "bd");
        bdFactory.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Button.BackgroundProperty));
        bdFactory.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
        bdFactory.SetValue(Border.BorderThicknessProperty, new Thickness(3, 0, 0, 0));
        bdFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
        bdFactory.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));
        var cpFactory = new FrameworkElementFactory(typeof(ContentPresenter));
        cpFactory.SetValue(ContentPresenter.HorizontalAlignmentProperty, System.Windows.HorizontalAlignment.Left);
        cpFactory.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        bdFactory.AppendChild(cpFactory);
        tocTemplate.VisualTree = bdFactory;
        var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
        hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, bgInput, "bd"));
        tocTemplate.Triggers.Add(hoverTrigger);

        foreach (var t in topics)
        {
            var topicRef = t;
            var btn = new Button
            {
                Content = $"{t.Icon}  {t.Title}",
                Template = tocTemplate,
                Background = System.Windows.Media.Brushes.Transparent,
                BorderBrush = System.Windows.Media.Brushes.Transparent,
                Foreground = textPri,
                HorizontalContentAlignment = System.Windows.HorizontalAlignment.Left,
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 1, 0, 1),
                FontSize = 12,
                Cursor = System.Windows.Input.Cursors.Hand
            };
            btn.Click += (_, _) =>
            {
                txtSearch.Text = "";
                selected = topicRef;
                HighlightToc(topicRef.Id);
                RenderTopic(topicRef);
            };
            tocButtons[t.Id] = btn;
            tocList.Children.Add(btn);
        }

        txtSearch.TextChanged += (_, _) =>
        {
            string q = txtSearch.Text.Trim();
            btnClear.Visibility = q.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (q.Length == 0)
            {
                HighlightToc(selected.Id);
                RenderTopic(selected);
                return;
            }
            var hits = topics.Where(t =>
                t.Title.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0 ||
                t.Intro.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0 ||
                t.Bullets.Any(b => b.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0) ||
                t.Shortcuts.Any(s => s.Keys.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0 || s.Desc.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0)
            ).ToList();

            HighlightToc("");
            readingHost.Children.Clear();
            readingHost.Children.Add(new TextBlock
            {
                Text = $"{UiStrings.Pick("Search results for", "Wyniki wyszukiwania dla", "Suchergebnisse für", "Résultats pour", "Risultati per", "Resultados para")} “{q}” ({hits.Count})",
                FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = textSec,
                Margin = new Thickness(0, 0, 0, 8)
            });
            if (hits.Count == 0)
                readingHost.Children.Add(new TextBlock { Text = UiStrings.Pick("No matching help topics found.", "Brak pasujących tematów w instrukcji.", "Keine Treffer.", "Aucun résultat.", "Nessun risultato.", "Sin resultados."), FontSize = 13, Foreground = textSec, Margin = new Thickness(0, 12, 0, 0) });
            else
                foreach (var h in hits) RenderTopic(h, isSearchResult: true);
            readingScroll.ScrollToTop();
        };

        btnClear.Click += (_, _) => { txtSearch.Text = ""; txtSearch.Focus(); };
        win.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control) { txtSearch.Focus(); txtSearch.SelectAll(); e.Handled = true; }
            else if (e.Key == Key.Escape && txtSearch.Text.Length > 0) { txtSearch.Text = ""; e.Handled = true; }
        };

        HighlightToc(selected.Id);
        RenderTopic(selected);
        win.Content = root;
        win.ShowDialog();
    }

    private static List<HelpTopic> BuildTopics(bool pl)
    {
        if (pl)
        {
            return new List<HelpTopic>
            {
                new()
                {
                    Id = "overview", Icon = "🏠", Title = "Układ interfejsu",
                    Intro = "MarGib Files to mały, szybki, natywny menedżer plików z dwoma panelami, wspólnym paskiem bocznym i gotowym zestawem narzędzi — bez instalatora i zewnętrznych bibliotek.",
                    Bullets = new[]
                    {
                        "Pasek boczny (Ctrl+Shift+L) — Miejsca (Pulpit, Pobrane, Dokumenty, Obrazy, Muzyka, Wideo, Dom), Chmura (OneDrive, Google Drive, Dropbox, iCloud), Dyski (z ilością wolnego miejsca) i Narzędzia.",
                        "Dwa panele (Lewy i Prawy) z kartami, historią Wstecz/Dalej, klikalną ścieżką (breadcrumbs) i paskiem szybkiego filtrowania.",
                        "Boczny podgląd na żywo (Ctrl+Q) — natychmiast pokazuje treść zaznaczonego pliku bez otwierania nowego okna.",
                        "Wiersz poleceń (>_) pod panelami — szybkie wykonywanie komend w aktywnym katalogu."
                    },
                    Tip = "Wskazówka: Kliknięcie na miejscu lub dysku otwiera go w aktywnym panelu, a Alt+klik od razu w drugim panelu!"
                },
                new()
                {
                    Id = "shortcuts", Icon = "⌨", Title = "Skróty klawiaturowe",
                    Intro = "Program został zaprojektowany tak, aby był równie wygodny myszką, jak i samą klawiaturą.",
                    Shortcuts = new[]
                    {
                        ("Enter", "Otwórz folder / uruchom plik"),
                        ("Backspace", "Katalog wyżej (zaznacza opuszczony folder)"),
                        ("Tab", "Przełącz aktywny panel (Lewy ↔ Prawy)"),
                        ("Insert", "Zaznacz plik i przejdź wiersz niżej"),
                        ("Space / F3", "Quick Look (zdjęcia, PDF, tekst, audio, wideo)"),
                        ("F1", "Otwórz to okno pomocy"),
                        ("F2", "Zmień nazwę"),
                        ("F4 / Shift+F4", "Edytuj plik / utwórz nowy plik"),
                        ("F5 / F6", "Kopiuj / przenieś w tle do drugiego panelu"),
                        ("F7", "Nowy folder (fokus zostaje na nowym folderze)"),
                        ("F8 / Delete", "Do Kosza (Shift+Del: trwałe usunięcie)"),
                        ("Ctrl+Z / Ctrl+Shift+Z", "Cofnij / Ponów operację na plikach"),
                        ("Ctrl+B", "Widok płaski (wszystkie pliki z podfolderów)"),
                        ("Ctrl+F", "Filtr w panelu (pisanie liter też filtruje; Esc czyści)"),
                        ("Ctrl+Shift+F", "Wyszukiwarka plików (z Wyślij do panelu)"),
                        ("Ctrl+Shift+I", "Import zdjęć i filmów z telefonu / karty SD"),
                        ("Ctrl+Shift+L", "Pokaż / ukryj pasek boczny"),
                        ("Ctrl+Q", "Pokaż / ukryj podgląd na żywo"),
                        ("Ctrl+H", "Pokaż / ukryj pliki ukryte"),
                        ("Ctrl+D", "Duplikuj zaznaczony plik"),
                        ("Ctrl+T / Ctrl+W", "Nowa karta / zamknij kartę"),
                        ("Alt+← / Alt+→", "Wstecz / Dalej w historii panelu"),
                        ("+ / *", "Zaznacz według wzorca / odwróć zaznaczenie")
                    }
                },
                new()
                {
                    Id = "ops", Icon = "⇄", Title = "Transfery, Cofnij i konflikty",
                    Intro = "Wszystkie operacje kopiowania i przenoszenia działają w tle, nie blokując pracy.",
                    Bullets = new[]
                    {
                        "Kolejka transferów pokazuje prędkość (MB/s), liczbę plików (gotowe/razem), ETA, pauzę/wznawianie i anulowanie.",
                        "Blokada usypiania: Windows nie uśnie podczas długiego kopiowania.",
                        "Kolejkowanie nośników USB i sieciowych: równoległe zadania na tym samym wolnym dysku czekają w kolejce.",
                        "Okno konfliktów „obok siebie”: pokazuje źródło i cel (rozmiar + data, wyróżnia nowszy) z 4 wyborami: Zastąp (stary do Kosza), Zachowaj oba, Zastąp starsze, Pomiń (+ Zastosuj do wszystkich).",
                        "Cofnij / Ponów (Ctrl+Z / Ctrl+Shift+Z) pamięta same ścieżki — zero duplikowania plików."
                    }
                },
                new()
                {
                    Id = "media", Icon = "🎬", Title = "Quick Look, audio i wideo",
                    Intro = "Szybki podgląd pod spacją obsługuje obrazy, PDF, tekst, foldery, muzykę i filmy.",
                    Bullets = new[]
                    {
                        "Natywny silnik Media Foundation odtwarza nagrania .mov / .m4v / .3gp (HEVC/hvc1 z iPhone’a) oraz pliki ze znakami macOS na pendrivach exFAT (np. U+F028).",
                        "Automatyczne obracanie filmów z telefonu (MP4/MOV tkhd); ręczny obrót: R / Shift+R lub przycisk ↻.",
                        "Napisy .srt / .vtt wykrywane automatycznie w tym samym katalogu (przycisk CC / klawisz C).",
                        "Odtwarzacz audio z 56-słupkowym tęczowym analizatorem FFT (WASAPI) i przełączaniem na oscyloskop liniowy."
                    },
                    Shortcuts = new[]
                    {
                        ("Space / P / K", "Play / Pause wideo i audio"),
                        ("← / →", "Skok ±10 s (Shift: ±60 s)"),
                        ("F / ⛶", "Pełny ekran (górny pasek z ✕ zawsze widoczny)"),
                        ("R / Shift+R", "Obrót wideo o 90°"),
                        ("C", "Pokaż / ukryj napisy")
                    }
                },
                new()
                {
                    Id = "usb", Icon = "💾", Title = "Pendrive’y USB i import zdjęć",
                    Intro = "Podłączone nośniki wymienne i karty SD pojawiają się automatycznie.",
                    Bullets = new[]
                    {
                        "Wykrywanie na żywo (WM_DEVICECHANGE): po podłączeniu lub odłączeniu pendrive’a od razu aktualizuje się pasek boczny i paski dysków z powiadomieniem.",
                        "Bezpieczne wysuwanie jednym kliknięciem: przycisk ⏏ obok każdego dysku wymiennego w pasku bocznym.",
                        "Odporny import zdjęć (Ctrl+Shift+I): wykrywa DCIM, wznawia przerwane kopiowanie przez pliki .part, pomija już skopiowane pliki o tym samym rozmiarze i opcjonalnie sortuje do folderów YYYY-MM."
                    }
                },
                new()
                {
                    Id = "tools", Icon = "🧰", Title = "Narzędzia i sieć",
                    Intro = "Wbudowany zestaw narzędzi bez instalowania dodatkowych programów.",
                    Bullets = new[]
                    {
                        "Szukaj (Ctrl+Shift+F) + Wyślij do panelu, Porównaj panele, Synchronizuj foldery, Auto-Sync (60 s), Diff plików tekstowych, Duplikaty (L+R).",
                        "Masowa zmiana nazw z licznikiem, podglądem i usuwaniem polskich znaków.",
                        "Sumy kontrolne SHA-256 / MD5, manifesty .sha256, metadane / EXIF, archiwa ZIP (z ochroną Zip-Slip i przeglądaniem wnętrza).",
                        "Szyfrowanie AES-256 (.ncenc — wspólny format z macOS!), dzielenie i łączenie plików (.001), eksport listy (CSV/MD/TXT), makra i etykiety kolorów.",
                        "Sieć: FTP/FTPS, natywne SFTP (wbudowany BSD OpenSSH) i udziały SMB/NAS (\\\\server\\share)."
                    }
                },
                new()
                {
                    Id = "author", Icon = "👤", Title = "Autor, linki i aktualizacje",
                    Intro = $"MarGib Files v{UpdateService.CurrentVersion} • Licencja GPL-3.0 • 100% za darmo i open source • Zero płatnych bibliotek.",
                    Bullets = new[]
                    {
                        "Aplikacja automatycznie sprawdza przy starcie dostępność nowej wersji na GitHubie (Pomoc → Sprawdź aktualizacje...).",
                        "Aktualizacja pobiera nowy plik .exe, weryfikuje nagłówek PE (MZ), zapisuje ustawienia, podmienia plik w miejscu i uruchamia ponownie."
                    },
                    ShowLinks = true
                }
            };
        }

        return new List<HelpTopic>
        {
            new()
            {
                Id = "overview", Icon = "🏠", Title = "Interface Layout",
                Intro = "MarGib Files is a small, fast, native dual-pane file manager with a shared sidebar and built-in tools — zero installer, zero external libraries.",
                Bullets = new[]
                {
                    "Left Sidebar (Ctrl+Shift+L) — Places (Desktop, Downloads, Documents, Pictures, Music, Videos, Home), Cloud (OneDrive, Google Drive, Dropbox, iCloud), Drives (with free space), and Tools.",
                    "Dual independent panels with tabs, Back/Forward history, clickable breadcrumbs, and instant filter.",
                    "Live inline preview pane (Ctrl+Q) shows the selected file immediately.",
                    "Command bar (>_) below the panels runs commands in the active folder."
                },
                Tip = "Tip: Click opens a place/drive in the active panel; Alt+click opens it directly in the opposite panel!"
            },
            new()
            {
                Id = "shortcuts", Icon = "⌨", Title = "Keyboard Shortcuts",
                Intro = "Designed to be equally fast with keyboard and mouse.",
                Shortcuts = new[]
                {
                    ("Enter", "Open folder / launch file"),
                    ("Backspace", "Parent folder (re-selects the folder you left)"),
                    ("Tab", "Switch active panel (Left ↔ Right)"),
                    ("Insert", "Toggle selection & move down"),
                    ("Space / F3", "Quick Look (images, PDF, text, audio, video)"),
                    ("F1", "Open this Help window"),
                    ("F2", "Rename item"),
                    ("F4 / Shift+F4", "Edit file / create new file"),
                    ("F5 / F6", "Copy / move in background to opposite panel"),
                    ("F7", "New folder (focus stays on the new folder)"),
                    ("F8 / Delete", "Move to Recycle Bin (Shift+Del: permanent)"),
                    ("Ctrl+Z / Ctrl+Shift+Z", "Undo / Redo file operation"),
                    ("Ctrl+B", "Flat view (all files in subfolders)"),
                    ("Ctrl+F", "Focus panel filter (typing letters also filters; Esc clears)"),
                    ("Ctrl+Shift+F", "Recursive file search (with Feed to Panel)"),
                    ("Ctrl+Shift+I", "Resilient photo & video import"),
                    ("Ctrl+Shift+L", "Toggle sidebar"),
                    ("Ctrl+Q", "Toggle live inline preview pane"),
                    ("Ctrl+H", "Toggle hidden files"),
                    ("Ctrl+D", "Duplicate selected file"),
                    ("Ctrl+T / Ctrl+W", "New tab / close tab"),
                    ("Alt+← / Alt+→", "Back / Forward history"),
                    ("+ / *", "Select by pattern / invert selection")
                }
            },
            new()
            {
                Id = "ops", Icon = "⇄", Title = "Transfers, Undo & Conflicts",
                Intro = "Copy and move jobs run smoothly in the background without freezing the UI.",
                Bullets = new[]
                {
                    "Background queue shows speed (MB/s), file count (done/total), ETA, pause/resume, and cancel.",
                    "Sleep guard keeps Windows awake until transfers complete.",
                    "Per-drive queue serializes jobs on removable/network drives.",
                    "Side-by-side Conflict dialog compares source & destination: Replace (old to Recycle Bin), Keep both, Replace older, Skip (+ Apply to all).",
                    "Undo / Redo (Ctrl+Z / Ctrl+Shift+Z) keeps paths only — zero duplicate file copies."
                }
            },
            new()
            {
                Id = "media", Icon = "🎬", Title = "Quick Look, Audio & Video",
                Intro = "Instant Spacebar preview for images, PDF, text, folders, audio, and video.",
                Bullets = new[]
                {
                    "Native Media Foundation engine plays .mov / .m4v / .3gp (iPhone HEVC/hvc1) and macOS exFAT paths (such as U+F028).",
                    "Auto-rotation for phone videos (MP4/MOV tkhd) plus manual rotate (R / Shift+R / ↻).",
                    "Subtitles (.srt / .vtt) auto-detected in the same folder (CC button / C key).",
                    "Audio player features a live 56-bar rainbow FFT spectrum analyzer (WASAPI) and linear waveform mode."
                },
                Shortcuts = new[]
                {
                    ("Space / P / K", "Play / Pause video & audio"),
                    ("← / →", "Seek ±10 s (Shift: ±60 s)"),
                    ("F / ⛶", "Fullscreen (top bar with ✕ stays visible)"),
                    ("R / Shift+R", "Rotate video 90°"),
                    ("C", "Toggle subtitles")
                }
            },
            new()
            {
                Id = "usb", Icon = "💾", Title = "USB Drives & Photo Import",
                Intro = "Removable drives and SD cards appear automatically.",
                Bullets = new[]
                {
                    "Live hotplug detection (WM_DEVICECHANGE) updates Sidebar & Drive Bars immediately with toast notifications.",
                    "One-click Safe Eject (⏏) button beside every removable drive in the Sidebar.",
                    "Resilient Photo Import (Ctrl+Shift+I): detects DCIM, resumes via .part files, skips existing exact-size files, verifies full byte size, and optionally sorts into YYYY-MM folders."
                }
            },
            new()
            {
                Id = "tools", Icon = "🧰", Title = "Power Tools & Network",
                Intro = "Everything built in — zero extra installs.",
                Bullets = new[]
                {
                    "Search (Ctrl+Shift+F) + Feed to Panel, Compare Panels, Sync Directories, Auto-Sync (60s), Text Diff, Duplicate Finder (L+R), Multi-Rename.",
                    "SHA-256/MD5 checksums, .sha256 manifests, Metadata/EXIF, ZIP (Zip-Slip protection & inner browser).",
                    "AES-256 encryption (.ncenc — cross-platform with macOS), Split/Join (.001), Export File List (CSV/MD/TXT), Custom Macros, and Color Tags.",
                    "Network: FTP/FTPS, native BSD OpenSSH SFTP, and SMB/NAS shares (\\\\server\\share)."
                }
            },
            new()
            {
                Id = "author", Icon = "👤", Title = "Author, Links & Updates",
                Intro = $"MarGib Files v{UpdateService.CurrentVersion} • GPL-3.0 License • 100% free & open source • Zero paid libraries.",
                Bullets = new[]
                {
                    "Checks GitHub Releases silently at startup (Help → Check for updates...).",
                    "Downloads, verifies PE header (MZ), saves settings, swaps the .exe in place, and restarts automatically."
                },
                ShowLinks = true
            }
        };
    }

    public static void ShowAbout(Window owner)
    {
        var bgPopup = (System.Windows.Media.Brush)owner.FindResource("BgPopup");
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
            Background = bgPopup,
            Foreground = textPri,
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new StackPanel { Margin = new Thickness(22) };
        root.Children.Add(new TextBlock { Text = $"MarGib Files v{UpdateService.CurrentVersion}", FontSize = 20, FontWeight = FontWeights.Bold, Foreground = textPri });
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
            Text = UiStrings.Pick("Author: Mariusz Gibki (MarGib)", "Autor: Mariusz Gibki (MarGib)", "Autor: Mariusz Gibki (MarGib)", "Auteur : Mariusz Gibki (MarGib)", "Autore: Mariusz Gibki (MarGib)", "Autor: Mariusz Gibki (MarGib)"),
            FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = textPri,
            Margin = new Thickness(0, 0, 0, 10)
        });

        void AddLinkRow(string icon, string label, string url)
        {
            var tb = new TextBlock { FontSize = 12.5, Margin = new Thickness(0, 3, 0, 3) };
            tb.Inlines.Add(new Run($"{icon}  {label}: ") { Foreground = textSec });
            var link = new Hyperlink(new Run(url)) { Foreground = accent, TextDecorations = TextDecorations.Underline, Cursor = System.Windows.Input.Cursors.Hand };
            link.Click += (_, _) => OpenUrl(url);
            tb.Inlines.Add(link);
            info.Children.Add(tb);
        }

        AddLinkRow("📝", "Blog", "https://margib.blogspot.com");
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
            Content = UiStrings.Close, IsCancel = true, IsDefault = true,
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
