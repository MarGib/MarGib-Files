//! The keys for media on keyboards and headphones. The desktop takes them and gives them to the program that has told
//! the bus about its player. The name of the file is not told, because the lock screen would show it.

use super::Viewer;
use gtk::glib::variant::ToVariant;
use gtk::prelude::*;
use gtk::{gio, glib};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::{Rc, Weak};

const PLACE: &str = "/org/mpris/MediaPlayer2";
const PLAYER: &str = "org.mpris.MediaPlayer2.Player";
const XML: &str = r#"<node>
<interface name="org.mpris.MediaPlayer2">
<method name="Raise"/><method name="Quit"/>
<property name="CanQuit" type="b" access="read"/><property name="CanRaise" type="b" access="read"/>
<property name="HasTrackList" type="b" access="read"/><property name="Identity" type="s" access="read"/>
<property name="DesktopEntry" type="s" access="read"/>
<property name="SupportedUriSchemes" type="as" access="read"/><property name="SupportedMimeTypes" type="as" access="read"/>
</interface>
<interface name="org.mpris.MediaPlayer2.Player">
<method name="Next"/><method name="Previous"/><method name="Pause"/><method name="PlayPause"/><method name="Stop"/><method name="Play"/>
<method name="Seek"><arg type="x" direction="in"/></method>
<method name="SetPosition"><arg type="o" direction="in"/><arg type="x" direction="in"/></method>
<method name="OpenUri"><arg type="s" direction="in"/></method>
<property name="PlaybackStatus" type="s" access="read"/><property name="Rate" type="d" access="read"/>
<property name="MinimumRate" type="d" access="read"/><property name="MaximumRate" type="d" access="read"/>
<property name="Metadata" type="a{sv}" access="read"/><property name="Volume" type="d" access="read"/>
<property name="Position" type="x" access="read"/>
<property name="CanGoNext" type="b" access="read"/><property name="CanGoPrevious" type="b" access="read"/>
<property name="CanPlay" type="b" access="read"/><property name="CanPause" type="b" access="read"/>
<property name="CanSeek" type="b" access="read"/><property name="CanControl" type="b" access="read"/>
</interface></node>"#;

pub struct Mpris {
    bus: gio::DBusConnection,
    registered: RefCell<Vec<gio::RegistrationId>>,
    name: Cell<Option<gio::OwnerId>>,
}

fn metadata() -> glib::Variant {
    let track = glib::variant::ObjectPath::try_from("/pl/margib/files/track").map(|p| p.to_variant()).unwrap_or_else(|_| "".to_variant());
    HashMap::from([("mpris:trackid", track), ("xesam:title", "MarGib Files".to_variant())]).to_variant()
}

fn property(viewer: &Weak<Viewer>, name: &str) -> glib::Variant {
    let viewer = viewer.upgrade();
    let can = |forward: bool| viewer.as_ref().is_some_and(|v| v.can_turn(forward)).to_variant();
    match name {
        "PlaybackStatus" => if viewer.as_ref().and_then(|v| v.player()).is_some_and(|p| p.is_playing()) { "Playing" } else { "Paused" }.to_variant(),
        "Rate" | "MinimumRate" | "MaximumRate" | "Volume" => 1.0f64.to_variant(),
        "Metadata" => metadata(),
        "Position" => 0i64.to_variant(),
        "CanGoNext" => can(true),
        "CanGoPrevious" => can(false),
        "Identity" => "MarGib Files".to_variant(),
        "DesktopEntry" => crate::APP_ID.to_variant(),
        "SupportedUriSchemes" | "SupportedMimeTypes" => Vec::<String>::new().to_variant(),
        "HasTrackList" | "CanQuit" | "CanSeek" => false.to_variant(),
        _ => true.to_variant(),
    }
}

fn call(viewer: &Weak<Viewer>, name: &str) {
    let Some(viewer) = viewer.upgrade() else { return };
    let play = |wanted: Option<bool>| {
        if let Some(player) = viewer.player().filter(|p| wanted != Some(p.is_playing())) {
            player.toggle();
        }
    };
    match name {
        "Next" => viewer.turn(true),
        "Previous" => viewer.turn(false),
        "PlayPause" => play(None),
        "Play" => play(Some(true)),
        "Pause" | "Stop" => play(Some(false)),
        "Raise" => viewer.window.present(),
        _ => {}
    }
}

impl Mpris {
    /// None without a bus, as in a session without a desktop.
    pub async fn start(viewer: Weak<Viewer>) -> Option<Mpris> {
        let bus = gio::bus_get_future(gio::BusType::Session).await.ok()?;
        let node = gio::DBusNodeInfo::for_xml(XML).ok()?;
        let mut registered = Vec::new();
        for name in ["org.mpris.MediaPlayer2", PLAYER] {
            let (one, other) = (viewer.clone(), viewer.clone());
            let id = bus
                .register_object(PLACE, &node.lookup_interface(name)?)
                .method_call(move |_, _, _, _, method, _, answer| {
                    call(&one, method);
                    answer.return_value(None);
                })
                .property(move |_, _, _, _, name| property(&other, name))
                .build();
            registered.extend(id.ok());
        }
        let name = gio::bus_own_name_on_connection(&bus, "org.mpris.MediaPlayer2.margibfiles", gio::BusNameOwnerFlags::REPLACE, |_, _| {}, |_, _| {});
        Some(Mpris { bus, registered: RefCell::new(registered), name: Cell::new(Some(name)) })
    }

    /// Something on the player is different now.
    pub fn tell(&self, viewer: &Rc<Viewer>) {
        let own = Rc::downgrade(viewer);
        let changed: HashMap<&str, glib::Variant> = ["PlaybackStatus", "CanGoNext", "CanGoPrevious"].into_iter().map(|name| (name, property(&own, name))).collect();
        let changed = (PLAYER, changed, Vec::<String>::new()).to_variant();
        let _ = self.bus.emit_signal(None, PLACE, "org.freedesktop.DBus.Properties", "PropertiesChanged", Some(&changed));
    }
}

impl Drop for Mpris {
    /// The keys belong to other programs again.
    fn drop(&mut self) {
        if let Some(name) = self.name.take() {
            gio::bus_unown_name(name);
        }
        for id in self.registered.take() {
            let _ = self.bus.unregister_object(id);
        }
    }
}
