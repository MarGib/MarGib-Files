using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using MenuItem = System.Windows.Controls.MenuItem;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles;

/// <summary>
/// Every command of the program in one table. Menus, context menus, toolbar tips, the row of function
/// keys, the keyboard and the manual are all made from it, so a name or a shortcut is changed in one place.
/// </summary>
public partial class MainWindow
{
    public sealed class Command
    {
        public string Id = "";
        public Func<string> Title = () => "";
        /// <summary>The first one is shown in menus, the others work as well.</summary>
        public string[] AllKeys = Array.Empty<string>();
        public string KeyText => AllKeys.Length > 0 ? AllKeys[0] : "";
        internal (Key Key, ModifierKeys Modifiers)[] Gestures = Array.Empty<(Key, ModifierKeys)>();
        public Func<Task> Run = () => Task.CompletedTask;
        public Func<bool>? IsOn;
        /// <summary>Null for a command that always works.</summary>
        public Func<bool>? CanRun;
        /// <summary>The same keys mean something else while a text is being typed.</summary>
        public bool NotWhileTyping;
    }

    private readonly Dictionary<string, Command> _commands = new();

    /// <summary>For the manual, which lists commands with their current names and keys.</summary>
    public Command? FindCommand(string id) => _commands.TryGetValue(id, out var c) ? c : null;

    private void Add(string id, string title, string keys, Action run, Func<bool>? isOn = null, bool notWhileTyping = false) =>
        Add(id, () => T(title), keys, () => { run(); return Task.CompletedTask; }, isOn, notWhileTyping);

    private void Add(string id, string title, string keys, Func<Task> run, bool notWhileTyping = false) =>
        Add(id, () => T(title), keys, run, null, notWhileTyping);

    private void Add(string id, Func<string> title, string keys, Func<Task> run, Func<bool>? isOn = null, bool notWhileTyping = false)
    {
        var all = keys.Length == 0 ? Array.Empty<string>() : keys.Split(' ');
        _commands[id] = new Command
        {
            Id = id, Title = title, Run = run, IsOn = isOn, NotWhileTyping = notWhileTyping,
            AllKeys = all, Gestures = all.Select(ParseKeys).ToArray()
        };
    }

    private static (Key Key, ModifierKeys Modifiers) ParseKeys(string text)
    {
        var mods = ModifierKeys.None;
        string key = "";
        foreach (string part in text.Split('+'))
            switch (part)
            {
                case "Ctrl": mods |= ModifierKeys.Control; break;
                case "Shift": mods |= ModifierKeys.Shift; break;
                case "Alt": mods |= ModifierKeys.Alt; break;
                default: key = part; break;
            }
        var k = key switch
        {
            "Backspace" => Key.Back, "Del" => Key.Delete, "," => Key.OemComma, "=" => Key.OemPlus, "←" => Key.Left, "→" => Key.Right, "↑" => Key.Up,
            _ => (Key)Enum.Parse(typeof(Key), key)
        };
        return (k, mods);
    }

    /// <summary>Names of keys as they are written on keyboards of the current language.</summary>
    public static string ShowKeys(string keys) => keys.Replace("Space", T("Space|key")).Replace("Ctrl", CurrentCode == "de" ? "Strg" : "Ctrl").Replace("Shift", CurrentCode == "de" ? "Umschalt" : "Shift").Replace("Del", CurrentCode switch { "de" => "Entf", "fr" => "Suppr", "it" => "Canc", "es" => "Supr", _ => "Del" });

    private void DefineCommands()
    {
        RoutedEventArgs none = new();

        // File
        Add("newTab", "New Tab", "Ctrl+T", () => AddTabAsync(_leftActive));
        Add("newFolder", "New Folder…", "F7 Ctrl+Shift+N", () => BtnF7MkDir_Click(this, none));
        Add("newFile", "New File…", "Shift+F4", NewFileAsync);
        Add("openSelected", "Open", "Ctrl+O", () => OpenSelectedAsync(_leftActive));
        Add("quickLook", "Quick Look", "Space", () => BtnQuickLook_Click(this, none), notWhileTyping: true);
        Add("view", "View", "F3", () => BtnQuickLook_Click(this, none));
        Add("edit", "Edit Text", "F4", () => BtnF4Edit_Click(this, none));
        Add("copyToOther", "Copy to Other Panel", "F5", () => StartTransferAsync(false));
        Add("moveToOther", "Move to Other Panel", "F6", () => StartTransferAsync(true));
        Add("rename", "Rename…", "F2", () => BtnF2Rename_Click(this, none));
        Add("duplicate", "Duplicate", "Ctrl+D", () => BtnDuplicateHere_Click(this, none));
        Add("pack", "Pack to ZIP…", "", () => BtnPackZip_Click(this, none));
        Add("unpack", "Unpack", "", () => BtnUnpackZip_Click(this, none));
        Add("browseArchive", "Browse Inside ZIP…", "", () => BtnBrowseZip_Click(this, none));
        Add("splitFile", "Split File…", "", () => BtnSplit_Click(this, none));
        Add("joinFiles", "Join Parts (.001)", "", () => BtnJoin_Click(this, none));
        Add("encrypt", "Encrypt AES-256 (.mgenc)…", "", () => BtnEncrypt_Click(this, none));
        Add("decrypt", "Decrypt (.mgenc)…", "", () => BtnDecrypt_Click(this, none));
        Add("checksums", "Checksums (SHA-256, MD5)…", "", () => BtnHash_Click(this, none));
        Add("createManifest", "Create .sha256 Manifest", "", () => BtnShaCreate_Click(this, none));
        Add("verifyManifest", "Verify .sha256 Manifest", "", () => BtnShaVerify_Click(this, none));
        Add("metadata", "Metadata and EXIF…", "Ctrl+I", () => BtnMetadata_Click(this, none));
        Add("exportList", "Export File List…", "", () => BtnExportList_Click(this, none));
        Add("revealInFinder", "Show in Explorer", "", () => MiReveal_Click(this, none));
        Add("moveToTrash", "Move to Recycle Bin", "F8 Del", () => DeleteAsync(false), notWhileTyping: true);
        Add("deleteForever", "Delete Permanently…", "Shift+F8 Shift+Del", () => DeleteAsync(true), notWhileTyping: true);
        Add("settings", "Settings…", "Ctrl+,", ShowSettings);
        Add("closeTab", "Close Tab", "Ctrl+W", () => CloseTabAsync(_leftActive, _leftActive ? _leftTabIdx : _rightTabIdx));
        Add("performClose", "Close Window", "", Close);

        // Edit
        Add("undo", "Undo", "Ctrl+Z", () => UndoOrRedoAsync(true), notWhileTyping: true);
        Add("redo", "Redo", "Ctrl+Shift+Z Ctrl+Y", () => UndoOrRedoAsync(false), notWhileTyping: true);
        Add("cut", "Cut", "Ctrl+X", () => CopyToClipboard(true), notWhileTyping: true);
        Add("copy", "Copy", "Ctrl+C", () => CopyToClipboard(false), notWhileTyping: true);
        Add("paste", "Paste", "Ctrl+V", () => PasteFromClipboardAsync(false), notWhileTyping: true);
        Add("pasteMove", "Move Here", "Ctrl+Shift+V", () => PasteFromClipboardAsync(true), notWhileTyping: true);
        Add("copyPath", "Copy Path", "Ctrl+Shift+C", () => MiCopyPath_Click(this, none), notWhileTyping: true);
        Add("selectAll", "Select All", "Ctrl+A", () => { ActiveGrid.Focus(); ActiveGrid.SelectAll(); }, notWhileTyping: true);
        Add("selectPattern", "Select by Pattern…", "", () => SelectByPattern(true));
        Add("deselectPattern", "Deselect by Pattern…", "", () => SelectByPattern(false));
        Add("invertSelection", "Invert Selection", "", () => BtnInvertSelection_Click(this, none));
        Add("focusFilter", "Filter|command", "Ctrl+F", () => OpenFilter(_leftActive).SelectAll());

        // View
        Add("toggleSidebar", () => T(_sidebarVisible ? "Hide Sidebar" : "Show Sidebar"), "F9 Ctrl+Shift+L", Do(ToggleSidebar));
        Add("togglePreview", () => T(_showPreviewPane ? "Hide Preview" : "Show Preview"), "Ctrl+Q", Do(TogglePreview));
        Add("toggleCommandLine", () => T(_showCommandLine ? "Hide Command Line" : "Show Command Line"), "", Do(() => { _showCommandLine = !_showCommandLine; ApplyBars(); }));
        Add("toggleKeyBar", () => T(_showKeyBar ? "Hide Function Keys" : "Show Function Keys"), "", Do(() => { _showKeyBar = !_showKeyBar; ApplyBars(); }));
        Add("toggleHidden", () => T(_showHidden ? "Hide Hidden Files" : "Show Hidden Files"), "Ctrl+H", ToggleHiddenAsync);
        Add("toggleFlat", () => T("All Files in Subfolders"), "Ctrl+B", ToggleFlatAsync, () => View(_leftActive).IsFlat);
        Add("toggleDark", "Light / dark", "", () => { ThemeService.Toggle(); SavePreferences(); });
        Add("refresh", "Refresh", "Ctrl+R Ctrl+F5", () => ReloadAsync(_leftActive));
        Add("switchToolbar", () => T(_showToolbar ? "Hide Toolbar" : "Show Toolbar"), "", Do(() => { _showToolbar = !_showToolbar; ApplyBars(); }));
        Add("switchFullScreen", () => T(_fullScreen ? "Exit Full Screen" : "Enter Full Screen"), "F11", Do(ToggleFullScreen));

        // Go
        Add("goBack", "Back", "Alt+←", () => GoBackAsync(_leftActive));
        Add("goForward", "Forward", "Alt+→", () => GoForwardAsync(_leftActive));
        Add("goUp", "Parent Folder", "Backspace Alt+↑", () => GoUpAsync(_leftActive), notWhileTyping: true);
        Add("goHome", "Home", "Alt+Home", () => NavigateAsync(_leftActive, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)));
        Add("editPath", "Go to Folder…", "Ctrl+L", () => EditPath(_leftActive));
        Add("leftDisk", "Disk of the Left Panel…", "Alt+F1", () => ShowDriveMenu(true));
        Add("rightDisk", "Disk of the Right Panel…", "Alt+F2", () => ShowDriveMenu(false));
        Add("switchPanel", "Other Panel", "Tab", SwitchPanel, notWhileTyping: true);
        Add("sameFolder", "Show This Folder in the Other Panel", "Ctrl+=", () => ShowInOtherAsync(_leftActive));
        Add("swapPanels", "Swap Panels", "Ctrl+U", SwapPanelsAsync);
        Add("nextTab", "Next Tab", "Ctrl+Tab", () => StepTabAsync(1));
        Add("previousTab", "Previous Tab", "Ctrl+Shift+Tab", () => StepTabAsync(-1));

        // Commands
        Add("search", "Search Files…", "Ctrl+Shift+F", () => BtnSearch_Click(this, none));
        Add("photosFromPhone", "Photos from a Phone…", "Ctrl+Shift+I", () => BtnPhotoImport_Click(this, none));
        Add("multiRename", "Rename Many Files…", "Ctrl+Shift+M", () => BtnMultiRename_Click(this, none));
        Add("comparePanels", "Compare Panels", "Ctrl+K", ComparePanels);
        Add("syncFolders", "Synchronize Folders…", "Ctrl+Shift+K", () => BtnSync_Click(this, none));
        Add("toggleAutoSync", "Check for Differences Every 60 s", "", () => BtnAutoSync_Click(this, none), () => _autoSyncEnabled);
        Add("diffFiles", "Compare Text Files (Left ↔ Right)", "", () => BtnDiffFiles_Click(this, none));
        Add("findDuplicates", "Find Duplicates (Left + Right)", "", () => BtnFindDupes_Click(this, none));
        Add("folderSizes", "Calculate Folder Sizes", "", () => BtnFolderSizes_Click(this, none));
        Add("terminalHere", "Terminal Here", "", () => BtnTerminal_Click(this, none));
        Add("macros", "My Commands…", "", () => BtnMacros_Click(this, none));

        // Git
        Add("gitWindow", "Changes and Commit…", "Ctrl+G", ShowGitChanges);
        Add("gitDiff", "What Has Changed in This File", "Ctrl+E", ShowGitDiff);
        Add("gitHistory", "History of the File or Folder", "Ctrl+J", ShowGitHistory);
        Add("gitOnlyChanged", "Show Only Changed Files", "", ShowOnlyChanged);
        Add("gitFetch", "Check the Server", "", GitFetchAsync);
        Add("gitPull", "Pull from the Server", "", GitPullAsync);
        Add("gitPush", "Push to the Server", "", GitPushAsync);
        Add("gitOpenPage", () => T(ActiveGit is { Address.Kind: not Git.ServerKind.GitHub } ? "Open the Page of the Repository" : "Open on GitHub"), "", Do(OpenGitPage));
        Add("gitCopyLink", "Copy Link to the File", "", CopyGitLinkAsync);
        Add("gitRestore", "Restore Last Version…", "", GitRestoreAsync);
        foreach (var c in _commands.Values.Where(c => c.Id.StartsWith("git", StringComparison.Ordinal))) c.CanRun = () => ActiveGit != null;

        // Network
        Add("siteManager", "FTP, FTPS and SFTP Sites…", "", () => BtnSites_Click(this, none));
        Add("connectSMB", "Connect to a Windows Share (SMB)…", "", () => BtnConnectSmb_Click(this, none));
        Add("disconnect", "Disconnect", "", DisconnectAsync);

        // Help
        Add("help", "MarGib Files Help", "F1", () => HelpService.ShowUserGuide(this));
        Add("shortcuts", "Keyboard Shortcuts", "Shift+F1", () => HelpService.ShowUserGuide(this, "keys"));
        Add("checkForUpdates", "Check for Updates…", "", () => BtnCheckUpdates_Click(this, none));
        Add("aboutAuthor", "Author and License", "", () => HelpService.ShowAbout(this));

        static Func<Task> Do(Action action) => () => { action(); return Task.CompletedTask; };
    }

    /// <summary>Commands in the order of the menus, for the list of shortcuts in the manual.</summary>
    public IEnumerable<(string Menu, List<string> Ids)> CommandsByMenu()
    {
        foreach (var top in TopMenu.Items.OfType<MenuItem>()) yield return ((string)top.Header, Ids(top).ToList());

        static IEnumerable<string> Ids(ItemsControl menu)
        {
            foreach (var item in menu.Items.OfType<MenuItem>())
            {
                if (item.Tag is Command c) yield return c.Id;
                foreach (string id in Ids(item)) yield return id;
            }
        }
    }

    // ── Menus ──

    private void BuildMenus()
    {
        TopMenu.Items.Clear();
        Top("File",
            "newTab", "newFolder", "newFile", "-", "openSelected", "quickLook", "view", "edit", "-",
            "copyToOther", "moveToOther", "rename", "duplicate", TagMenu(), "-",
            Group("pack", "Archive and Encryption", "pack", "unpack", "browseArchive", "-", "splitFile", "joinFiles", "-", "encrypt", "decrypt"),
            Group("checksums", "Checksums", "checksums", "createManifest", "verifyManifest"),
            "metadata", "exportList", "revealInFinder", "-", "moveToTrash", "deleteForever", "-", "settings", "-", "closeTab", "performClose");
        Top("Edit|menu",
            "undo", "redo", "-", "cut", "copy", "paste", "pasteMove", "copyPath", "-",
            "selectAll", "selectPattern", "deselectPattern", "invertSelection", "-", "focusFilter");
        Top("View|menu",
            "toggleSidebar", "togglePreview", "toggleCommandLine", "toggleKeyBar", "toggleHidden", "-",
            "toggleFlat", SortMenu(), "-", ThemeMenu(), IconMenu(), LanguageMenu(), "-", "refresh", "-",
            "switchToolbar", ToolbarMenu(), "-", "switchFullScreen");
        Top("Go|menu",
            "goBack", "goForward", "goUp", "goHome", "editPath", "leftDisk", "rightDisk", "-",
            "switchPanel", "sameFolder", "swapPanels", "nextTab", "previousTab");
        Top("Commands",
            "search", "photosFromPhone", "multiRename", "-", "comparePanels", "syncFolders", "toggleAutoSync", "diffFiles", "findDuplicates", "-",
            "folderSizes", "terminalHere", "macros");
        Top("Git", GitItems(withServer: true));
        Top("Network|menu", "siteManager", "connectSMB", "-", "disconnect");
        Top("Help", "help", "shortcuts", "-", "checkForUpdates", "-", "aboutAuthor",
            Link("blog", "Blog: margib.blogspot.com", "https://margib.blogspot.com"), Link("github", "MarGib Files — GitHub", "https://github.com/MarGib/MarGib-Files"),
            Link("linkedin", "LinkedIn: Mariusz Gibki", "https://www.linkedin.com/in/mariuszgibki"), Link("license", T("GPL-3.0 License"), HelpService.License));

        void Top(string title, params object[] items)
        {
            var top = Sub(title, items);
            // Names and check marks depend on the state, so they are read each time the menu opens
            top.SubmenuOpened += (_, e) => { if (ReferenceEquals(e.OriginalSource, top)) { UpdateItems(top); AddSymbols(top); } };
            if (title == "Git") (_gitMenu, top.Visibility) = (top, ActiveGit != null ? Visibility.Visible : Visibility.Collapsed);
            TopMenu.Items.Add(top);
        }
    }

    private MenuItem Sub(string title, params object[] items)
    {
        var menu = new MenuItem { Header = T(title) };
        Fill(menu, items);
        return menu;
    }

    /// <summary>A submenu inside a menu, with a symbol like the commands around it.</summary>
    private MenuItem Group(string symbol, string title, params object[] items)
    {
        var menu = Sub(title, items);
        menu.Tag = symbol;
        return menu;
    }

    /// <summary>Symbols are made when a menu opens for the first time, so the program starts sooner.</summary>
    private static void AddSymbols(ItemsControl menu)
    {
        foreach (var item in menu.Items.OfType<MenuItem>())
        {
            if (item.Icon == null && (item.Tag is Command c ? c.Id : item.Tag as string) is { } symbol) item.Icon = Symbols.Of(symbol, item);
            AddSymbols(item);
        }
    }

    private void Fill(ItemsControl menu, params object[] items)
    {
        foreach (object it in items)
            menu.Items.Add(it switch { "-" => new Separator(), string id => ItemFor(_commands[id]), _ => it });
    }

    private static MenuItem ItemFor(Command c)
    {
        var item = new MenuItem { Header = c.Title(), InputGestureText = ShowKeys(c.KeyText), Tag = c, IsChecked = c.IsOn?.Invoke() == true, IsEnabled = c.CanRun?.Invoke() != false };
        item.Click += async (_, _) => await c.Run();
        return item;
    }

    private void UpdateItems(ItemsControl menu)
    {
        foreach (var item in menu.Items.OfType<MenuItem>())
        {
            if (item.Tag is Command c)
            {
                item.Header = c.Title();
                item.IsChecked = c.IsOn?.Invoke() == true;
                item.IsEnabled = c.CanRun?.Invoke() != false;
            }
            else if (item.Tag is Func<bool> isOn) item.IsChecked = isOn();
            else if (item.Tag as string == "gitBranch") item.IsEnabled = ActiveGit != null;
            UpdateItems(item);
        }
    }

    private static MenuItem Choice(string title, Func<bool> isOn, Action choose, object? icon = null)
    {
        var item = new MenuItem { Header = title, Tag = isOn, IsChecked = isOn(), Icon = icon };
        item.Click += (_, _) => choose();
        return item;
    }

    private static MenuItem Link(string symbol, string title, string address)
    {
        var item = new MenuItem { Header = title, Tag = symbol };
        item.Click += (_, _) => OpenLink(address);
        return item;
    }

    private MenuItem TagMenu()
    {
        var menu = Group("tags", "Color tag");
        foreach (var (name, color) in new[] { ("Red", "#EF4444"), ("Orange", "#F59E0B"), ("Green", "#22C55E"), ("Blue", "#3B82F6"), ("Purple", "#A855F7") })
            menu.Items.Add(Choice(T(name), () => false, () => SetTag(name), Symbols.Dot(Symbols.Stripes(color), 11)));
        menu.Items.Add(Choice(T("None|tag"), () => false, () => SetTag(""), Symbols.Dot(System.Windows.Media.Brushes.Transparent, 11)));
        return menu;
    }

    private MenuItem SortMenu()
    {
        var menu = Group("sort", "Sort by");
        foreach (var (title, key) in new[] { ("Name", "Name"), ("Ext", "Extension"), ("Size", "SizeBytes"), ("Modified", "Modified"), ("Kind", "FileKind"), ("Attr", "AttributesText") })
            menu.Items.Add(Choice(T(title), () => Sorting(_leftActive).Member == key, () => SortBy(_leftActive, key)));
        return menu;
    }

    private MenuItem ThemeMenu()
    {
        var menu = Group("theme", "Theme", "toggleDark", "-");
        foreach (string id in ThemeService.Ids)
        {
            if (id == ThemeService.LightIds[0] || id == ThemeService.DarkIds[0] || id == ThemeService.MiddleIds[0]) menu.Items.Add(new Separator());
            menu.Items.Add(Choice(ThemeService.Title(id), () => ThemeService.Current == id, () => { ThemeService.Apply(id); SavePreferences(); }, Symbols.Dot(ThemeService.Swatch(id))));
        }
        return menu;
    }

    /// <summary>The same choice as on macOS. A color stands for one that all icons share.</summary>
    private static readonly (string Title, string Id, string? Color)[] IconStyles =
    {
        ("Black or white", "mono", null), ("Color of the theme", "accent", null), ("Each its own color", "color", null),
        ("Blue|icons", "blue", "#0A84FF"), ("Green|icons", "green", "#30D158"), ("Orange|icons", "orange", "#FF9F0A"),
        ("Red|icons", "red", "#FF453A"), ("Pink|icons", "pink", "#FF5CA8"), ("Purple|icons", "purple", "#BF5AF2")
    };

    private System.Windows.Media.Brush IconSwatch(string id) => id switch
    {
        "mono" => Symbols.Stripes("#000000", "#FFFFFF"),
        "accent" => (System.Windows.Media.Brush)FindResource("AccentBlue"),
        "color" => Symbols.Stripes("#FF453A", "#FF9F0A", "#30D158", "#0A84FF"),
        _ => Symbols.Stripes(IconStyles.First(s => s.Id == id).Color!)
    };

    private MenuItem IconMenu()
    {
        var menu = Group("icons", "Toolbar Icons");
        foreach (var (title, id, _) in IconStyles)
        {
            var dot = Symbols.Dot(IconSwatch(id));
            if (id == "accent") dot.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, "AccentBlue");
            menu.Items.Add(Choice(T(title), () => _toolbarIconStyle == id, () => { ApplyToolbarIconStyle(id); SavePreferences(); }, dot));
        }
        return menu;
    }

    private MenuItem LanguageMenu()
    {
        var menu = Group("language", "Language");
        foreach (var l in SupportedLanguages) menu.Items.Add(Choice(l.DisplayName, () => CurrentCode == l.Code, () => { SetLanguage(l.Code); SavePreferences(); }));
        return menu;
    }

    private MenuItem ToolbarMenu()
    {
        var menu = Group("toolbar", "Customize Toolbar…");
        foreach (var (button, id) in ToolbarButtons)
        {
            var item = Choice(_commands[id].Title().TrimEnd('…'), () => !_hiddenButtons.Contains(id), () => { if (!_hiddenButtons.Remove(id)) _hiddenButtons.Add(id); ShowToolbarButtons(); SavePreferences(); });
            item.StaysOpenOnClick = true;
            menu.Items.Add(item);
        }
        return menu;
    }

    private (Button Button, string Id)[] ToolbarButtons => new[]
    {
        (BtnNewFolderTop, "newFolder"), (BtnSearch, "search"), (BtnSites, "siteManager"), (BtnPhotosTop, "photosFromPhone"), (BtnCompare, "comparePanels"),
        (BtnSync, "syncFolders"), (BtnMultiRename, "multiRename"), (BtnZip, "pack"), (BtnUnzip, "unpack"), (BtnHash, "checksums"), (BtnFolderSizes, "folderSizes"),
        (BtnTerminal, "terminalHere"), (BtnHidden, "toggleHidden"), (BtnToggleTheme, "toggleDark"), (BtnPreviewPane, "togglePreview"), (BtnGit, "gitWindow")
    };

    /// <summary>The first commands of the groups in the toolbar; a gap separates the groups, as on macOS.</summary>
    private static readonly string[] ToolbarGroups = { "comparePanels", "pack", "terminalHere", "gitWindow" };

    /// <summary>What the user has switched off in the menu.</summary>
    private readonly HashSet<string> _hiddenButtons = new();

    /// <summary>The button of Git is there only in a repository.</summary>
    private void ShowToolbarButtons()
    {
        foreach (var (button, id) in ToolbarButtons) button.Visibility = !_hiddenButtons.Contains(id) && (id != "gitWindow" || ActiveGit != null) ? Visibility.Visible : Visibility.Collapsed;
        SpaceToolbar();
    }

    private void SpaceToolbar()
    {
        bool gap = false, any = false;
        foreach (var (button, id) in ToolbarButtons)
        {
            gap |= ToolbarGroups.Contains(id);
            if (button.Visibility != Visibility.Visible) continue;
            button.Margin = new Thickness(gap && any ? 18 : 2, 0, 2, 0);
            (gap, any) = (false, true);
        }
    }

    private void BuildContextMenu(bool isLeft)
    {
        var menu = new ContextMenu();
        var grid = List(isLeft);
        grid.ContextMenu = menu;
        grid.ContextMenuOpening += (_, _) =>
        {
            menu.Items.Clear();
            bool any = grid.SelectedItem is { IsParentEntry: false };
            if (!any) { Fill(menu, "newFile", "newFolder", "paste", "-", "terminalHere", "refresh"); AddSymbols(menu); return; }
            Fill(menu, "openSelected", "quickLook", "edit", "-");
            menu.Items.Add(Renamed("copyToOther", isLeft ? "Copy to Right Panel →" : "← Copy to Left Panel"));
            menu.Items.Add(Renamed("moveToOther", isLeft ? "Move to Right Panel →" : "← Move to Left Panel"));
            Fill(menu, "cut", "copy", "paste", "-", "rename", "duplicate", TagMenu(), "-", "pack", "checksums", "copyPath", "revealInFinder", "-", "moveToTrash");
            if (GitOf(isLeft).State != null) menu.Items.Insert(menu.Items.Count - 2, Group("gitBranch", "Git", "gitDiff", "gitHistory", "gitCopyLink", "-", "gitRestore"));
            AddSymbols(menu);
        };

        MenuItem Renamed(string id, string title)
        {
            var item = ItemFor(_commands[id]);
            item.Header = T(title);
            return item;
        }
    }

    // ── The row of function keys ──

    private void BuildKeyBar()
    {
        KeyBar.Children.Clear();
        foreach (var (id, title) in new[] { ("rename", "Rename"), ("view", "View"), ("edit", "Edit"), ("copyToOther", "Copy"), ("moveToOther", "Move"), ("newFolder", "New Folder"), ("moveToTrash", "Delete"), ("quickLook", "Quick Look") })
        {
            var command = _commands[id];
            var key = new TextBlock { Text = ShowKeys(command.KeyText), FontSize = 11.5, FontWeight = FontWeights.SemiBold };
            key.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondary");
            var cap = new Border { Child = key, CornerRadius = new CornerRadius(4), Padding = new Thickness(6, 1, 6, 2), VerticalAlignment = VerticalAlignment.Center };
            cap.SetResourceReference(Border.BackgroundProperty, "ChromeHover");
            var text = new TextBlock { Text = T(title), FontSize = 12.5, Margin = new Thickness(7, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            row.Children.Add(cap);
            row.Children.Add(text);
            var button = new Button { Content = row, Style = (Style)FindResource("KeyBarButton") };
            button.Click += async (_, _) => await command.Run();
            KeyBar.Children.Add(button);
        }
    }

    // ── Keyboard ──

    private async void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        bool typing = Keyboard.FocusedElement is TextBox;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;

        if (key == Key.Escape && CancelOpening(_leftActive)) { e.Handled = true; return; }
        var filter = _leftActive ? TxtLeftFilter : TxtRightFilter;
        if (filter.IsKeyboardFocused && key is (Key.Escape or Key.Enter or Key.Down))
        {
            e.Handled = true;
            if (key == Key.Escape) ClearFilter(_leftActive); else FocusGridRow(ActiveGrid);
            return;
        }

        foreach (var c in _commands.Values)
        {
            if (typing && c.NotWhileTyping) continue;
            foreach (var gesture in c.Gestures)
            {
                if (gesture != (key, mods)) continue;
                // Marked before anything is awaited, otherwise the key would also reach the control below
                e.Handled = true;
                await c.Run();
                return;
            }
        }
        if (typing) return;

        switch (key)
        {
            case Key.Enter when mods == ModifierKeys.None && Keyboard.FocusedElement is not Button:
                e.Handled = true;
                await OpenSelectedAsync(_leftActive);
                break;
            case Key.Insert when mods == ModifierKeys.None:
                e.Handled = true;
                ActiveGrid.ToggleAndMoveDown();
                break;
            case Key.Add:
                e.Handled = true;
                SelectByPattern(true);
                break;
            case Key.Subtract:
                e.Handled = true;
                SelectByPattern(false);
                break;
            case Key.Multiply:
                e.Handled = true;
                await _commands["invertSelection"].Run();
                break;
            case Key.Escape when filter.Visibility == Visibility.Visible:
                e.Handled = true;
                ClearFilter(_leftActive);
                break;
            case Key.Escape when View(_leftActive).IsFlat:
                e.Handled = true;
                await ToggleFlatAsync();
                break;
        }
    }
}
