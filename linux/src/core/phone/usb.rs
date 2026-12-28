//! Phones on the cable that share nothing. Only a guess from the numbers of their makers.

use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Maker {
    Apple,
    Other,
}

/// Makers of phones that make hardly anything else for USB
const MAKERS: [&str; 14] = ["18d1", "2717", "12d1", "2a70", "22d9", "0fce", "1004", "0bb4", "22b8", "0421", "2e04", "19d2", "2d95", "2ae5"];

fn maker(vendor: &str, product: &str) -> Option<Maker> {
    match vendor {
        // These two make also keyboards, screens and disks
        "05ac" => product.starts_with("12").then_some(Maker::Apple),
        "04e8" => product.starts_with("68").then_some(Maker::Other),
        _ => MAKERS.contains(&vendor).then_some(Maker::Other),
    }
}

pub fn phone_on_cable() -> Option<Maker> {
    find(Path::new("/sys/bus/usb/devices"))
}

fn find(devices: &Path) -> Option<Maker> {
    let read = |path: &Path, name: &str| std::fs::read_to_string(path.join(name)).ok().map(|t| t.trim().to_string());
    std::fs::read_dir(devices).ok()?.flatten().find_map(|d| maker(&read(&d.path(), "idVendor")?, &read(&d.path(), "idProduct")?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn phones_and_other_things() {
        let list = [("04e8", "6860"), ("04e8", "4001"), ("05ac", "12a8"), ("05ac", "024f"), ("18d1", "4ee1"), ("046d", "c52b")];
        assert_eq!(list.map(|(v, p)| maker(v, p)), [Some(Maker::Other), None, Some(Maker::Apple), None, Some(Maker::Other), None]);
    }
}
