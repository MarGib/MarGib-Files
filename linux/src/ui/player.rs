//! The player for films and music, with its buttons, keys and subtitles.

use super::bars::{Bars, Shape};
use super::frames::Still;
use super::icons::Icon;
use super::media::About;
use super::menu::{self, Choice, Entry};
use super::playback::{self, Event, Playback};
use super::style::{background, blocking, spawn};
use super::viewer::{Viewer, turn_title};
use super::{App, addons, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, gio, glib, pango};
use margib_core::disks;
use margib_core::log::{self, Area};
use margib_core::names::{decimal, display_name, readable};
use margib_core::positions;
use margib_core::subtitles::{EXTENSIONS, Subtitles, beside};
use margib_core::text::{LANGUAGES, language, t, tf};
use margib_core::theme::Kind;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

const SPEEDS: [f64; 6] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
const REST: Duration = Duration::from_millis(2500);

/// What stays the same for the next film.
#[derive(Clone, Copy)]
struct Habits {
    volume: f64,
    is_muted: bool,
    speed: f64,
    text_size: f64,
    shape: Shape,
}

thread_local! {
    static HABITS: Cell<Habits> = const { Cell::new(Habits { volume: 0.85, is_muted: false, speed: 1.0, text_size: 24.0, shape: Shape::Bars }) };
}

fn habits() -> Habits {
    HABITS.get()
}

fn change(edit: impl FnOnce(&mut Habits)) {
    let mut habits = HABITS.get();
    edit(&mut habits);
    HABITS.set(habits);
}

/// What a line of a menu does.
type Act = Box<dyn Fn(&Rc<Player>)>;

pub struct Player {
    app: Rc<App>,
    viewer: Weak<Viewer>,
    window: glib::WeakRef<gtk::Window>,
    path: RefCell<PathBuf>,
    is_audio: bool,
    pub root: gtk::Box,
    stage: gtk::Overlay,
    deck: gtk::Box,
    /// Where the buttons are in a window. In full screen they lie on the film.
    below: gtk::Box,
    previous: gtk::Button,
    next: gtk::Button,
    time: gtk::Scale,
    now: gtk::Label,
    length: gtk::Label,
    sound: gtk::Scale,
    play: gtk::Button,
    mute: gtk::Button,
    speed: gtk::Button,
    languages: gtk::Button,
    message: gtk::Label,
    /// Beside the message that a film goes on where it stopped
    again: gtk::Button,
    words: gtk::Label,
    /// The film under the pointer on the time slider
    still: Still,
    bars: Option<Bars>,
    media: RefCell<Option<Rc<Playback>>>,
    is_playing: Cell<bool>,
    is_failed: Cell<bool>,
    is_full: Cell<bool>,
    is_over_deck: Cell<bool>,
    subtitles: RefCell<Option<Rc<Subtitles>>>,
    /// The number of subtitles from inside the film
    inside: Cell<Option<i32>>,
    shift: Cell<f64>,
    said: Cell<Instant>,
    moved: Cell<Instant>,
    stepped: Cell<Instant>,
    is_dragged: Cell<bool>,
    /// The number of the last movement of the time slider
    drag: Cell<u32>,
    menu: glib::WeakRef<gtk::Popover>,
    awake: Cell<u32>,
}

pub(super) fn clock(seconds: f64) -> String {
    let all = seconds.max(0.0) as u64;
    let (hours, minutes, seconds) = (all / 3600, all / 60 % 60, all % 60);
    if hours > 0 { format!("{hours}:{minutes:02}:{seconds:02}") } else { format!("{minutes}:{seconds:02}") }
}

fn shape_title(shape: Shape) -> &'static str {
    match shape {
        Shape::Bars => t("Bars"),
        Shape::Wave => t("Wave"),
        Shape::Both => t("Both|spectrum"),
    }
}

/// "Polski", or the code itself for a language that the program does not know.
fn language_title((code, title): &(String, String), number: usize) -> String {
    let known = LANGUAGES.iter().find(|l| !code.is_empty() && code.starts_with(l.0)).map(|l| l.1.to_string());
    let name = known.unwrap_or_else(|| if code.is_empty() { format!("{number}") } else { code.to_uppercase() });
    if title.is_empty() { name } else { format!("{name}: {title}") }
}

fn set_symbol(button: &gtk::Button, symbol: &str) {
    if let Some(icon) = button.child().and_downcast::<Icon>() {
        icon.set_symbol(symbol);
        icon.set_filled(symbol == "play");
    }
}

impl Player {
    pub fn new(app: &Rc<App>, viewer: &Rc<Viewer>, path: &Path, is_audio: bool, below: &gtk::Box) -> Rc<Self> {
        let button = |content: &gtk::Widget, tip: &str, class: &str| {
            let button = gtk::Button::builder().child(content).css_classes([class]).focusable(false).build();
            if !tip.is_empty() {
                set_tip(&button, tip);
            }
            button
        };
        let text = |title: &str| gtk::Label::new(Some(title)).upcast::<gtk::Widget>();
        let icon = |name: &str| Icon::new(name, 17).upcast::<gtk::Widget>();
        let slider = |most: f64, title: &str| {
            let slider = gtk::Scale::builder().adjustment(&gtk::Adjustment::new(0.0, 0.0, most, 0.0, 0.0, 0.0)).draw_value(false).focusable(false).build();
            slider.update_property(&[gtk::accessible::Property::Label(title)]);
            slider
        };
        let player = Rc::new(Player {
            app: app.clone(),
            viewer: Rc::downgrade(viewer),
            window: viewer.window.downgrade(),
            path: RefCell::new(path.to_path_buf()),
            is_audio,
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["player"]).build(),
            stage: gtk::Overlay::builder().vexpand(true).css_classes([if is_audio { "music" } else { "film" }]).build(),
            deck: gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).css_classes(["deck"]).build(),
            below: below.clone(),
            previous: button(&icon("skipBack"), "", "button"),
            next: button(&icon("skipForward"), "", "button"),
            time: slider(1.0, t("Position|playback")),
            now: label("0:00", "clock"),
            length: label("0:00", "clock"),
            sound: slider(1.0, t("Volume|sound")),
            play: button(&icon("pause"), t("Play / pause (Space)"), "primary"),
            mute: button(&icon("sound"), t("Mute (M)"), "button"),
            speed: button(&text("1×"), t("Speed"), "button"),
            languages: button(&icon("subtitles"), t("Subtitles and languages (C)"), "button"),
            message: label("", "say"),
            again: gtk::Button::builder().label(t("From the Beginning")).css_classes(["button"]).focusable(false).visible(false).build(),
            words: gtk::Label::builder()
                .css_classes(["subtitles"])
                .wrap(true)
                .justify(gtk::Justification::Center)
                .halign(gtk::Align::Center)
                .valign(gtk::Align::End)
                .margin_start(40)
                .margin_end(40)
                .can_target(false)
                .visible(false)
                .build(),
            still: Still::new(),
            bars: is_audio.then(|| Bars::new(habits().shape)),
            media: RefCell::default(),
            is_playing: Cell::new(true),
            is_failed: Cell::default(),
            is_full: Cell::default(),
            is_over_deck: Cell::default(),
            subtitles: RefCell::default(),
            inside: Cell::default(),
            shift: Cell::default(),
            said: Cell::new(Instant::now()),
            moved: Cell::new(Instant::now()),
            stepped: Cell::new(Instant::now()),
            is_dragged: Cell::default(),
            drag: Cell::default(),
            menu: glib::WeakRef::new(),
            awake: Cell::default(),
        });

        let line = gtk::Box::builder().spacing(4).build();
        player.time.set_hexpand(true);
        line.append(&player.now);
        line.append(&player.time);
        line.append(&player.length);
        let row = gtk::CenterBox::new();
        let (left, right) = (gtk::Box::builder().spacing(6).build(), gtk::Box::builder().spacing(6).build());
        let back = button(&text("−10"), "←", "button");
        let on = button(&text("+10"), "→", "button");
        for part in [&player.previous, &back, &player.play, &on, &player.next] {
            left.append(part);
        }
        right.append(&player.speed);
        for (button, forward) in [(&player.previous, false), (&player.next, true)] {
            let kind = if is_audio { Kind::Audio } else { Kind::Video };
            set_tip(button, turn_title(Some(kind), forward));
            // They still work when this player is over and the next one has not come yet
            let viewer = player.viewer.clone();
            button.connect_clicked(move |_| {
                if let Some(viewer) = viewer.upgrade() {
                    viewer.turn(forward);
                }
            });
        }
        player.on(&back, |p| p.go_by(-10.0));
        player.on(&on, |p| p.go_by(10.0));
        player.on(&player.play, |p| p.toggle());
        player.on(&player.speed, |p| p.show_speeds());
        player.on(&player.mute, |p| p.set_muted(!habits().is_muted));
        if is_audio {
            let kind = button(&text(shape_title(habits().shape)), "", "button");
            right.append(&kind);
            kind.connect_clicked({
                let own = Rc::downgrade(&player);
                move |button| {
                    let next = match habits().shape {
                        Shape::Bars => Shape::Wave,
                        Shape::Wave => Shape::Both,
                        Shape::Both => Shape::Bars,
                    };
                    change(|h| h.shape = next);
                    if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                        label.set_text(shape_title(next));
                    }
                    if let Some(bars) = own.upgrade().and_then(|p| p.bars.clone()) {
                        bars.set_shape(next);
                    }
                }
            });
        } else {
            let turn = button(&icon("rotate"), t("Rotate (R, Shift+R)"), "button");
            let full = button(&icon("fullScreen"), t("Full screen (F)"), "button");
            right.append(&turn);
            right.append(&player.languages);
            right.append(&full);
            player.on(&turn, |p| p.turn(1));
            player.on(&player.languages, |p| p.show_languages());
            player.on(&full, |p| p.set_full(!p.is_full.get()));
        }
        right.append(&player.mute);
        player.sound.set_size_request(104, -1);
        player.sound.set_value(habits().volume);
        right.append(&player.sound);
        row.set_start_widget(Some(&left));
        let middle = gtk::Box::builder().spacing(8).halign(gtk::Align::Center).build();
        middle.append(&player.message);
        middle.append(&player.again);
        row.set_center_widget(Some(&middle));
        player.on(&player.again, |p| {
            p.go(0.0, true);
            p.said.set(Instant::now() - REST);
        });
        row.set_end_widget(Some(&right));
        player.deck.append(&line);
        player.deck.append(&row);
        player.root.append(&player.stage);
        player.below.append(&player.deck);
        if let Some(bars) = &player.bars {
            player.stage.set_child(Some(bars));
        } else {
            player.stage.add_overlay(&player.words);
            player.stage.add_overlay(&player.still.root);
            player.show_stills();
        }
        player.show_playing();
        player.show_habits();
        player.watch();
        let own = player.clone();
        spawn(async move { own.open().await });
        player
    }

    fn show_stills(self: &Rc<Self>) {
        let over = gtk::EventControllerMotion::new();
        let own = Rc::downgrade(self);
        // A server would have to send large parts of the film for each picture
        let is_near = disks::is_near(&self.path.borrow());
        over.connect_motion(move |_, x, y| {
            let Some((player, media)) = own.upgrade().and_then(|p| p.media().map(|m| (p, m))) else { return };
            let trough = player.time.range_rect();
            let part = ((x - f64::from(trough.x())) / f64::from(trough.width().max(1))).clamp(0.0, 1.0);
            let Some(place) = player.time.compute_point(&player.stage, &gtk::graphene::Point::new(x as f32, y as f32)) else { return };
            if is_near {
                player.still.root.set_margin_bottom(if player.is_full.get() { player.deck.height() } else { 0 });
                player.still.show(&player.path.borrow(), part * media.duration(), f64::from(place.x()), player.stage.width());
            }
        });
        let own = Rc::downgrade(self);
        over.connect_leave(move |_| {
            if let Some(player) = own.upgrade() {
                player.still.hide();
            }
        });
        self.time.add_controller(over);
    }

    fn on(self: &Rc<Self>, button: &gtk::Button, act: fn(&Rc<Self>)) {
        let own = Rc::downgrade(self);
        button.connect_clicked(move |_| {
            if let Some(player) = own.upgrade() {
                act(&player);
            }
        });
    }

    fn watch(self: &Rc<Self>) {
        // Only what the user does, not the time that passes
        let own = Rc::downgrade(self);
        self.time.connect_change_value(move |slider, _, value| {
            if let Some(player) = own.upgrade() {
                player.go_roughly(value.clamp(0.0, slider.adjustment().upper()));
            }
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(self);
        self.sound.connect_change_value(move |_, _, value| {
            if let Some(player) = own.upgrade() {
                player.set_volume(value);
            }
            glib::Propagation::Proceed
        });

        let hover = gtk::EventControllerMotion::new();
        let own = Rc::downgrade(self);
        hover.connect_contains_pointer_notify(move |hover| {
            if let Some(player) = own.upgrade() {
                player.is_over_deck.set(hover.contains_pointer());
            }
        });
        self.deck.add_controller(hover);

        let clicks = gtk::GestureClick::new();
        let own = Rc::downgrade(self);
        clicks.connect_pressed(move |_, count, _, _| {
            if let Some(player) = own.upgrade().filter(|_| count == 2) {
                player.set_full(!player.is_full.get());
            }
        });
        self.stage.add_controller(clicks);

        let motion = gtk::EventControllerMotion::new();
        let (own, last) = (Rc::downgrade(self), Cell::new((0.0, 0.0)));
        motion.connect_motion(move |_, x, y| {
            // A change of the layout is reported as a movement too
            if last.replace((x, y)) != (x, y)
                && let Some(player) = own.upgrade()
            {
                player.show_deck();
            }
        });
        self.root.add_controller(motion);

        let own = Rc::downgrade(self);
        glib::timeout_add_local(Duration::from_millis(if self.is_audio { 33 } else { 100 }), move || match own.upgrade() {
            Some(player) => {
                player.tick();
                glib::ControlFlow::Continue
            }
            None => glib::ControlFlow::Break,
        });
    }

    // Playing

    async fn open(self: Rc<Self>) {
        // The first time the system lists its codecs, which takes seconds
        let own = Rc::downgrade(&self);
        glib::timeout_add_local_once(Duration::from_millis(400), move || {
            if let Some(player) = own.upgrade().filter(|p| !p.is_failed.get() && p.media().is_none()) {
                player.message.set_text(t("Opening…"));
                player.said.set(Instant::now() + Duration::from_secs(60));
            }
        });
        let ready = blocking(playback::prepare).await.unwrap_or(Ok(()));
        // The window may be closed already
        if self.root.root().is_none() {
            return;
        }
        let own = Rc::downgrade(&self);
        let tell = move |event| {
            if let Some(player) = own.upgrade() {
                player.hear(event);
            }
        };
        match ready.and_then(|()| Playback::new(&self.path.borrow(), self.is_audio, tell)) {
            Ok(media) => {
                if let Some(paintable) = media.paintable() {
                    self.stage.set_child(Some(&gtk::Picture::builder().paintable(paintable).content_fit(gtk::ContentFit::Contain).build()));
                }
                media.set_volume(habits().volume, habits().is_muted);
                *self.media.borrow_mut() = Some(media);
            }
            Err(e) => self.show_failure("", "", e.message()),
        }
    }

    /// The film, once it can be played.
    fn media(&self) -> Option<Rc<Playback>> {
        self.media.borrow().clone().filter(|m| m.is_ready())
    }

    fn hear(self: &Rc<Self>, event: Event) {
        match event {
            Event::Ready | Event::Silent(_) => {
                let Some(media) = self.media() else { return };
                if self.message.text() == t("Opening…") {
                    self.message.set_text("");
                }
                let duration = media.duration();
                self.time.set_range(0.0, duration.max(0.1));
                self.length.set_text(&clock(duration));
                media.set_speed(habits().speed);
                if let Some(stopped) = positions::get(&self.path.borrow()).filter(|&s| s < duration) {
                    media.go(stopped, true);
                    self.say(&tf("Continued at {0}", &[&clock(stopped)]));
                    self.said.set(Instant::now() + Duration::from_secs(3));
                    self.again.set_visible(true);
                }
                if !self.is_audio {
                    spawn(self.clone().find_subtitles(media.clone()));
                }
                if let Event::Silent(codec) = event {
                    self.say(&tf("No sound, the system has no codec for it: {0}", &[&codec]));
                    // Longer than other notes
                    self.said.set(Instant::now() + Duration::from_secs(6));
                }
                self.set_playing(self.is_playing.get());
                if let Some(viewer) = self.viewer.upgrade() {
                    viewer.media_is_open(self);
                }
            }
            Event::Ended => {
                self.set_playing(false);
                self.show_deck();
                if let Some(viewer) = self.viewer.upgrade() {
                    viewer.media_has_ended();
                }
            }
            Event::Failed { codec, code, reason } => self.show_failure(&codec, &code, &reason),
        }
    }

    fn show_failure(self: &Rc<Self>, codec: &str, code: &str, reason: &str) {
        let code = [code, if codec.is_empty() { "app" } else { "codec" }].into_iter().find(|c| !c.is_empty()).unwrap_or_default();
        // In English and only for experts
        log::error(Area::Media, code, &[("path", &readable(&self.path.borrow())), ("codec", codec), ("msg", reason)]);
        self.set_full(false);
        self.is_failed.set(true);
        self.set_playing(false);
        let missing = playback::missing_packages();
        let mut why = Vec::new();
        if codec.is_empty() {
            // What the system adds to a missing codec says nothing more
            why.push(t("The file may be damaged, or it may need another program.").to_string());
        } else {
            why.push(tf("The system has no codec for it: {0}.", &[&codec]));
        }
        let about = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(10).valign(gtk::Align::Center).halign(gtk::Align::Center).build();
        about.append(&super::viewer::file_picture(&self.path.borrow(), 96));
        about.append(&gtk::Label::builder().label(t("Ubuntu cannot play this file by itself.")).css_classes(["big"]).wrap(true).justify(gtk::Justification::Center).build());
        for text in why.iter().filter(|w| !w.is_empty()) {
            let text = gtk::Label::builder().label(text).css_classes(["note"]).wrap(true).justify(gtk::Justification::Center).max_width_chars(60).selectable(true).focusable(false);
            about.append(&text.build());
        }
        let has_all = missing.is_empty();
        if !has_all {
            let viewer = self.viewer.clone();
            let open_again = move || viewer.upgrade().iter().for_each(|v| v.open_again());
            about.append(&addons::offer(if self.is_audio { Kind::Audio } else { Kind::Video }, missing, open_again));
        }
        let open = gtk::Button::builder()
            .label(t("Open in another program"))
            .css_classes(if has_all { &["primary"][..] } else { &[] })
            .halign(gtk::Align::Center)
            .margin_top(8)
            .focusable(false)
            .build();
        let own = Rc::downgrade(self);
        open.connect_clicked(move |_| {
            if let Some(player) = own.upgrade() {
                player.app.open_file(&player.path.borrow());
            }
        });
        about.append(&open);
        self.stage.set_css_classes(&["music"]);
        self.words.set_visible(false);
        self.stage.set_child(Some(&about));
        self.deck.set_visible(false);
        // The buttons for the next file are in the bar then
        if let Some(viewer) = self.viewer.upgrade() {
            viewer.media_has_changed();
        }
    }

    fn tick(&self) {
        let passed = self.stepped.replace(Instant::now()).elapsed().as_secs_f32().min(0.2);
        let media = self.media();
        let now = media.as_ref().map_or(0.0, |m| m.position());
        if let Some(media) = &media {
            // Some files tell their length only after a while
            let duration = media.duration();
            if duration > 0.0 && (duration - self.time.adjustment().upper()).abs() > 0.5 {
                self.time.set_range(0.0, duration);
                self.length.set_text(&clock(duration));
            }
            let text = clock(now);
            // While it is dragged, the hand shows the place
            if !self.is_dragged.get() {
                self.time.set_value(now);
                if self.now.text() != text {
                    self.now.set_text(&text);
                }
            }
        }
        if !self.is_audio {
            let words = self.subtitles.borrow().as_ref().map(|s| s.at(now - self.shift.get())).unwrap_or_default();
            if self.words.text() != words {
                self.words.set_text(&words);
                self.words.set_visible(!words.is_empty() && !self.is_failed.get());
            }
        }
        if !self.message.text().is_empty() && Instant::now().saturating_duration_since(self.said.get()) > REST {
            self.message.set_text("");
            self.again.set_visible(false);
        }
        if self.is_full.get() && self.is_playing.get() && self.deck.is_visible() && self.moved.get().elapsed() > REST && !self.is_over_deck.get() && !self.has_menu() {
            self.deck.set_visible(false);
            self.root.set_cursor_from_name(Some("none"));
            self.place_words();
        }
        if let Some(bars) = &self.bars {
            let heard = media.filter(|_| self.is_playing.get() && !habits().is_muted).map(|m| m.heard.clone());
            match heard.as_ref().and_then(|h| h.lock().ok()) {
                Some(heard) => bars.step(Some(&heard.samples), heard.rate, passed),
                None => bars.step(None, 1.0, passed),
            }
        }
    }

    fn show_playing(&self) {
        set_symbol(&self.play, if self.is_playing.get() { "pause" } else { "play" });
    }

    fn set_playing(&self, on: bool) {
        self.is_playing.set(on);
        if let Some(media) = self.media() {
            media.play(on);
        }
        self.show_playing();
        // The screen does not go dark during a film
        let wanted = on && !self.is_audio && !self.is_failed.get();
        let application = self.app.window.application();
        match (wanted, self.awake.get(), application) {
            (true, 0, Some(application)) => {
                let window = self.window.upgrade();
                self.awake.set(application.inhibit(
                    window.as_ref(),
                    gtk::ApplicationInhibitFlags::IDLE | gtk::ApplicationInhibitFlags::SUSPEND,
                    Some(&display_name(&self.path.borrow())),
                ));
            }
            (false, cookie @ 1.., Some(application)) => {
                application.uninhibit(cookie);
                self.awake.set(0);
            }
            _ => {}
        }
    }

    pub fn toggle(self: &Rc<Self>) {
        if self.is_failed.get() {
            return;
        }
        if let Some(media) = self.media().filter(|m| !self.is_playing.get() && m.position() >= m.duration() - 0.2) {
            media.go(0.0, true);
        }
        self.set_playing(!self.is_playing.get());
        self.show_deck();
        if let Some(viewer) = self.viewer.upgrade() {
            viewer.media_has_changed();
        }
    }

    pub fn is_playing(&self) -> bool {
        self.is_playing.get()
    }

    pub fn is_failed(&self) -> bool {
        self.is_failed.get()
    }

    /// What the file tells about itself, once it is open.
    pub fn about(&self) -> Option<About> {
        self.media().map(|m| m.about())
    }

    /// The open file has another name now.
    pub fn set_path(&self, path: &Path) {
        self.path.replace(path.to_path_buf());
        if let Some(media) = &*self.media.borrow() {
            media.set_path(path);
        }
        self.still.hide();
    }

    pub fn show_turns(&self, back: bool, on: bool) {
        for (button, can) in [(&self.previous, back), (&self.next, on)] {
            button.set_visible(back || on);
            button.set_sensitive(can);
        }
    }

    fn go(&self, seconds: f64, exactly: bool) {
        let Some(media) = self.media() else { return };
        let seconds = seconds.min(media.duration() - 0.05).max(0.0);
        self.is_dragged.set(false);
        media.go(seconds, exactly);
        self.now.set_text(&clock(seconds));
        self.time.set_value(seconds);
    }

    /// At once to a picture that is near, and to the exact place when the hand rests.
    fn go_roughly(self: &Rc<Self>, seconds: f64) {
        self.go(seconds, false);
        let drag = self.drag.get() + 1;
        self.drag.set(drag);
        self.is_dragged.set(true);
        let (own, media) = (Rc::downgrade(self), self.media());
        glib::timeout_add_local_once(Duration::from_millis(200), move || {
            let Some(player) = own.upgrade().filter(|p| p.drag.get() == drag) else { return };
            if player.is_dragged.take()
                && let Some(media) = media
            {
                media.go(seconds.min(media.duration() - 0.05).max(0.0), true);
            }
        });
    }

    fn go_by(&self, seconds: f64) {
        if let Some(media) = self.media() {
            self.go(media.position() + seconds, true);
        }
    }

    fn show_speeds(self: &Rc<Self>) {
        let entries = SPEEDS.map(|speed| {
            let own = self.clone();
            let set = move || {
                change(|h| h.speed = speed);
                own.show_habits();
                if let Some(media) = own.media() {
                    media.set_speed(speed);
                }
            };
            Entry::Choice(Choice::new(decimal(format!("{speed}×")), move || habits().speed == speed, set))
        });
        self.show_menu(&self.speed, entries.into());
    }

    fn show_habits(&self) {
        let habits = habits();
        if let Some(label) = self.speed.child().and_downcast::<gtk::Label>() {
            label.set_text(&decimal(format!("{}×", habits.speed)));
        }
        set_symbol(&self.mute, if habits.is_muted { "muted" } else { "sound" });
        let look = pango::AttrList::new();
        look.insert(pango::AttrSize::new_size_absolute((habits.text_size * pango::SCALE as f64) as i32));
        self.words.set_attributes(Some(&look));
        self.place_words();
        if let Some(media) = &*self.media.borrow() {
            media.set_volume(habits.volume, habits.is_muted);
            media.set_inside_look(habits.text_size, self.shift.get());
        }
    }

    fn set_muted(&self, on: bool) {
        change(|h| h.is_muted = on);
        self.show_habits();
    }

    fn set_volume(&self, volume: f64) {
        change(|h| {
            h.volume = volume.clamp(0.0, 1.0);
            h.is_muted = false;
        });
        self.sound.set_value(habits().volume);
        self.show_habits();
    }

    fn change_volume(&self, by: f64) {
        self.set_volume(habits().volume + by);
        self.say(&format!("{}: {:.0} %", t("Volume|sound"), habits().volume * 100.0));
    }

    fn turn(&self, quarters: i32) {
        if let Some(media) = self.media() {
            media.turn(quarters);
        }
    }

    /// A short note between the buttons.
    pub fn say(&self, text: &str) {
        self.again.set_visible(false);
        self.message.set_text(text);
        self.said.set(Instant::now());
        self.show_deck();
    }

    // Full screen

    fn set_full(&self, on: bool) {
        let Some(window) = self.window.upgrade().filter(|_| !self.is_audio && !self.is_failed.get()) else { return };
        if on {
            window.fullscreen();
        } else {
            window.unfullscreen();
        }
    }

    /// In full screen the buttons lie on the picture and leave when the mouse rests.
    pub fn show_full(&self, on: bool) {
        if self.is_full.replace(on) == on {
            return;
        }
        if on {
            self.below.remove(&self.deck);
            self.deck.set_valign(gtk::Align::End);
            self.stage.add_overlay(&self.deck);
        } else {
            self.stage.remove_overlay(&self.deck);
            self.deck.set_valign(gtk::Align::Fill);
            self.below.append(&self.deck);
        }
        self.show_deck();
    }

    fn show_deck(&self) {
        self.moved.set(Instant::now());
        if !self.deck.is_visible() && !self.is_failed.get() {
            self.deck.set_visible(true);
        }
        self.root.set_cursor(None);
        self.place_words();
    }

    fn place_words(&self) {
        let covered = if self.is_full.get() && self.deck.is_visible() { self.deck.height().max(80) } else { 0 };
        self.words.set_margin_bottom(24 + covered);
    }

    // Subtitles

    /// Those next to the film, otherwise those inside it in the language of the user, unless that is what is spoken.
    async fn find_subtitles(self: Rc<Self>, media: Rc<Playback>) {
        let film = self.path.borrow().clone();
        if let Some(found) = background(move || beside(&film).iter().find_map(|file| Subtitles::load(file))).await {
            return self.subtitles.replace(Some(Rc::new(found))).map_or((), drop);
        }
        let mine = |spoken: &(String, String)| spoken.0.starts_with(language());
        if media.languages(true).first().is_some_and(mine) {
            return;
        }
        if let Some(at) = media.languages(false).iter().position(mine) {
            self.use_subtitles(None, Some(at as i32));
        }
    }

    fn use_subtitles(&self, file: Option<Subtitles>, inside: Option<i32>) {
        *self.subtitles.borrow_mut() = file.map(Rc::new);
        self.shift.set(0.0);
        self.inside.set(inside);
        if let Some(media) = self.media() {
            media.show_inside(inside);
        }
        self.show_habits();
    }

    fn load_subtitles(self: &Rc<Self>, file: &Path) {
        let (own, file) = (self.clone(), file.to_path_buf());
        spawn(async move {
            match background(move || Subtitles::load(&file)).await {
                Some(found) => own.use_subtitles(Some(found), None),
                None => own.say(t("There are no subtitles in this file.")),
            }
        });
    }

    fn has_subtitles(&self) -> bool {
        self.inside.get().is_some() || self.subtitles.borrow().is_some()
    }

    fn shift_subtitles(&self, by: f64) {
        if self.has_subtitles() {
            self.shift.set(self.shift.get() + by);
            self.show_habits();
            self.say(&tf("Subtitles shifted by {0} s", &[&format!("{:+.1}", self.shift.get())]));
        }
    }

    fn choose_subtitles(self: &Rc<Self>) {
        let filter = gtk::FileFilter::new();
        filter.set_name(Some("SRT, VTT, ASS, SUB, TXT"));
        EXTENSIONS.iter().for_each(|e| filter.add_suffix(e));
        let dialog = gtk::FileDialog::builder().title(t("Choose a file with subtitles")).default_filter(&filter).build();
        if let Some(folder) = self.path.borrow().parent() {
            dialog.set_initial_folder(Some(&gio::File::for_path(folder)));
        }
        let own = self.clone();
        spawn(async move {
            let file = dialog.open_future(own.window.upgrade().as_ref()).await;
            if let Some(path) = file.ok().and_then(|f| f.path()) {
                own.load_subtitles(&path);
            }
        });
    }

    fn show_languages(self: &Rc<Self>) {
        let (own, film) = (self.clone(), self.path.borrow().clone());
        spawn(async move {
            let files = background(move || beside(&film)).await;
            own.show_languages_and(files);
        });
    }

    fn show_languages_and(self: &Rc<Self>, mut files: Vec<PathBuf>) {
        let Some(media) = self.media() else { return };
        let choice = |title: &str, on: bool, act: Act| {
            let own = self.clone();
            Entry::Choice(Choice::new(title, move || on, move || act(&own)))
        };
        let used = self.subtitles.borrow().as_ref().map(|s| s.path.clone());
        files.truncate(20);
        files.extend(used.iter().filter(|u| !files.contains(u)).cloned().collect::<Vec<_>>());

        let mut entries = vec![choice(t("No Subtitles"), !self.has_subtitles(), Box::new(|p| p.use_subtitles(None, None)))];
        for (i, track) in media.languages(false).iter().enumerate() {
            entries.push(choice(&language_title(track, i + 1), self.inside.get() == Some(i as i32), Box::new(move |p| p.use_subtitles(None, Some(i as i32)))));
        }
        for file in files {
            entries.push(choice(&display_name(&file), used.as_ref() == Some(&file), Box::new(move |p| p.load_subtitles(&file))));
        }
        entries.push(Entry::Line);
        entries.push(choice(t("Subtitles from a file…"), false, Box::new(|p| p.choose_subtitles())));
        if self.has_subtitles() {
            entries.push(Entry::Line);
            entries.push(choice(t("Subtitles 0.5 s earlier (G)"), false, Box::new(|p| p.shift_subtitles(-0.5))));
            entries.push(choice(t("Subtitles 0.5 s later (H)"), false, Box::new(|p| p.shift_subtitles(0.5))));
            for (title, by) in [(t("Larger subtitles"), 4.0), (t("Smaller subtitles"), -4.0)] {
                let resize = move |p: &Rc<Self>| {
                    change(|h| h.text_size = (h.text_size + by).clamp(12.0, 60.0));
                    p.show_habits();
                };
                entries.push(choice(title, false, Box::new(resize)));
            }
        }
        let voices = media.languages(true);
        if voices.len() > 1 {
            entries.push(Entry::Line);
            for (i, voice) in voices.iter().enumerate() {
                let use_voice = move |p: &Rc<Self>| {
                    if let Some(media) = p.media() {
                        media.set_voice(i as i32);
                    }
                };
                entries.push(choice(&tf("Sound: {0}", &[&language_title(voice, i + 1)]), media.voice() == i as i32, Box::new(use_voice)));
            }
        }
        self.show_deck();
        self.show_menu(&self.languages, entries);
    }

    fn has_menu(&self) -> bool {
        self.menu.upgrade().is_some_and(|m| m.is_visible())
    }

    fn show_menu(&self, button: &gtk::Button, entries: Vec<Entry>) {
        let menu = menu::popup(&self.app, button, None, entries);
        menu.set_position(gtk::PositionType::Top);
        // Otherwise the keyboard stays with the row of a menu that is gone
        let window = self.window.clone();
        menu.connect_closed(move |_| {
            if let Some(window) = window.upgrade() {
                gtk::prelude::GtkWindowExt::set_focus(&window, None::<&gtk::Widget>);
            }
        });
        self.menu.set(Some(&menu));
    }

    // Keys

    /// Keys of the player; false for a key that means nothing here.
    pub fn key(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) -> bool {
        if key == gdk::Key::Escape && self.is_full.get() {
            self.set_full(false);
            return true;
        }
        let other = gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::ALT_MASK | gdk::ModifierType::SUPER_MASK;
        if self.is_failed.get() || self.has_menu() || state.intersects(other) {
            return false;
        }
        let shift = state.contains(gdk::ModifierType::SHIFT_MASK);
        let duration = self.media().map_or(0.0, |m| m.duration());
        let step = |by: f64| {
            if self.is_playing.get() {
                self.toggle();
            }
            self.go_by(by);
        };
        let far = if shift { 60.0 } else { 10.0 };
        match key.to_lower() {
            gdk::Key::space | gdk::Key::KP_Space | gdk::Key::k | gdk::Key::p => self.toggle(),
            gdk::Key::Left | gdk::Key::KP_Left => self.go_by(-far),
            gdk::Key::Right | gdk::Key::KP_Right => self.go_by(far),
            gdk::Key::Home | gdk::Key::KP_Home => self.go(0.0, true),
            gdk::Key::End | gdk::Key::KP_End => self.go(duration - 5.0, true),
            gdk::Key::comma | gdk::Key::less => step(-0.04),
            gdk::Key::period | gdk::Key::greater => step(0.04),
            gdk::Key::Up | gdk::Key::KP_Up => self.change_volume(0.05),
            gdk::Key::Down | gdk::Key::KP_Down => self.change_volume(-0.05),
            gdk::Key::m => self.set_muted(!habits().is_muted),
            gdk::Key::r if !self.is_audio => self.turn(if shift { -1 } else { 1 }),
            gdk::Key::f if !self.is_audio => self.set_full(!self.is_full.get()),
            gdk::Key::g if !self.is_audio => self.shift_subtitles(-0.5),
            gdk::Key::h if !self.is_audio => self.shift_subtitles(0.5),
            gdk::Key::c if !self.is_audio => self.show_languages(),
            other => match other.to_unicode().and_then(|c| c.to_digit(10)) {
                Some(tenth) => self.go(duration * tenth as f64 / 10.0, true),
                None => return false,
            },
        }
        true
    }

    /// Ends the playing and remembers the place. Called when the window closes.
    pub fn close(&self) {
        if let Some(media) = self.media() {
            positions::set(&self.path.borrow(), media.position(), media.duration());
        }
        self.still.hide();
        self.is_failed.set(true);
        self.set_playing(false);
        self.media.borrow_mut().take();
    }
}
