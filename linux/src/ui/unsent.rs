//! Sends changes of files to their servers, and offers again those that did not get there.

use super::panel::Cursor;
use super::style::{background, spawn};
use super::{App, dialogs};
use gtk::glib;
use gtk::prelude::*;
use margib_core::names::display_name;
use margib_core::sites;
use margib_core::text::{t, tf};
use margib_core::textfile;
use margib_core::unsent::{self, Draft};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;

impl App {
    /// The path at which the server has the draft now. None when the user gave up; then the draft stays.
    pub async fn send_draft(self: &Rc<Self>, window: &gtk::Window, draft: &Arc<Draft>) -> Option<PathBuf> {
        let mut asks = false;
        for attempt in 0.. {
            let why = match self.try_to_send(window, draft, asks).await {
                Ok(sent) => {
                    if sent.is_some() {
                        let own = draft.clone();
                        background(move || own.discard()).await;
                    }
                    return sent;
                }
                Err(why) => why,
            };
            self.doubt(&draft.path);
            // The connection may have ended just now
            if attempt == 0 {
                continue;
            }
            let (dialog, content) = dialogs::frame(window, t("Not saved on the server"), 520);
            dialog.set_modal(true);
            let body = dialogs::text(&format!("{}\n{why}\n\n{}", display_name(&draft.path), tf("Your version stayed on the computer: {0}", &[&draft.file().display()])));
            body.set_selectable(true);
            body.set_focusable(false);
            content.append(&body);
            let (answer, receiver) = dialogs::Answer::new(&dialog);
            dialogs::buttons(&content, &answer, &[(t("Close"), "button", None), (t("Try again"), "primary", Some(()))]);
            dialog.present();
            receiver.await.ok()?;
            asks = true;
        }
        None
    }

    async fn try_to_send(self: &Rc<Self>, window: &gtk::Window, draft: &Arc<Draft>, asks: bool) -> Result<Option<PathBuf>, String> {
        self.reach(&draft.path, asks).await.map_err(|refusal| refusal.why)?;
        let own = draft.clone();
        let look = move || {
            let now = textfile::modified(&own.path);
            let is_changed = now.is_some() && now != own.before;
            (is_changed, is_changed && own.is_there())
        };
        let (is_changed, is_done) = self.work_at(&draft.path, look).await;
        if is_done {
            return Ok(Some(draft.path.clone()));
        }
        let mut to = draft.path.clone();
        if is_changed {
            match ask_about_changed(window).await {
                Some(true) => {}
                Some(false) => {
                    let dialog = gtk::FileDialog::builder().title(t("Save As…")).initial_name(display_name(&to)).build();
                    let Some(path) = dialog.save_future(Some(window)).await.ok().and_then(|f| f.path()) else { return Ok(None) };
                    to = path;
                }
                None => return Ok(None),
            }
        }
        let (own, target) = (draft.clone(), to.clone());
        self.work_at(&to, move || own.send(&target)).await.map_err(|e| e.to_string())?;
        self.hear(&draft.path);
        Ok(Some(to))
    }

    /// Asks about changes that did not reach their servers before the program ended.
    pub fn offer_unsent(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            glib::timeout_future_seconds(2).await;
            let mut drafts = background(unsent::left).await;
            drafts.reverse();
            while let Some(draft) = drafts.pop() {
                let (name, address) = (display_name(&draft.path), sites::address_of(&draft.path).unwrap_or_default());
                let (window, content) = dialogs::frame(&app.window, t("Not saved on the server"), 600);
                window.set_modal(true);
                let text = tf("“{0}” was changed on this computer, and the changes have not reached the server {1}.", &[&name, &sites::host_of(&address)]);
                content.append(&dialogs::text(&text));
                let (answer, receiver) = dialogs::Answer::new(&window);
                let made = dialogs::buttons(
                    &content,
                    &answer,
                    &[
                        (t("Later"), "button", None),
                        (t("Discard Changes"), "button", Some(What::Discard)),
                        (t("Show the file"), "button", Some(What::Show)),
                        (t("Send"), "primary", Some(What::Send)),
                    ],
                );
                window.present();
                made[3].grab_focus();
                match receiver.await {
                    Ok(What::Send) => {
                        if app.send_draft(app.window.upcast_ref(), &Arc::new(draft)).await.is_some() {
                            app.toast(&tf("Saved on the server: {0}", &[&name]));
                            (0..2).for_each(|side| app.reload(side));
                        }
                    }
                    Ok(What::Discard) => {
                        let text = tf("Your changes to “{0}” will be deleted from this computer. The file on the server stays as it is.", &[&name]);
                        if dialogs::confirm_unlikely(&app.window, t("Discard Changes?"), &format!("{text}\n{}", t("This cannot be undone.")), t("Discard Changes")).await {
                            background(move || draft.discard()).await;
                        } else {
                            drafts.push(draft);
                        }
                    }
                    Ok(What::Show) => {
                        let file = draft.file();
                        let name = file.file_name().map(Into::into);
                        app.navigate_to(app.active(), file.parent().unwrap_or(&file), Cursor { name, row: None });
                    }
                    Err(_) => {}
                }
            }
        });
    }
}

#[derive(Clone, Copy)]
enum What {
    Send,
    Show,
    Discard,
}

/// Somebody else changed the file on the server: true replaces it, false saves under another name. Enter does nothing.
async fn ask_about_changed(parent: &gtk::Window) -> Option<bool> {
    let (window, content) = dialogs::frame(parent, t("Somebody has changed this file on the server"), 460);
    window.set_modal(true);
    content.append(&dialogs::text(t("Saving replaces those changes.")));
    let (answer, receiver) = dialogs::Answer::new(&window);
    let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Save As…"), "button", Some(false)), (t("Overwrite"), "danger", Some(true))]);
    window.set_default_widget(Some(&made[0]));
    window.present();
    made[0].grab_focus();
    receiver.await.ok()
}
