//! Pages that the preview shows: documents, PDF, and what fills a folder.

use super::super::icons;
use super::super::pictures::Pdf;
use super::super::style::spawn;
use gtk::prelude::*;
use gtk::{gdk, glib, graphene};
use margib_core::Cancel;
use margib_core::documents::{Align, Look, Rtf};
use margib_core::folder::kind_of;
use margib_core::names::{date_text, grouped, size_text};
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::path::Path;
use std::rc::Rc;
use std::sync::Mutex;

/// A document with its fonts and colors, on white paper as in a word processor.
pub fn paper(document: &Rtf) -> gtk::TextView {
    let page = gtk::TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .wrap_mode(gtk::WrapMode::WordChar)
        .left_margin(28)
        .right_margin(28)
        .top_margin(22)
        .bottom_margin(22)
        .css_classes(["paper"])
        .build();
    let buffer = page.buffer();
    buffer.set_text(&document.text);
    let ends = document.looks.iter().skip(1).map(|l| l.0 as i32).chain([buffer.char_count()]);
    let mut tags: Vec<(Look, gtk::TextTag)> = Vec::new();
    for ((start, look), end) in document.looks.iter().zip(ends) {
        let tag = match tags.iter().find(|t| t.0 == *look) {
            Some((_, tag)) => tag.clone(),
            None => {
                let points = if look.size > 0 { f64::from(look.size) / 2.0 } else { 12.0 };
                let tag = gtk::TextTag::builder()
                    .size_points(points)
                    .weight(if look.bold { 700 } else { 400 })
                    .style(if look.italic { gtk::pango::Style::Italic } else { gtk::pango::Style::Normal })
                    .underline(if look.underline { gtk::pango::Underline::Single } else { gtk::pango::Underline::None })
                    .strikethrough(look.strike)
                    .justification(match look.align {
                        Align::Left => gtk::Justification::Left,
                        Align::Middle => gtk::Justification::Center,
                        Align::Right => gtk::Justification::Right,
                    })
                    .build();
                if let Some(font) = document.fonts.get(&look.font) {
                    tag.set_family(Some(font));
                }
                if let Some([r, g, b]) = document.colors.get(look.color).copied().flatten() {
                    tag.set_foreground(Some(&format!("#{r:02x}{g:02x}{b:02x}")));
                }
                buffer.tag_table().add(&tag);
                tags.push((*look, tag.clone()));
                tag
            }
        };
        buffer.apply_tag(&tag, &buffer.iter_at_offset(*start as i32), &buffer.iter_at_offset(end));
    }
    page
}

pub const MOST_COLUMNS: usize = 60;

pub fn ending(path: &Path) -> String {
    path.extension().unwrap_or_default().to_string_lossy().to_lowercase()
}

/// Files of text that are shown in another way until they are edited.
pub fn has_look(path: &Path) -> bool {
    matches!(ending(path).as_str(), "svg" | "rtf" | "csv" | "tsv")
}

/// The icon of a file as a picture.
pub fn file_picture(path: &Path, size: i32) -> gtk::Image {
    let kind = kind_of(path);
    let snapshot = gtk::Snapshot::new();
    icons::draw_file(&snapshot, kind, 0.0, 0.0, size as f32, false);
    let picture = snapshot.to_paintable(Some(&graphene::Size::new(size as f32, size as f32)));
    gtk::Image::builder().paintable(&picture.expect("An icon has a size")).pixel_size(size).halign(gtk::Align::Center).build()
}

/// What fills a folder.
#[derive(Default)]
pub struct Contents {
    files: i64,
    folders: i64,
    bytes: i64,
    largest: Vec<(i64, i64, String)>,
}

impl Contents {
    const SHOWN: usize = 40;

    pub fn count(all: &Mutex<Contents>, top: &Path, stop: &Cancel) {
        let mut waiting = vec![top.to_path_buf()];
        while let Some(folder) = waiting.pop().filter(|_| !stop.is_set()) {
            let Ok(entries) = std::fs::read_dir(&folder) else { continue };
            let (mut files, mut folders) = (Vec::new(), 0);
            for entry in entries.flatten() {
                use std::os::unix::fs::MetadataExt;
                match entry.metadata() {
                    Ok(info) if info.is_dir() => {
                        folders += 1;
                        waiting.push(entry.path());
                    }
                    Ok(info) => files.push((info.len() as i64, info.mtime(), entry.path())),
                    Err(_) => {}
                }
            }
            let Ok(mut all) = all.lock() else { return };
            all.folders += folders;
            for (size, time, path) in files {
                all.files += 1;
                all.bytes += size;
                if all.largest.len() == Self::SHOWN && all.largest.last().is_some_and(|l| l.0 >= size) {
                    continue;
                }
                let at = all.largest.partition_point(|l| l.0 >= size);
                all.largest.insert(at, (size, time, path.strip_prefix(top).unwrap_or(&path).to_string_lossy().into_owned()));
                all.largest.truncate(Self::SHOWN);
            }
        }
    }

    pub fn report(&self) -> String {
        let mut text = tf("Files: {0}, folders: {1}, together {2}", &[&grouped(self.files), &grouped(self.folders), &size_text(self.bytes)]);
        text += &format!("\n\n{}\n", t("The largest files:"));
        for (size, time, name) in &self.largest {
            text += &format!("{:>12}   {}   {name}\n", size_text(*size), date_text(*time));
        }
        text
    }
}

/// Pages one under another. Only those near the screen are drawn and kept in memory.
pub fn pdf_view(pdf: Pdf) -> gtk::ScrolledWindow {
    const GAP: i32 = 12;
    let pages = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(GAP).margin_top(GAP).margin_bottom(GAP).halign(gtk::Align::Center).build();
    let scroll = gtk::ScrolledWindow::builder().child(&pages).css_classes(["pages"]).focusable(true).build();
    // Height to width, known after the first page
    let shape = Rc::new(Cell::new(1.414));
    let width = Rc::new(Cell::new(0));
    let all: Vec<gtk::Picture> = (0..pdf.pages).map(|_| gtk::Picture::builder().css_classes(["page"]).content_fit(gtk::ContentFit::Fill).build()).collect();
    all.iter().for_each(|p| pages.append(p));
    let busy = Rc::new(RefCell::new(vec![false; all.len()]));
    let pdf = Rc::new(pdf);
    let show = {
        let (all, scroll) = (Rc::new(all), scroll.downgrade());
        move || {
            let Some(scroll) = scroll.upgrade() else { return };
            let wanted = (scroll.width() - 40).clamp(200, 900);
            if width.replace(wanted) != wanted {
                all.iter().for_each(|page| {
                    let own = page.paintable().map_or(shape.get(), |p| p.intrinsic_height() as f64 / p.intrinsic_width().max(1) as f64);
                    page.set_size_request(wanted, (wanted as f64 * own) as i32);
                });
            }
            let (top, height) = (scroll.vadjustment().value(), scroll.height() as f64);
            let mut y = GAP as f64;
            for (n, page) in all.iter().enumerate() {
                let own = page.size_request().1 as f64;
                let near = y < top + 2.0 * height && y + own > top - height;
                y += own + GAP as f64;
                if !near {
                    page.set_paintable(None::<&gdk::Paintable>);
                    continue;
                }
                if page.paintable().is_some() || std::mem::replace(&mut busy.borrow_mut()[n], true) {
                    continue;
                }
                let (pdf, page, busy, shape, all) = (pdf.clone(), page.clone(), busy.clone(), shape.clone(), all.clone());
                spawn(async move {
                    let picture = pdf.draw(n as i32, wanted * page.scale_factor()).await;
                    busy.borrow_mut()[n] = false;
                    let Some(picture) = picture else { return };
                    let own = picture.height() as f64 / picture.width() as f64;
                    page.set_size_request(wanted, (wanted as f64 * own) as i32);
                    page.set_paintable(Some(&picture));
                    if n == 0 && (own - shape.replace(own)).abs() > 0.01 {
                        all.iter().filter(|p| p.paintable().is_none()).for_each(|p| p.set_size_request(wanted, (wanted as f64 * own) as i32));
                    }
                });
            }
        }
    };
    let adjustment = scroll.vadjustment();
    adjustment.connect_value_changed({
        let show = show.clone();
        move |_| show()
    });
    // Also when the window gets another size
    adjustment.connect_changed(move |_| {
        let show = show.clone();
        glib::idle_add_local_once(show);
    });
    scroll
}
