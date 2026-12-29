//! Phones on the cable that share nothing. Only a guess from the numbers of their makers.

use std::collections::BTreeSet;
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

/// Everything on USB, with the number that a device gets each time it is connected.
pub fn connections() -> BTreeSet<String> {
    numbers(Path::new("/sys/bus/usb/devices"))
}

fn numbers(devices: &Path) -> BTreeSet<String> {
    let number = |d: std::fs::DirEntry| Some(format!("{} {}", d.file_name().to_string_lossy(), std::fs::read_to_string(d.path().join("devnum")).ok()?.trim()));
    std::fs::read_dir(devices).into_iter().flatten().flatten().filter_map(number).collect()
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
    fn a_device_that_was_away_has_another_number() {
        let folder = std::env::temp_dir().join(format!("margib-usb-{}", std::process::id()));
        for (name, number) in [("usb1", "1"), ("1-2", "7")] {
            std::fs::create_dir_all(folder.join(name)).unwrap();
            std::fs::write(folder.join(name).join("devnum"), format!("{number}\n")).unwrap();
        }
        std::fs::create_dir_all(folder.join("1-2:1.0")).unwrap();
        let before = numbers(&folder);
        assert_eq!(before, BTreeSet::from(["1-2 7".to_string(), "usb1 1".to_string()]));
        std::fs::create_dir_all(folder.join("1-3")).unwrap();
        std::fs::write(folder.join("1-3/devnum"), "8\n").unwrap();
        assert!(before.is_subset(&numbers(&folder)));
        std::fs::write(folder.join("1-2/devnum"), "9\n").unwrap();
        assert!(!before.is_subset(&numbers(&folder)));
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn phones_and_other_things() {
        let list = [("04e8", "6860"), ("04e8", "4001"), ("05ac", "12a8"), ("05ac", "024f"), ("18d1", "4ee1"), ("046d", "c52b")];
        assert_eq!(list.map(|(v, p)| maker(v, p)), [Some(Maker::Other), None, Some(Maker::Apple), None, Some(Maker::Other), None]);
    }
}
