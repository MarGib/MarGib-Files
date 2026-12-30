//! A website as the user describes it: its two folders, its address, and what is never sent.

use super::icons::Icon;
use super::style::{background, blocking, spawn};
use super::tools::{bottom, button, cancel_button, field};
use super::webmenu::web_address;
use super::{App, dialogs, label, set_name};
use gtk::glib;
use gtk::prelude::*;
use margib_core::names::display_name;
use margib_core::sites::{self, Site};
use margib_core::text::{t, tf};
use margib_core::www::server::lacks_sftp;
use margib_core::www::site::Website;
use margib_core::www::skip::{Skip, is_secret};
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// The rules as buttons: a click on one of them takes it away.
struct Rules {
    window: glib::WeakRef<gtk::Window>,
    root: gtk::FlowBox,
    list: RefCell<Vec<String>>,
}

impl Rules {
    fn new(window: &gtk::Window, skip: &Skip) -> Rc<Self> {
        let root = gtk::FlowBox::builder().selection_mode(gtk::SelectionMode::None).max_children_per_line(30).column_spacing(6).row_spacing(6).css_classes(["rules"]).build();
        set_name(&root, t("Never send these files"));
        let rules = Rc::new(Rules { window: window.downgrade(), root, list: RefCell::new(skip.rules().to_vec()) });
        rules.show();
        rules
    }

    fn show(self: &Rc<Self>) {
        self.root.remove_all();
        for rule in self.list.borrow().iter() {
            let line = gtk::Box::builder().spacing(5).build();
            line.append(&gtk::Label::new(Some(rule)));
            line.append(&Icon::new("close", 9));
            let title = tf("Remove “{0}”", &[rule]);
            let chip = gtk::Button::builder().child(&line).css_classes(["chip", "rule"]).tooltip_text(&title).build();
            chip.update_property(&[gtk::accessible::Property::Label(&title)]);
            let (own, rule) = (self.clone(), rule.clone());
            chip.connect_clicked(move |_| own.remove(rule.clone()));
            self.put(&chip);
        }
    }

    fn put(&self, chip: &gtk::Button) {
        let place = gtk::FlowBoxChild::builder().child(chip).focusable(false).halign(gtk::Align::Start).build();
        self.root.append(&place);
    }

    fn remove(self: &Rc<Self>, rule: String) {
        let own = self.clone();
        spawn(async move {
            let Some(window) = own.window.upgrade() else { return };
            let text = t("These files usually hold passwords. On the server everybody who knows the address could download them.");
            if is_secret(&rule) && !dialogs::confirm_unlikely(&window, &tf("Send “{0}” too?", &[&rule]), text, t("Remove from List")).await {
                return;
            }
            own.list.borrow_mut().retain(|r| *r != rule);
            own.show();
        });
    }

    fn add(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move {
            let Some(window) = own.window.upgrade() else { return };
            let text = t("A name, also with * and ?, fits in every folder: *.log. With a slash in front it fits only at the top: /stats.");
            let check = |text: &str| text.is_empty().then(|| t("Enter a name.").to_string());
            let Some(rule) = dialogs::ask(&window, t("Never send these files"), text, "", t("Add"), 0, check).await else { return };
            let mut list = own.list.borrow_mut();
            for rule in Skip::new([rule]).rules() {
                if !list.contains(rule) {
                    list.push(rule.clone());
                }
            }
            drop(list);
            own.show();
        });
    }

    fn skip(&self) -> Skip {
        Skip::new(self.list.borrow().iter())
    }
}

/// The panel with a server, and the one with a folder of this computer.
fn sides(app: &App) -> Option<(usize, Site)> {
    let server = |side: usize| sites::address_of(&app.panel(side).path()).and_then(|a| Site::at(&a));
    match [server(0), server(1)] {
        [Some(site), None] => Some((0, site)),
        [None, Some(site)] => Some((1, site)),
        _ => None,
    }
}

impl App {
    /// The folders of both panels, when one of them is on a server where websites live.
    pub fn pair(&self) -> Option<Website> {
        let (side, mut server) = sides(self)?;
        if server.folder.is_empty() {
            server.folder = "/".into();
        }
        let here = self.panel(1 - side).list.folder();
        let is_folder = here.place.is_none() && !here.is_list && here.error.is_none();
        let path = self.panel(1 - side).path();
        is_folder.then(|| Website::new(&display_name(&path), &path, server))
    }

    pub fn new_website(self: &Rc<Self>) {
        let Some(site) = self.pair() else {
            let text = t("Open the folder of the website in one panel, and its folder on the server (SFTP, FTPS or FTP) in the other one. Then choose this command again.");
            return dialogs::info(&self.window, t("New Website"), text);
        };
        let known = self.websites().into_iter().find(|s| s.here == site.here && s.there == site.there && s.server.address() == site.server.address());
        self.edit_website(known.as_ref().unwrap_or(&site), known.is_none());
    }

    /// Panels cannot show a server without SFTP, but a website can live there. False when that is not the reason.
    pub async fn offer_shell(self: &Rc<Self>, address: &str, password: Option<String>) -> bool {
        let Some(server) = Site::at(address).filter(|s| s.protocol == "SFTP") else { return false };
        let own = server.clone();
        if !blocking(move || lacks_sftp(&own, password)).await.unwrap_or(false) {
            return false;
        }
        let known = self.websites().into_iter().find(|s| s.server.address() == server.address() && (server.folder.is_empty() || s.there == Path::new(&server.folder)));
        if let Some(site) = known {
            if let Some(web) = self.open_web(&site).await {
                self.open_site_window(&web);
            }
            return true;
        }
        let text = t("This server offers only SCP, so a panel cannot show it. A website can be sent to it: choose its folder here and its folder on the server.");
        if dialogs::confirm(&self.window, &server.host, text, t("New Website"), false).await {
            let here = self.panel(0).path();
            let folder = if server.folder.is_empty() { "/".into() } else { server.folder.clone() };
            self.edit_website(&Website::new(&display_name(&here), &here, Site { folder, ..server }), true);
        }
        true
    }

    pub fn web_settings(self: &Rc<Self>, site: &Website) {
        self.edit_website(site, false);
    }

    pub fn edit_website(self: &Rc<Self>, site: &Website, is_new: bool) {
        let title = if is_new { t("New Website") } else { t("Settings of the Website") };
        let (window, body) = dialogs::frame(&self.window_of_server(&site.server), title, 660);
        window.set_modal(true);
        let entry = |text: &str| gtk::Entry::builder().text(text).activates_default(true).build();
        let (name, address) = (entry(&site.name), entry(&site.address));
        address.set_placeholder_text(Some("https://example.org"));
        let (here, there) = (entry(&site.here.to_string_lossy()), entry(&site.there.to_string_lossy()));
        let row = |parts: [gtk::Box; 2]| {
            let row = gtk::Box::builder().spacing(12).homogeneous(true).build();
            parts.iter().for_each(|p| row.append(p));
            body.append(&row);
        };
        row([field(t("Name"), &name), field(t("Address for visitors, for “Open Website”"), &address)]);
        row([field(t("On this computer"), &here), field(&tf("On the server {0}", &[&site.server.host]), &there)]);

        let rules = Rules::new(&window, &site.skip);
        let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
        let head = gtk::Box::builder().build();
        let title = label(t("Never send these files"), "small");
        title.set_hexpand(true);
        head.append(&title);
        let own = rules.clone();
        head.append(&button(&format!("+ {}", t("Add…")), "link", move || own.add()));
        column.append(&head);
        column.append(
            &gtk::ScrolledWindow::builder()
                .child(&rules.root)
                .hscrollbar_policy(gtk::PolicyType::Never)
                .propagate_natural_height(true)
                .max_content_height(132)
                .css_classes(["rulebox"])
                .build(),
        );
        body.append(&column);

        let at_once = gtk::Switch::builder().active(site.at_once).valign(gtk::Align::Start).build();
        let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).hexpand(true).build();
        words.append(&label(t("Send changes at once after saving"), "strong"));
        let explained = t(
            "It begins after the first comparison. The program stops and asks when somebody has changed the same file on the server, when more than 20 files change at a time, and when something would have to be deleted on the server.",
        );
        words.append(&gtk::Label::builder().label(explained).xalign(0.0).wrap(true).css_classes(["small"]).build());
        at_once.update_property(&[gtk::accessible::Property::Label(t("Send changes at once after saving")), gtk::accessible::Property::Description(explained)]);
        let part = gtk::Box::builder().spacing(12).css_classes(["webpart"]).build();
        part.append(&words);
        part.append(&at_once);
        body.append(&part);

        if !is_new {
            let (app, site) = (self.clone(), site.clone());
            let own = window.downgrade();
            let clear = button(t("Clear Earlier Versions…"), "link", move || {
                let (app, site) = (app.clone(), site.clone());
                if let Some(window) = own.upgrade() {
                    spawn(async move { app.clear_earlier(&window, &site).await });
                }
            });
            clear.set_halign(gtk::Align::Start);
            body.append(&clear);
        }
        let problem = gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["problem"]).visible(false).build();
        body.append(&problem);
        let note = label(t("Nothing is sent or deleted now."), "small");
        let save = button(if is_new { t("Save and Compare") } else { t("Save") }, "primary", || ());
        body.append(&bottom(&note, &[&cancel_button(&window), &save]));
        window.set_default_widget(Some(&save));

        let (app, old, own, first) = (self.clone(), site.clone(), window.downgrade(), name.clone());
        save.connect_clicked(move |_| {
            let Some(window) = own.upgrade() else { return };
            let typed = address.text().trim().to_string();
            let site = Website {
                name: name.text().trim().to_string(),
                here: if here.text().trim().is_empty() { PathBuf::new() } else { app.full_path(app.active(), &here.text()) },
                there: PathBuf::from(there.text().trim()),
                address: if typed.is_empty() { typed.clone() } else { web_address(&typed).unwrap_or_default() },
                skip: rules.skip(),
                at_once: old.at_once && at_once.is_active(),
                ..old.clone()
            };
            let wrong = if site.name.is_empty() {
                Some((&name, t("Enter a name.")))
            } else if !typed.is_empty() && site.address.is_empty() {
                Some((&address, t("Enter an address that begins with http:// or https://.")))
            } else if !site.here.is_absolute() || site.here == Path::new("/") {
                Some((&here, t("Enter the folder of the website.")))
            } else if !site.there.is_absolute() {
                Some((&there, t("Enter the folder on the server. It begins with a slash.")))
            } else {
                None
            };
            if let Some((entry, why)) = wrong {
                problem.set_text(why);
                problem.set_visible(true);
                entry.grab_focus();
                return;
            }
            let (app, wants) = (app.clone(), at_once.is_active() && !old.at_once);
            spawn(async move { app.save_website(&window, site, is_new, wants).await });
        });
        window.present();
        first.grab_focus();
    }

    async fn save_website(self: &Rc<Self>, window: &gtk::Window, site: Website, is_new: bool, at_once: bool) {
        let own = site.here.clone();
        if !self.work_at(&site.here, move || own.is_dir()).await {
            return dialogs::info(window, &site.name, t("This folder is not there now."));
        }
        if is_new && site.server.protocol == "FTP" {
            let text = t("This connection sends the password and the files without encryption. Ask the hosting company about SFTP or FTPS.");
            if !dialogs::confirm(window, t("Not encrypted"), text, t("Save"), false).await {
                return;
            }
        }
        window.close();
        self.put_website(site.clone());
        let Some(web) = self.open_web(&site).await else { return };
        if at_once {
            self.set_at_once(&web, true);
        }
        if is_new {
            self.find_web(0);
            self.find_web(1);
            self.open_site_window(&web);
        }
    }

    async fn clear_earlier(self: &Rc<Self>, window: &gtk::Window, site: &Website) {
        let text = t("Files on both sides stay as they are, but replaced and deleted versions from the server cannot be brought back any more.");
        if dialogs::confirm(window, t("Clear the earlier versions of this website?"), text, t("Clear"), true).await
            && let Some(web) = self.open_web(site).await
        {
            let books = web.books.clone();
            background(move || books.kept.clear()).await;
            self.toast(t("The earlier versions were cleared."));
        }
    }
}
