//! Where a word may be divided: the patterns of Franklin Liang, as in TeX. Each language has a file of its own in shared/reader/hyphens.

use crate::text::resource;
use std::collections::HashMap;

const SHORTEST: usize = 5;

pub struct Hyphens {
    /// Letters, and the numbers between them: an odd one allows a division, a larger one wins
    patterns: HashMap<Box<str>, Box<[u8]>>,
    longest: usize,
    /// Fewest letters before and after a division
    least: (usize, usize),
    /// Words that were asked for before. A book has the same ones again and again.
    known: HashMap<Box<str>, Box<[u8]>>,
}

impl Hyphens {
    /// None when there are no patterns for the language.
    pub fn of(language: &str) -> Option<Hyphens> {
        let (name, least) = match language.split(['-', '_']).next().unwrap_or_default().to_ascii_lowercase().as_str() {
            "pl" | "pol" => ("pl", (2, 2)),
            "en" | "eng" => ("en", (2, 3)),
            _ => return None,
        };
        Some(Hyphens::new(resource(&format!("hyphens/{name}.txt")), least)).filter(|h| !h.patterns.is_empty())
    }

    pub fn new(text: &str, least: (usize, usize)) -> Hyphens {
        let mut patterns = HashMap::with_capacity(6000);
        let mut longest = 0;
        for pattern in text.lines().filter(|l| !l.starts_with('%')).flat_map(str::split_whitespace) {
            let mut numbers = vec![0];
            let mut letters = String::with_capacity(pattern.len());
            for c in pattern.chars() {
                match c.to_digit(10) {
                    Some(n) => numbers[letters.chars().count()] = n as u8,
                    None => {
                        letters.push(c);
                        numbers.push(0);
                    }
                }
            }
            longest = longest.max(numbers.len() - 1);
            patterns.insert(letters.into(), numbers.into());
        }
        Hyphens { patterns, longest, least, known: HashMap::new() }
    }

    /// Places in the word, in bytes, where it may be divided. It has only letters.
    fn divide(&self, word: &str) -> Box<[u8]> {
        let whole: String = format!(".{}.", word.to_lowercase());
        let starts: Vec<usize> = whole.char_indices().map(|c| c.0).chain([whole.len()]).collect();
        let letters = starts.len() - 1;
        // A letter that becomes two when it is small would shift everything after it
        if letters != word.chars().count() + 2 || word.len() > 250 {
            return Box::default();
        }
        let mut numbers = vec![0; letters + 1];
        for from in 0..letters {
            for to in from + 1..=letters.min(from + self.longest) {
                if let Some(own) = self.patterns.get(&whole[starts[from]..starts[to]]) {
                    for (number, own) in numbers[from..].iter_mut().zip(own) {
                        *number = (*number).max(*own);
                    }
                }
            }
        }
        let (before, after) = self.least;
        let places = word.char_indices().enumerate().filter(|(n, _)| *n >= before && letters - 2 - n >= after && numbers[n + 1] % 2 == 1);
        places.map(|(_, (at, _))| at as u8).collect()
    }

    /// Adds the places in a text where a word may be divided. Addresses, names with digits and the like stay whole.
    pub fn find(&mut self, text: &str, places: &mut Vec<u32>) {
        for word in text.split(|c: char| c.is_whitespace() || matches!(c, '—' | '–')) {
            let inner = word.trim_matches(|c: char| !c.is_alphabetic());
            if inner.len() < SHORTEST || inner.chars().count() < SHORTEST || !inner.chars().all(char::is_alphabetic) {
                continue;
            }
            let at = inner.as_ptr() as usize - text.as_ptr() as usize;
            if !self.known.contains_key(inner) {
                let own = self.divide(inner);
                self.known.insert(inner.into(), own);
            }
            places.extend(self.known[inner].iter().map(|p| at as u32 + u32::from(*p)));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn divided(language: &str, least: (usize, usize), text: &str) -> String {
        let file = std::fs::read_to_string(format!("../shared/reader/hyphens/{language}.txt")).unwrap();
        let mut places = Vec::new();
        Hyphens::new(&file, least).find(text, &mut places);
        let mut out = text.to_string();
        places.iter().rev().for_each(|p| out.insert(*p as usize, '-'));
        out
    }

    #[test]
    fn words_are_divided() {
        assert_eq!(divided("pl", (2, 2), "Żelazne łóżko, pajęczyna i szczebrzeszyn."), "Że-la-zne łóż-ko, pa-ję-czy-na i szcze-brze-szyn.");
        assert_eq!(divided("en", (2, 3), "hyphenation of an associate table"), "hy-phen-ation of an as-so-ciate ta-ble");
        assert_eq!(divided("en", (2, 3), "www.example.com/something mail@example.com B2B-something"), "www.example.com/something mail@example.com B2B-something");
    }
}
