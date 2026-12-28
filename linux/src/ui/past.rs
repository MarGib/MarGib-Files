//! A folder as it was at some commit, in a panel: choosing the version, the line about it, and work with its files.

use super::App;
use super::badge::Badge;
use super::git::{Desk, Repo};
use super::githistory::short;
use super::gitwindow::{GitWindow, Page};
use super::menu::{self, Choice, Entry};
use super::style::{background, spawn};
use super::versions::{Asked, End};
use gtk::prelude::*;
use margib_core::Cancel;
use margib_core::git::history::Filter;
use margib_core::git::past::{self, Seen};
use margib_core::git::{self, Repository};
use margib_core::names::date_text;
use margib_core::text::t;
use std::path::{Path, PathBuf};
use std::rc::Rc;

const COMMITS: usize = 12;
const TAGS: usize = 8;

/// "2026-12-12", the name of a commit that has no other.
pub fn day(time: i64) -> String {
    date_text(time).split(' ').next().unwrap_or_default().into()
}

impl App {
    /// The version that the active panel shows, when it is one of the past.
    pub fn seen(&self) -> Option<Seen> {
        past::seen(&self.panel(self.active()).path())
    }

    /// Whether the files have a history, in the present or in the past.
    pub fn has_history(&self) -> bool {
        self.can_git() || self.has_git() && self.seen().is_some()
    }

    /// Shows a version in the panel next to the active one, so that both can be seen together.
    pub fn open_version(self: &Rc<Self>, repo: &Repo, id: &str, label: &str, folder: &Path) {
        self.window.present();
        self.show_version(1 - self.active(), &repo.place.root, id, label, folder);
    }

    fn show_version(self: &Rc<Self>, side: usize, root: &Path, id: &str, label: &str, folder: &Path) {
        self.navigate(side, &past::path(root, id, label, folder));
        self.activate(side, true);
    }

    /// The badge after the path: which commit it is.
    pub fn past_badge(&self, side: usize) -> Option<Badge> {
        let seen = past::seen(&self.panel(side).path())?;
        Some(Badge { branch: short(&seen.id).into(), is_past: true, ..Badge::default() })
    }

    /// The latest versions of the shown folder. From a version of the past others are shown in its place.
    pub fn choose_version(self: &Rc<Self>, at: Option<(f64, f64)>) {
        let app = self.clone();
        spawn(async move {
            let own = app.active();
            let Some((repo, folder, now)) = app.repo_and_folder().await else { return };
            let title = t("This Folder from the Past");
            let filter = Filter { path: folder.clone(), from: Some("HEAD".into()), ..Filter::default() };
            let look = move |r: &Repository, _: &Cancel| {
                let commits = if r.present()?.is_some() { r.log(&filter)?.next(COMMITS)? } else { Vec::new() };
                Ok((commits, r.refs()?.tags))
            };
            let Some((commits, tags)) = app.run_git(&Desk::Main, &repo, title, None, look).await else { return };
            if commits.is_empty() && tags.is_empty() {
                return app.toast(t("This folder has no earlier versions."));
            }
            let side = if now.is_some() { own } else { 1 - own };
            let version = |id: &str, name: String, label: String, symbol| {
                let (app, root, id, folder) = (app.clone(), repo.place.root.clone(), id.to_string(), folder.clone());
                let is_on = now.as_ref() == Some(&id);
                Entry::Choice(Choice { symbol, ..Choice::new(name, move || is_on, move || app.show_version(side, &root, &id, &label, &folder)) })
            };
            let mut list = Vec::new();
            if now.is_some() {
                let (app, path) = (app.clone(), repo.place.root.join(&folder));
                list.push(Entry::Choice(Choice { symbol: "computer", ..Choice::new(t("Files on Disk, Now"), || false, move || app.navigate(side, &path)) }));
                list.push(Entry::Line);
            }
            // A long subject would make the menu wider than the panel
            let subject = |text: &str| if text.chars().count() > 48 { text.chars().take(47).chain(['…']).collect() } else { text.to_string() };
            list.extend(commits.iter().map(|(c, _)| version(&c.id, format!("{}  {}", day(c.time), subject(&c.subject)), day(c.time), "gitHistory")));
            if !tags.is_empty() {
                list.push(Entry::Line);
                list.extend(tags.iter().take(TAGS).map(|tag| version(&tag.last.id, tag.name.clone(), tag.name.clone(), "tags")));
            }
            list.push(Entry::Line);
            let own = app.clone();
            let all = move || GitWindow::open(&own, &repo, Page::History(folder.clone(), false));
            list.push(Entry::Choice(Choice { symbol: "gitWindow", ..Choice::new(t("All Versions…"), || false, all) }));
            menu::popup(&app, &app.panel(app.active()).path_bar, at, list);
        });
    }

    /// The repository of the active panel, the folder in it, and the commit when the panel shows the past.
    async fn repo_and_folder(self: &Rc<Self>) -> Option<(Rc<Repo>, PathBuf, Option<String>)> {
        if let Some(repo) = self.repo() {
            let folder = repo.place.relative(&self.panel(self.active()).path())?;
            return Some((repo, folder, None));
        }
        let seen = self.seen()?;
        Some((self.repo_in(&seen.root).await?, seen.inside, Some(seen.id)))
    }

    /// The path of the current file in the repository, and whether it is a file.
    fn past_item(&self) -> Option<(PathBuf, bool)> {
        let folder = self.list().folder();
        let item = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent);
        let path = item.map_or_else(|| self.panel(self.active()).path(), |i| folder.path_of(i));
        Some((past::seen(&path)?.inside, item.is_some_and(|i| !i.is_folder)))
    }

    /// What has changed since the shown version.
    pub fn compare_past(self: &Rc<Self>, seen: Seen) {
        let folder = self.list().folder();
        let selected = self.list().selected();
        let mut paths: Vec<PathBuf> = selected.iter().filter_map(|i| Some(past::seen(&folder.path_of(&folder.items[*i as usize]))?.inside)).collect();
        if paths.is_empty() {
            paths.extend(self.past_item().map(|i| i.0).filter(|p| !p.as_os_str().is_empty()));
        }
        let app = self.clone();
        spawn(async move {
            let Some(repo) = app.repo_in(&seen.root).await else { return };
            let before = End::named(&seen.id, "gitHistory", format!("{} • {}", short(&seen.id), seen.label));
            app.compare_versions(&repo, Asked { before, after: End::disk(), paths, file: None, note: String::new() });
        });
    }

    pub fn open_git_of_past(self: &Rc<Self>) {
        let Some(seen) = self.seen() else { return };
        let app = self.clone();
        spawn(async move {
            if let Some(repo) = app.repo_in(&seen.root).await {
                GitWindow::open(&app, &repo, Page::Changes);
            }
        });
    }

    pub fn show_past_history(self: &Rc<Self>, seen: Seen) {
        let Some((path, is_file)) = self.past_item() else { return };
        let app = self.clone();
        spawn(async move {
            if let Some(repo) = app.repo_in(&seen.root).await {
                GitWindow::open(&app, &repo, Page::History(path, is_file));
            }
        });
    }

    /// The repository at a folder, also when no panel is in it.
    pub async fn repo_in(self: &Rc<Self>, root: &Path) -> Option<Rc<Repo>> {
        let root = root.to_path_buf();
        let found = background(move || git::find(&root).map(|place| (place.glance(), place))).await;
        if found.is_none() {
            self.toast(t("The repository of this version is not there any more."));
        }
        found.map(|(glance, place)| self.repo_at(place, glance))
    }
}
