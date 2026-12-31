//! Creating, renaming, copying, moving and deleting files, and everything handed to other programs.

use super::App;
use super::dialogs;
use super::panel::Cursor;
use super::pictures;
use super::style::{background, blocking, spawn};
use super::taken::{self, Seen, Taken};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::archives::place::{self as archives, Changes};
use margib_core::disks::{is_near, same_disk};
use margib_core::history::{self, Direction, Step};
use margib_core::log::{self, Area, Noted};
use margib_core::names::{display_name, exists, free_path, name_problem};
use margib_core::place::{self, Place, Wish};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use margib_core::transfer::{Ask, Choice, Conflict, Job, Refusal, Source};
use margib_core::{Cancel, connection, files, links, sites, sizes, store, trash};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::{Arc, mpsc};
use std::time::Duration;

pub const GNOME_FILES: &str = "x-special/gnome-copied-files";

fn already_exists(name: &str) -> String {
    tf("“{0}” already exists.", &[&name])
}

impl App {
    /// Paths of the selected files; tells the user when there are none.
    pub fn selected_paths(self: &Rc<Self>) -> Vec<PathBuf> {
        let folder = self.list().folder();
        let paths: Vec<_> = self.list().selected().into_iter().map(|i| folder.path_of(&folder.items[i as usize])).collect();
        if paths.is_empty() {
            self.toast(t("Select files or folders first."));
        }
        paths
    }

    /// The other panel often shows the same folder, or the one above it.
    pub async fn refresh_both(self: &Rc<Self>, side: usize, cursor: Cursor) {
        self.open_now(side, cursor).await;
        self.open_now(1 - side, Cursor::default()).await;
    }

    // ── Copy and move ──

    pub fn transfer(self: &Rc<Self>, moves: bool) {
        let target = self.panel(1 - self.active()).path();
        self.put_files(self.selected_paths(), target, moves);
    }

    fn put_files(self: &Rc<Self>, paths: Vec<PathBuf>, target: PathBuf, moves: bool) {
        if !paths.is_empty() && archives::of(&target).is_some() {
            return self.put_into_archive(paths, target, moves);
        }
        if let Some(archive) = paths.first().filter(|_| moves).and_then(|p| archives::of(p)).filter(|a| a.refuses(Wish::Move).is_none()) {
            return self.move_out_of_archive(archive, paths, target);
        }
        if paths.first().is_some_and(|p| !p.is_absolute()) {
            return self.copy_from_place(paths, target, moves);
        }
        if !moves && self.transfer_in_web(&paths, &target) {
            return;
        }
        let app = self.clone();
        spawn(async move {
            if app.may_leave_for_web(&paths, &target).await {
                let sources: Vec<_> = paths.into_iter().filter_map(|from| Some(Source { to: target.join(from.file_name()?), from })).collect();
                if !sources.is_empty() {
                    app.run_transfer(sources, target, moves, true);
                }
            }
        });
    }

    /// Puts a job into the queue. Problems with single files are shown together at the end.
    /// Without questions existing files are replaced through the Trash.
    pub fn run_transfer(self: &Rc<Self>, sources: Vec<Source>, target: PathBuf, moves: bool, asks: bool) {
        self.run_sources(sources, moves, move |sources, ask| Job::new(sources, &target, moves, asks.then_some(ask)));
    }

    /// The same for a job of another kind.
    pub fn run_sources(self: &Rc<Self>, sources: Vec<Source>, moves: bool, make: impl FnOnce(Vec<Source>, Ask) -> Job + 'static) {
        let app = self.clone();
        spawn(async move {
            if moves && sources.iter().any(|s| links::is_silent(&s.from)) {
                let own = sources.clone();
                let goes_in = move || own.iter().any(|s| links::is_silent(&s.from) && s.from.is_dir() && (exists(&s.to) || !same_disk(&s.from, &s.to)));
                let question = t("This server does not tell links from folders. If there is a link to another folder inside, the files in that other folder will be moved too.");
                if background(goes_in).await && !dialogs::confirm_unlikely(&app.window, t("Move"), question, t("Move")).await {
                    return;
                }
            }
            app.run_job(moves, move |ask| make(sources, ask));
        });
    }

    pub fn run_job(self: &Rc<Self>, moves: bool, make: impl FnOnce(Ask) -> Job + 'static) {
        let app = self.clone();
        spawn(async move {
            app.carry(app.window.upcast_ref(), moves, make).await;
        });
    }

    /// Asks about files that exist already, from any thread but the main one.
    pub fn asking(&self, window: &gtk::Window) -> Ask {
        let window = glib::SendWeakRef::from(window.downgrade());
        Box::new(move |list: Vec<Conflict>| {
            let (sender, receiver) = mpsc::channel();
            let window = window.clone();
            glib::MainContext::default().invoke(move || {
                spawn(async move {
                    let answer = match (App::running(), window.upgrade()) {
                        (Some(app), Some(window)) => app.ask_conflicts(&window, list, true).await,
                        _ => Choice::Cancel.into(),
                    };
                    let _ = sender.send(answer);
                });
            });
            receiver.recv().unwrap_or(Choice::Cancel.into())
        })
    }

    /// The same, with questions over the given window, until everything is done.
    pub async fn carry(self: &Rc<Self>, window: &gtk::Window, moves: bool, make: impl FnOnce(Ask) -> Job) -> Arc<Job> {
        let (side, row) = (self.active(), self.list().cursor());
        let parent = window;
        let ask = self.asking(window);
        let connect = move |server: &Path, asks: bool| {
            let (sender, receiver) = mpsc::channel();
            let server = server.to_path_buf();
            glib::MainContext::default().invoke(move || {
                spawn(async move {
                    let Some(app) = App::running() else { return };
                    app.doubt(&server);
                    let _ = sender.send(app.reach(&server, asks).await);
                });
            });
            receiver.recv().unwrap_or(Err(Refusal { why: String::new(), is_final: true }))
        };
        let job = Arc::new(make(ask).connecting(Box::new(connect)));
        self.queue.add(job.clone());
        let work = job.clone();
        let errors = blocking(move || work.run()).await.unwrap_or_default();
        if !errors.is_empty() {
            const SHOWN: usize = 12;
            let mut text = errors.iter().take(SHOWN).cloned().collect::<Vec<_>>().join("\n\n");
            if errors.len() > SHOWN {
                text += &format!("\n\n{}", tf("+ {0} more", &[&(errors.len() - SHOWN)]));
            }
            dialogs::info(parent, &job.title, &text);
        }
        if errors.is_empty() && job.number.load(std::sync::atomic::Ordering::Relaxed) > 0 {
            self.tell_arrived(&job.target, job.sources.len(), moves);
        }
        let renamed = job.renamed.lock().unwrap().join(", ");
        if !renamed.is_empty() {
            self.toast(&tf("Kept both, because they appeared in the meantime: {0}", &[&renamed]));
        }
        self.queue.remove_later(job.clone(), !errors.is_empty());
        self.refresh_both(side, Cursor { name: None, row: moves.then_some(row) }).await;
        job
    }

    // ── Drag and drop, also with other programs ──

    pub fn connect_drops(self: &Rc<Self>, side: usize) {
        let list = &self.panel(side).list;
        let source = gtk::DragSource::builder().actions(gdk::DragAction::COPY | gdk::DragAction::MOVE).build();
        let app = self.clone();
        source.connect_prepare(move |_, _, _| {
            let list = &app.panel(side).list;
            // Other programs cannot read the paths of a phone
            let folder = list.folder();
            let is_archive = archives::of(&folder.path).is_some();
            if !list.may_drag() || !folder.path.is_absolute() && !is_archive {
                return None;
            }
            let paths: Vec<_> = list.selected().into_iter().map(|i| folder.path_of(&folder.items[i as usize])).collect();
            (!paths.is_empty()).then(|| if is_archive { Taken::new(paths).upcast() } else { file_content(&paths, false) })
        });
        list.add_controller(source);

        let app = self.clone();
        self.accept_files(list, move |x, y| {
            let panel = app.panel(side);
            let folder = panel.list.folder();
            let below = panel.list.item_at(x, y).map(|i| &folder.items[i as usize]).filter(|i| i.is_folder);
            Some(below.map_or_else(|| panel.path(), |i| folder.path_of(i)))
        });
    }

    /// Files let go over the widget go to the folder that belongs to this place.
    pub fn accept_files(self: &Rc<Self>, widget: &impl IsA<gtk::Widget>, target: impl Fn(f64, f64) -> Option<PathBuf> + 'static) {
        let drop = gtk::DropTarget::new(gdk::FileList::static_type(), gdk::DragAction::COPY | gdk::DragAction::MOVE);
        drop.connect_motion(|drop, _, _| if is_shift(drop) { gdk::DragAction::MOVE } else { gdk::DragAction::COPY });
        let app = self.clone();
        drop.connect_drop(move |drop, value, x, y| {
            let (Ok(files), Some(target)) = (value.get::<gdk::FileList>(), target(x, y)) else { return false };
            if let Some(why) = place::of(&target).and_then(|p| p.refuses(Wish::Write)) {
                app.toast(why);
                return false;
            }
            // Letting go over the same folder is a slip of the hand, not a wish for a second copy
            let paths: Vec<_> = files.files().iter().filter_map(taken::path_of).filter(|p| p.parent() != Some(&target) && *p != target).collect();
            app.put_files(paths, target, is_shift(drop));
            true
        });
        widget.add_controller(drop);
    }

    // ── Clipboard, shared with other programs ──

    pub fn copy_to_clipboard(self: &Rc<Self>, cut: bool) {
        let paths = self.selected_paths();
        if paths.is_empty() {
            return;
        }
        let content = if archives::of(&paths[0]).is_some() { Taken::new(paths.clone()).upcast() } else { file_content(&paths, cut) };
        let done = self.window.clipboard().set_content(Some(&content));
        self.toast(&match done {
            Ok(()) if cut => tf("Cut: {0}. Paste with Ctrl+V.", &[&paths.len()]),
            Ok(()) => tf("Copied: {0}. Paste with Ctrl+V.", &[&paths.len()]),
            Err(e) => e.to_string(),
        });
    }

    /// The only selected file, when it is a picture.
    pub fn chosen_image(&self) -> Option<u32> {
        let [n] = self.list().selected()[..] else { return None };
        (self.list().folder().items[n as usize].kind == Kind::Img).then_some(n)
    }

    pub fn copy_image(self: &Rc<Self>) {
        let Some(n) = self.chosen_image() else { return };
        let (app, folder) = (self.clone(), self.list().folder());
        spawn(async move {
            if let Some(path) = app.local_file(&folder, n, true).await {
                app.toast(&app.put_image(&path).await);
            }
        });
    }

    /// Puts the file itself on the clipboard, for a folder, a messenger or a page. Returns what to tell the user.
    /// A program that takes only pictures gets what is seen in a photo.
    pub fn put_file(&self, path: &Path, is_photo: bool) -> String {
        let file = file_content(&[path.to_path_buf()], false);
        self.put(&if is_photo { gdk::ContentProvider::new_union(&[file, Seen::new(path).upcast()]) } else { file })
    }

    pub fn put_files_on_clipboard(&self, paths: &[PathBuf]) -> String {
        self.put(&file_content(paths, false))
    }

    fn put(&self, content: &gdk::ContentProvider) -> String {
        match self.window.clipboard().set_content(Some(content)) {
            Ok(()) => tf("Copied. Paste with {0}", &[&"Ctrl+V"]),
            Err(e) => e.to_string(),
        }
    }

    /// Puts only what is seen on the clipboard, without the name and the data of the camera. Returns what to tell the user.
    pub async fn put_image(&self, path: &Path) -> String {
        let path = path.to_path_buf();
        match background(move || pictures::whole(&path)).await {
            Some(picture) => {
                self.window.clipboard().set_texture(&picture);
                tf("Copied. Paste with {0}", &[&"Ctrl+V"])
            }
            None => t("There is no preview for this kind of file.").into(),
        }
    }

    pub fn paste(self: &Rc<Self>, moves: bool) {
        let app = self.clone();
        spawn(async move {
            let clipboard = app.window.clipboard();
            let mut cut = false;
            let mut paths = clipboard.content().and_downcast::<Taken>().map(|own| own.paths()).unwrap_or_default();
            if paths.is_empty()
                && clipboard.formats().contain_mime_type(GNOME_FILES)
                && let Ok((stream, _)) = clipboard.read_future(&[GNOME_FILES], glib::Priority::DEFAULT).await
            {
                let text = read_all(stream).await;
                let mut lines = text.lines();
                cut = lines.next() == Some("cut");
                paths = lines.filter_map(|l| gio::File::for_uri(l).path()).collect();
            }
            if paths.is_empty()
                && let Ok(value) = clipboard.read_value_future(gdk::FileList::static_type(), glib::Priority::DEFAULT).await
                && let Ok(list) = value.get::<gdk::FileList>()
            {
                paths = list.files().iter().filter_map(|f| f.path()).collect();
            }
            if paths.is_empty() {
                return app.toast(t("There are no files on the clipboard."));
            }
            if cut {
                // What was cut can be pasted only once
                let _ = clipboard.set_content(None::<&gdk::ContentProvider>);
            }
            app.put_files(paths, app.panel(app.active()).path(), cut || moves);
        });
    }

    pub fn copy_path(self: &Rc<Self>) {
        let paths = self.selected_paths();
        if !paths.is_empty() {
            let text =
                paths.iter().map(|p| sites::address_of(p).unwrap_or_else(|| archives::plain_path(p).as_ref().unwrap_or(p).to_string_lossy().into())).collect::<Vec<_>>().join("\n");
            self.window.clipboard().set_text(&text);
            self.toast(t("Path copied."));
        }
    }

    // ── New, rename, duplicate, delete ──

    /// Asks for a name that is valid and free in the folder.
    async fn ask_name(self: &Rc<Self>, title: &str, prompt: &str, suggestion: &str, yes: &str, select: i32, folder: PathBuf, own: Option<PathBuf>) -> Option<String> {
        let (near, listed) = (is_near(&folder), self.list().folder());
        let check = move |name: &str| {
            if let Some(problem) = name_problem(name) {
                return Some(problem.to_string());
            }
            let path = folder.join(name);
            let taken = if near {
                exists(&path) && !own.as_ref().is_some_and(|own| files::is_same_file(own, &path))
            } else {
                // A server is not asked after every letter
                own.as_ref() != Some(&path) && listed.items.iter().any(|i| !i.is_parent && listed.path_of(i) == path)
            };
            taken.then(|| already_exists(name))
        };
        dialogs::ask(&self.window, title, prompt, suggestion, yes, select, check).await
    }

    fn create(self: &Rc<Self>, title: &'static str, suggestion: String, is_folder: bool) {
        let app = self.clone();
        spawn(async move {
            let (side, folder) = (app.active(), app.panel(app.active()).path());
            let Some(name) = app.ask_name(title, t("Name:"), &suggestion, t("Create"), -1, folder.clone(), None).await else { return };
            let path = folder.join(&name);
            if archives::of(&folder).is_some() {
                let title = format!("{title}: {name}");
                let empty = if is_folder { Ok(None) } else { background(empty_file).await.map(Some) };
                let changes = match empty {
                    Ok(None) => Changes { folders: vec![path], ..Changes::default() },
                    Ok(Some(from)) => Changes { add: vec![Source { from, to: path }], ..Changes::default() },
                    Err(e) => return dialogs::info(&app.window, &title, &e.to_string()),
                };
                if app.change_in_archive(&folder, title, changes, Cursor { name: Some(name.into()), row: None }).await && !is_folder && app.active() == side {
                    app.view_selected(true);
                }
                return;
            }
            if let Err(refusal) = app.reach(&folder, false).await {
                return dialogs::info(&app.window, title, &refusal.why);
            }
            let new = path.clone();
            match app
                .work_at(&folder, move || {
                    let result = if is_folder { files::make_folder(&new) } else { files::make_empty_file(&new) };
                    result.map_err(|e| connection::reason(&new, e)).noted(Area::Other, &new)
                })
                .await
            {
                Ok(()) => {
                    history::record(format!("{title}: {name}"), vec![Step::created(path, is_folder)]);
                    app.refresh_both(side, Cursor { name: Some(name.into()), row: None }).await;
                    if !is_folder && app.active() == side {
                        app.view_selected(true);
                    }
                }
                Err(e) => dialogs::info(&app.window, title, &e.to_string()),
            }
        });
    }

    pub fn new_folder(self: &Rc<Self>) {
        self.create(t("New folder"), t("New folder").into(), true);
    }

    pub fn new_file(self: &Rc<Self>) {
        self.create(t("New file"), format!("{}.txt", t("New file")), false);
    }

    /// The file under the cursor, for commands that work on one.
    fn current_path(self: &Rc<Self>) -> Option<PathBuf> {
        let folder = self.list().folder();
        let item = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent);
        if item.is_none() {
            self.toast(t("Select a file or folder first."));
        }
        item.map(|i| folder.path_of(i))
    }

    pub fn rename(self: &Rc<Self>) {
        let Some(path) = self.current_path() else { return };
        let folder = self.list().folder();
        let is_folder = self.list().current().is_some_and(|i| folder.items[i as usize].is_folder);
        let app = self.clone();
        spawn(async move {
            let (side, old) = (app.active(), display_name(&path));
            let folder = path.parent().unwrap_or(&path).to_path_buf();
            // The ending of a file is seldom what someone wants to change
            let stem = if is_folder { old.chars().count() } else { margib_core::names::split_name(&old).0.chars().count() };
            let Some(name) = app.ask_name(t("Rename"), t("Name:"), &old, t("Rename"), stem as i32, folder.clone(), Some(path.clone())).await else { return };
            if name == old {
                return;
            }
            let to = folder.join(&name);
            if archives::of(&folder).is_some() {
                let title = format!("{}: {old}", t("Rename"));
                app.change_in_archive(&folder, title, Changes { rename: vec![(path, to)], ..Changes::default() }, Cursor { name: Some(name.into()), row: None }).await;
                return;
            }
            if let Err(refusal) = app.reach(&folder, false).await {
                return dialogs::info(&app.window, t("Rename"), &refusal.why);
            }
            let (own, new) = (path.clone(), to.clone());
            match app.work_at(&folder, move || files::rename(&own, &new).map_err(|e| connection::reason(&own, e)).noted(Area::Move, &own)).await {
                Ok(()) => {
                    store::move_tags(&path, &to);
                    sizes::forget_in(&path);
                    history::record(format!("{}: {old}", t("Rename")), vec![Step::Moved { from: path, to }]);
                    app.refresh_both(side, Cursor { name: Some(name.into()), row: None }).await;
                }
                Err(e) => dialogs::info(&app.window, t("Rename"), &e.to_string()),
            }
        });
    }

    pub fn duplicate(self: &Rc<Self>) {
        let paths = self.selected_paths();
        let target = self.panel(self.active()).path();
        // From a list of many folders each copy stays next to its original
        if paths.is_empty() {
            return;
        }
        let app = self.clone();
        spawn(async move {
            let sources = background(move || paths.into_iter().map(|from| Source { to: free_path(from.clone()), from }).collect()).await;
            app.run_transfer(sources, target, false, true);
        });
    }

    pub fn delete(self: &Rc<Self>, forever: bool) {
        let paths = self.selected_paths();
        let Some(first) = paths.first() else { return };
        if self.delete_in_web(&paths) {
            return;
        }
        let what = if paths.len() == 1 { display_name(first) } else { paths.len().to_string() };
        if archives::of(first).is_some() {
            return self.delete_in_archive(paths, what);
        }
        let app = self.clone();
        let row = self.list().cursor();
        let folder = self.list().folder();
        let has_folders = self.list().selected().iter().any(|i| folder.items[*i as usize].is_folder);
        spawn(async move {
            let (paths, has_trash) = background(move || {
                // Servers have none, and they are not asked
                let has_trash = paths.iter().all(|p| is_near(p) && trash::is_available(p));
                (paths, has_trash)
            })
            .await;
            let forever = forever || !has_trash;
            let ask = forever || app.options().confirm_delete;
            if ask {
                let is_silent = forever && has_folders && paths.iter().any(|p| links::is_silent(p));
                let (title, question) = if forever {
                    let mut question = tf("Delete permanently: {0}?\nThis cannot be undone.", &[&what]);
                    if is_silent {
                        question += "\n\n";
                        question +=
                            t("This server does not tell links from folders. If there is a link to another folder inside, the files in that other folder will be deleted too.");
                    }
                    (t("Delete Permanently…").trim_end_matches('…'), question)
                } else {
                    (t("Move to Trash"), tf("Move to the Trash: {0}?", &[&what]))
                };
                let is_sure = if is_silent {
                    dialogs::confirm_unlikely(&app.window, title, &question, t("Delete")).await
                } else {
                    dialogs::confirm(&app.window, title, &question, if forever { t("Delete") } else { title }, forever).await
                };
                if !is_sure {
                    return;
                }
            }
            app.delete_now(paths, forever, Some(row)).await;
        });
    }

    /// An archive has no Trash, but the change can be undone as long as the archive is open.
    fn delete_in_archive(self: &Rc<Self>, paths: Vec<PathBuf>, what: String) {
        let (app, row) = (self.clone(), Some(self.list().cursor()));
        spawn(async move {
            let title = t("Remove from the archive");
            let question = tf("Remove from the archive: {0}?\nThis can be undone as long as the archive is open.", &[&what]);
            if app.options().confirm_delete && !dialogs::confirm(&app.window, title, &question, t("Delete"), false).await {
                return;
            }
            let first = paths[0].clone();
            let title = format!("{title}: {what}");
            if app.change_in_archive(&first, title.clone(), Changes { remove: paths, ..Changes::default() }, Cursor { name: None, row }).await {
                app.toast(&title);
            }
        });
    }

    /// Deletes without a question; a move to the Trash can be undone.
    pub async fn delete_now(self: &Rc<Self>, paths: Vec<PathBuf>, forever: bool, row: Option<usize>) {
        let side = self.active();
        let what = if paths.len() == 1 { display_name(&paths[0]) } else { paths.len().to_string() };
        let title = format!("{}: {what}", t(if forever { "Delete" } else { "Move to Trash" }));
        // The note stays as long as it takes
        let note = forever.then(|| self.show_note(t("Deleting…")));
        if let Some(number) = note.filter(|_| paths.first().is_some_and(|p| !is_near(p))) {
            let app = Rc::downgrade(self);
            glib::timeout_add_local_once(Duration::from_secs(3), move || {
                if let Some(app) = app.upgrade() {
                    app.change_note(number, &format!("{} {}", t("Deleting…"), t("Waiting for the server…")));
                }
            });
        }
        if let Some(path) = paths.first()
            && let Err(refusal) = self.reach(path, false).await
        {
            note.into_iter().for_each(|n| self.hide_note(n));
            return dialogs::info(&self.window, t("Delete"), &refusal.why);
        }
        let place = paths.first().cloned().unwrap_or_default();
        let errors = self.work_at(&place, move || remove(title, paths, forever)).await.1;
        self.refresh_both(side, Cursor { name: None, row }).await;
        note.into_iter().for_each(|n| self.hide_note(n));
        if errors.is_empty() {
            self.toast(&if forever { format!("{}: {what}", t("Deleted")) } else { tf("Moved to Trash: {0}", &[&what]) });
        } else {
            dialogs::info(&self.window, t("Delete"), &super::tools::list_of_problems(&errors));
        }
    }

    pub fn undo(self: &Rc<Self>, direction: Direction) {
        let app = self.clone();
        spawn(async move {
            let Ok((message, changed)) = blocking(move || history::run(direction)).await else { return };
            app.toast(&message);
            if changed {
                app.refresh_both(app.active(), Cursor::default()).await;
            }
        });
    }

    // ── Tags ──

    pub fn set_tag(self: &Rc<Self>, tag: u8) {
        let paths = self.selected_paths();
        if paths.is_empty() {
            return;
        }
        let folder = self.list().folder();
        self.list().selected().into_iter().for_each(|i| folder.items[i as usize].set_tag(tag));
        store::set_tags(paths, tag);
        self.list().refresh();
        self.reload(1 - self.active());
    }

    // ── Other programs ──

    pub fn open_file(self: &Rc<Self>, path: &Path) {
        self.open_address(&gio::File::for_path(path).uri());
    }

    pub fn open_link(self: &Rc<Self>, address: &str) {
        self.open_address(address);
    }

    fn open_address(self: &Rc<Self>, address: &str) {
        if address.starts_with("https:") && !has_browser() {
            return self.toast(t("There is no web browser on this computer."));
        }
        let (app, address) = (self.clone(), address.to_string());
        let context = gtk::prelude::WidgetExt::display(&self.window).app_launch_context();
        spawn(async move {
            if let Err(e) = gio::AppInfo::launch_default_for_uri_future(&address, Some(&context)).await {
                app.toast(&if e.matches(gio::IOErrorEnum::NotSupported) { t("No program is set for this kind of file.").to_string() } else { e.message().to_string() });
            }
        });
    }

    /// The terminal of the system in the folder of the active panel, with a command or without.
    pub fn terminal(self: &Rc<Self>, command: &str) {
        self.terminal_in(&self.panel(self.active()).path(), command);
    }

    pub fn terminal_in(self: &Rc<Self>, folder: &Path, command: &str) {
        // After the command the shell stays open, so its output can be read
        let script = format!("{command}\nexec \"${{SHELL:-/bin/bash}}\"");
        let (folder, there) = (folder.to_path_buf(), folder.to_path_buf());
        let start = move || {
            let mut candidates: Vec<Vec<&str>> = vec![
                vec!["xdg-terminal-exec"],
                vec!["gnome-terminal", "--"],
                vec!["ptyxis", "--"],
                vec!["kgx", "--"],
                vec!["konsole", "-e"],
                vec!["x-terminal-emulator", "-e"],
                vec!["xterm", "-e"],
            ];
            candidates.retain(|c| glib::find_program_in_path(c[0]).is_some());
            for mut line in candidates {
                line.extend(["sh", "-c", &script]);
                let words: Vec<&std::ffi::OsStr> = line.iter().map(|w| w.as_ref()).collect();
                let launcher = gio::SubprocessLauncher::new(gio::SubprocessFlags::NONE);
                launcher.set_cwd(&folder);
                if launcher.spawn(&words).is_ok() {
                    return true;
                }
            }
            false
        };
        let app = self.clone();
        spawn(async move {
            if let Err(refusal) = app.reach(&there, true).await {
                return app.toast(&refusal.why);
            }
            // A new program begins only when it is in its folder, and a silent server lets it wait
            if !background(start).await {
                app.toast(t("No program is set for this kind of file."));
            }
        });
    }

    /// The line at the bottom: "cd folder" goes there, anything else runs in a terminal.
    pub fn run_command(self: &Rc<Self>, text: &str) {
        match text.strip_prefix("cd").filter(|rest| rest.is_empty() || rest.starts_with(' ')) {
            Some(folder) => {
                self.navigate(self.active(), &self.full_path(self.active(), margib_core::places::without_quotes(folder)));
                self.list().grab_focus();
            }
            None if !text.is_empty() => self.terminal(text),
            None => {}
        }
    }
}

/// A new file in an archive begins as one here.
fn empty_file() -> margib_core::Result<PathBuf> {
    let path = place::cache_folder("empty")?.join("empty");
    std::fs::write(&path, "")?;
    Ok(path)
}

fn is_shift(drop: &gtk::DropTarget) -> bool {
    let keyboard = drop.widget().and_then(|w| gtk::prelude::WidgetExt::display(&w).default_seat()).and_then(|s| s.keyboard());
    keyboard.is_some_and(|k| k.modifier_state().contains(gdk::ModifierType::SHIFT_MASK))
}

pub fn addresses(paths: &[PathBuf]) -> Vec<String> {
    paths.iter().map(|p| gio::File::for_path(p).uri().into()).collect()
}

/// Files in the forms that other programs understand.
pub(super) fn file_content(paths: &[PathBuf], cut: bool) -> gdk::ContentProvider {
    let list: Vec<gio::File> = paths.iter().map(gio::File::for_path).collect();
    let gnome = format!("{}\n{}", if cut { "cut" } else { "copy" }, addresses(paths).join("\n"));
    gdk::ContentProvider::new_union(&[
        gdk::ContentProvider::for_bytes(GNOME_FILES, &glib::Bytes::from_owned(gnome.into_bytes())),
        gdk::ContentProvider::for_value(&gdk::FileList::from_array(&list).to_value()),
    ])
}

async fn read_all(stream: gio::InputStream) -> String {
    let mut all = Vec::new();
    while let Ok(bytes) = stream.read_bytes_future(65536, glib::Priority::DEFAULT).await {
        if bytes.is_empty() {
            break;
        }
        all.extend_from_slice(&bytes);
    }
    String::from_utf8_lossy(&all).into_owned()
}

/// Without one the system would fetch the page itself to learn what it is.
pub fn has_browser() -> bool {
    gio::AppInfo::default_for_uri_scheme("https").is_some()
}

/// Deletes files, or puts them into the Trash. Gives the number of it in the history, and what went wrong.
pub fn remove(title: String, paths: Vec<PathBuf>, forever: bool) -> (u64, Vec<String>) {
    let _doing = log::doing(Area::Delete);
    let (mut steps, mut errors) = (Vec::new(), Vec::new());
    for path in paths {
        let result = if forever { files::delete(&path, &Cancel::default()) } else { trash::put(&path).map(|bin| steps.push(Step::Trashed { from: path.clone(), bin })) };
        sizes::forget(&path);
        sizes::forget_in(&path);
        if let Err(e) = result {
            errors.push(margib_core::folder::with_path(&path, connection::reason(&path, e)));
        }
    }
    (history::record(title, steps), errors)
}
