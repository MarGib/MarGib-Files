//! May a file disappear from the phone? One place decides, just before every single file.

use super::Item;
use super::journal::Known;

/// Everything that has to be known and true. What is not known stays None, and that is a refusal.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Facts {
    pub route_is_cable_mtp: Option<bool>,
    pub platform_can_delete: Option<bool>,
    pub icloud_off: Option<bool>,
    pub target_is_local_disk: Option<bool>,
    pub target_connected: Option<bool>,
    pub copy_hash_from_phone_bytes: Option<bool>,
    pub copy_reread_uncached: Option<bool>,
    pub hashes_equal: Option<bool>,
    pub copy_unchanged_since_check: Option<bool>,
    pub phone_size_same: Option<bool>,
    pub phone_date_same: Option<bool>,
    pub one_object_with_path: Option<bool>,
    pub unit_complete: Option<bool>,
    pub confirmed_in_this_run: Option<bool>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Refusal {
    Route,
    System,
    Cloud,
    Target,
    DiskAway,
    NoSum,
    NotChecked,
    Different,
    CopyChanged,
    PhoneChanged,
    Ambiguous,
    Unit,
    NoConsent,
}

/// The first reason against it, in the order that all three systems share.
pub fn decide(facts: &Facts) -> Result<(), Refusal> {
    let order = [
        (facts.route_is_cable_mtp, Refusal::Route),
        (facts.platform_can_delete, Refusal::System),
        (facts.icloud_off, Refusal::Cloud),
        (facts.target_is_local_disk, Refusal::Target),
        (facts.target_connected, Refusal::DiskAway),
        (facts.copy_hash_from_phone_bytes, Refusal::NoSum),
        (facts.copy_reread_uncached, Refusal::NotChecked),
        (facts.hashes_equal, Refusal::Different),
        (facts.copy_unchanged_since_check, Refusal::CopyChanged),
        (facts.phone_size_same, Refusal::PhoneChanged),
        (facts.phone_date_same, Refusal::PhoneChanged),
        (facts.one_object_with_path, Refusal::Ambiguous),
        (facts.unit_complete, Refusal::Unit),
        (facts.confirmed_in_this_run, Refusal::NoConsent),
    ];
    order.into_iter().find(|(fact, _)| *fact != Some(true)).map_or(Ok(()), |(_, refusal)| Err(refusal))
}

/// A copy that was read again in this run of the program.
#[derive(Clone, Debug, PartialEq)]
pub struct Checked {
    pub item: Item,
    pub copy: Known,
    /// Size and date of the copy when it was read
    pub stamp: (u64, i64, i64),
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use tinyjson::JsonValue;

    #[test]
    fn the_same_answers_as_on_other_systems() {
        let cases: JsonValue = include_str!("delete-cases.json").parse().unwrap();
        let cases: &Vec<JsonValue> = cases.get().unwrap();
        let mut allowed = 0;
        for case in cases {
            let case: &HashMap<String, JsonValue> = case.get().unwrap();
            let given: &HashMap<String, JsonValue> = case["in"].get().unwrap();
            let fact = |key: &str| given.get(key).and_then(|v| v.get::<bool>().copied());
            let facts = Facts {
                route_is_cable_mtp: fact("route_is_cable_mtp"),
                platform_can_delete: fact("platform_can_delete"),
                icloud_off: fact("icloud_off"),
                target_is_local_disk: fact("target_is_local_disk"),
                target_connected: fact("target_connected"),
                copy_hash_from_phone_bytes: fact("copy_hash_from_phone_bytes"),
                copy_reread_uncached: fact("copy_reread_uncached"),
                hashes_equal: fact("hashes_equal"),
                copy_unchanged_since_check: fact("copy_unchanged_since_check"),
                phone_size_same: fact("phone_size_same"),
                phone_date_same: fact("phone_date_same"),
                one_object_with_path: fact("one_object_with_path"),
                unit_complete: fact("unit_complete"),
                confirmed_in_this_run: fact("confirmed_in_this_run"),
            };
            let expected = match case["expect"].get::<String>().unwrap().as_str() {
                "wolno" => Ok(()),
                "droga" => Err(Refusal::Route),
                "system" => Err(Refusal::System),
                "icloud" => Err(Refusal::Cloud),
                "cel" => Err(Refusal::Target),
                "dysk-odlaczony" => Err(Refusal::DiskAway),
                "brak-sumy-z-telefonu" => Err(Refusal::NoSum),
                "kopia-niesprawdzona" => Err(Refusal::NotChecked),
                "kopia-inna" => Err(Refusal::Different),
                "kopia-zmieniona" => Err(Refusal::CopyChanged),
                "telefon-zmieniony" => Err(Refusal::PhoneChanged),
                "niejednoznaczny" => Err(Refusal::Ambiguous),
                "para" => Err(Refusal::Unit),
                "brak-zgody" => Err(Refusal::NoConsent),
                other => panic!("{other}"),
            };
            assert_eq!(decide(&facts), expected, "{:?}", case["name"]);
            allowed += usize::from(expected.is_ok());
        }
        assert_eq!((cases.len() > 20, allowed), (true, 1));
    }
}
