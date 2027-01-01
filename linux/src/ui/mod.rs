//! The main window.

mod actions;
mod addons;
mod archives;
mod backup;
mod backupback;
mod backupsetup;
mod backupwindow;
mod badge;
mod bars;
mod clone;
mod clouds;
mod code;
mod columns;
mod commander;
mod commands;
mod compare;
mod complete;
mod conflicts;
mod convert;
mod copyto;
mod dialogs;
mod diff;
mod editor;
mod files;
mod find;
mod fit;
mod fold;
mod frames;
mod git;
mod gitconflict;
mod githistory;
mod gitjoin;
mod gitline;
mod gitrows;
mod gitsetup;
mod gitshelf;
mod gitside;
mod gittidy;
mod gitwindow;
mod goto;
mod help;
mod icons;
mod keyring;
mod keys;
mod list;
mod media;
mod memory;
mod menu;
mod multirename;
mod openwith;
mod options;
mod pack;
mod panel;
mod past;
mod pathbar;
mod phone;
mod pictures;
mod playback;
mod player;
mod preview;
mod problemlog;
mod projects;
mod queue;
mod reader;
mod search;
mod select;
mod servers;
mod settings;
mod share;
mod shortcuts;
mod sidebar;
mod split;
pub mod style;
mod table;
mod taken;
mod toolbar;
mod tools;
mod unsent;
mod update;
mod updatechoice;
mod versions;
mod viewer;
mod webfiles;
mod webmenu;
mod websetup;
mod website;
mod webwindow;

use glib_unix::unix_signal_add_local_once;
use gtk::prelude::*;
use gtk::{gdk, glib};
use icons::Icon;
use list::FileList;
use margib_core::Cancel;
use margib_core::store::Settings;
use margib_core::text::{self, plain, t};
use margib_core::{places, transfer};
use options::Options;
use panel::Panel;
use rustix::process::{Signal, getpid, kill_process};
use std::cell::{Cell, OnceCell, RefCell};
use std::path::PathBuf;
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};
use style::{announce, spawn};

/// The program and its window. Both live equally long, so handlers simply hold on to it.
pub struct App {
    pub window: gtk::ApplicationWindow,
    pub menus: menu::Bar,
    panels: [Panel; 2],
    active: Cell<usize>,
    options: RefCell<Options>,
    settings: RefCell<Settings>,
    save_waits: Cell<bool>,
    known: RefCell<panel::Known>,
    comparing: Cell<bool>,
    /// Contents that are being compared for the panels
    contents: RefCell<Cancel>,

    title: gtk::Label,
    toolbar: fit::Fit,
    /// Buttons of the window itself and the texts that explain them
    tips: RefCell<Vec<(gtk::Button, &'static str)>>,
    tools: RefCell<Vec<(&'static str, gtk::Button, Icon)>>,
    sidebar: sidebar::Sidebar,
    mine: projects::Mine,
    webs: website::Webs,
    safes: backup::Safes,
    fold: fold::Fold,
    preview: preview::Preview,
    queue: queue::Queue,
    command_line: gtk::Box,
    /// The folder in which a command would run
    prompt: gtk::Label,
    command: gtk::Entry,
    key_bar: gtk::Box,
    toast: gtk::Label,
    toast_number: Cell<u32>,
    /// Longer operations under way, which Esc cancels
    works: tools::Works,
    updates: update::Updates,
    phones: phone::Phones,
    servers: servers::Servers,
    checking: compare::Checking,
    settings_window: RefCell<Option<gtk::Window>>,
    viewers: RefCell<Vec<Rc<viewer::Viewer>>>,
    /// The window with a file that is on its way to the front, and since when
    coming: RefCell<Option<(Weak<viewer::Viewer>, Instant)>>,
    help: RefCell<Option<Rc<help::Help>>>,
    git: git::State,
    /// The word on the key F5, which takes files out of an archive
    copy_name: RefCell<gtk::Label>,
    /// Everything in the window, with what lies above it
    layer: gtk::Overlay,
    goto: goto::GoTo,
    versions: RefCell<Option<Rc<versions::Versions>>>,
}

thread_local! {
    static APP: OnceCell<Rc<App>> = const { OnceCell::new() };
}

/// A button with a symbol and nothing around it.
pub fn icon_button(symbol: &str, size: i32, class: &str) -> gtk::Button {
    gtk::Button::builder().child(&Icon::new(symbol, size)).css_classes([class]).focusable(false).valign(gtk::Align::Center).build()
}

pub fn set_tip(widget: &(impl IsA<gtk::Widget> + IsA<gtk::Accessible>), text: &str) {
    widget.set_tooltip_text(Some(text));
    widget.update_property(&[gtk::accessible::Property::Label(text)]);
}

/// What a screen reader says about something without a title of its own.
pub fn set_name(widget: &impl IsA<gtk::Accessible>, name: &str) {
    widget.update_property(&[gtk::accessible::Property::Label(name)]);
}

/// A row of a list, with the name that a screen reader says.
pub fn add_row(list: &gtk::ListBox, child: &impl IsA<gtk::Widget>, name: &str) {
    let row = gtk::ListBoxRow::builder().child(child).build();
    set_name(&row, name);
    list.append(&row);
}

pub fn label(text: &str, class: &str) -> gtk::Label {
    gtk::Label::builder().label(text).css_classes([class]).xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::End).build()
}

impl App {
    /// Opens the window, or brings the open one to the front. Folders given by the system get tabs of their own.
    pub fn show(application: &gtk::Application, folders: &[PathBuf]) {
        let app = APP.with(|a| a.get_or_init(|| App::build(application)).clone());
        for folder in folders {
            app.show_in_tab(app.active(), folder);
        }
        app.window.present();
    }

    /// For work in other threads that needs the window.
    fn running() -> Option<Rc<App>> {
        APP.with(|a| a.get().cloned())
    }

    /// Called when the program has ended.
    pub fn finish() {
        phone::look::forget_fetched();
        margib_core::share::tidy();
        APP.with(|a| a.get().into_iter().for_each(|app| app.leave_backups()));
        margib_core::store::finish();
        margib_core::log::finish();
        APP.with(|a| a.get().into_iter().for_each(|app| app.restart_if_updated()));
    }

    fn build(application: &gtk::Application) -> Rc<App> {
        let mut settings = Settings::load();
        options::upgrade(&mut settings);
        let options = Options::load(&settings);
        text::set_language(&options.language);
        commands::set_like_commander(options.commander_keys);
        problemlog::set_on(options.problem_log);
        archives::start();
        style::apply(&options.theme);
        style::set_code_size(options.code.size);
        transfer::set_speed_limit(options.speed_limit);

        let phones = phone::Phones::default();
        phones.restore(&settings);
        let active = settings.number("active", 0.0, 0.0, 1.0) as usize;
        let app = Rc::new(App {
            window: gtk::ApplicationWindow::builder().application(application).icon_name(crate::APP_ID).build(),
            menus: Default::default(),
            panels: [Panel::new("left", &settings), Panel::new("right", &settings)],
            active: Cell::new(active),
            options: RefCell::new(options),
            settings: RefCell::new(settings),
            save_waits: Default::default(),
            known: Default::default(),
            comparing: Default::default(),
            contents: Default::default(),
            title: label("", "title"),
            toolbar: fit::Fit::new(false),
            tips: RefCell::default(),
            tools: Default::default(),
            sidebar: Default::default(),
            mine: Default::default(),
            webs: Default::default(),
            safes: Default::default(),
            preview: Default::default(),
            fold: Default::default(),
            queue: Default::default(),
            command_line: gtk::Box::builder().css_classes(["commandline"]).build(),
            prompt: label("", "prompt"),
            command: gtk::Entry::builder().hexpand(true).css_classes(["field", "mono"]).build(),
            key_bar: gtk::Box::builder().css_classes(["keybar"]).build(),
            toast: gtk::Label::builder().wrap(true).max_width_chars(60).visible(false).halign(gtk::Align::End).valign(gtk::Align::End).css_classes(["toast"]).build(),
            toast_number: Default::default(),
            works: Default::default(),
            updates: Default::default(),
            phones,
            servers: Default::default(),
            checking: Default::default(),
            settings_window: Default::default(),
            viewers: Default::default(),
            coming: Default::default(),
            help: Default::default(),
            git: Default::default(),
            copy_name: Default::default(),
            layer: Default::default(),
            goto: Default::default(),
            versions: Default::default(),
        });
        app.build_window();
        app.apply_language();
        app.apply_options();
        app.watch_keys();
        for side in 0..2 {
            app.connect_panel(side);
            app.reload(side);
        }
        app.activate(active, true);
        app.start_sidebar();
        app.start_updates();
        glib::timeout_add_seconds_local_once(20, || drop(style::blocking(margib_core::share::tidy)));
        app.find_git_program();
        app.start_phones();
        app.start_websites();
        app.start_backups();
        app.offer_unsent();
        // Logging out is an ordinary end, and the process ends as it would without this
        for signal in [Signal::HUP, Signal::TERM] {
            unix_signal_add_local_once(signal.as_raw(), move || {
                margib_core::log::finish();
                // By then the signal does again what it does by default
                glib::idle_add_local_once(move || {
                    let _ = kill_process(getpid(), signal);
                });
            });
        }
        app
    }

    fn build_window(self: &Rc<Self>) {
        // The title bar: icon, menus and buttons of the window
        let bar = gtk::Box::builder().css_classes(["titlebar"]).build();
        bar.append(&gtk::Image::builder().icon_name(crate::APP_ID).pixel_size(18).margin_start(10).margin_end(6).build());
        self.menus.widget.set_hexpand(true);
        self.menus.build(self);
        bar.append(&self.menus.widget);
        for (symbol, class, tip, act) in [
            ("minimize", "windowbutton", "Minimize", (|w| w.minimize()) as fn(&gtk::ApplicationWindow)),
            ("maximize", "windowbutton", "Zoom", |w| if w.is_maximized() { w.unmaximize() } else { w.maximize() }),
            ("close", "windowclose", "Close", |w| w.close()),
        ] {
            let button = icon_button(symbol, 16, class);
            let window = self.window.clone();
            button.connect_clicked(move |_| act(&window));
            bar.append(&button);
            self.tips.borrow_mut().push((button, tip));
        }
        let handle = gtk::WindowHandle::builder().child(&bar).build();
        self.window.set_titlebar(Some(&handle));

        // Name of the folder and the toolbar
        let head = gtk::Box::builder().css_classes(["head"]).build();
        let side = icon_button("toggleSidebar", 19, "tool");
        side.connect_clicked(glib::clone!(
            #[strong(rename_to = app)]
            self,
            move |_| app.change(|o| o.sidebar ^= true)
        ));
        head.append(&side);
        self.tips.borrow_mut().push((side, "Sidebar"));
        self.title.set_margin_start(10);
        head.append(&self.title);
        self.toolbar.set_hexpand(true);
        head.append(&self.toolbar);
        let right_click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
        right_click.connect_pressed(glib::clone!(
            #[strong(rename_to = app)]
            self,
            move |_, _, _, _| toolbar::customize(&app)
        ));
        self.toolbar.add_controller(right_click);
        for (id, ..) in commands::TOOLBAR {
            let Some(command) = commands::find(id) else { continue };
            let icon = Icon::new(command.symbol(), 19);
            let button = gtk::Button::builder().child(&icon).css_classes(["tool"]).focusable(false).build();
            let app = self.clone();
            button.connect_clicked(move |_| command.run(&app));
            self.toolbar.append(&button);
            self.tools.borrow_mut().push((id, button, icon));
        }

        let part = self.settings.borrow().number("split", split::HALF, 0.0, 1.0);
        let middle = split::Split::new([self.panels[0].root.clone().upcast(), self.panels[1].root.clone().upcast()], part);
        middle.set_hexpand(true);
        middle.set_vexpand(true);
        let app = Rc::downgrade(self);
        middle.connect_moved(move |part| {
            if let Some(app) = app.upgrade() {
                app.settings.borrow_mut().set("split", format!("{part:.4}"));
                app.save_soon();
            }
        });
        // In a narrow window both panels need the place of the sidebar
        let body = fit::Fit::new(true);
        body.set_vexpand(true);
        body.append(&self.sidebar.root);
        let app = Rc::downgrade(self);
        self.sidebar.version.connect_clicked(move |_| app.upgrade().iter().for_each(|app| app.check_for_updates()));
        body.append(&middle);
        body.append(&self.preview.root);
        self.let_sides_be_resized(&body, &middle);

        self.prompt.set_max_width_chars(28);
        self.command_line.append(&self.prompt);
        self.command_line.append(&self.command);
        self.command.connect_activate(glib::clone!(
            #[strong(rename_to = app)]
            self,
            move |entry| {
                let text = entry.text();
                entry.set_text("");
                app.run_command(text.trim());
            }
        ));

        self.build_update_bar();
        let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["frame"]).build();
        for part in [
            head.upcast_ref::<gtk::Widget>(),
            self.updates.bar.upcast_ref(),
            body.upcast_ref(),
            self.queue.root.upcast_ref(),
            self.command_line.upcast_ref(),
            self.key_bar.upcast_ref(),
        ] {
            all.append(part);
        }
        let overlay = &self.layer;
        overlay.set_child(Some(&all));
        overlay.add_overlay(&self.toast);
        self.let_panels_fold(&middle, overlay);
        self.window.set_child(Some(overlay));
        self.place_window();
        let app = self.clone();
        self.window.connect_is_active_notify(move |window| {
            if window.is_active() {
                app.refresh_repos();
                app.refresh_webs();
            }
        });
    }

    /// The window gets its last size, but never one that does not fit on the screen.
    fn place_window(self: &Rc<Self>) {
        let screen = self.screen();
        let settings = self.settings.borrow();
        let width = settings.number("width", 1380.0, 700.0, 20_000.0) as i32;
        let height = settings.number("height", 840.0, 400.0, 20_000.0) as i32;
        let room = (screen.width() - 80, screen.height() - 60);
        self.window.set_default_size(width.min(room.0), height.min(room.1));
        // On a small screen the whole of it is needed
        let small = settings.text("maximized").is_none() && (width > room.0 || height > room.1);
        if small || settings.flag("maximized", false) {
            self.window.maximize();
        }
        drop(settings);
        self.window.connect_close_request(glib::clone!(
            #[strong(rename_to = app)]
            self,
            move |_| app.close()
        ));
        // Help, Git and the like would keep the program running. A text with changes still asks about them
        self.window.connect_unrealize(|own| {
            let others = gtk::Window::list_toplevels().into_iter().filter(|w| w != own.upcast_ref::<gtk::Widget>());
            others.filter_map(|w| w.downcast::<gtk::Window>().ok()).for_each(|w| w.close());
        });
    }

    fn close(self: &Rc<Self>) -> glib::Propagation {
        if self.queue.is_working() {
            let app = self.clone();
            spawn(async move {
                let phone = app.is_copying_a_phone().filter(|_| !app.queue.is_lost_at_end());
                let (title, text, yes) = match &phone {
                    Some(text) => (t("Files are still being copied."), text.as_str(), t("Quit")),
                    None => (t("Files are still being copied."), t("Quitting cancels the transfer. Files copied so far stay."), t("Cancel transfer and quit")),
                };
                if dialogs::confirm(&app.window, title, text, yes, phone.is_none()).await {
                    app.queue.cancel_all();
                    app.leave_phones();
                    app.save_now();
                    app.window.destroy();
                }
            });
            return glib::Propagation::Stop;
        }
        let unsent = self.unsent_changes();
        if unsent > 0 && !self.webs.is_leaving.replace(true) {
            let app = self.clone();
            spawn(async move {
                match app.ask_unsent(unsent).await {
                    Some(true) => app.send_all_webs().await,
                    Some(false) => {}
                    None => return app.webs.is_leaving.set(false),
                }
                app.window.close();
                // A text with changes may keep the program open
                app.webs.is_leaving.set(false);
            });
            return glib::Propagation::Stop;
        }
        // Texts with changes ask about them, and the program stays until each has its answer
        let changed: Vec<_> = self.viewers.borrow().iter().filter(|v| v.is_changed()).cloned().collect();
        if !changed.is_empty() {
            changed.iter().for_each(|v| v.window.close());
            return glib::Propagation::Stop;
        }
        let open: Vec<_> = self.viewers.borrow().clone();
        self.save_now();
        open.iter().for_each(|v| v.window.destroy());
        glib::Propagation::Proceed
    }

    pub fn screen(&self) -> gdk::Rectangle {
        let display = gtk::prelude::WidgetExt::display(&self.window);
        let own = self.window.surface().and_then(|s| display.monitor_at_surface(&s));
        let monitor = own.or_else(|| display.monitors().item(0).and_downcast());
        monitor.map_or(gdk::Rectangle::new(0, 0, 1366, 768), |m| m.geometry())
    }

    pub fn screen_height(&self) -> i32 {
        self.screen().height()
    }

    // ── Panels ──

    pub fn active(&self) -> usize {
        self.active.get()
    }

    pub fn panel(&self, side: usize) -> &Panel {
        &self.panels[side]
    }

    /// The list of the active panel.
    pub fn list(&self) -> &FileList {
        &self.panels[self.active()].list
    }

    pub fn activate(self: &Rc<Self>, side: usize, focus: bool) {
        // The cursor is never in a panel that cannot be seen
        if self.fold.side() == Some(side) {
            self.fold_panel(None, false);
        }
        let is_other = self.active.replace(side) != side;
        for (n, panel) in self.panels.iter().enumerate() {
            panel.set_active(n == side);
        }
        if focus {
            self.panels[side].list.grab_focus();
        }
        self.show_place();
        self.show_tools();
        if is_other {
            self.show_preview();
            self.save_soon();
        }
    }

    /// The place of a hidden button stays, so the other ones never move under the pointer.
    fn show_tool(&self, id: &str, on: bool) {
        for (_, button, _) in self.tools.borrow().iter().filter(|(own, ..)| *own == id) {
            button.set_opacity(if on { 1.0 } else { 0.0 });
            button.set_can_target(on);
        }
    }

    /// Buttons of commands that cannot be used now are gray.
    fn show_tools(&self) {
        for (id, button, _) in self.tools.borrow().iter() {
            button.set_sensitive(commands::find(id).is_some_and(|c| c.can_run(self)));
        }
        self.show_git_tools();
    }

    /// The title and the marked row of the sidebar follow the active panel.
    fn show_place(self: &Rc<Self>) {
        let path = self.panels[self.active()].path();
        let name = panel::place_name(&path);
        self.title.set_text(&name);
        self.prompt.set_text(&format!("{name} ❯"));
        self.window.set_title(Some(&format!("{name} — MarGib Files")));
        self.sidebar.mark(&path);
        self.show_refusals();
    }

    // ── Settings ──

    pub fn options(&self) -> std::cell::Ref<'_, Options> {
        self.options.borrow()
    }

    /// Changes settings and applies only what is different, so a click never reads folders without need.
    pub fn change(self: &Rc<Self>, change: impl FnOnce(&mut Options)) {
        let before = self.options.borrow().clone();
        change(&mut self.options.borrow_mut());
        let mut now = self.options.borrow().clone();
        if now == before {
            return;
        }
        if now.font_size != before.font_size {
            // Dates and sizes have to fit in letters of the new size
            now.columns = now.columns.map(|c| if c > 0.0 { (c * now.font_size / before.font_size).clamp(36.0, 400.0) } else { c });
            self.options.borrow_mut().columns = now.columns;
        }
        transfer::set_speed_limit(now.speed_limit);
        style::set_code_size(now.code.size);
        if now.language != before.language {
            text::set_language(&now.language);
            self.apply_language();
        }
        if now.commander_keys != before.commander_keys {
            commands::set_like_commander(now.commander_keys);
            self.apply_language();
        }
        if now.theme != before.theme || now.language != before.language {
            style::apply(&now.theme);
        }
        self.apply_options();
        let places = |o: &Options| (o.update_from_server, o.update_from_github, o.update_from_own, o.update_own.clone());
        if places(&now) != places(&before) {
            self.change_update_places();
        }
        if now.problem_log != before.problem_log {
            problemlog::set_on(now.problem_log);
        }
        if now.preview != before.preview || now.language != before.language || now.commander_keys != before.commander_keys {
            self.show_preview();
        }
        if now.default_sort != before.default_sort {
            self.known.borrow_mut().clear();
            (0..2).for_each(|side| self.set_sort(side, now.sort()));
        } else if now.folders_first != before.folders_first {
            (0..2).for_each(|side| self.set_sort(side, panel::Sort { folders_first: now.folders_first, ..self.panels[side].sort() }));
        }
        if now.git != before.git || now.git_ignored != before.git_ignored {
            (0..2).for_each(|side| self.find_repo(side));
        }
        if now.hidden != before.hidden || now.auto_sizes != before.auto_sizes {
            (0..2).for_each(|side| self.reload(side));
        }
        self.save_soon();
    }

    /// Bars, columns and icons as they are set now.
    fn apply_options(self: &Rc<Self>) {
        let o = self.options();
        self.sidebar.root.set_visible(o.sidebar);
        self.preview.root.set_visible(o.preview);
        self.hide_hint();
        self.toolbar.set_visible(o.toolbar);
        self.command_line.set_visible(o.command_line);
        self.key_bar.set_visible(o.key_bar);
        for panel in &self.panels {
            panel.list.set_look(o.font_size, o.columns, o.attributes, Duration::from_millis(o.tip_delay.into()));
        }
        self.arrange_toolbar(&o);
    }

    pub fn apply_language(self: &Rc<Self>) {
        self.menus.show_names(self);
        self.build_key_bar();
        for (id, button, _) in self.tools.borrow().iter() {
            if let Some(command) = commands::find(id) {
                set_tip(button, &command.tip(self));
            }
        }
        for (button, tip) in self.tips.borrow().iter() {
            let keys = commands::find("toggleSidebar").filter(|_| *tip == "Sidebar").map(|c| format!(" ({})", commands::show_keys(c.first_key())));
            set_tip(button, &(t(tip).to_string() + &keys.unwrap_or_default()));
        }
        self.command.set_placeholder_text(Some(t("Command, or cd folder")));
        self.command.update_property(&[gtk::accessible::Property::Label(t("Command, or cd folder"))]);
        for (n, panel) in self.panels.iter().enumerate() {
            panel.apply_language(self);
            if panel.is_empty() {
                self.show_rows(n);
            }
            self.show_head(n);
            panel.list.update_property(&[gtk::accessible::Property::Label(t(if n == 0 { "Left panel" } else { "Right panel" }))]);
            self.show_footer(n);
        }
        self.queue.apply_language();
        self.show_update();
        self.build_sidebar();
        help::reopen(self);
    }

    fn build_key_bar(self: &Rc<Self>) {
        self.forget_targets();
        while let Some(child) = self.key_bar.first_child() {
            self.key_bar.remove(&child);
        }
        for (id, title) in commands::KEY_BAR {
            // The last one has no key as in Total Commander, where F3 does the same
            let Some(command) = commands::find(id).filter(|c| !c.first_key().is_empty()) else { continue };
            let line = gtk::Box::builder().spacing(7).halign(gtk::Align::Center).build();
            line.append(&label(&commands::show_keys(command.first_key()), "cap"));
            let name = label(plain(title), "name");
            if id == "copyToOther" {
                self.copy_name.replace(name.clone());
            }
            if self.fold.side().is_some() && matches!(id, "copyToOther" | "moveToOther") {
                // In a narrow window the folder gives way to the name
                let words = fit::Fit::generous();
                name.set_hexpand(true);
                words.append(&name);
                words.append(&self.target_label());
                line.append(&words);
            } else {
                line.append(&name);
            }
            let button = gtk::Button::builder().child(&line).css_classes(["key"]).hexpand(true).focusable(false).build();
            let app = self.clone();
            button.connect_clicked(move |_| command.run(&app));
            self.key_bar.append(&button);
        }
        self.show_strip();
        self.show_refusals();
    }

    /// Function keys that do nothing here are dimmed, and say why.
    fn show_refusals(&self) {
        self.copy_name.borrow().set_text(plain(if self.archive_of(self.active()).is_some() { "Extract" } else { "Copy" }));
        let mut button = self.key_bar.first_child();
        for command in commands::KEY_BAR.iter().filter_map(|(id, _)| commands::find(id)) {
            let Some(own) = button else { return };
            let why = command.refusal(self);
            if why.is_some() {
                own.add_css_class("off")
            } else {
                own.remove_css_class("off")
            }
            own.set_tooltip_text(why);
            button = own.next_sibling();
        }
    }

    /// Written a moment later, so many changes in a row are one file.
    pub fn save_soon(self: &Rc<Self>) {
        if !self.save_waits.replace(true) {
            let app = self.clone();
            glib::timeout_add_local_once(Duration::from_millis(600), move || app.save_now());
        }
    }

    fn save_now(&self) {
        self.save_waits.set(false);
        let mut s = self.settings.borrow_mut();
        self.options().save(&mut s);
        self.panels.iter().for_each(|p| p.save(&mut s, &self.known.borrow()));
        s.set("active", self.active().to_string());
        self.phones.save(&mut s);
        s.set_flag("maximized", self.window.is_maximized());
        if !self.window.is_maximized() && !self.window.is_fullscreen() && self.window.is_mapped() {
            let (width, height) = self.window.default_size();
            s.set("width", width.to_string());
            s.set("height", height.to_string());
        }
        s.save();
        places::save();
    }

    // ── Messages ──

    /// A short note in the corner that goes away by itself.
    pub fn toast(self: &Rc<Self>, text: &str) {
        self.toast_for(Duration::from_millis(2200 + 40 * text.chars().count().min(120) as u64), text);
    }

    fn toast_for(self: &Rc<Self>, time: Duration, text: &str) {
        let number = self.show_note(text);
        let app = self.clone();
        glib::timeout_add_local_once(time, move || app.hide_note(number));
    }

    /// A note that stays until it is hidden by its number, or another one comes.
    fn show_note(&self, text: &str) -> u32 {
        self.toast.set_text(text);
        self.toast.set_visible(true);
        announce(&self.toast, text);
        self.toast_number.set(self.toast_number.get() + 1);
        self.toast_number.get()
    }

    /// Other words in a note that is still there.
    fn change_note(&self, number: u32, text: &str) {
        if self.toast_number.get() == number {
            self.toast.set_text(text);
        }
    }

    fn hide_note(&self, number: u32) {
        if self.toast_number.get() == number {
            self.toast.set_visible(false);
        }
    }

    fn watch_keys(self: &Rc<Self>) {
        let app = self.clone();
        let keys = keys::first(move |key, code, state| if app.key(commands::plain_key(key, code), key, state) { glib::Propagation::Stop } else { glib::Propagation::Proceed });
        self.window.add_controller(keys);
        keys::watch(&self.window);
        let app = self.clone();
        self.window.connect_is_active_notify(move |_| drop(app.coming.take()));
    }

    /// Whether the key was for the window; the other ones go on to what has the focus.
    fn key(self: &Rc<Self>, key: gdk::Key, typed: gdk::Key, state: gdk::ModifierType) -> bool {
        use gdk::ModifierType as Mods;
        // Whatever the system does with the keyboard, no key works on files under an open question
        if let Some(question) = dialogs::asking() {
            question.present();
            return true;
        }
        // Keys pressed right after a file was opened are meant for its window, which gets the keyboard only a moment later
        let coming = self.coming.borrow().as_ref().filter(|(_, since)| since.elapsed() < Duration::from_secs(1)).and_then(|(viewer, _)| viewer.upgrade());
        if let Some(viewer) = coming {
            viewer.key(key, state);
            return true;
        }
        let mut mods = state & (Mods::CONTROL_MASK | Mods::SHIFT_MASK | Mods::ALT_MASK | Mods::SUPER_MASK);
        // These signs count, not the keys, because they need Shift on some keyboards and on others not
        let is_sign = matches!(key, gdk::Key::plus | gdk::Key::minus | gdk::Key::slash);
        if is_sign && (mods - Mods::SHIFT_MASK - Mods::ALT_MASK).is_empty() {
            mods -= Mods::SHIFT_MASK;
        }
        if let Some(is_own) = self.goto_key(key, typed, mods) {
            return is_own;
        }
        let side = self.active();
        let panel = &self.panels[side];
        let typing = gtk::prelude::RootExt::focus(&self.window).is_some_and(|w| w.is::<gtk::Text>());
        if key == gdk::Key::Escape && (self.cancel_opening(side) || !typing && self.cancel_works()) {
            return true;
        }
        if panel.filter.has_visible_focus() || typing && panel.is_filtering_now() {
            match key {
                gdk::Key::Escape => {
                    self.close_filter(side);
                    return true;
                }
                gdk::Key::Return | gdk::Key::Down => {
                    panel.list.grab_focus();
                    return true;
                }
                _ => {}
            }
        }
        if let Some(command) = commands::for_key(key, mods, typing) {
            command.run(self);
            return true;
        }
        if typing || !panel.list.has_focus() {
            return false;
        }
        let is_plain = (mods - Mods::SHIFT_MASK).is_empty();
        let sign = typed.to_unicode().filter(|c| is_plain && !c.is_control() && *c != ' ');
        match key {
            gdk::Key::Return if mods.is_empty() => self.open_selected(side),
            gdk::Key::space if mods.is_empty() && commands::is_like_commander() => self.mark_and_count(),
            gdk::Key::space if mods.is_empty() => self.view_selected(false),
            gdk::Key::space if mods == Mods::SHIFT_MASK => panel.list.mark_and_go_down(),
            gdk::Key::Insert if mods.is_empty() => panel.list.mark_and_go_down(),
            // Also without the numeric keypad, which many laptops do not have
            _ if sign == Some('+') => self.select_by_pattern(true),
            _ if sign == Some('-') => self.select_by_pattern(false),
            _ if sign == Some('*') => commands::find("invertSelection").into_iter().for_each(|c| c.run(self)),
            gdk::Key::F10 if mods.is_empty() => self.menus.open(self, 0),
            gdk::Key::F10 if mods == Mods::SHIFT_MASK => self.show_context_menu(side, 40.0, 60.0),
            gdk::Key::Menu => self.show_context_menu(side, 40.0, 60.0),
            gdk::Key::Escape if panel.has_filter() => self.close_filter(side),
            gdk::Key::Escape if panel.is_flat() => self.toggle_flat(),
            _ => match sign {
                Some(letter) if self.options().typing_filters => self.open_filter(side, letter.encode_utf8(&mut [0; 4])),
                Some(letter) => panel.list.jump_to(letter),
                None => return false,
            },
        }
        true
    }
}
