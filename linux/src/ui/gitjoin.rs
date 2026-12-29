//! Joining branches, moving commits, taking them back and removing what is not needed any more: questions before, and
//! what is said after.

use super::dialogs::{self, Answer};
use super::git::{Desk, Repo, counter};
use super::gitwindow::{GitWindow, Page};
use super::style::spawn;
use super::tools::list_of_problems;
use super::{App, label};
use gtk::prelude::*;
use margib_core::Cancel;
use margib_core::git::branches::{Branch, Tag};
use margib_core::git::history::Commit;
use margib_core::git::shelf::Unshelved;
use margib_core::git::{Problem, Reason, Repository, Result};
use margib_core::text::{t, tf};
use std::path::PathBuf;
use std::rc::Rc;

/// So many names are shown before the rest is only counted
const SHOWN: usize = 5;

/// What a question about joining says.
struct Forecast {
    commits: Vec<Commit>,
    /// None when this Git cannot tell
    conflicts: Option<Vec<PathBuf>>,
    is_clean: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum How {
    Merge,
    /// My commits are written anew on top of the others
    OnTop,
}

fn subjects(commits: &[Commit]) -> String {
    let mut lines: Vec<String> = commits.iter().take(SHOWN).map(|c| format!("• {}", super::diff::one_line(&c.subject))).collect();
    if commits.len() > SHOWN {
        lines.push(tf("and {0} more", &[&(commits.len() - SHOWN)]));
    }
    lines.join("\n")
}

/// Whether it will fit, and what becomes of changes that are not recorded.
fn outlook(forecast: &Forecast, how: How) -> String {
    let mut lines = Vec::new();
    match &forecast.conflicts {
        Some(files) if files.is_empty() => lines.push(t("There will be no conflicts.").to_string()),
        Some(files) => {
            let names = list_of_problems(&files.iter().map(|f| f.to_string_lossy().into_owned()).collect::<Vec<_>>());
            let title = if how == How::OnTop {
                tf("Probably files with a conflict: {0}", &[&files.len()])
            } else {
                tf("Files with a conflict: {0}. You will choose what stays.", &[&files.len()])
            };
            lines.push(format!("{title}\n{names}"));
        }
        None => {}
    }
    if !forecast.is_clean {
        lines.push(t("Your changes that are not committed are put aside for this time and come back at the end.").into());
    }
    lines.join("\n\n")
}

impl App {
    /// Tells how it went, and what became of changes that were waiting aside.
    pub fn after_joining(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, back: Unshelved, text: &str, can_undo: bool) {
        self.repo_changed(repo);
        match (back, desk) {
            (Unshelved::Conflict(_), _) => {
                desk.say(self, t("Your own changes do not fit any more. Choose what stays."));
                GitWindow::open(self, repo, Page::Conflicts);
            }
            (Unshelved::Waits, _) => {
                dialogs::info(&desk.window(self), "Git", &format!("{text}\n\n{}", t("Your own changes could not come back. They are still put aside in the Git window.")))
            }
            (Unshelved::Whole, Desk::Window(own)) if can_undo => own.say_done(text),
            (Unshelved::Whole, _) => desk.say(self, text),
        }
    }

    pub fn merge_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch) {
        self.join_branch(desk, repo, branch, How::Merge);
    }

    pub fn move_onto_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch) {
        self.join_branch(desk, repo, branch, How::OnTop);
    }

    fn join_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch, how: How) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        let name = branch.remote.as_ref().map_or_else(|| branch.name.clone(), |remote| format!("{remote}/{}", branch.name));
        let exact = branch.whole_name();
        spawn(async move {
            let title = if how == How::Merge { t("Merge Branch") } else { t("Move onto a Branch") };
            let (own, other) = (exact.clone(), exact.clone());
            let look = move |r: &Repository, _: &Cancel| {
                let commits = if how == How::Merge {
                    r.commits_between("HEAD", &own)?
                } else {
                    r.may_rebase(&own)?;
                    r.commits_between(&own, "HEAD")?
                };
                Ok(Forecast { commits, conflicts: r.preview(&own)?, is_clean: r.is_clean()? })
            };
            let Some(forecast) = app.run_git(&desk, &repo, title, None, look).await else { return };
            let present = repo.branch();
            if forecast.commits.is_empty() {
                let text = if how == How::Merge { tf("{0} has everything from {1} already.", &[&present, &name]) } else { tf("{0} has no commits of its own.", &[&present]) };
                return desk.say(&app, &text);
            }
            let first = match how {
                How::Merge => tf("From {0} into {1} come commits: {2}", &[&name, &present, &forecast.commits.len()]),
                How::OnTop => tf("Commits of {0} that are written anew on top of {1}: {2}", &[&present, &name, &forecast.commits.len()]),
            };
            let message = [first + "\n" + &subjects(&forecast.commits), outlook(&forecast, how)].join("\n\n");
            if !dialogs::confirm(&desk.window(&app), title, message.trim_end(), if how == How::Merge { t("Merge") } else { t("Move") }, false).await {
                return;
            }
            app.run_join(&desk, &repo, how, name, other, !forecast.is_clean).await;
        });
    }

    async fn run_join(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, how: How, name: String, exact: String, aside: bool) {
        let title = if how == How::Merge { t("Merge Branch") } else { t("Move onto a Branch") };
        let done = if how == How::Merge { tf("Merged: {0}", &[&name]) } else { tf("Moved onto {0}.", &[&name]) };
        let run = move |r: &Repository, _: &Cancel| if how == How::Merge { r.merge(&name, aside) } else { r.rebase(&name, &exact, aside) };
        if let Some(back) = self.run_git(desk, repo, title, None, run).await {
            self.after_joining(desk, repo, back, &done, true);
        }
    }

    /// The server and this computer both have something new.
    pub async fn join_both_sides(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>) {
        let look = |r: &Repository, _: &Cancel| {
            let Some(name) = r.status("".as_ref())?.upstream else { return Err(Problem::Git(Reason::NoServer, String::new())) };
            let exact = format!("refs/remotes/{name}");
            let (ahead, behind) = r.distance(&exact, "HEAD")?;
            let forecast = Forecast { commits: Vec::new(), conflicts: r.preview(&exact)?, is_clean: r.is_clean()? };
            let may = r.may_rebase(&exact).is_ok();
            Ok((name, exact, ahead, behind, may.then_some(r.likes_rebase()?), forecast))
        };
        let Some((name, exact, ahead, behind, on_top, forecast)) = self.run_git(desk, repo, t("Pull"), None, look).await else { return };
        let (window, content) = dialogs::frame(&desk.window(self), t("Pull"), 520);
        window.set_modal(true);
        content.append(&dialogs::text(&tf("There are different changes on the server and here. Commits there: {0}, here: {1}.", &[&behind, &ahead])));
        let outlook = outlook(&forecast, How::Merge);
        if !outlook.is_empty() {
            content.append(&dialogs::text(&outlook));
        }
        let note = label(t("Merge keeps both histories. Mine on Top writes your commits that are not sent yet anew, and the history stays straight."), "small");
        note.set_wrap(true);
        note.set_ellipsize(gtk::pango::EllipsizeMode::None);
        note.set_max_width_chars(64);
        note.set_visible(on_top.is_some());
        content.append(&note);
        let (answer, receiver) = Answer::new(&window);
        let class = |is_first: bool| if is_first { "primary" } else { "button" };
        let mut list =
            vec![(t("Cancel"), "button", None), (t("Mine on Top"), class(on_top == Some(true)), Some(How::OnTop)), (t("Merge"), class(on_top != Some(true)), Some(How::Merge))];
        match on_top {
            Some(true) => list.swap(1, 2),
            Some(false) => {}
            None => drop(list.remove(1)),
        }
        if let Some(last) = dialogs::buttons(&content, &answer, &list).last() {
            last.grab_focus();
        }
        window.present();
        if let Ok(how) = receiver.await {
            self.run_join(desk, repo, how, name, exact, !forecast.is_clean).await;
        }
    }

    /// Something that can stop at a conflict, with a question about it before. An empty one is not asked.
    fn change_history(
        self: &Rc<Self>,
        desk: &Desk,
        repo: &Rc<Repo>,
        [title, message, yes, done]: [String; 4],
        run: impl Fn(&Repository, bool) -> Result<Unshelved> + Clone + Send + 'static,
    ) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let Some(is_clean) = app.run_git(&desk, &repo, &title, None, |r, _| r.is_clean()).await else { return };
            let aside = if is_clean { "" } else { t("Your changes that are not committed are put aside for this time and come back at the end.") };
            let message = [message.as_str(), aside].into_iter().filter(|m| !m.is_empty()).collect::<Vec<_>>().join("\n\n");
            if !dialogs::confirm(&desk.window(&app), &title, &message, &yes, false).await {
                return;
            }
            let run = move |r: &Repository, _: &Cancel| {
                let before = r.commit_of("HEAD")?;
                Ok((run(r, !is_clean)?, r.commit_of("HEAD")? != before))
            };
            if let Some((back, is_new)) = app.run_git(&desk, &repo, &title, None, run).await {
                // Undo would take back what was done before it
                let said = if is_new { &done } else { t("The files have these changes already, so nothing was recorded.") };
                app.after_joining(&desk, &repo, back, said, is_new);
            }
        });
    }

    /// The commits are the oldest first.
    pub fn take_over(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, commits: Vec<Commit>) {
        let message = format!("{}\n{}", tf("These commits are recorded once more on the branch {0}:", &[&repo.branch()]), subjects(&commits));
        let words = [t("Take Over to the Current Branch").into(), message, t("Take Over").into(), t("The commits were taken over.").into()];
        self.change_history(desk, repo, words, move |r, aside| r.pick(&commits.iter().collect::<Vec<_>>(), aside));
    }

    pub fn revert_commit(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, commit: Commit) {
        let mut message = tf("A new commit takes back everything that “{0}” has changed. The history keeps both.", &[&super::diff::one_line(&commit.subject)]);
        if commit.parents.len() > 1 {
            message += "\n\n";
            message += t("This commit joins branches: everything that came with it will be gone from the files.");
        }
        let words = [t("Revert Safely").into(), message, t("Revert").into(), t("Reverted with a new commit.").into()];
        self.change_history(desk, repo, words, move |r, aside| r.revert(&commit, aside));
    }

    // ── What is not needed any more ──

    pub fn delete_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch) {
        let (app, desk, repo, branch) = (self.clone(), desk.clone(), repo.clone(), branch.clone());
        spawn(async move {
            let title = t("Delete Branch");
            let own = branch.clone();
            let Some(only) = app.run_git(&desk, &repo, title, None, move |r, _| r.only_in(&own)).await else { return };
            let message = if only.is_empty() {
                tf("The branch {0} goes away from this computer. All of its commits are on other branches as well.", &[&branch.name])
            } else {
                let first = tf("The branch {0} has commits that are nowhere else: {1}", &[&branch.name, &only.len()]);
                format!("{first}\n{}\n\n{}", subjects(&only), t("They go away with it. Undo brings the branch back."))
            };
            let window = desk.window(&app);
            // Commits that nobody else has are not deleted by a mere Enter
            let is_sure = if only.is_empty() {
                dialogs::confirm(&window, title, &message, t("Delete"), true).await
            } else {
                dialogs::confirm_unlikely(&window, title, &message, t("Delete")).await
            };
            if !is_sure {
                return;
            }
            let own = branch.clone();
            if app.run_git(&desk, &repo, title, None, move |r, _| r.delete_branch(&own)).await.is_some() {
                app.after_joining(&desk, &repo, Unshelved::Whole, &tf("Deleted: {0}", &[&branch.name]), true);
            }
        });
    }

    pub fn delete_branch_on_server(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, remote: String, name: String) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let title = t("Delete Branch on the Server");
            let message = tf("The branch {0} goes away from the server {1}, for everybody who works with it.", &[&name, &remote]);
            if !dialogs::confirm_unlikely(&desk.window(&app), title, &message, t("Delete on the Server")).await {
                return;
            }
            let done = tf("Deleted: {0}", &[&format!("{remote}/{name}")]);
            let run = move |r: &Repository, cancel: &Cancel| r.delete_on_server(&remote, &name, cancel, &mut counter(cancel));
            if app.run_git(&desk, &repo, title, Some(t("Sending changes…")), run).await.is_some() {
                app.after_joining(&desk, &repo, Unshelved::Whole, &done, false);
            }
        });
    }

    /// A list of branches whose work is done.
    pub fn clean_branches(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let title = t("Clean Up Merged Branches");
            let Some(old) = app.run_git(&desk, &repo, title, None, |r, _| r.old_branches()).await else { return };
            if old.is_empty() {
                return desk.say(&app, t("There are no branches to clean up."));
            }
            let (window, content) = dialogs::frame(&desk.window(&app), title, 480);
            window.set_modal(true);
            content.append(&dialogs::text(t("Their work is in the main branch already. They go away only from this computer.")));
            let list = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
            let mut checks = Vec::new();
            for (branch, is_merged) in old {
                let check = gtk::CheckButton::builder().label(&branch.name).active(is_merged).build();
                list.append(&check);
                if !is_merged {
                    let note = label(t("Gone from the server, but Git does not find its work in the main branch. It may have been joined into one commit there."), "small");
                    note.set_wrap(true);
                    note.set_ellipsize(gtk::pango::EllipsizeMode::None);
                    note.set_margin_start(26);
                    list.append(&note);
                }
                checks.push((check, branch));
            }
            content.append(&gtk::ScrolledWindow::builder().child(&list).hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(320).build());
            let (answer, receiver) = Answer::new(&window);
            if let Some(last) = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Delete Checked"), "danger", Some(()))]).last() {
                last.grab_focus();
            }
            window.present();
            if receiver.await.is_err() {
                return;
            }
            let chosen: Vec<Branch> = checks.into_iter().filter(|(check, _)| check.is_active()).map(|(_, branch)| branch).collect();
            let count = chosen.len();
            if count > 0 && app.run_git(&desk, &repo, title, None, move |r, _| chosen.iter().try_for_each(|b| r.delete_branch(b))).await.is_some() {
                app.after_joining(&desk, &repo, Unshelved::Whole, &tf("Deleted branches: {0}", &[&count]), true);
            }
        });
    }

    pub fn send_tag(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, tag: &Tag) {
        let (app, desk, repo, tag) = (self.clone(), desk.clone(), repo.clone(), tag.clone());
        spawn(async move {
            let name = tag.name.clone();
            let run = move |r: &Repository, cancel: &Cancel| r.send_tag(&tag, cancel, &mut counter(cancel));
            if app.run_git(&desk, &repo, t("Push Tag"), Some(t("Sending changes…")), run).await.is_some() {
                desk.say(&app, &tf("The tag {0} is on the server.", &[&name]));
            }
        });
    }

    pub fn delete_tag(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, tag: &Tag) {
        let (app, desk, repo, tag) = (self.clone(), desk.clone(), repo.clone(), tag.clone());
        spawn(async move {
            let name = tag.name.clone();
            if app.run_git(&desk, &repo, t("Delete Tag"), None, move |r, _| r.delete_tag(&tag)).await.is_some() {
                app.after_joining(&desk, &repo, Unshelved::Whole, &tf("Deleted: {0}", &[&name]), true);
            }
        });
    }
}
