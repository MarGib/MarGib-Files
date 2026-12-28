//! Which folders of a phone hold photos and films.

use super::choice::kind_of;
use super::line::{Line, Rank};
use super::{Entry, Item, Tried, Trouble};
use crate::Cancel;
use std::collections::BTreeMap;

/// Folders of programs for messages at the top of a storage
const MESSENGERS: [&str; 9] = ["whatsapp", "whatsapp business", "telegram", "viber", "signal", "messenger", "snapchat", "instagram", "tencent"];
const KNOWN: [&str; 5] = ["dcim", "pictures", "movies", "download", "android"];

/// A line in the list of folders.
#[derive(Clone, Debug, PartialEq)]
pub struct Group {
    pub path: String,
    pub count: usize,
    pub size: u64,
    /// Chosen at the beginning
    pub is_usual: bool,
}

/// Reads the whole list. `found` gets the files folder by folder, so they can be shown at once.
pub fn read(line: &Line, is_phone: bool, cancel: &Cancel, found: &mut dyn FnMut(Vec<Item>)) -> Tried<()> {
    let folder = |path: &str| {
        let path = path.to_string();
        line.ask(Rank::Look, cancel, move |link| link.folder(&path))
    };
    let join = |folder: &str, name: &str| if folder.is_empty() { name.to_string() } else { format!("{folder}/{name}") };
    // Small copies and the bin of Android begin with a dot
    let folders_in = |entries: &[Entry]| entries.iter().filter(|e| e.is_folder && !e.name.starts_with('.')).map(|e| e.name.clone()).collect::<Vec<_>>();
    let mut waiting = Vec::new();
    let top = folder("")?;
    if is_phone {
        let is_storage = folders_in(&top).iter().any(|n| KNOWN[..3].contains(&n.to_lowercase().as_str()));
        let storages = if is_storage { vec![String::new()] } else { folders_in(&top) };
        for storage in storages {
            let inside = if is_storage { top.clone() } else { folder(&storage)? };
            let names = folders_in(&inside);
            // A camera has its photos under names of its own
            let has_known = names.iter().any(|n| KNOWN.contains(&n.to_lowercase().as_str()));
            let own: Vec<_> = inside.iter().filter(|_| !has_known).cloned().collect();
            found(items(&storage, &own));
            for name in names {
                let path = join(&storage, &name);
                match name.to_lowercase().as_str() {
                    "android" => match folder(&join(&path, "media")) {
                        Ok(programs) => waiting.extend(folders_in(&programs).iter().map(|p| format!("{path}/media/{p}"))),
                        Err(Trouble::File(_)) => {}
                        Err(e) => return Err(e),
                    },
                    n if !has_known || KNOWN.contains(&n) || MESSENGERS.contains(&n) => waiting.push(path),
                    _ => {}
                }
            }
        }
        waiting.sort_by(|a, b| b.cmp(a));
    } else {
        found(items("", &top));
        waiting = folders_in(&top);
    }
    while let Some(path) = waiting.pop() {
        let entries = match folder(&path) {
            Ok(entries) => entries,
            // One folder that cannot be read does not hide the others
            Err(Trouble::File(_)) => continue,
            Err(e) => return Err(e),
        };
        found(items(&path, &entries));
        waiting.extend(folders_in(&entries).iter().map(|n| format!("{path}/{n}")));
    }
    Ok(())
}

fn items(folder: &str, entries: &[Entry]) -> Vec<Item> {
    let is_wanted = |e: &&Entry| !e.is_folder && kind_of(&e.name).is_some();
    let path = |name: &str| if folder.is_empty() { name.to_string() } else { format!("{folder}/{name}") };
    entries.iter().filter(is_wanted).map(|e| Item { path: path(&e.name), size: e.size, modified: e.modified }).collect()
}

/// The folder that stands for a file in the list: `DCIM/Camera`, `Movies`, `Android/media/com.whatsapp`.
pub fn group_of(path: &str) -> &str {
    let folder = path.rsplit_once('/').map_or("", |(f, _)| f);
    let mut end = 0;
    let mut left = usize::MAX;
    for name in folder.split('/') {
        if left == 0 {
            break;
        }
        end += name.len() + usize::from(end > 0);
        left = match name.to_lowercase().as_str() {
            _ if left != usize::MAX => left - 1,
            "dcim" | "pictures" => 1,
            "android" => 2,
            n if KNOWN.contains(&n) || MESSENGERS.contains(&n) => 0,
            _ => left,
        };
    }
    &folder[..end]
}

fn is_usual(path: &str) -> bool {
    let is = |n: &str| KNOWN[..3].contains(&n.to_lowercase().as_str());
    let mut names = path.split('/');
    let first = names.next().unwrap_or_default();
    is(first) || names.next().is_some_and(is) || !path.split('/').take(2).any(|n| KNOWN.contains(&n.to_lowercase().as_str()) || MESSENGERS.contains(&n.to_lowercase().as_str()))
}

/// The usual folders first, the largest at the top.
pub fn groups(items: &[Item]) -> Vec<Group> {
    let mut all: BTreeMap<&str, (usize, u64)> = BTreeMap::new();
    for item in items {
        let group = all.entry(group_of(&item.path)).or_default();
        group.0 += 1;
        group.1 += item.size;
    }
    let mut list: Vec<Group> = all.into_iter().map(|(path, (count, size))| Group { path: path.into(), count, size, is_usual: is_usual(path) }).collect();
    list.sort_by_key(|g| (!g.is_usual, std::cmp::Reverse(g.size)));
    list
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_in_the_list() {
        for (path, group, usual) in [
            ("Internal storage/DCIM/Camera/a.jpg", "Internal storage/DCIM/Camera", true),
            ("Internal storage/DCIM/a.jpg", "Internal storage/DCIM", true),
            ("DCIM/100APPLE/a.jpg", "DCIM/100APPLE", true),
            ("Phone/Pictures/Screenshots/more/a.png", "Phone/Pictures/Screenshots", true),
            ("Phone/Movies/x/y/a.mp4", "Phone/Movies", true),
            ("Phone/Android/media/com.whatsapp/WhatsApp/Media/a.jpg", "Phone/Android/media/com.whatsapp", false),
            ("Phone/Download/a/b.jpg", "Phone/Download", false),
            ("Phone/WhatsApp/Media/b.jpg", "Phone/WhatsApp", false),
            ("a.jpg", "", true),
            ("holiday/day 1/a.jpg", "holiday/day 1", true),
        ] {
            assert_eq!((group_of(path), is_usual(group)), (group, usual), "{path}");
        }
    }
}
