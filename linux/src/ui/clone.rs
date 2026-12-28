//! Bringing a repository from a server, or beginning one in a folder.

use super::git::{Desk, Way, counter, tell};
use super::projects::short_problem;
use super::style::spawn;
use super::tools::{bottom, button, cancel_button, field};
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::Cancel;
use margib_core::git::address::Address;
use margib_core::git::clone::{self, Refusal};
use margib_core::git::run::Progress;
use margib_core::git::{self, Problem, Reason, Repository};
use margib_core::text::{t, tf};
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;

impl App {
    pub fn clone_repository(self: &Rc<Self>) {
        if self.git_program().is_none() {
            return self.offer_git(self.window.upcast_ref());
        }
        let side = self.active();
        let (window, content) = dialogs::frame(&self.window, t("Clone Repository"), 560);
        let (address, folder, name) = (gtk::Entry::new(), gtk::Entry::new(), gtk::Entry::new());
        address.set_placeholder_text(Some("https://github.com/…"));
        // One repository inside of another is seldom what is wanted, so it goes beside it
        let beside = self.repo_of(side).and_then(|repo| repo.place.root.parent().map(Path::to_path_buf));
        let here = beside.unwrap_or_else(|| self.panel(side).path());
        folder.set_text(&if here.is_absolute() { here } else { glib::home_dir() }.to_string_lossy());
        content.append(&field(t("Address"), &address));
        let second = gtk::Box::builder().spacing(14).build();
        second.append(&field(t("Into Folder"), &folder));
        second.append(&field(t("Name"), &name));
        content.append(&second);

        // The name follows the address until somebody writes another one
        let follows = Rc::new(Cell::new(true));
        let (own, is_free, writes) = (name.clone(), follows.clone(), Rc::new(Cell::new(false)));
        let by_us = writes.clone();
        address.connect_changed(move |address| {
            if is_free.get() {
                by_us.set(true);
                own.set_text(&clone::address(&address.text()).map_or(String::new(), |a| clone::name_of(&a)));
                by_us.set(false);
            }
        });
        name.connect_changed(move |name| {
            if !writes.get() {
                follows.set(name.text().is_empty());
            }
        });

        let note = label("", "bad");
        let start = {
            let (app, own, note) = (self.clone(), window.downgrade(), note.clone());
            let (address, folder, name) = (address.clone(), folder.clone(), name.clone());
            move || {
                let url = match clone::address(&address.text()) {
                    Ok(url) => url,
                    Err(why) => {
                        note.set_text(t(match why {
                            Refusal::Form => "Enter an address that begins with https:// or ssh://, or like git@server:path.",
                            Refusal::Password => "Take the password out of the address. Git would keep it in a file that anybody can read, and asks for it by itself.",
                        }));
                        address.grab_focus();
                        return;
                    }
                };
                let name = name.text().trim().to_string();
                if name.is_empty() || name.contains('/') || matches!(name.as_str(), "." | "..") {
                    return note.set_text(t("Enter a name."));
                }
                let into = app.full_path(side, &folder.text());
                if !into.is_absolute() {
                    return note.set_text(t("This folder is not there now."));
                }
                if let Some(window) = own.upgrade() {
                    window.close();
                }
                let app = app.clone();
                spawn(async move { app.bring(side, url, into.join(name)).await });
            }
        };
        let main = button(t("Clone"), "primary", start);
        let or = gtk::Box::builder().spacing(10).css_classes(["limits"]).build();
        let words = label(t("Or begin a new repository in this folder, with the files that are in it."), "small");
        words.set_hexpand(true);
        words.set_wrap(true);
        words.set_ellipsize(gtk::pango::EllipsizeMode::None);
        or.append(&words);
        let (app, own, place) = (self.clone(), window.downgrade(), folder.clone());
        or.append(&button(t("Create Here"), "button", move || {
            let folder = app.full_path(side, &place.text());
            if let Some(window) = own.upgrade() {
                window.close();
            }
            app.begin_repository(side, folder);
        }));
        content.append(&bottom(&note, &[&cancel_button(&window), &main]));
        content.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        content.append(&or);
        note.set_wrap(true);
        note.set_ellipsize(gtk::pango::EllipsizeMode::None);
        for entry in [&address, &folder, &name] {
            entry.set_activates_default(true);
        }
        window.set_default_widget(Some(&main));
        window.present();
        address.grab_focus();

        // What was copied on the page of the repository is what is wanted
        let clipboard = self.window.clipboard();
        spawn(async move {
            if let Ok(Some(text)) = clipboard.read_text_future().await
                && clone::is_likely(&text)
                && address.text().is_empty()
                && let Ok(url) = clone::address(&text)
            {
                address.set_text(&url);
                address.select_region(0, -1);
            }
        });
    }

    async fn bring(self: &Rc<Self>, side: usize, url: String, folder: PathBuf) {
        let title = t("Clone Repository");
        loop {
            let Some(git) = self.git_program() else { return };
            let (address, to) = (url.clone(), folder.clone());
            let run = move |cancel: &Cancel, progress: &mut dyn FnMut(Progress)| clone::clone(git, &address, &to, cancel, progress);
            match self.git_work(t("Cloning…"), run).await {
                Ok(()) => break,
                Err(Problem::Cancelled) => return self.toast(t("Cancelled")),
                Err(Problem::Git(Reason::Login, words))
                    if matches!(Address::new(&url), Address::GitHub(..)) && url.starts_with("https:") && !words.contains("Permission denied (") =>
                {
                    let parent = folder.parent().unwrap_or(Path::new("/"));
                    if !self.log_in_to_github(self.window.upcast_ref(), parent).await {
                        return;
                    }
                }
                Err(problem) => return self.explain_clone(title, &url, folder.parent(), problem),
            }
        }
        self.navigate(side, &folder);
        self.activate(side, true);
        self.toast(&tf("Cloned: {0}", &[&margib_core::names::display_name(&folder)]));
        let look = folder.clone();
        let Some(open) = self.repository_at() else { return };
        let wants = move || git::find(&look).map(open).filter(Repository::wants_submodules);
        if let Some(repository) = gio::spawn_blocking(wants).await.ok().flatten() {
            self.offer_submodules(side, repository).await;
        }
    }

    /// They come from addresses that the authors of the repository have written, so they wait for a yes.
    async fn offer_submodules(self: &Rc<Self>, side: usize, repository: Repository) {
        let title = t("Submodules");
        let mut text = t("This repository uses others inside of it (submodules). They can be brought from their servers too.").to_string();
        if !repository.is_safe_for_submodules() {
            text += "\n\n";
            text += t(
                "This version of Git had a known hole in this: a hostile repository could write outside of its folder. Bring them only from people you trust, and keep the system up to date.",
            );
        }
        if !dialogs::confirm(&self.window, title, &text, t("Bring Them"), false).await {
            return;
        }
        let own = repository.clone();
        let run = move |cancel: &Cancel, progress: &mut dyn FnMut(Progress)| own.get_submodules(cancel, progress);
        match self.git_work(t("Cloning…"), run).await {
            Ok(()) => self.reload(side),
            Err(Problem::Cancelled) => self.toast(t("Cancelled")),
            Err(problem) => self.explain_clone(title, "", Some(&repository.place.root), problem),
        }
    }

    /// Work without a repository, or with one that nobody looks at yet. It is shown and can be stopped.
    async fn git_work(self: &Rc<Self>, note: &str, run: impl FnOnce(&Cancel, &mut dyn FnMut(Progress)) -> git::Result<()> + Send + 'static) -> git::Result<()> {
        let (cancel, is_over) = (Cancel::default(), Rc::new(Cell::new(false)));
        let number = self.show_work(&Desk::Main, note, &cancel, &is_over);
        let result = gio::spawn_blocking(move || run(&cancel, &mut counter(&cancel))).await;
        is_over.set(true);
        self.hide_work(&Desk::Main, number);
        result.unwrap_or(Err(Problem::Cancelled))
    }

    fn explain_clone(self: &Rc<Self>, title: &str, url: &str, folder: Option<&Path>, problem: Problem) {
        let details = if let Problem::Git(_, words) = &problem { words.clone() } else { String::new() };
        let mut text = short_problem(&problem);
        let mut command = None;
        let mut ways: Vec<Way> = Vec::new();
        if matches!(problem, Problem::Git(Reason::Login | Reason::ServerKey, _)) && !url.is_empty() {
            text += " ";
            text += t("Try it once in the terminal, where Git can ask you:");
            command = Some(format!("git ls-remote {}", glib::shell_quote(url).to_string_lossy()));
            let (app, folder) = (self.clone(), folder.map_or_else(glib::home_dir, Path::to_path_buf));
            ways.push((t("Terminal"), Box::new(move || app.terminal_in(&folder, ""))));
        }
        tell(self.window.upcast_ref(), title, &text, command.as_deref(), &details, ways);
    }

    fn begin_repository(self: &Rc<Self>, side: usize, folder: PathBuf) {
        let Some(git) = self.git_program() else { return };
        let app = self.clone();
        spawn(async move {
            let title = t("New Repository");
            let to = folder.clone();
            match gio::spawn_blocking(move || clone::create(git, &to)).await {
                Ok(Ok(())) => {
                    app.navigate(side, &folder);
                    app.toast(t("The repository is ready. Your first commit begins its history."));
                }
                Ok(Err(Problem::Git(Reason::Refused, root))) => dialogs::info(&app.window, title, &tf("This folder already belongs to a repository: {0}", &[&root])),
                Ok(Err(problem)) => app.explain_clone(title, "", None, problem),
                Err(_) => {}
            }
        });
    }
}
