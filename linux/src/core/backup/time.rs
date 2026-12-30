//! When a backup copies by itself, and what became of its last copies.

use super::plan::{Backup, When};
use crate::names::date;
use crate::store::{read_lines, write_lines};
use std::collections::HashMap;
use std::path::Path;

const FILE: &str = "backups.ini";
/// After the start other things come first
pub const AFTER_START: i64 = 120;
/// So long nothing may have changed before a copy "after changes" begins
pub const QUIET: i64 = 600;
/// A cloud that was not there is asked again after this time
const AGAIN: i64 = 3600;
const DAYS: i64 = 3 * 86_400;

/// What is known about one cloud of one backup.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Past {
    /// The last copy that worked, also when there was nothing to copy
    pub done: i64,
    pub tried: i64,
    /// Since when it does not work, 0 when it does
    pub failing: i64,
    /// When the user was told about it
    pub told: i64,
    /// In a few words, for the user
    pub why: String,
}

/// Everything about all backups, by the ids of a backup and a cloud. In a file: `id/id|done|tried|failing|told|why`.
#[derive(Default)]
pub struct Diary(HashMap<String, Past>);

fn name(backup: &Backup, n: usize) -> String {
    format!("{}/{}", backup.id, backup.targets[n].id)
}

impl Diary {
    pub fn load() -> Diary {
        let read = |line: String| {
            let mut parts = line.splitn(6, '|');
            let name = parts.next()?.to_string();
            let mut number = || parts.next()?.parse::<i64>().ok();
            let (done, tried, failing, told) = (number()?, number()?, number()?, number()?);
            Some((name, Past { done, tried, failing, told, why: parts.next().unwrap_or_default().into() }))
        };
        Diary(read_lines(FILE).into_iter().filter_map(read).collect())
    }

    fn save(&self) {
        let mut lines: Vec<String> = self.0.iter().map(|(name, p)| format!("{name}|{}|{}|{}|{}|{}", p.done, p.tried, p.failing, p.told, p.why)).collect();
        lines.sort();
        write_lines(FILE, lines);
    }

    pub fn of(&self, backup: &Backup, n: usize) -> Past {
        self.0.get(&name(backup, n)).cloned().unwrap_or_default()
    }

    /// `why` is empty when it has worked.
    pub fn write(&mut self, backup: &Backup, n: usize, why: &str, now: i64) {
        let past = self.0.entry(name(backup, n)).or_default();
        past.tried = now;
        past.why = why.into();
        if why.is_empty() {
            (past.done, past.failing) = (now, 0);
        } else if past.failing == 0 {
            past.failing = now;
        }
        self.save();
    }

    pub fn forget(&mut self, id: &str) {
        self.0.retain(|name, _| name.split('/').next() != Some(id));
        self.save();
    }

    /// The last time when any cloud has got a copy.
    pub fn last(&self, backup: &Backup) -> i64 {
        (0..backup.targets.len()).map(|n| self.of(backup, n).done).max().unwrap_or(0)
    }

    /// Whether the user has to hear about it: three days without a copy, or a question that waits. At most once a day.
    pub fn is_worth_telling(&mut self, backup: &Backup, waits_for_user: bool, now: i64) -> bool {
        let pasts: Vec<Past> = (0..backup.targets.len()).map(|n| self.of(backup, n)).collect();
        let is_long = pasts.iter().any(|p| p.failing > 0 && now - p.failing >= DAYS);
        if !(is_long || waits_for_user) || pasts.iter().any(|p| now - p.told < 86_400) {
            return false;
        }
        for n in 0..backup.targets.len() {
            self.0.entry(name(backup, n)).or_default().told = now;
        }
        self.save();
        true
    }
}

/// Whether a copy is due by itself. `changed` is the time of the last change that was seen, 0 without one.
pub fn is_due(backup: &Backup, diary: &Diary, start: i64, changed: i64, now: i64) -> bool {
    if backup.is_paused || !backup.is_approved || now - start < AFTER_START {
        return false;
    }
    let pasts: Vec<Past> = (0..backup.targets.len()).map(|n| diary.of(backup, n)).collect();
    let tried = pasts.iter().map(|p| p.tried).max().unwrap_or(0);
    // A clock that was wrong does not stop the copies for years
    let has_rested = !(0..AGAIN).contains(&(now - tried));
    let day = |time: i64| date(time, "%Y-%m-%d");
    let is_old = |p: &Past| p.done > now || day(p.done) != day(now);
    match backup.when {
        When::ByHand => false,
        When::Daily => has_rested && pasts.iter().any(is_old),
        When::AfterChanges => changed > tried && now - changed >= QUIET || has_rested && pasts.iter().any(|p| p.failing > 0 || is_old(p)),
    }
}

/// Copies wait while the battery is low.
pub fn is_battery_low() -> bool {
    battery_low(Path::new("/sys/class/power_supply"))
}

fn battery_low(folder: &Path) -> bool {
    let is_low = |entry: std::fs::DirEntry| {
        let text = |name: &str| std::fs::read_to_string(entry.path().join(name)).unwrap_or_default().trim().to_string();
        // Mice and keyboards have batteries as well
        text("type") == "Battery" && text("scope") != "Device" && text("status") == "Discharging" && text("capacity").parse::<u32>().is_ok_and(|c| c < 20)
    };
    std::fs::read_dir(folder).into_iter().flatten().flatten().any(is_low)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::backup::plan::Target;

    #[test]
    fn copies_start_when_they_are_due() {
        let target = |id: &str| Target { id: id.into(), name: id.into(), service: "OneDrive".into(), path: "/c".into(), is_disk: false };
        let mut backup = Backup { targets: vec![target("a"), target("b")], is_approved: true, ..Backup::new("x", &[]) };
        let mut diary = Diary::default();
        let now = 1_800_000_000;
        let past = |done, tried, failing| Past { done, tried, failing, ..Default::default() };
        let set = |diary: &mut Diary, backup: &Backup, p: [Past; 2]| p.into_iter().enumerate().for_each(|(n, p)| drop(diary.0.insert(name(backup, n), p)));
        assert!(is_due(&backup, &diary, now - 200, 0, now) && !is_due(&backup, &diary, now - 100, 0, now));
        // Both have got it today
        set(&mut diary, &backup, [past(now - 60, now - 60, 0), past(now - 60, now - 60, 0)]);
        assert!(!is_due(&backup, &diary, 0, now - 700, now));
        // One of them was not there: again after an hour
        set(&mut diary, &backup, [past(now - 60, now - 60, 0), past(now - 90_000, now - 60, now - 60)]);
        assert!(!is_due(&backup, &diary, 0, 0, now) && is_due(&backup, &diary, 0, 0, now + 3600));
        // The clock was years ahead
        set(&mut diary, &backup, [past(now * 2, now * 2, 0), past(now * 2, now * 2, 0)]);
        assert!(is_due(&backup, &diary, 0, 0, now));
        backup.when = When::AfterChanges;
        set(&mut diary, &backup, [past(now - 800, now - 800, 0), past(now - 800, now - 800, 0)]);
        assert!(is_due(&backup, &diary, 0, now - 600, now) && !is_due(&backup, &diary, 0, now - 500, now) && !is_due(&backup, &diary, 0, now - 900, now));
        for change in [|b: &mut Backup| b.when = When::ByHand, |b: &mut Backup| b.is_paused = true, |b: &mut Backup| b.is_approved = false] {
            let mut other = backup.clone();
            change(&mut other);
            assert!(!is_due(&other, &diary, 0, now - 600, now));
        }
    }

    #[test]
    fn nobody_is_told_twice_a_day() {
        let target = Target { id: "a".into(), name: "a".into(), service: "Box".into(), path: "/c".into(), is_disk: false };
        let backup = Backup { targets: vec![target], ..Backup::new("x", &[]) };
        let now = 1_800_000_000;
        let mut diary = Diary(HashMap::from([(name(&backup, 0), Past { failing: now - DAYS + 10, ..Default::default() })]));
        assert!(!diary.is_worth_telling(&backup, false, now));
        assert!(diary.is_worth_telling(&backup, false, now + 10));
        assert!(!diary.is_worth_telling(&backup, true, now + 80_000));
        assert!(diary.is_worth_telling(&backup, true, now + 90_000));
    }

    #[test]
    fn batteries() {
        let folder = std::env::temp_dir().join(format!("margib-battery-{}", std::process::id()));
        for (name, kind, status, capacity) in [("AC", "Mains", "", ""), ("BAT0", "Battery", "Discharging", "50\n")] {
            std::fs::create_dir_all(folder.join(name)).unwrap();
            for (file, text) in [("type", kind), ("status", status), ("capacity", capacity)] {
                std::fs::write(folder.join(name).join(file), text).unwrap();
            }
        }
        assert!(!battery_low(&folder));
        std::fs::write(folder.join("BAT0/capacity"), "19\n").unwrap();
        assert!(battery_low(&folder));
        std::fs::write(folder.join("BAT0/status"), "Charging\n").unwrap();
        assert!(!battery_low(&folder));
        std::fs::remove_dir_all(folder).unwrap();
    }
}
