using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Archives;
using MarGibFiles.Controls;
using MarGibFiles.Models;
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
        /// <summary>A sign that works in the list, wherever it is on the keyboard.</summary>
        public string Sign = "";
        public string KeyText => AllKeys.Length > 0 ? AllKeys[0] : Sign;
        internal (Key Key, ModifierKeys Modifiers)[] Gestures = Array.Empty<(Key, ModifierKeys)>();
        /// <summary>For a list where nothing tells what menu it is in.</summary>
        public string WholeTitle => (Id.StartsWith("sort", StringComparison.Ordinal) ? T("Sort by") + ": " : "") + Title().TrimEnd('…');
        public Func<Task> Run = () => Task.CompletedTask;
        public Func<bool>? IsOn;
        /// <summary>Null for a command that always works.</summary>
        public Func<bool>? CanRun;
        /// <summary>Null for a command that menus always show.</summary>
        public Func<bool>? IsShown;
        /// <summary>Needs a folder that other programs can open, and is grey elsewhere.</summary>
        public bool OnDiskOnly;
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
            "Backspace" => Key.Back, "Del" => Key.Delete, "," => Key.OemComma, "=" => Key.OemPlus, "←" => Key.Left, "→" => Key.Right, "↑" => Key.Up, "↓" => Key.Down,
            { Length: 1 } when char.IsDigit(key[0]) => Key.D0 + (key[0] - '0'),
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
        Add("share", "Share…", "Ctrl+Shift+S", () => _ = ShareAsync());
        Add("copyToOther", "Copy to Other Panel", "F5", () => StartTransferAsync(false));
        Add("moveToOther", "Move to Other Panel", "F6", () => StartTransferAsync(true));
        Add("copyTo", "Copy To…", "Shift+F5", CopyToAsync);
        _commands["copyTo"].CanRun = () => ActiveGrid.SelectedItems.Any(i => !i.IsParentEntry);
        Add("rename", "Rename…", "F2", () => (IsOnDiskOrServer(ActiveTab) && GetSelectedItems(ActiveGrid).Count > 1 ? (RoutedEventHandler)BtnMultiRename_Click : BtnF2Rename_Click)(this, none)); // one name in its own window, many by one rule
        Add("duplicate", "Duplicate", "Ctrl+D", () => BtnDuplicateHere_Click(this, none));
        Add("renameOne", "Rename…", "Shift+F6", () => BtnF2Rename_Click(this, none));
        Add("mark", "Mark and stay", "", MarkAndStayAsync, notWhileTyping: true);
        Add("pack", "Pack…", "Alt+F5", () => BtnPackZip_Click(this, none));
        Add("unpack", "Unpack", "Alt+F9", UnpackChosenAsync);
        Add("browseArchive", "Open Archive", "", async () => { if (OneFileOnly(out var file)) await EnterArchiveAsync(_leftActive, file); });
        Add("splitFile", "Split File…", "", () => BtnSplit_Click(this, none));
        Add("joinFiles", "Join Parts (.001)", "", () => BtnJoin_Click(this, none));
        Add("encrypt", "Encrypt AES-256 (.mgenc)…", "", () => BtnEncrypt_Click(this, none));
        Add("decrypt", "Decrypt (.mgenc)…", "", () => BtnDecrypt_Click(this, none));
        Add("checksums", "Checksums (SHA-256, MD5)…", "", () => BtnHash_Click(this, none));
        Add("createManifest", "Create .sha256 Manifest", "", () => BtnShaCreate_Click(this, none));
        Add("verifyManifest", "Verify .sha256 Manifest", "", () => BtnShaVerify_Click(this, none));
        Add("metadata", "Metadata and EXIF…", "Ctrl+I", () => BtnMetadata_Click(this, none));
        Add("properties", "Properties", "Alt+Enter", ShowPropertiesAsync);
        _commands["properties"].CanRun = () => !ActiveTab.IsRemote;
        Add("exportList", "Export File List…", "", () => BtnExportList_Click(this, none));
        Add("revealInFinder", "Show in Explorer", "", () => MiReveal_Click(this, none));
        Add("moveToTrash", () => IsServer(ActiveTab) ? T("Delete on the Server") + "…" : T("Move to Recycle Bin"), "F8 Del", () => DeleteAsync(false), notWhileTyping: true);
        Add("deleteForever", "Delete Permanently…", "Shift+F8 Shift+Del", () => DeleteAsync(true), notWhileTyping: true);
        Add("settings", "Settings…", "Ctrl+,", ShowSettings);
        Add("closeTab", "Close Tab", "Ctrl+W", () => CloseTabAsync(_leftActive, _leftActive ? _leftTabIdx : _rightTabIdx));
        Add("reopenTab", "Reopen Closed Tab", "Ctrl+Shift+T", ReopenTabAsync);
        Add("performClose", "Close Window", "", Close);

        // Edit
        Add("undo", "Undo", "Ctrl+Z", () => UndoOrRedoAsync(true), notWhileTyping: true);
        Add("redo", "Redo", "Ctrl+Shift+Z Ctrl+Y", () => UndoOrRedoAsync(false), notWhileTyping: true);
        Add("cut", "Cut", "Ctrl+X", () => CopyToClipboard(true), notWhileTyping: true);
        Add("copy", "Copy", "Ctrl+C", () => CopyToClipboard(false), notWhileTyping: true);
        Add("copyImage", "Copy Image", "", CopyImageAsync);
        _commands["copyImage"].CanRun = () => ChosenImage != null;
        Add("paste", "Paste", "Ctrl+V", () => PasteFromClipboardAsync(false), notWhileTyping: true);
        Add("pasteMove", "Move Here", "Ctrl+Shift+V", () => PasteFromClipboardAsync(true), notWhileTyping: true);
        Add("copyPath", "Copy Path", "Ctrl+Shift+C", () => MiCopyPath_Click(this, none), notWhileTyping: true);
        Add("selectAll", "Select All", "Ctrl+A", () => { ActiveGrid.Focus(); KeepSelection(_leftActive); ActiveGrid.SelectAll(); }, notWhileTyping: true);
        Add("selectPattern", "Select by Pattern…", "", () => SelectByPattern(true));
        Add("deselectPattern", "Deselect by Pattern…", "", () => SelectByPattern(false));
        Add("invertSelection", "Invert Selection", "", InvertSelection);
        Add("selectType", "Select This Type", "", () => SelectType(true));
        Add("deselectType", "Deselect This Type", "", () => SelectType(false));
        Add("restoreSelection", "Restore Selection", "", RestoreSelection);
        foreach (var (id, sign) in new[] { ("selectPattern", "+"), ("deselectPattern", "−"), ("invertSelection", "*"), ("selectType", "Alt++"), ("deselectType", "Alt+−"), ("restoreSelection", "/") }) _commands[id].Sign = sign;
        Add("focusFilter", "Filter|command", "Ctrl+F", () => OpenFilter(_leftActive).SelectAll());

        // View
        Add("toggleSidebar", () => T(_sidebarVisible ? "Hide Sidebar" : "Show Sidebar"), "F9 Ctrl+Shift+L", Do(ToggleSidebar));
        Add("togglePreview", () => T(_showPreviewPane ? "Hide Preview" : "Show Preview"), "Ctrl+Q", Do(TogglePreview));
        Add("foldPanel", () => T(_folded == null ? "Fold Other Panel" : "Expand Panel"), "Shift+F9", Do(ToggleFold));
        Add("toggleCommandLine", () => T(_showCommandLine ? "Hide Command Line" : "Show Command Line"), "Ctrl+F9", Do(() => { _showCommandLine = !_showCommandLine; ApplyBars(); }));
        Add("toggleKeyBar", () => T(_showKeyBar ? "Hide Function Keys" : "Show Function Keys"), "", Do(() => { _showKeyBar = !_showKeyBar; ApplyBars(); }));
        Add("toggleHidden", () => T(_showHidden ? "Hide Hidden Files" : "Show Hidden Files"), "Ctrl+H", ToggleHiddenAsync);
        Add("toggleFlat", () => T("All Files in Subfolders"), "Ctrl+B", ToggleFlatAsync, () => View(_leftActive).IsFlat);
        Add("toggleDark", "Light / dark", "", () => { ThemeService.Toggle(); SavePreferences(); });
        Add("refresh", "Refresh", "Ctrl+R Ctrl+F5", () => ReloadAsync(_leftActive));
        Add("switchToolbar", () => T(_showToolbar ? "Hide Toolbar" : "Show Toolbar"), "Ctrl+Shift+F9", Do(() => { _showToolbar = !_showToolbar; ApplyBars(); }));
        Add("customizeToolbar", "Customize Toolbar…", "", CustomizeToolbar);
        Add("switchFullScreen", () => T(_fullScreen ? "Exit Full Screen" : "Enter Full Screen"), "F11", Do(ToggleFullScreen));

        foreach (var (title, key, n) in new[] { ("Name", "Name", 1), ("Ext", "Extension", 2), ("Size", "SizeBytes", 3), ("Modified", "Modified", 4), ("Kind", "FileKind", 5), ("Attr", "AttributesText", 6) })
            Add("sort" + key, () => T(title), "Ctrl+" + n, Do(() => SortBy(_leftActive, key)), () => Sorting(_leftActive).Member == key, notWhileTyping: true);

        // Go
        Add("goBack", "Back", "Alt+←", () => GoBackAsync(_leftActive));
        Add("goForward", "Forward", "Alt+→", () => GoForwardAsync(_leftActive));
        Add("goUp", "Parent Folder", "Backspace Alt+↑", () => GoUpAsync(_leftActive), notWhileTyping: true);
        Add("goHome", "Home", "Alt+Home", () => NavigateAsync(_leftActive, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)));
        Add("goTo", "Go To…", "Ctrl+P", () => ShowGoTo(GoToView.All));
        Add("bookmarks", "Bookmarks", "", () => ShowGoTo(GoToView.Bookmarks), notWhileTyping: true);
        Add("recentFolders", "Recent Folders", "Alt+↓", () => ShowGoTo(GoToView.Recent));
        Add("editPath", "Go to Folder…", "Ctrl+L", () => EditPath(_leftActive));
        Add("leftDisk", "Disk of the Left Panel…", "Alt+F1", () => ShowDriveMenu(true));
        Add("rightDisk", "Disk of the Right Panel…", "Alt+F2", () => ShowDriveMenu(false));
        Add("switchPanel", "Other Panel", "Tab", SwitchPanel, notWhileTyping: true);
        Add("sameFolder", "Show This Folder in the Other Panel", "Ctrl+=", () => ShowInOtherAsync(_leftActive));
        Add("swapPanels", "Swap Panels", "Ctrl+U", SwapPanelsAsync);
        Add("nextTab", "Next Tab", "Ctrl+Tab", () => StepTabAsync(1));
        Add("previousTab", "Previous Tab", "Ctrl+Shift+Tab", () => StepTabAsync(-1));

        // Commands
        Add("search", "Search Files…", "Ctrl+Shift+F Alt+F7", () => BtnSearch_Click(this, none));
        Add("photosFromPhone", "Photos from a Phone…", "Ctrl+Shift+I", () => BtnPhotoImport_Click(this, none));
        Add("multiRename", "Rename Many Files…", "Ctrl+Shift+M Ctrl+M", () => BtnMultiRename_Click(this, none));
        Add("comparePanels", "Compare Panels", "Ctrl+K", ComparePanelsAsync);
        Add("syncFolders", () => T(ComparesWithServer ? "Compare and Send…" : "Synchronize Folders…"), "Ctrl+Shift+K", Do(() => CompareWithServer()));
        Add("toggleAutoSync", "Check for Differences Every 60 s", "", () => BtnAutoSync_Click(this, none), () => _autoSyncEnabled);
        Add("diffFiles", "Compare Text Files (Left ↔ Right)", "", () => BtnDiffFiles_Click(this, none));
        Add("findDuplicates", "Find Duplicates (Left + Right)", "", () => BtnFindDupes_Click(this, none));
        Add("folderSizes", "Calculate Folder Sizes", "", () => BtnFolderSizes_Click(this, none));
        Add("terminalHere", "Terminal Here", "", () => BtnTerminal_Click(this, none));
        Add("macros", "My Commands…", "", () => BtnMacros_Click(this, none));
        foreach (string id in new[] { "terminalHere", "macros", "revealInFinder" }) _commands[id].OnDiskOnly = true;

        // Git
        Add("gitWindow", "Changes and Commit…", "Ctrl+G", ShowGitChangesAsync);
        Add("gitDiff", "What Changed in This File", "Ctrl+E", ShowGitDiffAsync);
        Add("gitHistory", "History of File or Folder", "Ctrl+J", ShowGitHistoryAsync);
        Add("gitPast", "This Folder from the Past…", "", ChooseVersionAsync);
        Add("gitOnlyChanged", "Show Only Changed Files", "", ShowOnlyChanged);
        Add("gitFetch", "Check Server", "", GitFetchAsync);
        Add("gitPull", "Pull|Git", "", GitPullAsync);
        Add("gitPush", "Push|Git", "", GitPushAsync);
        Add("gitOpenPage", () => T(ActiveGit is { Address.Kind: not Git.ServerKind.GitHub } ? "Open Repository Page" : "Open on GitHub"), "", Do(OpenGitPage));
        Add("gitCopyLink", "Copy Link to File", "", CopyGitLinkAsync);
        Add("gitRestore", "Restore Last Version…", "", GitRestoreAsync);
        Add("gitProject", () => T(ActiveGit is { } git && MyProjects.Has(git.Place.Root) ? "Remove from My Projects" : "Add to My Projects"), "", Do(ToggleProject));
        foreach (var c in _commands.Values.Where(c => c.Id.StartsWith("git", StringComparison.Ordinal))) c.CanRun = () => ActiveGit != null;
        foreach (string id in new[] { "gitWindow", "gitDiff", "gitHistory", "gitPast" }) _commands[id].CanRun = () => HasHistory;

        // Network
        Add("siteManager", "FTP, FTPS and SFTP Sites…", "", () => BtnSites_Click(this, none));
        Add("connectSMB", "Connect to a Windows Share (SMB)…", "", () => BtnConnectSmb_Click(this, none));
        Add("gitClone", "Clone Repository…", "", CloneRepositoryAsync);
        _commands["gitClone"].CanRun = () => _showGit;
        Add("disconnect", "Disconnect", "", DisconnectAsync);
        Add("siteSave", () => T(ActiveSite != null ? "Settings of the Website…" : "Save as Website…"), "", Do(SaveSite));
        Add("siteAtOnce", "Send Changes at Once", "", () => { if (ActiveSite is { } site) _ = SetAtOnceAsync(this, site, !site.Site.AtOnce); }, () => ActiveSite?.Site.AtOnce == true);
        Add("siteTogether", "Panels Walk Together", "", () => { if (ActiveSite is { } site) SiteService.Change(site, site.Site.With(together: !site.Site.Together)); }, () => ActiveSite?.Site.Together == true);
        Add("siteHistory", "History of Sending", "", () => CompareWithServer(SitePage.History));
        Add("openWebsite", "Open Website", "", OpenWebsite);
        Add("terminalThere", "Terminal on the Server", "", OpenServerTerminal);
        Add("rights", "Permissions…", "", ChangeRightsAsync);
        foreach (string id in new[] { "siteAtOnce", "siteTogether", "siteHistory", "openWebsite" }) _commands[id].IsShown = () => ActiveSite != null;
        _commands["terminalThere"].IsShown = () => (ActiveTab.Place as ServerPlace ?? ActiveSite?.Place) is { IsServer: true, Server.IsSftp: true };
        _commands["rights"].IsShown = () => IsServer(ActiveTab);
        _commands["toggleAutoSync"].IsShown = () => ActiveSite == null;

        // Help
        Add("help", "MarGib Files Help", "F1", () => HelpService.ShowUserGuide(this));
        Add("shortcuts", "Keyboard Shortcuts", "Shift+F1", () => ShortcutsWindow.Show(this, _typingFilters));
        Add("backup", "Backup to Clouds…", "", () => NewBackup(null));
        Add("commander", "Moving from Total Commander…", "", () => CommanderWindow.Show(this));
        Add("checkForUpdates", "Check for Updates…", "", () => BtnCheckUpdates_Click(this, none));
        Add("problemLog", "Problem Log", "", () => ProblemLogWindow.Show(this, TurnLog, LooksForLog()));
        Add("version", () => UpdateService.ProgramAndVersion, "", () => { BtnCheckUpdates_Click(this, none); return Task.CompletedTask; });
        Add("aboutAuthor", "Author and License", "", () => HelpService.ShowAbout(this));

        SetCommanderKeys(_commanderKeys);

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
            "newTab", "newFolder", "newFile", "-", "openSelected", OpenWithMenu(), "quickLook", "view", "edit", "share", "-",
            "copyToOther", "moveToOther", "copyTo", "rename", "duplicate", TagMenu(), "-",
            Group("pack", "Archive and Encryption", "pack", "unpack", "browseArchive", "-", "splitFile", "joinFiles", "-", "encrypt", "decrypt"),
            Group("checksums", "Checksums", "checksums", "createManifest", "verifyManifest"),
            "metadata", "properties", "exportList", "revealInFinder", "-", "moveToTrash", "deleteForever", "-", "settings", "-", "closeTab", "reopenTab", "performClose");
        Top("Edit|menu",
            "undo", "redo", "-", "cut", "copy", "copyImage", "paste", "pasteMove", "copyPath", "-",
            "selectAll", "selectPattern", "deselectPattern", "selectType", "deselectType", "invertSelection", "restoreSelection", "-", "focusFilter");
        Top("View|menu",
            "toggleSidebar", "togglePreview", "foldPanel", "toggleCommandLine", "toggleKeyBar", "toggleHidden", "-",
            "toggleFlat", Group("sort", "Sort by", "sortName", "sortExtension", "sortSizeBytes", "sortModified", "sortFileKind", "sortAttributesText"), "-", ThemeMenu(), IconMenu(), LanguageMenu(), "-", "refresh", "-",
            "switchToolbar", "customizeToolbar", "-", "switchFullScreen");
        Top("Go|menu",
            "goBack", "goForward", "goUp", "goHome", "-", "goTo", "recentFolders", "editPath", "leftDisk", "rightDisk", "-",
            "switchPanel", "sameFolder", "swapPanels", "nextTab", "previousTab");
        Top("Commands",
            "search", "photosFromPhone", "multiRename", "-", "comparePanels", "syncFolders", "toggleAutoSync", "siteAtOnce", "diffFiles", "findDuplicates", "backup", "-",
            "folderSizes", "terminalHere", "macros");
        Top("Git", GitItems(withServer: true));
        Top("Network|menu", "siteManager", "connectSMB", "-", "siteSave", "siteTogether", "siteHistory", "openWebsite", "terminalThere", "rights", "-", "gitClone", "-", "disconnect");
        Top("Help", "help", "shortcuts", "commander", "-", "checkForUpdates", "problemLog", "-", "aboutAuthor",
            Link("page", "MarGib Files: files.margib.smallhost.pl", HelpService.Page), Link("blog", "Blog: margib.blogspot.com", "https://margib.blogspot.com"),
            Link("linkedin", "LinkedIn: Mariusz Gibki", "https://www.linkedin.com/in/mariuszgibki"), Link("license", T("GPL-3.0 License"), HelpService.License), "-", "version");
        BtnVersion.Content = UpdateService.ProgramAndVersion;
        BtnVersion.ToolTip = T("Check for Updates…");

        void Top(string title, params object[] items)
        {
            var top = Sub(title, items);
            // Names and check marks depend on the state, so they are read each time the menu opens
            top.SubmenuOpened += (_, e) => { if (ReferenceEquals(e.OriginalSource, top)) { UpdateItems(top); AddSymbols(top); } };
            if (title == "Git") (_gitMenu, top.Visibility) = (top, HasHistory ? Visibility.Visible : Visibility.Collapsed);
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

    private MenuItem ItemFor(Command c)
    {
        var item = new MenuItem { Header = c.Title(), InputGestureText = ShowKeys(c.KeyText), Tag = c, IsChecked = c.IsOn?.Invoke() == true };
        item.Click += async (_, _) => await c.Run();
        AllowItem(item, c);
        return item;
    }

    private void AllowItem(MenuItem item, Command c)
    {
        bool isElsewhere = c.OnDiskOnly && ActiveTab.IsRemote;
        item.IsEnabled = !isElsewhere && c.CanRun?.Invoke() != false;
        item.Visibility = c.IsShown?.Invoke() != false ? Visibility.Visible : Visibility.Collapsed;
        item.ToolTip = isElsewhere ? T("This works on local folders only.") : null;
        System.Windows.Controls.ToolTipService.SetShowOnDisabled(item, true);
    }

    private void UpdateItems(ItemsControl menu)
    {
        foreach (var item in menu.Items.OfType<MenuItem>())
        {
            if (item.Tag is Command c)
            {
                item.Header = c.Title();
                item.IsChecked = c.IsOn?.Invoke() == true;
                AllowItem(item, c);
            }
            else if (item.Tag is Func<bool> isOn) item.IsChecked = isOn();
            else if (item.Tag as string == "gitBranch") item.IsEnabled = ActiveGit != null;
            else if (item.Tag as string == "openWith") item.IsEnabled = CanOpenWith;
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

    private MenuItem TagMenu() => MakeTagMenu(SetTag);

    internal static MenuItem MakeTagMenu(Action<string> choose)
    {
        var menu = new MenuItem { Header = T("Color tag"), Tag = "tags" };
        foreach (var (name, color) in new[] { ("Red", "#EF4444"), ("Orange", "#F59E0B"), ("Green", "#22C55E"), ("Blue", "#3B82F6"), ("Purple", "#A855F7") })
            menu.Items.Add(Choice(T(name), () => false, () => choose(name), Symbols.Dot(Symbols.Stripes(color), 11)));
        menu.Items.Add(Choice(T("None|tag"), () => false, () => choose(""), Symbols.Dot(System.Windows.Media.Brushes.Transparent, 11)));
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
        ArrangeToolbar();
    }

    private static int GroupOf(string id, IEnumerable<string> all) => all.TakeWhile(x => x != id).Append(id).Count(ToolbarGroups.Contains);

    private List<string> _toolbarOrder = new();

    /// <summary>Puts the buttons into the chosen order, with a gap where two groups meet, wherever their buttons are now.</summary>
    private void ArrangeToolbar()
    {
        var buttons = ToolbarButtons;
        var first = buttons.Select(b => b.Id).ToList();
        int last = -1, place = 0;
        foreach (string id in ButtonOrder.Of(first, _toolbarOrder))
        {
            var button = buttons[first.IndexOf(id)].Button;
            if (!ReferenceEquals(ToolbarPanel.Children[place], button)) { ToolbarPanel.Children.Remove(button); ToolbarPanel.Children.Insert(place, button); }
            place++;
            if (button.Visibility != Visibility.Visible) continue;
            int group = GroupOf(id, first);
            button.Margin = new Thickness(last >= 0 && last != group ? 18 : 2, 0, 2, 0);
            last = group;
        }
    }

    private void CustomizeToolbar() => _ = new ToolbarWindow(this,
        () => ButtonOrder.Of(ToolbarButtons.Select(b => b.Id).ToList(), _toolbarOrder).Select(id => (id, Button: ToolbarButtons.First(b => b.Id == id).Button))
            .Select(b => (b.id, _commands[b.id].Title().TrimEnd('…'), (System.Windows.Shapes.Path)b.Button.Content, !_hiddenButtons.Contains(b.id))),
        (order, hidden) =>
        {
            _toolbarOrder = order.SequenceEqual(ToolbarButtons.Select(b => b.Id)) ? new() : order;
            _hiddenButtons.Clear();
            _hiddenButtons.UnionWith(hidden);
            ShowToolbarButtons();
            SavePreferences();
        });

    private void ToolbarPanel_RightClick(object sender, MouseButtonEventArgs e) => CustomizeToolbar();

    private void BuildContextMenu(bool isLeft)
    {
        var menu = new ContextMenu();
        var grid = List(isLeft);
        grid.ContextMenu = menu;
        grid.ContextMenuOpening += (_, _) =>
        {
            menu.Items.Clear();
            bool any = grid.SelectedItem is { IsParentEntry: false };
            if (Tab(isLeft).Place is ArchivePlace)
            {
                bool isOpen = !IsFixed(Tab(isLeft));
                if (any)
                {
                    Fill(menu, "openSelected", OpenWithMenu(), "quickLook");
                    if (isOpen) Fill(menu, "edit");
                    Fill(menu, "-", Renamed("copyToOther", isLeft ? "Unpack to Right Panel →" : "← Unpack to Left Panel"));
                    if (isOpen) menu.Items.Add(Renamed("moveToOther", isLeft ? "Move to Right Panel →" : "← Move to Left Panel"));
                    Fill(menu, "copyTo", "copy");
                    if (isOpen) Fill(menu, "paste", "-", "rename", "duplicate");
                    Fill(menu, "-", "checksums", "copyPath");
                    if (isOpen) Fill(menu, "-", Renamed("moveToTrash", "Remove from the archive"));
                }
                else
                {
                    if (isOpen) Fill(menu, "newFile", "newFolder", "paste", "-");
                    Fill(menu, "unpack", "comparePanels", "-", "refresh");
                }
                AddSymbols(menu);
                return;
            }
            if (!any) { Fill(menu, "newFile", "newFolder", "paste", "-", "terminalHere", "refresh", "-", "properties"); AddSymbols(menu); return; }
            Fill(menu, "openSelected", OpenWithMenu(), "quickLook", "edit", "share", "-");
            menu.Items.Add(Renamed("copyToOther", isLeft ? "Copy to Right Panel →" : "← Copy to Left Panel"));
            menu.Items.Add(Renamed("moveToOther", isLeft ? "Move to Right Panel →" : "← Move to Left Panel"));
            Fill(menu, "copyTo", "cut", "copy", "paste", "-", "rename", "duplicate", TagMenu(), "-", "pack", "checksums", "copyPath", "revealInFinder", "-", "moveToTrash");
            if (Tab(isLeft).Place == null && grid.SelectedItem is { IsDirectory: false } file && ArchiveFormat.LooksLikeOne(file.Name))
            {
                int at = menu.Items.IndexOf(menu.Items.OfType<MenuItem>().First(i => i.Tag == _commands["pack"]));
                menu.Items.Insert(at + 1, ItemFor(_commands["unpack"]));
            }
            if (grid.SelectedItem is { IsDirectory: false } secret && Encryption.Extensions.Any(x => secret.Name.EndsWith(x, StringComparison.OrdinalIgnoreCase)))
                menu.Items.Insert(menu.Items.IndexOf(menu.Items.OfType<MenuItem>().First(i => i.Tag == _commands["pack"])) + 1, ItemFor(_commands["decrypt"]));
            if (GitOf(isLeft).State != null) menu.Items.Insert(menu.Items.Count - 2, Group("gitBranch", "Git", "gitDiff", "gitHistory", "gitCopyLink", "-", "gitRestore"));
            else if (Tab(isLeft).Place is PastPlace) Fill(menu, "-", "gitDiff", "gitHistory", "gitPast");
            if (IsServer(Tab(isLeft)))
            {
                Fill(menu, "-", "rights");
                if (grid.SelectedItem is { IsDirectory: true } && ActiveSite == null) Fill(menu, "siteSave");
            }
            AddCloudItems(menu, isLeft);
            Fill(menu, "-", "properties");
            if (ChosenImage != null) menu.Items.Insert(menu.Items.IndexOf(menu.Items.OfType<MenuItem>().First(i => i.Tag == _commands["copy"])) + 1, ItemFor(_commands["copyImage"]));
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
        KeyBar.ColumnDefinitions.Clear();
        _targets.Clear();
        _barKeys.Clear();
        _keyBar = default;
        foreach (var (id, title) in StartValues.Keys.Zip(new[] { "Rename", "View", "Edit", "Copy", "Move", "New Folder", "Delete", "Sidebar", "Quick Look" }, (id, title) => (id, title)))
        {
            var command = _commands[id];
            var key = new TextBlock { Text = ShowKeys(command.KeyText), FontSize = 11.5, FontWeight = FontWeights.SemiBold };
            key.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondary");
            var cap = new Border { Child = key, CornerRadius = new CornerRadius(4), Padding = new Thickness(6, 1, 6, 2), VerticalAlignment = VerticalAlignment.Center, Visibility = command.KeyText.Length > 0 ? Visibility.Visible : Visibility.Collapsed };
            cap.SetResourceReference(Border.BackgroundProperty, "ChromeHover");
            var text = new TextBlock { Text = T(title), FontSize = 12.5, Margin = new Thickness(7, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            row.Children.Add(cap);
            row.Children.Add(text);
            if (id is "copyToOther" or "moveToOther")
            {
                _targets.Add(new NameLine { IsBold = false, Color = "AccentBlue", MaxWidth = 160, Margin = new Thickness(5, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed });
                row.Children.Add(_targets[_targets.Count - 1]);
            }
            var button = new Button { Content = row, Style = (Style)FindResource("KeyBarButton") };
            System.Windows.Automation.AutomationProperties.SetName(button, T(title));
            button.Click += async (_, _) => await command.Run();
            _barKeys.Add((id, title, button, text));
            // Every key gets as much place as its text needs, and what is left is divided equally
            KeyBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(button, KeyBar.ColumnDefinitions.Count - 1);
            KeyBar.ColumnDefinitions.Add(new ColumnDefinition());
            KeyBar.Children.Add(button);
        }
        ShowKeysOfPlace();
        FitTargets();
    }

    // ── Keyboard ──

    private async void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        // While a question is open no key may reach the panels, where it could delete files
        if (System.Windows.Interop.ComponentDispatcher.IsThreadModal) { e.Handled = true; return; }
        bool typing = Keyboard.FocusedElement is TextBox;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;

        if (key == Key.Escape && (StopFetching() || CancelOpening(_leftActive))) { e.Handled = true; return; }
        // The number of a page or a word that is sought must not act on the files of the panel
        if (_toRead != null && (_asksReader |= mods == ModifierKeys.Control && key is Key.G or Key.F)) { e.Handled = true; return; }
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
        if (TypeCommand(key, mods) is { } typeCommand)
        {
            e.Handled = true;
            await _commands[typeCommand].Run();
            return;
        }

        switch (key)
        {
            case Key.Enter when mods == ModifierKeys.None && Keyboard.FocusedElement is not Button:
                e.Handled = true;
                await OpenSelectedAsync(_leftActive);
                break;
            case Key.Insert when mods == ModifierKeys.None:
            case Key.Space when mods == ModifierKeys.Shift && Keyboard.FocusedElement is not Button:
                e.Handled = true;
                ActiveGrid.ToggleAndMoveDown();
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
