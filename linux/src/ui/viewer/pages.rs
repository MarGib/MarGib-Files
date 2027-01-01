//! Pages that the preview shows: documents, and what fills a folder.

use super::super::icons;
use gtk::graphene;
use gtk::prelude::*;
use margib_core::Cancel;
use margib_core::documents::{Align, Look, Rtf};
use margib_core::folder::kind_of;
use margib_core::names::{date_text, grouped, size_text};
use margib_core::text::{t, tf};
use std::path::Path;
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
    icons::draw_file(&snapshot, &super::super::style::theme(), kind, 0.0, 0.0, size as f32, false);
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
