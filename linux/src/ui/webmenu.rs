//! What a website offers from its badge: how it stands, sending at once, the page in the browser and a terminal there.

use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::spawn;
use super::tools::button;
use super::website::{Spot, Web, clock};
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::folder::Way;
use margib_core::names::now;
use margib_core::text::{t, tf};
use margib_core::www::kept::How;
use margib_core::www::sftp;
use margib_core::www::site::Website;
use margib_core::www::watch::{Phase, Reason};
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// "a minute ago", for something that was looked at.
pub fn how_long_ago(at: i64) -> String {
    match (now() - at).max(0) / 60 {
        0 => t("just now").into(),
        minutes @ 1..60 => tf("{0} min ago", &[&minutes]),
        _ => clock(at),
    }
}

/// For a shell: whatever the name holds, it stays one word.
fn quoted(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// Opens a shell of the server in the folder of the website.
pub fn terminal_command(site: &Website, folder: &Path) -> String {
    let there = format!("cd {} && exec \"$SHELL\" -l", quoted(&folder.to_string_lossy()));
    let own = sftp::arguments(&site.server).into_iter().filter(|a| a != "-oClearAllForwardings=yes");
    let words = ["ssh".to_string(), "-t".into()].into_iter().chain(own).chain(["--".into(), sftp::host(&site.server).to_string(), there]);
    words.map(|w| if w.bytes().all(|b| b.is_ascii_alphanumeric() || b"-=._:".contains(&b)) { w } else { quoted(&w) }).collect::<Vec<_>>().join(" ")
}

fn closes_menu(button: &gtk::Button) {
    button.connect_clicked(|b| {
        if let Some(menu) = b.ancestor(gtk::Popover::static_type()).and_downcast::<gtk::Popover>() {
            menu.popdown();
        }
    });
}

impl App {
    pub fn show_web_menu(self: &Rc<Self>, side: usize, at: gdk::Rectangle) {
        let Some(spot) = self.spot(side) else { return };
        let web = spot.web;
        let place = (f64::from(at.x()), f64::from(at.y() + at.height()));
        let choice = |symbol, title: &'static str, run: fn(&Rc<App>, &Rc<Web>)| {
            let (app, web) = (self.clone(), web.clone());
            Choice { symbol, ..Choice::new(t(title), || false, move || run(&app, &web)) }
        };
        let (own, both) = (web.clone(), web.clone());
        let site = web.site.borrow().clone();
        let entries = vec![
            Entry::Head(self.web_head(&web)),
            Entry::Line,
            Entry::Choice(Choice {
                is_on: Rc::new(move || own.site.borrow().at_once),
                ..choice("", "Send Changes at Once", |app, web| app.set_at_once(web, !web.site.borrow().at_once))
            }),
            Entry::Choice(Choice {
                is_on: Rc::new(move || both.site.borrow().together),
                stays: true,
                ..choice("", "Panels Walk Together", |app, web| app.change_website(&web.id(), |s| s.together = !s.together))
            }),
            Entry::Line,
            Entry::Choice(Choice { keys: "Ctrl+Shift+K", ..choice("syncFolders", "Compare and Send…", |app, web| app.open_site_window(web)) }),
            Entry::Choice(choice("gitHistory", "History of Sending", |app, web| app.open_web_history(web))),
            Entry::Choice(choice("siteManager", "Open Website", |app, web| app.open_page(web))),
            Entry::Choice(Choice { can: site.server.protocol == "SFTP", ..choice("terminalHere", "Terminal on the Server", |app, web| app.terminal_there(web)) }),
            Entry::Line,
            Entry::Choice(choice("settings", "Settings of the Website…", |app, web| app.web_settings(&web.site.borrow().clone()))),
        ];
        menu::popup(self, &self.panel(side).path_bar, Some(place), entries);
    }

    fn web_head(self: &Rc<Self>, web: &Rc<Web>) -> gtk::Widget {
        let site = web.site.borrow().clone();
        let head = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["repohead"]).build();
        let title = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        title.append(&Icon::new("siteManager", 16));
        title.append(&label(&site.name, "repotitle"));
        title.append(&label(&tf("on {0}", &[&site.server.host]), "small"));
        head.append(&title);
        let (last, at) = (web.status.borrow().last.clone(), web.survey.borrow().at);
        let last = last.map(|l| l.1).or_else(|| web.books.record().sent.values().map(|s| s.at).max());
        let checked = if web.is_looking() { t("Checking the server…").into() } else { tf("Server checked: {0}", &[&how_long_ago(at)]) };
        let lines = [last.map(|at| tf("Last sent: {0}", &[&clock(at)])), (at > 0 || web.is_looking()).then_some(checked)];
        lines.iter().flatten().for_each(|line| head.append(&label(line, "small")));
        if let Some((title, text)) = web.notice() {
            let warning = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).margin_top(6).css_classes(["webwarning"]).build();
            for (words, class) in [(title, "strong"), (text, "small")] {
                warning.append(&gtk::Label::builder().label(words).xalign(0.0).wrap(true).max_width_chars(44).css_classes([class]).build());
            }
            head.append(&warning);
        }
        let line = gtk::Box::builder().spacing(8).homogeneous(true).margin_top(8).build();
        let act = |title: &str, class: &str, run: fn(&Rc<App>, &Rc<Web>)| {
            let (app, web) = (self.clone(), web.clone());
            let made = button(title, class, move || run(&app, &web));
            closes_menu(&made);
            line.append(&made);
        };
        if web.is_looking() {
            act(t("Cancel"), "button", |_, web| web.stop_looking());
        } else {
            act(t("Check Server"), "button", |app, web| app.check_web(web, true));
        }
        let waits = web.count(Way::Up) + web.count(Way::Both);
        match &web.status.borrow().phase {
            Phase::Stopped(Reason::Login) | Phase::NoConnection => act(t("Connect again"), "primary", |app, web| app.connect_web(web)),
            Phase::Stopped(Reason::Server(_)) => act(t("Continue"), "primary", |app, web| app.connect_web(web)),
            _ if waits > 0 => act(&tf("See changes: {0}", &[&waits]), "primary", |app, web| app.open_site_window(web)),
            Phase::Stopped(_) => act(t("Continue"), "primary", |app, web| app.connect_web(web)),
            _ => {}
        }
        head.append(&line);
        head.upcast()
    }

    /// After a break: signs in when that is needed, and sends what waits.
    pub fn connect_web(self: &Rc<Self>, web: &Rc<Web>) {
        if !self.restart_web(web)
            && let Some(watcher) = web.watcher().as_ref()
        {
            watcher.connect();
            watcher.go_on();
        }
        self.check_web(web, true);
    }

    pub fn toggle_at_once(self: &Rc<Self>, side: usize) {
        if let Some(spot) = self.spot(side) {
            let on = !spot.web.site.borrow().at_once;
            self.set_at_once(&spot.web, on);
        }
    }

    pub fn toggle_web(self: &Rc<Self>) {
        if let Some(web) = self.web_here() {
            self.set_at_once(&web, !web.site.borrow().at_once);
        }
    }

    /// The page of the chosen file, or of the shown folder, in the browser.
    /// The panel that shows the website, and the place in it.
    fn side_of(&self, web: &Rc<Web>) -> Option<(usize, Spot)> {
        [self.active(), 1 - self.active()].into_iter().find_map(|side| self.spot(side).filter(|s| Rc::ptr_eq(&s.web, web)).map(|s| (side, s)))
    }

    /// Opens the file under the cursor in the browser, or the website itself.
    pub fn open_page(self: &Rc<Self>, web: &Rc<Web>) {
        let (app, web) = (self.clone(), web.clone());
        spawn(async move {
            let path = app.side_of(&web).map_or_else(PathBuf::new, |(side, spot)| {
                let folder = app.panel(side).list.folder();
                let item = app.panel(side).list.current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent && !i.is_folder && !folder.is_list);
                item.map_or(spot.inside.clone(), |i| spot.inside.join(folder.raw_name(i)))
            });
            let site = web.site.borrow().clone();
            if let Some(address) = site.address_of(&path) {
                return app.open_link(&address);
            }
            let check = |text: &str| web_address(text).is_none().then(|| t("Enter an address that begins with http:// or https://.").to_string());
            let suggestion = format!("https://{}/", site.server.host);
            let prompt = t("Where do visitors find this website?");
            let Some(typed) = dialogs::ask(&app.window_of_server(&site.server), t("Open Website"), prompt, &suggestion, t("Open"), -1, check).await else { return };
            let Some(address) = web_address(&typed) else { return };
            app.change_website(&site.id, |s| s.address = address.clone());
            if let Some(address) = (Website { address, ..site }).address_of(&path) {
                app.open_link(&address);
            }
        });
    }

    pub fn terminal_there(self: &Rc<Self>, web: &Rc<Web>) {
        let site = web.site.borrow().clone();
        if site.server.protocol != "SFTP" {
            return self.toast(t("A terminal on the server needs SFTP."));
        }
        let folder = self.side_of(web).filter(|(_, spot)| spot.is_there).map_or_else(|| site.there.clone(), |(_, spot)| site.there.join(spot.inside));
        self.terminal_in(&glib::home_dir(), &terminal_command(&site, &folder));
    }

    pub fn forget_website(self: &Rc<Self>, site: &Website) {
        let (app, site) = (self.clone(), site.clone());
        spawn(async move {
            let text = t("The files stay on both sides. The program forgets the settings, the history of sending and the earlier versions of files from the server.");
            if dialogs::confirm(&app.window, &tf("Remove the website “{0}” from the list?", &[&site.name]), text, t("Remove"), true).await {
                app.remove_website(&site);
            }
        });
    }

    /// Puts an earlier version of a file back on the server.
    pub fn restore_there(self: &Rc<Self>, web: &Rc<Web>, path: &PathBuf, sum: &str) {
        let record = web.books.theirs().as_ref().and_then(|t| t.files.get(path).cloned());
        let row = margib_core::www::compare::Row {
            path: path.clone(),
            here_path: path.clone(),
            there_path: record.as_ref().map_or(path.clone(), |r| r.0.clone()),
            here: None,
            there: record.map(|r| r.1),
            state: margib_core::www::compare::State::Newer,
        };
        self.run_web(web, tf("Restoring on {0}", &[&web.site.borrow().name]), How::Back, vec![(margib_core::www::work::Task::Restore(sum.into()), row)]);
    }
}

/// Only what a browser opens as a page.
pub fn web_address(text: &str) -> Option<String> {
    let text = text.trim();
    let with = if text.contains("://") || text.is_empty() { text.to_string() } else { format!("https://{text}") };
    let is_web = with.starts_with("http://") || with.starts_with("https://");
    (is_web && glib::Uri::parse(&with, glib::UriFlags::NONE).is_ok_and(|u| u.host().is_some_and(|h| !h.is_empty()))).then_some(with)
}

#[cfg(test)]
mod tests {
    use super::*;
    use margib_core::sites::Site;

    #[test]
    fn a_folder_stays_one_word_for_both_shells() {
        let server = Site { protocol: "SFTP".into(), host: "example.org".into(), port: 2222, user: "jan".into(), ..Default::default() };
        let site = Website::new("shop", Path::new("/home/jan/shop"), server);
        let command = terminal_command(&site, Path::new("/www/it's; rm -rf"));
        // What a shell here makes of it, and then the one on the server
        let words = gtk::glib::shell_parse_argv(&command).unwrap();
        assert!(words.contains(&"-p".into()) && words.contains(&"2222".into()) && words[words.len() - 2] == "example.org");
        let there = gtk::glib::shell_parse_argv(words.last().unwrap()).unwrap();
        assert_eq!((there[0].to_str(), there[1].to_str()), (Some("cd"), Some("/www/it's; rm -rf")));
    }

    #[test]
    fn addresses_for_visitors() {
        assert_eq!(web_address(" example.org/shop ").as_deref(), Some("https://example.org/shop"));
        assert_eq!(web_address("http://localhost:8000").as_deref(), Some("http://localhost:8000"));
        for wrong in ["", "javascript://x", "file:///etc", "https://"] {
            assert_eq!(web_address(wrong), None, "{wrong}");
        }
    }
}
