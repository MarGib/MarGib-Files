//! Copies of files for somebody else: smaller, and without the place where a photo was taken. The files themselves stay
//! as they are. Nothing is sent from here.

pub mod clean;
mod colors;
pub mod places;

use crate::folder::kind_of;
use crate::names::{display_name, free_path};
use crate::store::state_path;
use crate::text::t;
use crate::theme::Kind;
use crate::{Cancel, Result, disks, files, metadata};
use clean::{clean, is_moving};
use colors::Profile;
use gtk::gdk_pixbuf::Pixbuf;
use gtk::glib;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

/// The longer side of a photo that is made smaller
pub const SMALL: i32 = 2048;
/// So many files go to a page at once
pub const MOST: usize = 30;
/// Mail programs read an attachment only when the message is sent
const KEPT: u64 = 24 * 3600;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Wish {
    pub is_small: bool,
    pub is_clean: bool,
}

pub enum Body {
    /// Nothing about it has to change
    Same(PathBuf),
    Bytes(Vec<u8>),
}

/// What will be given away of one file.
pub struct Ready {
    /// With another ending when it became a JPEG
    pub name: String,
    pub body: Body,
    pub size: u64,
    /// The file tells where it was taken, and so does the copy
    pub had_place: bool,
    pub has_place: bool,
}

/// Whether the settings for copies mean anything for this file.
pub fn is_photo(path: &Path) -> bool {
    kind_of(path) == Kind::Img && path.extension().is_none_or(|e| !e.eq_ignore_ascii_case("svg"))
}

/// Whether it becomes a JPEG, because the one who gets it might not be able to open it.
pub fn is_converted(path: &Path) -> bool {
    let ending = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    is_photo(path) && !matches!(ending.as_str(), "jpg" | "jpeg" | "jfif" | "png" | "gif")
}

/// None when what has to be taken out cannot be taken out safely.
pub fn prepare(path: &Path, wish: Wish) -> Option<Ready> {
    make(path, wish).or_else(|| if wish.is_clean { None } else { same(path, false) })
}

fn same(path: &Path, has_place: bool) -> Option<Ready> {
    let size = path.metadata().ok()?.len();
    Some(Ready { name: display_name(path), body: Body::Same(path.to_path_buf()), size, had_place: has_place, has_place })
}

fn make(path: &Path, wish: Wish) -> Option<Ready> {
    let name = display_name(path);
    if !is_photo(path) {
        return same(path, false);
    }
    let bytes = std::fs::read(path).ok()?;
    let had_place = metadata::place(&bytes).is_some();
    let made = |name: String, bytes: Vec<u8>| {
        // Not what was wanted counts, but what is in the copy
        let has_place = metadata::place(&bytes).is_some();
        (!has_place || !wish.is_clean).then(|| Ready { name, size: bytes.len() as u64, body: Body::Bytes(bytes), had_place, has_place })
    };
    if bytes.starts_with(b"GIF8") {
        return if had_place && wish.is_clean { None } else { same(path, had_place) };
    }
    let (_, width, height) = Pixbuf::file_info(path)?;
    let is_large = width.max(height) > SMALL;
    let is_common = matches!(&bytes[..], [0xFF, 0xD8, 0xFF, ..] | [0x89, b'P', b'N', b'G', ..]);
    let is_moving = is_moving(&bytes);
    if is_moving || is_common && !(is_large && wish.is_small) {
        if !wish.is_clean {
            return same(path, had_place);
        }
        match clean(&bytes) {
            Some(bytes) => return made(name, bytes),
            // A photo that lies on its side is made anew
            None if !is_moving && bytes.starts_with(b"\x89PNG") => {}
            None => return None,
        }
    }
    let (ending, bytes) = convert(path, &bytes, width.max(height), wish)?;
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let is_same = path.extension().is_some_and(|e| kind_of_picture(&e.to_string_lossy()) == ending);
    made(if is_same { name } else { format!("{stem}.{ending}") }, bytes)
}

fn kind_of_picture(ending: &str) -> &'static str {
    match ending.to_lowercase().as_str() {
        "jpg" | "jpeg" | "jfif" => "jpg",
        "png" => "png",
        _ => "",
    }
}

/// Writes the picture anew as a JPEG, or as a PNG when something can be seen through it.
fn convert(path: &Path, bytes: &[u8], longer: i32, wish: Wish) -> Option<(&'static str, Vec<u8>)> {
    let is_smaller = wish.is_small && longer > SMALL;
    let picture = if is_smaller { Pixbuf::from_file_at_scale(path, SMALL, SMALL, true) } else { Pixbuf::from_file(path) }.ok()?;
    let mut profile = picture.option("icc-profile").map(|p| p.to_string());
    let mut picture = picture.apply_embedded_orientation().unwrap_or(picture);
    let known = profile.as_ref().map(|p| glib::base64_decode(p));
    if wish.is_small
        && let Some(colors) = known.as_deref().and_then(Profile::read)
    {
        if !colors.is_srgb() {
            picture = in_srgb(&picture, &colors);
        }
        profile = None;
    }
    // A profile for printing says nothing about a picture that was already made for the screen
    let profile = profile.filter(|_| known.as_deref().and_then(|p| p.get(16..20)) == Some(b"RGB "));
    let is_clear =
        picture.has_alpha() && picture.read_pixel_bytes().chunks(picture.rowstride() as usize).any(|l| l.chunks_exact(4).take(picture.width() as usize).any(|p| p[3] < 255));
    let mut options = if is_clear { Vec::new() } else { vec![("quality", if wish.is_small { "85" } else { "92" })] };
    options.extend(profile.as_deref().map(|p| ("icc-profile", p)));
    if is_clear {
        return Some(("png", picture.save_to_bufferv("png", &options).ok()?));
    }
    let jpeg = picture.save_to_bufferv("jpeg", &options).ok()?;
    let tiff = if bytes.starts_with(&[0xFF, 0xD8]) { clean::exif_of(bytes) } else { metadata::find(bytes) };
    Some(("jpg", tiff.map_or_else(|| jpeg.clone(), |tiff| clean::add_exif(&jpeg, tiff, !wish.is_clean))))
}

fn in_srgb(picture: &Pixbuf, colors: &Profile) -> Pixbuf {
    let (width, height, row) = (picture.width(), picture.height(), picture.rowstride());
    let mut pixels = picture.read_pixel_bytes().to_vec();
    colors.to_srgb(&mut pixels, width as usize, row as usize, if picture.has_alpha() { 4 } else { 3 });
    Pixbuf::from_bytes(&glib::Bytes::from_owned(pixels), picture.colorspace(), picture.has_alpha(), 8, width, height, row)
}

// ── The folder with the copies ──

/// Browsers and mail programs from the shop of Ubuntu see only the folders of the user that are not hidden.
pub fn is_seen_by_all(path: &Path) -> bool {
    let inside = path.strip_prefix(glib::home_dir()).ok().filter(|p| !p.as_os_str().is_empty());
    let is_open = |p: &Path| p.iter().next().is_some_and(|first| !first.to_string_lossy().starts_with('.') && first != "snap");
    disks::is_near(path) && inside.is_some_and(is_open)
}

fn list_file() -> PathBuf {
    state_path("shared")
}

/// One writer of the list at a time
static LIST: Mutex<()> = Mutex::new(());

/// A new folder for one time of sharing. Only the user can look into it.
pub fn new_folder() -> Result<PathBuf> {
    let pictures = glib::user_special_dir(glib::UserDirectory::Pictures).filter(|p| is_seen_by_all(p)).unwrap_or_else(glib::home_dir);
    let time = glib::DateTime::now_local().and_then(|d| d.format("%Y-%m-%d %H.%M.%S")).map(|d| d.to_string()).unwrap_or_default();
    let folder = free_path(pictures.join(t("To Send (MarGib Files)")).join(time));
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&folder)?;
    Ok(folder)
}

/// When sharing was cancelled: nothing stays of a new folder but what somebody else has put there.
pub fn discard(folder: &Path, copies: &[PathBuf]) {
    copies.iter().filter(|c| c.starts_with(folder)).for_each(|copy| drop(std::fs::remove_file(copy)));
    // Folders go only when they are empty
    if std::fs::remove_dir(folder).is_ok() {
        folder.parent().into_iter().for_each(|above| drop(std::fs::remove_dir(above)));
    }
}

/// Remembers a file before it is made, so that it is deleted a day later whatever happens.
fn note(path: &Path) -> Result<()> {
    use std::io::Write;
    let _one = LIST.lock().unwrap_or_else(|e| e.into_inner());
    let list = list_file();
    if let Some(folder) = list.parent() {
        std::fs::create_dir_all(folder)?;
    }
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let mut file = std::fs::File::options().create(true).append(true).open(list)?;
    writeln!(file, "{now}\t{}", glib::filename_to_uri(path, None).unwrap_or_default())?;
    Ok(())
}

/// Puts what was prepared where every program can read it. A file that is there already stays where it is.
pub fn write(ready: &Ready, folder: &Path, cancel: &Cancel) -> Result<PathBuf> {
    if let Body::Same(path) = &ready.body
        && is_seen_by_all(path)
    {
        return Ok(path.clone());
    }
    let path = free_path(folder.join(&ready.name));
    note(&path)?;
    match &ready.body {
        // What a link points to, not the link
        Body::Same(from) => {
            let mut before = 0;
            files::copy_file(&from.canonicalize()?, &path, files::Copy::default(), cancel, &mut |now| {
                cancel.advance((now - before) as usize);
                before = now;
                Ok(())
            })?;
        }
        Body::Bytes(bytes) => {
            if let Err(e) = std::fs::write(&path, bytes) {
                let _ = std::fs::remove_file(&path);
                return Err(e.into());
            }
            cancel.advance(bytes.len());
        }
    }
    Ok(path)
}

/// All of it in one ZIP, for many files and for folders. What cannot be read is left out and named.
pub fn write_zip(paths: &[PathBuf], folder: &Path, name: &str, cancel: &Cancel) -> Result<(PathBuf, Vec<String>)> {
    let path = free_path(folder.join(format!("{name}.zip")));
    note(&path)?;
    let skipped = crate::archives::pack(paths, &path, &Default::default(), cancel)?;
    Ok((path, skipped))
}

/// Deletes the copies that are older than a day. Only files from the own list are touched.
pub fn tidy() {
    let _one = LIST.lock().unwrap_or_else(|e| e.into_inner());
    let list = list_file();
    let Ok(text) = std::fs::read_to_string(&list) else { return };
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let mut left = String::new();
    for line in text.lines() {
        let Some((time, address)) = line.split_once('\t') else { continue };
        let is_old = time.parse::<u64>().map_or(true, |t| t + KEPT < now);
        let Ok((path, _)) = glib::filename_from_uri(address) else { continue };
        if !is_old || std::fs::remove_file(&path).is_err_and(|e| e.kind() != std::io::ErrorKind::NotFound) {
            left += &format!("{line}\n");
            continue;
        }
        // This one stays when the program ends while the copy is being made
        let mut unfinished = path.clone().into_os_string();
        unfinished.push(files::PART);
        let _ = std::fs::remove_file(unfinished);
        // Folders go only when they are empty
        for folder in path.ancestors().skip(1).take(2) {
            if std::fs::remove_dir(folder).is_err() {
                break;
            }
        }
    }
    if left.is_empty() { drop(std::fs::remove_file(&list)) } else { drop(std::fs::write(&list, left)) }
}
