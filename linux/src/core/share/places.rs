//! Where pictures can be taken to: messengers and pages. The program only opens them, it never signs in or sends.

use crate::store::{read_lines, write_lines};

const FILE: &str = "share-places.ini";
/// So many are shown at once
pub const MOST: usize = 6;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Group {
    Messenger,
    Public,
    Notes,
    /// Added by the user
    Own,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Place {
    pub id: String,
    pub name: String,
    pub group: Group,
    /// The address that the program of this place has registered, such as "whatsapp:"
    pub program: String,
    /// Of the page, or the path of a program that the user chose
    pub page: String,
}

const KNOWN: [(&str, &str, Group, &str, &str); 16] = [
    ("messenger", "Messenger", Group::Messenger, "", "https://www.facebook.com/messages"),
    ("whatsapp", "WhatsApp", Group::Messenger, "whatsapp:", "https://web.whatsapp.com/"),
    ("telegram", "Telegram", Group::Messenger, "tg:", "https://web.telegram.org/"),
    ("discord", "Discord", Group::Messenger, "discord:", "https://discord.com/app"),
    ("signal", "Signal", Group::Messenger, "sgnl:", ""),
    ("viber", "Viber", Group::Messenger, "viber:", ""),
    ("teams", "Teams", Group::Messenger, "msteams:", "https://teams.microsoft.com/"),
    ("facebook", "Facebook", Group::Public, "", "https://www.facebook.com/"),
    ("instagram", "Instagram", Group::Public, "", "https://www.instagram.com/"),
    ("x", "X", Group::Public, "", "https://x.com/compose/post"),
    ("linkedin", "LinkedIn", Group::Public, "", "https://www.linkedin.com/feed/"),
    ("tiktok", "TikTok", Group::Public, "", "https://www.tiktok.com/upload"),
    ("pinterest", "Pinterest", Group::Public, "", "https://www.pinterest.com/pin-creation-tool/"),
    ("threads", "Threads", Group::Public, "", "https://www.threads.com/"),
    ("keep", "Google Keep", Group::Notes, "", "https://keep.google.com/"),
    ("photos", "Google Photos", Group::Notes, "", "https://photos.google.com/"),
];
const FIRST: [&str; MOST] = ["messenger", "whatsapp", "facebook", "instagram", "x", "keep"];

/// All places, and which of them the user wants to see at once, in this order.
#[derive(Clone, PartialEq, Debug)]
pub struct Places {
    pub all: Vec<Place>,
    pub chosen: Vec<String>,
}

impl Places {
    pub fn load() -> Places {
        Places::read(&read_lines(FILE))
    }

    /// "+", name and address for a place of the user, "*" and the id for one that is chosen.
    pub fn read(lines: &[String]) -> Places {
        let known = KNOWN.map(|(id, name, group, program, page)| Place { id: id.into(), name: name.into(), group, program: program.into(), page: page.into() });
        let mut places = Places { all: known.to_vec(), chosen: Vec::new() };
        for line in lines {
            match line.split('\t').collect::<Vec<_>>()[..] {
                ["+", name, address] => drop(places.add(name, address)),
                ["*", id] if places.chosen.len() < MOST && places.find(id).is_some() && !places.is_chosen(id) => places.chosen.push(id.into()),
                _ => {}
            }
        }
        if lines.is_empty() {
            places.chosen = FIRST.map(String::from).to_vec();
        }
        places
    }

    pub fn lines(&self) -> Vec<String> {
        let own = self.all.iter().filter(|p| p.group == Group::Own).map(|p| format!("+\t{}\t{}", p.name, p.page));
        // A first line, so that a file without any chosen place is not empty
        std::iter::once("places".to_string()).chain(own).chain(self.chosen.iter().map(|id| format!("*\t{id}"))).collect()
    }

    pub fn save(&self) {
        write_lines(FILE, self.lines());
    }

    pub fn find(&self, id: &str) -> Option<&Place> {
        self.all.iter().find(|p| p.id == id)
    }

    pub fn is_chosen(&self, id: &str) -> bool {
        self.chosen.iter().any(|c| c == id)
    }

    /// Only a page with a safe address, or a program on this computer. False when it is neither.
    pub fn add(&mut self, name: &str, address: &str) -> bool {
        let (name, address) = (name.trim(), address.trim());
        let is_page = address.strip_prefix("https://").is_some_and(|rest| !rest.is_empty() && !rest.starts_with('/'));
        let is_odd = address.chars().chain(name.chars()).any(char::is_control) || is_page && address.contains(' ');
        if name.is_empty() || is_odd || !(is_page || address.starts_with('/')) {
            return false;
        }
        if self.find(address).is_none() {
            self.all.push(Place { id: address.into(), name: name.into(), group: Group::Own, program: String::new(), page: address.into() });
        }
        true
    }

    pub fn remove(&mut self, id: &str) {
        self.all.retain(|p| p.id != id || p.group != Group::Own);
        self.chosen.retain(|c| c != id);
    }

    /// Adds it to the chosen ones or takes it away. False when there are six already.
    pub fn toggle(&mut self, id: &str) -> bool {
        if self.is_chosen(id) {
            self.chosen.retain(|c| c != id);
        } else if self.chosen.len() < MOST {
            self.chosen.push(id.into());
        } else {
            return false;
        }
        true
    }

    /// Puts a chosen place where another one stands.
    pub fn put(&mut self, id: &str, at: usize) {
        if let Some(from) = self.chosen.iter().position(|c| c == id) {
            let own = self.chosen.remove(from);
            self.chosen.insert(at.min(self.chosen.len()), own);
        }
    }
}
