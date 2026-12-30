//! Every command of the program in one table. Menus, context menus, the toolbar, the row of function keys, the keyboard
//! and the manual are all made from it, so a name or a shortcut is changed in one place.

use super::App;
use super::git::Desk;
use super::menu::{self, Choice, Entry};
use super::style::{self, ICON_STYLES, rgba};
use gtk::gdk;
use gtk::prelude::*;
use margib_core::archives;
use margib_core::disks::is_near;
use margib_core::folder::By;
use margib_core::goto::View;
use margib_core::place::{self, Wish};
use margib_core::store::TAGS;
use margib_core::text::{self, t};
use margib_core::theme::{self, Color, Theme};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};

pub struct Command {
    pub id: &'static str,
    /// A command that switches something is named after what it will do
    title: fn(&App) -> &'static str,
    keys: &'static str,
    run: fn(&Rc<App>),
    is_on: Option<fn(&App) -> bool>,
    /// None when it always can be used
    can_run: Option<fn(&App) -> bool>,
    /// The same keys mean something else while a text is being typed
    pub not_while_typing: bool,
}

impl Command {
    pub fn title(&self, app: &App) -> &'static str {
        t((self.title)(app))
    }
    pub fn run(&self, app: &Rc<App>) {
        match self.refusal(app) {
            Some(why) => app.toast(why),
            None if self.can_run(app) => {
                // “/” brings the selection back
                if matches!(
                    self.id,
                    "copyToOther" | "moveToOther" | "copyTo" | "pack" | "moveToTrash" | "deleteForever" | "rename" | "multiRename" | "selectAll" | "invertSelection"
                ) {
                    app.keep_selection(app.active());
                    app.count_visit(app.active());
                }
                (self.run)(app)
            }
            None => {}
        }
    }
    /// Why it cannot be done where the panels are now.
    pub fn refusal(&self, app: &App) -> Option<&'static str> {
        let refuses = |side: usize, wish| place::of(&app.panel(side).path()).and_then(|p| p.refuses(wish));
        let (own, other) = (app.active(), 1 - app.active());
        match self.id {
            "copyToOther" => refuses(other, Wish::Write),
            "moveToOther" => refuses(own, Wish::Move).or_else(|| refuses(other, Wish::Write)),
            // A phone keeps names and folders of its own
            "copyTo" if app.phones.place(&app.panel(own).path()).is_some() => refuses(own, Wish::RealPath),
            "newFolder" => refuses(own, Wish::NewFolder),
            "newFile" | "edit" | "paste" | "pasteMove" => refuses(own, Wish::Write),
            "multiRename" if app.archive_of(own).is_some() => refuses(own, Wish::RealPath),
            "rename" | "multiRename" => refuses(own, Wish::Rename),
            "moveToTrash" | "deleteForever" => refuses(own, Wish::Delete),
            "syncFolders" | "toggleAutoSync" | "diffFiles" | "findDuplicates" => refuses(own, Wish::RealPath).or_else(|| refuses(other, Wish::RealPath)),
            "unpack" | "browseArchive" | "openOutside" | "toggleFlat" | "search" | "copy" | "copyPath" if app.archive_of(own).is_some() => None,
            "duplicate" | "pack" | "unpack" | "browseArchive" | "splitFile" | "joinFiles" | "encrypt" | "decrypt" | "metadata" | "exportList" | "checksums" | "createManifest"
            | "verifyManifest" | "revealInFinder" | "cut" | "copy" | "copyPath" | "toggleFlat" | "search" | "terminalHere" | "macros" | "properties" => {
                refuses(own, Wish::RealPath)
            }
            "reopenTab" if !app.panel(own).has_closed_tab() => Some(t("No tab was closed yet.")),
            _ => None,
        }
    }
    /// Whether there is anything to do it with.
    pub fn can_run(&self, app: &App) -> bool {
        self.can_run.is_none_or(|f| f(app))
    }
    pub fn is_on(&self, app: &App) -> bool {
        self.is_on.is_some_and(|f| f(app))
    }
    /// The first one is shown in menus, the others work as well.
    pub fn keys(&self) -> &'static str {
        self.commander_keys().filter(|_| is_like_commander()).unwrap_or(self.keys)
    }
    /// What is different in the keys of Total Commander. There Space marks in the list, so F3 is left for a look at the file.
    fn commander_keys(&self) -> Option<&'static str> {
        match self.id {
            "bookmarks" => Some("Ctrl+D"),
            "folderSizes" => Some("Ctrl+L"),
            "duplicate" | "editPath" | "quickLook" => Some(""),
            _ => None,
        }
    }
    pub fn first_key(&self) -> &'static str {
        self.keys().split(' ').next().unwrap_or("")
    }
    pub fn symbol(&self) -> &'static str {
        match self.id {
            "leftDisk" | "rightDisk" => "disk",
            "copyImage" => "copy",
            "copyTo" => "copyToOther",
            "selectType" => "selectPattern",
            "deselectType" => "deselectPattern",
            "restoreSelection" => "undo",
            "properties" => "metadata",
            "renameOnly" => "rename",
            "goTo" => "search",
            "bookmarks" => "bookmark",
            "recentFolders" => "gitHistory",
            "openOutside" => "share",
            "browseArchive" => "openSelected",
            "gitInstall" => "gitWindow",
            "gitPast" => "gitHistory",
            "gitProject" => "bookmark",
            "gitClone" => "gitPull",
            "fromCommander" => "swapPanels",
            "siteAtOnce" => "gitPush",
            "saveWebsite" => "bookmark",
            "openWebsite" => "siteManager",
            "terminalThere" => "terminalHere",
            "rights" => "encrypt",
            // In a menu of their own, where all would have the same one
            "sortName" | "sortExt" | "sortSize" | "sortModified" | "sortKind" | "sortMode" => "",
            id => id,
        }
    }
    /// For a list where nothing tells what menu it is in.
    pub fn whole_title(&self, app: &App) -> String {
        let title = self.title(app).trim_end_matches('…');
        if self.id.starts_with("sort") { format!("{}: {title}", t("Sort by")) } else { title.to_string() }
    }
    /// For a tooltip: the name with the first shortcut.
    pub fn tip(&self, app: &App) -> String {
        let title = self.title(app).trim_end_matches('…');
        if self.first_key().is_empty() { title.to_string() } else { format!("{title} ({})", show_keys(self.first_key())) }
    }
}

const fn command(id: &'static str, title: fn(&App) -> &'static str, keys: &'static str, run: fn(&Rc<App>)) -> Command {
    Command { id, title, keys, run, is_on: None, can_run: None, not_while_typing: false }
}

impl Command {
    const fn list_only(mut self) -> Self {
        self.not_while_typing = true;
        self
    }
    const fn on(mut self, is_on: fn(&App) -> bool) -> Self {
        self.is_on = Some(is_on);
        self
    }
    /// Gray when it cannot be used now.
    const fn when(mut self, can_run: fn(&App) -> bool) -> Self {
        self.can_run = Some(can_run);
        self
    }
}

fn has_server(app: &App) -> bool {
    app.can_git() && app.repo().is_some_and(|r| !r.is_only_here())
}

/// Alt+F1 and Alt+F2 belong to the system here, so disks have Ctrl.
static COMMANDS: &[Command] = &[
    // File
    command("newTab", |_| "New Tab", "Ctrl+T", |a| a.add_tab(a.active(), None)),
    command("newFolder", |_| "New Folder…", "F7 Ctrl+Shift+N", |a| a.new_folder()),
    command("newFile", |_| "New File…", "Shift+F4", |a| a.new_file()),
    command("openSelected", |_| "Open", "Ctrl+O", |a| a.open_selected(a.active())),
    command("quickLook", |_| "Quick Look", "Space", |a| a.view_selected(false)).list_only(),
    command("view", |_| "View", "F3", |a| a.view_selected(false)),
    command("edit", |_| "Edit Text", "F4", |a| a.view_selected(true)),
    command("copyToOther", |_| "Copy to Other Panel", "F5", |a| a.transfer(false)),
    command("moveToOther", |_| "Move to Other Panel", "F6", |a| a.transfer(true)),
    command("copyTo", |_| "Copy To…", "Shift+F5", |a| a.copy_to()).when(|a| !a.list().selected().is_empty()),
    // One name in its own window, many by one rule
    command("rename", |_| "Rename…", "F2", |a| if a.list().selected().len() > 1 { super::multirename::show(a) } else { a.rename() }),
    command("renameOnly", |_| "Rename…", "Shift+F6", |a| a.rename()),
    command("duplicate", |_| "Duplicate", "Ctrl+D", |a| a.duplicate()),
    // Ubuntu keeps Alt+F5 and Alt+F7 for its windows. The space hides them in menus, on other desktops they work
    command("pack", |_| "Pack…", " Alt+F5", |a| a.pack()),
    command("unpack", |_| "Unpack", "Alt+F9", |a| a.unpack()),
    command("browseArchive", |_| "Open Archive", "", |a| a.open_archive()),
    command("openOutside", |_| "Open in Another Program", "", |a| a.open_outside()),
    command("splitFile", |_| "Split File…", "", |a| a.split_file()),
    command("joinFiles", |_| "Join Parts (.001)", "", |a| a.join_parts()),
    command("encrypt", |_| "Encrypt AES-256 (.mgenc)…", "", |a| a.encrypt()),
    command("decrypt", |_| "Decrypt (.mgenc)…", "", |a| a.decrypt()),
    command("metadata", |_| "Metadata and EXIF…", "Ctrl+I", |a| a.show_metadata()),
    command("exportList", |_| "Export File List…", "", |a| a.export_list()),
    command("checksums", |_| "Checksums (SHA-256, MD5)…", "", |a| a.show_checksums()),
    command("createManifest", |_| "Create .sha256 Manifest", "", |a| a.create_sum_list()),
    command("verifyManifest", |_| "Verify .sha256 Manifest", "", |a| a.verify_sum_list()),
    command("revealInFinder", |_| "Show in Files", "", |a| a.reveal()),
    command("properties", |_| "Properties", "Alt+Enter", |a| a.show_properties()).when(|a| is_near(&a.panel(a.active()).path())),
    command("moveToTrash", |a| if is_near(&a.panel(a.active()).path()) { "Move to Trash" } else { "Delete on the Server" }, "F8 Del", |a| a.delete(false)).list_only(),
    command("deleteForever", |_| "Delete Permanently…", "Shift+F8 Shift+Del", |a| a.delete(true)).list_only(),
    command("settings", |_| "Settings…", "Ctrl+,", super::settings::show),
    command("closeTab", |_| "Close Tab", "Ctrl+W", |a| a.close_tab(a.active(), None)),
    command("closeOtherTabs", |_| "Close Other Tabs", "", |a| a.close_other_tabs(a.active(), None)),
    command("reopenTab", |_| "Reopen Closed Tab", "Ctrl+Shift+T", |a| a.reopen_tab(a.active())),
    command("performClose", |_| "Close Window", "", |a| a.window.close()),
    // Edit
    command("undo", |_| "Undo", "Ctrl+Z", |a| a.undo(margib_core::history::Direction::Undo)).list_only(),
    command("redo", |_| "Redo", "Ctrl+Shift+Z Ctrl+Y", |a| a.undo(margib_core::history::Direction::Redo)).list_only(),
    command("cut", |_| "Cut", "Ctrl+X", |a| a.copy_to_clipboard(true)).list_only(),
    command("copy", |_| "Copy", "Ctrl+C", |a| a.copy_to_clipboard(false)).list_only(),
    command("share", |_| "Share…", "Ctrl+Shift+S", |a| a.share_selected()).when(|a| !a.list().selected().is_empty()),
    command("copyImage", |_| "Copy Image", "", |a| a.copy_image()).when(|a| a.chosen_image().is_some()),
    command("paste", |_| "Paste", "Ctrl+V", |a| a.paste(false)).list_only(),
    command("pasteMove", |_| "Move Here", "Ctrl+Shift+V", |a| a.paste(true)).list_only(),
    command("copyPath", |_| "Copy Path", "Ctrl+Shift+C", |a| a.copy_path()).list_only(),
    command("selectAll", |_| "Select All", "Ctrl+A", |a| a.list().select_where(|_, _, _| true)).list_only(),
    command("selectPattern", |_| "Select by Pattern…", "", |a| a.select_by_pattern(true)),
    command("deselectPattern", |_| "Deselect by Pattern…", "", |a| a.select_by_pattern(false)),
    command("invertSelection", |_| "Invert Selection", "", |a| a.list().select_where(|_, _, was| !was)),
    command("selectType", |_| "Select This Type", "Alt++", |a| a.select_type(true)).list_only(),
    command("deselectType", |_| "Deselect This Type", "Alt+-", |a| a.select_type(false)).list_only(),
    command("restoreSelection", |_| "Restore Selection", "/", |a| a.restore_selection()).list_only(),
    command("focusFilter", |_| "Filter|command", "Ctrl+F", |a| a.open_filter(a.active(), "")),
    // View
    command("togglePreview", |a| if a.options().preview { "Hide Preview" } else { "Show Preview" }, "Ctrl+Q", |a| a.change(|o| o.preview ^= true)),
    command("toggleSidebar", |a| if a.options().sidebar { "Hide Sidebar" } else { "Show Sidebar" }, "F9 Ctrl+Shift+L", |a| a.change(|o| o.sidebar ^= true)),
    command("foldPanel", |a| if a.is_folded() { "Expand Panel" } else { "Fold Other Panel" }, "Shift+F9", |a| a.toggle_fold()),
    command("toggleCommandLine", |a| if a.options().command_line { "Hide Command Line" } else { "Show Command Line" }, "Ctrl+F9", |a| a.change(|o| o.command_line ^= true)),
    command("toggleKeyBar", |a| if a.options().key_bar { "Hide Function Keys" } else { "Show Function Keys" }, "", |a| a.change(|o| o.key_bar ^= true)),
    command(
        "toggleHidden",
        |a| if a.options().hidden { "Hide Hidden Files" } else { "Show Hidden Files" },
        "Ctrl+H",
        |a| {
            a.change(|o| o.hidden ^= true);
            a.toast(t(if a.options().hidden { "Hidden files are shown." } else { "Hidden files are not shown." }));
        },
    ),
    command("toggleFlat", |_| "All Files in Subfolders", "Ctrl+B", |a| a.toggle_flat()).on(|a| a.panel(a.active()).is_flat()),
    command(
        "toggleDark",
        |_| "Light / dark",
        "",
        |a| {
            let next = if style::theme().dark { "light" } else { "dark" };
            a.change(|o| o.theme = next.into());
        },
    ),
    command("refresh", |_| "Refresh", "Ctrl+R Ctrl+F5", |a| a.refresh()),
    command("customizeToolbar", |_| "Customize Toolbar…", "", super::toolbar::customize),
    command("switchToolbar", |a| if a.options().toolbar { "Hide Toolbar" } else { "Show Toolbar" }, "Ctrl+Shift+F9", |a| a.change(|o| o.toolbar ^= true)),
    command(
        "switchFullScreen",
        |a| if a.window.is_fullscreen() { "Exit Full Screen" } else { "Enter Full Screen" },
        "F11",
        |a| a.window.set_fullscreened(!a.window.is_fullscreen()),
    ),
    command("sortName", |_| "Name", "Ctrl+1", |a| a.sort_by(a.active(), By::Name)).list_only().on(|a| a.is_sorted(By::Name)),
    command("sortExt", |_| "Ext", "Ctrl+2", |a| a.sort_by(a.active(), By::Extension)).list_only().on(|a| a.is_sorted(By::Extension)),
    command("sortSize", |_| "Size", "Ctrl+3", |a| a.sort_by(a.active(), By::Size)).list_only().on(|a| a.is_sorted(By::Size)),
    command("sortModified", |_| "Modified", "Ctrl+4", |a| a.sort_by(a.active(), By::Modified)).list_only().on(|a| a.is_sorted(By::Modified)),
    command("sortKind", |_| "Kind", "Ctrl+5", |a| a.sort_by(a.active(), By::Kind)).list_only().on(|a| a.is_sorted(By::Kind)),
    command("sortMode", |_| "Attr", "Ctrl+6", |a| a.sort_by(a.active(), By::Mode)).list_only().on(|a| a.is_sorted(By::Mode)),
    // Go
    command("goBack", |_| "Back", "Alt+←", |a| a.go_back(a.active())),
    command("goForward", |_| "Forward", "Alt+→", |a| a.go_forward(a.active())),
    command("goUp", |_| "Parent Folder", "Backspace Alt+↑", |a| a.go_up(a.active())).list_only(),
    command("goHome", |_| "Home", "Alt+Home", |a| a.navigate(a.active(), &gtk::glib::home_dir())),
    command("goTo", |_| "Go To…", "Ctrl+P", |a| a.show_goto(View::All)),
    command("bookmarks", |_| "Bookmarks", "", |a| a.show_goto(View::Bookmarks)),
    command("recentFolders", |_| "Recent Folders", "Alt+↓", |a| a.show_goto(View::Recent)).list_only(),
    command("editPath", |_| "Go to Folder…", "Ctrl+L", |a| a.edit_path(a.active())),
    command("leftDisk", |_| "Disk of the Left Panel…", "Ctrl+F1", |a| a.show_disks(0)),
    command("rightDisk", |_| "Disk of the Right Panel…", "Ctrl+F2", |a| a.show_disks(1)),
    command("switchPanel", |_| "Other Panel", "Tab", |a| a.activate(1 - a.active(), true)).list_only(),
    command("sameFolder", |_| "Show This Folder in the Other Panel", "Ctrl+=", |a| a.navigate(1 - a.active(), &a.panel(a.active()).path())),
    command("swapPanels", |_| "Swap Panels", "Ctrl+U", |a| a.swap_panels()),
    command("nextTab", |_| "Next Tab", "Ctrl+Tab", |a| a.step_tab(true)),
    command("previousTab", |_| "Previous Tab", "Ctrl+Shift+Tab", |a| a.step_tab(false)),
    // Commands
    command("search", |_| "Search Files…", "Ctrl+Shift+F Alt+F7", super::search::show),
    command("multiRename", |_| "Rename Many Files…", "Ctrl+Shift+M Ctrl+M", super::multirename::show),
    command("comparePanels", |_| "Compare Panels", "Ctrl+K", |a| a.compare_panels()),
    command(
        "syncFolders",
        |a| if a.meets_server() { "Compare and Send…" } else { "Synchronize Folders…" },
        "Ctrl+Shift+K",
        |a| {
            if !a.compare_with_server() {
                a.synchronize(false)
            }
        },
    ),
    command("toggleAutoSync", |_| "Check for Differences Every 60 s", "", |a| a.toggle_auto_sync()).on(App::is_checking),
    command("siteAtOnce", |_| "Send Changes at Once", "", |a| a.toggle_web()).on(|a| a.web_here().is_some_and(|w| w.site.borrow().at_once)).when(|a| a.web_here().is_some()),
    command("diffFiles", |_| "Compare Text Files (Left ↔ Right)", "", |a| a.compare_texts()),
    command("findDuplicates", |_| "Find Duplicates (Left + Right)", "", |a| a.find_duplicates()),
    command("macros", |_| "My Commands…", "", |a| a.show_own_commands()),
    command("folderSizes", |_| "Calculate Folder Sizes", "", |a| a.count_sizes()),
    command("terminalHere", |_| "Terminal Here", "", |a| a.terminal("")),
    command("photosFromPhone", |_| "Photos from a Phone…", "Ctrl+Shift+I", |a| a.import_photos(None)),
    // Git
    command("gitWindow", |_| "Changes and Commit…", "Ctrl+G", |a| a.open_git()).when(|a| a.repo().is_some() || a.seen().is_some()),
    command("gitDiff", |_| "What Changed in This File", "Ctrl+E", |a| a.show_git_diff()).when(App::has_history),
    command("gitHistory", |_| "History of File or Folder", "Ctrl+J", |a| a.show_git_history()).when(App::has_history),
    command("gitPast", |_| "This Folder from the Past…", "", |a| a.choose_version(None)).when(App::has_history),
    command("gitClone", |_| "Clone Repository…", "", |a| a.clone_repository()).when(|a| a.options().git),
    command("gitProject", |a| if a.repo().is_some_and(|r| a.is_project(&r.place.root)) { "Remove from My Projects" } else { "Add to My Projects" }, "", |a| a.toggle_project())
        .when(App::can_git),
    command("gitChanged", |_| "Show Only Changed Files", "", |a| a.show_only_changed()).when(App::can_git),
    command("gitFetch", |_| "Check Server", "", |a| a.repo().into_iter().for_each(|r| a.git_fetch(Desk::Main, r))).when(has_server),
    command("gitPull", |_| "Pull", "", |a| a.repo().into_iter().for_each(|r| a.git_pull(Desk::Main, r))).when(has_server),
    command("gitPush", |_| "Push", "", |a| a.repo().into_iter().for_each(|r| a.git_push(Desk::Main, r))).when(has_server),
    command("gitWeb", |a| if a.is_on_github() || a.repo_page().is_none() { "Open on GitHub" } else { "Open Repository Page" }, "", |a| a.open_repo_page())
        .when(|a| a.repo_page().is_some()),
    command("gitLink", |_| "Copy Link to File", "", |a| a.copy_git_link()).when(|a| a.can_git() && a.is_on_github()),
    command("gitRestore", |_| "Restore Last Version…", "", |a| a.restore_selected()).when(App::can_git),
    command("gitInstall", |_| "Install Git…", "", |a| a.offer_git(a.window.upcast_ref())),
    // Network
    command("siteManager", |_| "FTP, FTPS and SFTP Sites…", "", |a| a.show_sites()),
    command("connectSMB", |_| "Connect to a Windows Share (SMB)…", "", |a| a.connect_share()),
    command("saveWebsite", |_| "Save as Website…", "", |a| a.new_website()),
    command("backup", |_| "Backup to Clouds…", "", |a| a.new_backup(None)),
    command("openWebsite", |_| "Open Website", "", |a| a.web_here().iter().for_each(|w| a.open_page(w))).when(|a| a.web_here().is_some()),
    command("terminalThere", |_| "Terminal on the Server", "", |a| a.web_here().iter().for_each(|w| a.terminal_there(w))).when(|a| a.web_here().is_some()),
    command("rights", |_| "Permissions…", "", |a| a.show_rights()).when(App::has_rights),
    command("disconnect", |_| "Disconnect", "", |a| a.disconnect()),
    // Help
    command("help", |_| "MarGib Files Help", "F1", |a| super::help::show(a, None)),
    command("shortcuts", |_| "Keyboard Shortcuts", "Shift+F1", super::shortcuts::show),
    command("fromCommander", |_| "Moving from Total Commander…", "", super::commander::show),
    command("aboutAuthor", |_| "Author and License", "", super::dialogs::about),
    command("blog", |_| "Blog: margib.blogspot.com", "", |a| a.open_link("https://margib.blogspot.com")),
    command("checkForUpdates", |_| "Check for Updates…", "", |a| a.check_for_updates()),
    command("problemLog", |_| "Problem Log", "", super::problemlog::show),
    command("homePage", |_| "MarGib Files: files.margib.smallhost.pl", "", |a| a.open_link(margib_core::update::SERVER)),
    command("linkedin", |_| "LinkedIn: Mariusz Gibki", "", |a| a.open_link("https://www.linkedin.com/in/mariuszgibki")),
    command("license", |_| "GPL-3.0 License", "", |a| a.open_link("https://www.gnu.org/licenses/gpl-3.0.html")),
];

/// The commands that can run now, for the field that finds them by name.
pub fn usable(app: &App) -> impl Iterator<Item = &'static Command> {
    COMMANDS.iter().filter(|c| !matches!(c.id, "goTo" | "bookmarks" | "recentFolders") && c.refusal(app).is_none() && c.can_run(app))
}

pub fn find(id: &str) -> Option<&'static Command> {
    COMMANDS.iter().find(|c| c.id == id)
}

// ── Keys ──

static LIKE_COMMANDER: AtomicBool = AtomicBool::new(false);

/// Whether the few keys that differ are those of Total Commander.
pub fn is_like_commander() -> bool {
    LIKE_COMMANDER.load(Relaxed)
}

pub fn set_like_commander(on: bool) {
    LIKE_COMMANDER.store(on, Relaxed);
}

/// The key that shows the file under the cursor, for sentences.
pub fn look_key() -> String {
    show_keys(if is_like_commander() { "F3" } else { "Space" })
}

/// Names of keys as they are written on keyboards of the current language.
pub fn show_keys(keys: &str) -> String {
    let (ctrl, shift, del) = match text::language() {
        "de" => ("Strg", "Umschalt", "Entf"),
        "fr" => ("Ctrl", "Maj", "Suppr"),
        "it" => ("Ctrl", "Maiusc", "Canc"),
        "es" => ("Ctrl", "Mayús", "Supr"),
        _ => ("Ctrl", "Shift", "Del"),
    };
    let name = |key: &str| match key {
        "Ctrl" => ctrl.to_string(),
        "Shift" => shift.to_string(),
        "Del" => del.to_string(),
        "Space" => t("Space|key").to_string(),
        other => other.to_string(),
    };
    keys.split('+').map(name).collect::<Vec<_>>().join("+")
}

type Mods = gdk::ModifierType;

fn parse_keys(keys: &str) -> Option<(gdk::Key, Mods)> {
    if keys.is_empty() {
        return None;
    }
    let mut mods = Mods::empty();
    let mut key = None;
    for part in keys.split('+') {
        match part {
            "Ctrl" => mods |= Mods::CONTROL_MASK,
            "Shift" => mods |= Mods::SHIFT_MASK,
            "Alt" => mods |= Mods::ALT_MASK,
            "Backspace" => key = Some(gdk::Key::BackSpace),
            "Del" => key = Some(gdk::Key::Delete),
            "Space" => key = Some(gdk::Key::space),
            "←" => key = Some(gdk::Key::Left),
            "→" => key = Some(gdk::Key::Right),
            "↑" => key = Some(gdk::Key::Up),
            "↓" => key = Some(gdk::Key::Down),
            "," => key = Some(gdk::Key::comma),
            "=" => key = Some(gdk::Key::equal),
            "-" => key = Some(gdk::Key::minus),
            "/" => key = Some(gdk::Key::slash),
            "Enter" => key = Some(gdk::Key::Return),
            // What is left of "Alt++"
            "" => key = Some(gdk::Key::plus),
            name if name.len() == 1 => key = gdk::Key::from_name(name.to_lowercase()),
            name => key = gdk::Key::from_name(name),
        }
    }
    Some((key?, mods))
}

/// The key as it would be on a Latin keyboard, so Ctrl+C works also when Cyrillic letters are typed.
pub fn plain_key(key: gdk::Key, code: u32) -> gdk::Key {
    let key = match key {
        gdk::Key::ISO_Left_Tab => gdk::Key::Tab,
        gdk::Key::KP_Delete => gdk::Key::Delete,
        gdk::Key::KP_Enter => gdk::Key::Return,
        gdk::Key::KP_Insert => gdk::Key::Insert,
        gdk::Key::KP_Add => gdk::Key::plus,
        gdk::Key::KP_Subtract => gdk::Key::minus,
        gdk::Key::KP_Divide => gdk::Key::slash,
        key => key.to_lower(),
    };
    // Letters with accents, where a French keyboard has digits
    const DIGITS: [gdk::Key; 6] = [gdk::Key::_1, gdk::Key::_2, gdk::Key::_3, gdk::Key::_4, gdk::Key::_5, gdk::Key::_6];
    if let Some(digit) = code.checked_sub(10).and_then(|n| DIGITS.get(n as usize)).filter(|_| !key.to_unicode().is_some_and(|c| c.is_ascii_alphanumeric())) {
        return *digit;
    }
    let foreign = key.to_unicode().is_some_and(|c| !c.is_ascii());
    let map = foreign.then(|| gdk::Display::default()?.map_keycode(code)).flatten();
    let latin = map.into_iter().flatten().find(|(k, value)| k.level() == 0 && value.to_unicode().is_some_and(|c| c.is_ascii_alphanumeric()));
    latin.map_or(key, |(_, value)| value)
}

pub fn for_key(key: gdk::Key, mods: Mods, typing: bool) -> Option<&'static Command> {
    let mods = mods & (Mods::CONTROL_MASK | Mods::SHIFT_MASK | Mods::ALT_MASK | Mods::SUPER_MASK);
    let fits = |c: &&Command| c.keys().split(' ').filter_map(parse_keys).any(|k| k == (key, mods));
    let is_for_list = |c: &Command| c.not_while_typing || is_like_commander() && c.commander_keys().is_some();
    COMMANDS.iter().filter(|c| !(typing && is_for_list(c))).find(fits)
}

// ── Menus ──

pub const MENUS: [&str; 8] = ["File", "Edit|menu", "View|menu", "Go|menu", "Commands", "Git", "Network|menu", "Help"];

pub fn menu(app: &Rc<App>, name: &str) -> Vec<Entry> {
    let mut list = Vec::new();
    let mut add = |ids: &[&str]| list.extend(menu::entries(ids));
    match name {
        "File" => {
            add(&["newTab", "newFolder", "newFile", "-", "openSelected"]);
            list.push(app.open_with_menu());
            list.extend(menu::entries(&["quickLook", "view", "edit", "share", "-", "copyToOther", "moveToOther", "copyTo", "rename", "duplicate"]));
            list.push(tag_menu(app));
            list.push(Entry::Line);
            for (symbol, title, ids) in [
                ("pack", "Archive and Encryption", &["pack", "unpack", "browseArchive", "-", "splitFile", "joinFiles", "-", "encrypt", "decrypt"][..]),
                ("checksums", "Checksums", &["checksums", "createManifest", "verifyManifest"][..]),
            ] {
                let inside = menu::entries(ids);
                if inside.iter().any(|e| !matches!(e, Entry::Line)) {
                    list.push(Entry::Group(symbol, t(title).into(), inside));
                }
            }
            list.extend(menu::entries(&[
                "metadata",
                "exportList",
                "revealInFinder",
                "properties",
                "-",
                "moveToTrash",
                "deleteForever",
                "-",
                "settings",
                "-",
                "closeTab",
                "reopenTab",
                "performClose",
            ]));
        }
        "Edit|menu" => add(&[
            "undo",
            "redo",
            "-",
            "cut",
            "copy",
            "copyImage",
            "paste",
            "pasteMove",
            "copyPath",
            "-",
            "selectAll",
            "selectPattern",
            "deselectPattern",
            "invertSelection",
            "selectType",
            "deselectType",
            "restoreSelection",
            "-",
            "focusFilter",
        ]),
        "View|menu" => {
            add(&["toggleSidebar", "togglePreview", "foldPanel", "toggleCommandLine", "toggleKeyBar", "toggleHidden", "-", "toggleFlat"]);
            let by = menu::entries(&["sortName", "sortExt", "sortSize", "sortModified", "sortKind", "sortMode"]);
            list.extend([Entry::Group("sort", t("Sort by").into(), by), Entry::Line, theme_menu(app), icon_menu(app), language_menu(app), Entry::Line]);
            list.extend(menu::entries(&["refresh", "-", "switchToolbar", "customizeToolbar", "-", "switchFullScreen"]));
        }
        "Go|menu" => add(&[
            "goTo",
            "bookmarks",
            "recentFolders",
            "-",
            "goBack",
            "goForward",
            "goUp",
            "goHome",
            "editPath",
            "leftDisk",
            "rightDisk",
            "-",
            "switchPanel",
            "sameFolder",
            "swapPanels",
            "nextTab",
            "previousTab",
        ]),
        "Commands" => add(&[
            "search",
            "photosFromPhone",
            "multiRename",
            "-",
            "comparePanels",
            "syncFolders",
            if app.web_here().is_some() { "siteAtOnce" } else { "toggleAutoSync" },
            "diffFiles",
            "findDuplicates",
            "backup",
            "-",
            "folderSizes",
            "terminalHere",
            "macros",
        ]),
        "Git" if !app.has_git() => add(&["gitInstall"]),
        "Git" => {
            add(&["gitWindow", "gitDiff", "gitHistory", "gitPast", "gitChanged", "-", "gitFetch", "gitPull", "gitPush"]);
            list.push(app.branch_menu());
            list.extend(menu::entries(&["-", "gitWeb", "gitLink", "terminalHere", "gitProject"]));
        }
        "Network|menu" => {
            add(&["siteManager", "connectSMB", "-"]);
            add(if app.web_here().is_some() { &["openWebsite", "terminalThere", "-"] } else { &["saveWebsite", "-"] });
            add(&["gitClone", "-", "disconnect"]);
        }
        _ => {
            add(&["help", "shortcuts", "fromCommander", "-", "checkForUpdates", "problemLog", "-", "aboutAuthor", "homePage", "blog", "linkedin", "license", "-"]);
            let app = app.clone();
            list.push(Entry::Choice(menu::Choice::new(margib_core::update::name(), || false, move || app.check_for_updates())));
        }
    }
    list
}

/// The menu of the right mouse button.
pub fn context_menu(app: &Rc<App>, side: usize) -> Vec<Entry> {
    if app.list().selected().is_empty() {
        let mut list = menu::entries(&["newFile", "newFolder", "paste", "-", "terminalHere", "refresh"]);
        if app.meets_server() && app.web_here().is_none() {
            list.extend(menu::entries(&["-", "saveWebsite"]));
        }
        return list;
    }
    let left = side == 0;
    let mut list = menu::entries(&["openSelected"]);
    list.push(app.open_with_menu());
    let (folder, name) = (app.list().folder(), app.list().current());
    let name = name.map(|i| &folder.items[i as usize]).filter(|i| !i.is_folder).map(|i| folder.raw_name(i));
    match name {
        Some(name) if archives::is_archive_name(name) => list.extend(menu::entries(&["openOutside", "unpack"])),
        Some(name) if folder.place.is_none() && margib_core::crypt::plain_name(&name.to_string_lossy()).is_some() => list.extend(menu::entries(&["decrypt"])),
        Some(name) if archives::is_document(name) => list.extend(menu::entries(&["browseArchive"])),
        _ => {}
    }
    list.extend(menu::entries(&["quickLook", "edit", "share", "-"]));
    for (id, title) in
        [("copyToOther", if left { "Copy to Right Panel →" } else { "← Copy to Left Panel" }), ("moveToOther", if left { "Move to Right Panel →" } else { "← Move to Left Panel" })]
    {
        list.extend(find(id).map(|c| Entry::Renamed(c, title)));
    }
    list.extend(menu::entries(&["copyTo", "cut", "copy"]));
    if app.chosen_image().is_some() {
        list.extend(menu::entries(&["copyImage"]));
    }
    list.extend(menu::entries(&["paste", "-", "rename", "duplicate"]));
    list.push(tag_menu(app));
    if app.has_history() {
        list.push(Entry::Group("gitWindow", "Git".into(), menu::entries(&["gitDiff", "gitHistory", "gitLink", "-", "gitRestore"])));
    }
    list.extend(menu::entries(&["-", "pack", "checksums", "copyPath", "revealInFinder", "-", "moveToTrash", "-"]));
    if !app.folders_for_backup().is_empty() {
        list.extend(menu::entries(&["backup"]));
    }
    list.extend(menu::entries(&[if app.has_rights() { "rights" } else { "properties" }]));
    if app.meets_server() && app.web_here().is_none() {
        list.extend(menu::entries(&["saveWebsite"]));
    }
    list
}

fn choice(app: &Rc<App>, title: impl Into<String>, is_on: impl Fn(&Rc<App>) -> bool + 'static, run: impl Fn(&Rc<App>) + 'static) -> Choice {
    let (a, b) = (app.clone(), app.clone());
    Choice::new(title, move || is_on(&a), move || run(&b))
}

fn tag_menu(app: &Rc<App>) -> Entry {
    let tag = |n: usize| {
        let (name, color) = TAGS[n];
        let color = if n == 0 { gdk::RGBA::TRANSPARENT } else { rgba(Color::hex(color)) };
        Entry::Choice(Choice { dot: vec![color], ..choice(app, t(name), |_| false, move |a| a.set_tag(n as u8)) })
    };
    Entry::Group("tags", t("Color tag").into(), (1..TAGS.len()).chain([0]).map(tag).collect())
}

fn theme_menu(app: &Rc<App>) -> Entry {
    let mut list = menu::entries(&["toggleDark"]);
    for group in theme::GROUPS {
        list.push(Entry::Line);
        for id in group {
            let colors = match *id {
                "system" => vec![Theme::build("light").color.bg, Theme::build("dark").color.bg],
                id => {
                    let c = Theme::build(id).color;
                    vec![c.bg, c.accent]
                }
            };
            let item = choice(app, theme::title(id), move |a| a.options().theme == *id, move |a| a.change(|o| o.theme = (*id).into()));
            list.push(Entry::Choice(Choice { dot: colors.into_iter().map(rgba).collect(), ..item }));
        }
    }
    Entry::Group("theme", t("Theme").into(), list)
}

/// The colors in the dot of an icon style.
pub fn icon_dot(style: &str) -> Vec<gdk::RGBA> {
    let colors: &[u32] = match style {
        "mono" => &[0, 0xffffff],
        "accent" => return vec![rgba(style::theme().color.accent)],
        "color" => &[0xff453a, 0xff9f0a, 0x30d158, 0x0a84ff],
        _ => return ICON_STYLES.iter().filter(|s| s.1 == style).map(|s| rgba(Color::hex(s.2))).collect(),
    };
    colors.iter().map(|c| rgba(Color::hex(*c))).collect()
}

fn icon_menu(app: &Rc<App>) -> Entry {
    let entry = |(title, id, _): (&'static str, &'static str, u32)| {
        let item = choice(app, t(title), move |a| a.options().icons == id, move |a| a.change(|o| o.icons = id.into()));
        Entry::Choice(Choice { dot: icon_dot(id), ..item })
    };
    Entry::Group("icons", t("Toolbar Icons").into(), ICON_STYLES.into_iter().map(entry).collect())
}

fn language_menu(app: &Rc<App>) -> Entry {
    let entry = |(code, name): (&'static str, &'static str)| Entry::Choice(choice(app, name, move |_| text::language() == code, move |a| a.change(|o| o.language = code.into())));
    Entry::Group("language", t("Language").into(), text::LANGUAGES.iter().copied().map(entry).collect())
}

// ── Toolbar and function keys ──

/// Commands with their own colors, in their first order; a new group begins where it is true.
pub const TOOLBAR: [(&str, u32, bool); 16] = [
    ("newFolder", 0x4ade80, false),
    ("search", 0x38bdf8, false),
    ("siteManager", 0x22d3ee, false),
    ("photosFromPhone", 0xfb7185, false),
    ("comparePanels", 0xf87171, true),
    ("syncFolders", 0x2dd4bf, false),
    ("multiRename", 0xc084fc, false),
    ("pack", 0xfbbf24, true),
    ("unpack", 0xfdba74, false),
    ("checksums", 0xa78bfa, false),
    ("folderSizes", 0xf472b6, false),
    ("terminalHere", 0x4ade80, true),
    ("toggleHidden", 0xfacc15, false),
    ("toggleDark", 0xfde047, false),
    ("togglePreview", 0x818cf8, false),
    ("gitWindow", 0xf0573d, true),
];

/// The color of a symbol in the toolbar, for other places where it stands.
pub fn own_color(id: &str) -> u32 {
    TOOLBAR.iter().find(|b| b.0 == id).map_or(0, |b| b.1)
}

/// The row at the bottom of the window.
pub const KEY_BAR: [(&str, &str); 9] = [
    ("rename", "Rename"),
    ("view", "View"),
    ("edit", "Edit"),
    ("copyToOther", "Copy"),
    ("moveToOther", "Move"),
    ("newFolder", "New Folder"),
    ("moveToTrash", "Delete"),
    ("toggleSidebar", "Sidebar"),
    ("quickLook", "Quick Look"),
];

#[cfg(test)]
mod tests {
    use super::super::icons::has_symbol;
    use super::*;

    #[test]
    fn commands_have_keys_and_symbols() {
        for is_commander in [false, true] {
            let mut seen = Vec::new();
            for c in COMMANDS {
                assert!(c.symbol().is_empty() || has_symbol(c.symbol()), "{} has no symbol", c.id);
                let own = c.commander_keys().filter(|_| is_commander).unwrap_or(c.keys);
                for keys in own.split(' ').filter(|k| !k.is_empty()) {
                    let parsed = parse_keys(keys).unwrap_or_else(|| panic!("{}: {keys}", c.id));
                    assert!(!seen.contains(&parsed), "{keys} is used twice");
                    seen.push(parsed);
                }
            }
        }
    }
}
