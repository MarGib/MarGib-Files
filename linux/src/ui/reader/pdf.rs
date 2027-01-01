//! A PDF file as pages with text, links and contents.

use super::doc::Plan;
use gtk::glib::translate::ToGlibPtr;
use gtk::{cairo, glib};
use margib_core::book::text::{PageText, Rect};
use margib_core::book::{Chapter, Place, Target};
use poppler::{Document, ffi};
use std::ffi::CStr;
use std::path::Path;

/// Points of the screen for one point of print, so that 100% is the real size
const DOT: f64 = 96.0 / 72.0;
const DEEPEST: u8 = 6;
const MOST_LINES: usize = 20_000;

pub struct Pdf {
    document: Document,
    /// Quarters to the right
    pub turned: i32,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Fault {
    Locked,
    Damaged,
}

impl Pdf {
    pub fn open(path: &Path) -> Result<Pdf, Fault> {
        let uri = glib::filename_to_uri(path, None).map_err(|_| Fault::Damaged)?;
        match Document::from_file(&uri, None) {
            Ok(document) if document.n_pages() > 0 => Ok(Pdf { document, turned: 0 }),
            Err(e) if e.matches(poppler::Error::Encrypted) => Err(Fault::Locked),
            _ => Err(Fault::Damaged),
        }
    }

    pub fn names(&self) -> (String, String) {
        let text = |value: Option<glib::GString>| value.map_or(String::new(), |v| v.trim().to_string());
        (text(self.document.title()), text(self.document.author()))
    }

    pub fn count(&self) -> usize {
        self.document.n_pages() as usize
    }

    pub fn words(&self, page: usize) -> String {
        self.document.page(page as i32).and_then(|p| p.text()).map_or(String::new(), Into::into)
    }

    /// Width and height as they are shown, in units of the page.
    fn size(&self, page: i32) -> (f64, f64) {
        let (wide, high) = self.document.page(page).map_or((595.0, 842.0), |p| p.size());
        let (wide, high) = (wide.max(1.0) * DOT, high.max(1.0) * DOT);
        if self.turned % 2 == 0 { (wide, high) } else { (high, wide) }
    }

    pub fn plan(&self) -> Plan {
        let count = self.document.n_pages();
        Plan {
            sizes: (0..count).map(|n| self.size(n)).collect(),
            places: (0..count as u32).map(|block| Place { block, offset: 0 }).collect(),
            chapters: self.contents(),
            is_part: false,
        }
    }

    pub fn draw(&self, page: usize, width: i32) -> Option<(cairo::ImageSurface, f64)> {
        let (wide, high) = self.size(page as i32);
        let page = self.document.page(page as i32)?;
        let scale = f64::from(width) / wide;
        let height = (high * scale).round().clamp(1.0, 16_000.0) as i32;
        let surface = cairo::ImageSurface::create(cairo::Format::Rgb24, width, height).ok()?;
        let context = cairo::Context::new(&surface).ok()?;
        context.set_source_rgb(1.0, 1.0, 1.0);
        context.paint().ok()?;
        context.translate(f64::from(width) / 2.0, f64::from(height) / 2.0);
        context.rotate(f64::from(self.turned) * std::f64::consts::FRAC_PI_2);
        context.scale(scale * DOT, scale * DOT);
        let (own_wide, own_high) = page.size();
        context.translate(-own_wide / 2.0, -own_high / 2.0);
        page.render(&context);
        Some((surface, scale))
    }

    /// From points of print to units of the page as it is shown.
    fn show(&self, (wide, high): (f64, f64), [x1, y1, x2, y2]: [f64; 4]) -> Rect {
        let turn = |x: f64, y: f64| match self.turned {
            1 => (high - y, x),
            2 => (wide - x, high - y),
            3 => (y, wide - x),
            _ => (x, y),
        };
        let ((ax, ay), (bx, by)) = (turn(x1, y1), turn(x2, y2));
        [ax.min(bx), ay.min(by), (bx - ax).abs(), (by - ay).abs()].map(|n| (n * DOT) as f32)
    }

    #[allow(unsafe_code)]
    pub fn text(&self, number: usize) -> PageText {
        let Some(page) = self.document.page(number as i32) else { return PageText::default() };
        let size = page.size();
        let letters: Vec<char> = page.text().map_or(Vec::new(), |t| t.chars().collect());
        let mut places = Vec::new();
        let mut links = Vec::new();
        // SAFETY: the array and the list come from the library, are read only within their length, and go back to it
        unsafe {
            let (mut first, mut count) = (std::ptr::null_mut::<ffi::PopplerRectangle>(), 0);
            if ffi::poppler_page_get_text_layout(page.to_glib_none().0, &mut first, &mut count) != 0 && !first.is_null() {
                places.extend(std::slice::from_raw_parts(first, count as usize).iter().map(|r| self.show(size, [r.x1, r.y1, r.x2, r.y2])));
                glib::ffi::g_free(first.cast());
            }
            let list = ffi::poppler_page_get_link_mapping(page.to_glib_none().0);
            let mut next = list;
            while let Some(item) = next.as_ref() {
                if let Some(link) = item.data.cast::<ffi::PopplerLinkMapping>().as_ref()
                    && let Some(target) = self.target(link.action)
                {
                    // Links count from the bottom of the page
                    links.push((self.show(size, [link.area.x1, size.1 - link.area.y2, link.area.x2, size.1 - link.area.y1]), target));
                }
                next = item.next;
            }
            ffi::poppler_page_free_link_mapping(list);
        }
        places.resize(letters.len(), Rect::default());
        // An end of a line has a width here
        letters.iter().zip(&mut places).filter(|(c, _)| **c == '\n').for_each(|(_, r)| *r = Rect::default());
        PageText { letters, places, starts: vec![(0, Place { block: number as u32, offset: 0 })], links }
    }

    /// SAFETY: `action` is null or an action of this document that is still there.
    #[allow(unsafe_code)]
    unsafe fn target(&self, action: *const ffi::PopplerAction) -> Option<Target> {
        // SAFETY: the type says which part of the union is there
        unsafe {
            let action = action.as_ref()?;
            match action.type_ {
                ffi::POPPLER_ACTION_GOTO_DEST => Some(Target::Place(self.place(action.goto_dest.dest)?)),
                ffi::POPPLER_ACTION_URI if !action.uri.uri.is_null() => Some(Target::Address(CStr::from_ptr(action.uri.uri).to_string_lossy().into_owned())),
                _ => None,
            }
        }
    }

    /// SAFETY: as above.
    #[allow(unsafe_code)]
    unsafe fn place(&self, goal: *const ffi::PopplerDest) -> Option<Place> {
        // SAFETY: a place that was found by its name is ours and is given back
        unsafe {
            let goal = goal.as_ref()?;
            if goal.type_ == ffi::POPPLER_DEST_NAMED {
                let found = ffi::poppler_document_find_dest(self.document.to_glib_none().0, goal.named_dest);
                let place = found.as_ref().filter(|f| f.type_ != ffi::POPPLER_DEST_NAMED).and_then(|f| self.place(f));
                if !found.is_null() {
                    ffi::poppler_dest_free(found);
                }
                return place;
            }
            let block = u32::try_from(goal.page_num - 1).ok().filter(|n| (*n as i32) < self.document.n_pages())?;
            // How far down, in units of the page
            let down = if goal.type_ == ffi::POPPLER_DEST_XYZ || goal.type_ == ffi::POPPLER_DEST_FITH { self.size(block as i32).1 - goal.top * DOT } else { 0.0 };
            Some(Place { block, offset: if goal.top > 0.0 && self.turned == 0 { down.max(0.0) as u32 } else { 0 } })
        }
    }

    #[allow(unsafe_code)]
    fn contents(&self) -> Vec<Chapter> {
        let mut all = Vec::new();
        // SAFETY: the library gives null when there are no contents
        unsafe {
            self.add_contents(ffi::poppler_index_iter_new(self.document.to_glib_none().0), 1, &mut all);
        }
        all
    }

    /// SAFETY: `lines` is null or a new iterator, which ends here.
    #[allow(unsafe_code)]
    unsafe fn add_contents(&self, lines: *mut ffi::PopplerIndexIter, level: u8, all: &mut Vec<Chapter>) {
        if lines.is_null() {
            return;
        }
        // SAFETY: each action and iterator is freed once, after it was read
        unsafe {
            loop {
                let action = ffi::poppler_index_iter_get_action(lines);
                if let Some(Target::Place(place)) = self.target(action) {
                    let title = (*action).any.title;
                    let title = if title.is_null() { String::new() } else { CStr::from_ptr(title).to_string_lossy().trim().to_string() };
                    all.push(Chapter { title, level, place });
                }
                if !action.is_null() {
                    ffi::poppler_action_free(action);
                }
                if level < DEEPEST {
                    self.add_contents(ffi::poppler_index_iter_get_child(lines), level + 1, all);
                }
                if all.len() >= MOST_LINES || ffi::poppler_index_iter_next(lines) == 0 {
                    break;
                }
            }
            ffi::poppler_index_iter_free(lines);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pdf_that_does_not_open_says_why() {
        let file = std::env::temp_dir().join(format!("margib-pdf-{}.pdf", std::process::id()));
        let page = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n\
            3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 99 99]>>endobj\n";
        // No password makes these sums
        let sum = "0".repeat(64);
        let lock = format!("4 0 obj<</Filter/Standard/V 1/R 2/P -4/O<{sum}>/U<{sum}>>>endobj\n");
        let cases = [
            (format!("{page}trailer<</Root 1 0 R>>\n%%EOF"), Ok(1)),
            (format!("{page}{lock}trailer<</Root 1 0 R/Encrypt 4 0 R/ID[<00><00>]>>\n%%EOF"), Err(Fault::Locked)),
            ("%PDF-1.4\nnothing more".into(), Err(Fault::Damaged)),
            (String::new(), Err(Fault::Damaged)),
        ];
        for (content, expected) in cases {
            std::fs::write(&file, &content).unwrap();
            assert_eq!(Pdf::open(&file).map(|pdf| pdf.count()), expected, "{content}");
        }
        std::fs::remove_file(file).unwrap();
    }
}
