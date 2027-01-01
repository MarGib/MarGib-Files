//! The list of files beside the preview. Only the rows on the screen exist.

use super::super::gitrows::Rows;
use super::super::icons::Icon;
use super::super::menu::{self, Choice, Entry};
use super::super::player::clock;
use super::Viewer;
use super::thumbs::{self, HEIGHT, Thumbs, WIDTH};
use gtk::gdk;
use gtk::prelude::*;
use margib_core::folder::kind_of;
use margib_core::names::size_text;
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use std::cell::{Cell, RefCell};
use std::rc::{Rc, Weak};

struct Row {
    item: gtk::ListItem,
    picture: gtk::Picture,
    icon: Icon,
    name: gtk::Label,
    about: gtk::Label,
    /// Of the file in it
    id: Cell<u32>,
}

pub struct Shelf {
    pub root: gtk::ScrolledWindow,
    pub view: gtk::ListView,
    rows: Rows,
    selection: gtk::SingleSelection,
    /// Those that the list has made; it uses them again for other files
    made: RefCell<Vec<Rc<Row>>>,
    viewer: Weak<Viewer>,
    pub thumbs: RefCell<Rc<Thumbs>>,
    /// The selection follows the preview, not the other way
    is_led: Cell<bool>,
}

impl Shelf {
    pub fn new(viewer: Weak<Viewer>) -> Rc<Shelf> {
        let rows = Rows::default();
        let selection = gtk::SingleSelection::builder().model(&rows).autoselect(false).can_unselect(true).build();
        let view = gtk::ListView::builder().model(&selection).css_classes(["album"]).build();
        view.update_property(&[gtk::accessible::Property::Label(t("Files"))]);
        let shelf = Rc::new(Shelf {
            root: gtk::ScrolledWindow::builder().child(&view).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build(),
            view,
            rows,
            selection,
            made: RefCell::default(),
            viewer,
            thumbs: RefCell::new(Thumbs::new(false, |_| {})),
            is_led: Cell::default(),
        });
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(&shelf);
        factory.connect_setup(move |_, item| {
            if let (Some(shelf), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) {
                shelf.make(item);
            }
        });
        let own = Rc::downgrade(&shelf);
        factory.connect_bind(move |_, item| {
            if let (Some(shelf), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>())
                && let Some(row) = shelf.row_of(item)
            {
                shelf.fill(&row);
            }
        });
        let own = Rc::downgrade(&shelf);
        factory.connect_unbind(move |_, item| {
            if let (Some(shelf), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>())
                && let Some(row) = shelf.row_of(item)
            {
                shelf.thumbs.borrow().forget(row.id.take());
            }
        });
        let own = Rc::downgrade(&shelf);
        factory.connect_teardown(move |_, item| {
            if let (Some(shelf), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) {
                shelf.made.borrow_mut().retain(|r| r.item != *item);
            }
        });
        shelf.view.set_factory(Some(&factory));
        let own = Rc::downgrade(&shelf);
        shelf.selection.connect_selected_notify(move |selection| {
            let Some(shelf) = own.upgrade().filter(|s| !s.is_led.get()) else { return };
            if let Some(viewer) = shelf.viewer.upgrade().filter(|_| selection.selected() != gtk::INVALID_LIST_POSITION) {
                viewer.go(selection.selected() as usize);
            }
        });
        // Files that were chosen in the panel can be copied together
        let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(&shelf);
        click.connect_pressed(move |_, _, x, y| {
            let Some(shelf) = own.upgrade() else { return };
            let Some(viewer) = shelf.viewer.upgrade() else { return };
            let count = viewer.album.borrow().as_ref().filter(|a| a.is_part()).map_or(0, |a| a.len());
            if count > 1 {
                let own = viewer.clone();
                let copy = Choice { symbol: "copy", ..Choice::new(tf("Copy All ({0})", &[&count]), || false, move || own.copy_all()) };
                menu::popup(&viewer.app, &shelf.view, Some((x, y)), vec![Entry::Choice(copy)]);
            }
        });
        shelf.view.add_controller(click);
        shelf
    }

    fn row_of(&self, item: &gtk::ListItem) -> Option<Rc<Row>> {
        self.made.borrow().iter().find(|r| r.item == *item).cloned()
    }

    fn make(&self, item: &gtk::ListItem) {
        let text = |class: &str| gtk::Label::builder().xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::Middle).css_classes([class]).build();
        let row = Row {
            item: item.clone(),
            picture: gtk::Picture::builder().width_request(WIDTH).height_request(HEIGHT).can_shrink(true).build(),
            icon: Icon::new("", 34),
            name: text("filename"),
            about: text("small"),
            id: Cell::default(),
        };
        let line = gtk::Box::builder().spacing(10).build();
        let place = gtk::Box::builder().width_request(WIDTH).height_request(HEIGHT).valign(gtk::Align::Center).hexpand(false).hexpand_set(true).build();
        row.icon.set_hexpand(true);
        place.append(&row.picture);
        place.append(&row.icon);
        line.append(&place);
        let texts = gtk::Box::builder().orientation(gtk::Orientation::Vertical).valign(gtk::Align::Center).hexpand(true).build();
        texts.append(&row.name);
        texts.append(&row.about);
        line.append(&texts);
        item.set_child(Some(&line));
        self.made.borrow_mut().push(Rc::new(row));
    }

    fn fill(&self, row: &Row) {
        let Some(viewer) = self.viewer.upgrade() else { return };
        let album = viewer.album.borrow();
        let n = row.item.position() as usize;
        let Some((album, entry)) = album.as_ref().and_then(|a| Some((a, a.get(n)?))) else { return };
        let (name, folder) = album.title(n);
        row.name.set_text(&name);
        let place = if folder.is_empty() { name } else { format!("{folder}/{name}") };
        if let Some(line) = row.item.child() {
            line.set_tooltip_text(Some(&place));
        }
        let thumbs = self.thumbs.borrow();
        let thumb = thumbs.get(entry.id);
        let kind = kind_of(&entry.path);
        row.id.set(entry.id);
        row.icon.set_file(kind, false);
        // A cover is shown whole, a photo fills its place
        let is_page = matches!(kind, Kind::Book | Kind::Pdf);
        let picture = thumb.as_ref().and_then(|p| p.picture.as_ref());
        let picture = picture.and_then(|p| if is_page { Some(p.clone().upcast()) } else { thumbs::fill(p) });
        row.icon.set_visible(picture.is_none());
        row.picture.set_visible(picture.is_some());
        row.picture.set_paintable(picture.as_ref());
        let length = thumb.as_ref().filter(|t| t.length > 0.0).map(|t| clock(t.length));
        let about = [length, Some(size_text(entry.size)), Some(folder).filter(|f| !f.is_empty())];
        let about = about.into_iter().flatten().collect::<Vec<_>>().join(" · ");
        row.item.set_accessible_label(&format!("{} {about}", row.name.text()));
        row.about.set_text(&about);
        if thumb.is_none() && !entry.is_gone {
            thumbs.ask(entry.id, &entry.path, kind, entry.modified);
        }
    }

    /// Fills the row of one file again.
    pub fn refresh_one(&self, id: u32) {
        let row = self.made.borrow().iter().find(|r| r.id.get() == id).cloned();
        if let Some(row) = row {
            self.fill(&row);
        }
    }

    /// Reads again what had no picture.
    pub fn look_again(&self) {
        self.thumbs.borrow().forget_empty();
        for row in self.made.borrow().iter().filter(|r| r.id.get() > 0) {
            self.fill(row);
        }
    }

    /// The list has other files than before.
    pub fn set(&self, count: usize, now: usize) {
        self.is_led.set(true);
        self.rows.replace(count);
        self.is_led.set(false);
        self.show(now);
    }

    /// The preview shows this file now.
    pub fn show(&self, now: usize) {
        self.is_led.set(true);
        self.selection.set_selected(now as u32);
        self.is_led.set(false);
        if self.view.is_mapped() && now < self.rows.n_items() as usize {
            self.view.scroll_to(now as u32, gtk::ListScrollFlags::FOCUS, None);
        }
    }
}
