//! Names in older archives: written on Windows or DOS in the code page of the language, without a word about which one.

use gtk::glib;

/// Of DOS and of Windows; the programs of Windows used the first one in archives.
const PAGES: [(&str, [&str; 2], &str); 13] = [
    ("en", ["CP437", "WINDOWS-1252"], "àáâäåæçèéêëìíîïñòóôöøùúûüß"),
    ("pl", ["CP852", "WINDOWS-1250"], "ąćęłńóśźż"),
    ("de", ["CP850", "WINDOWS-1252"], "äöüß"),
    ("fr", ["CP850", "WINDOWS-1252"], "àâæçèéêëîïôœùûüÿ"),
    ("it", ["CP850", "WINDOWS-1252"], "àèéìíîòóùú"),
    ("es", ["CP850", "WINDOWS-1252"], "áéíñóúü"),
    ("nl", ["CP850", "WINDOWS-1252"], "áèéêëíïóöúü"),
    ("pt", ["CP850", "WINDOWS-1252"], "àáâãçéêíóôõú"),
    ("cs", ["CP852", "WINDOWS-1250"], "áčďéěíňóřšťúůýž"),
    ("uk", ["CP866", "WINDOWS-1251"], "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"),
    ("ja", ["CP932", "CP932"], ""),
    ("zh-Hans", ["GB18030", "GB18030"], ""),
    ("ko", ["CP949", "CP949"], ""),
];

/// Every byte means something in it, so it reads any name.
const LAST: &str = "CP437";

/// The code page of all names in one archive.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct CodePage(&'static str);

impl CodePage {
    /// The one that gives the most letters of the languages from the names together.
    pub fn of(names: &[&[u8]], languages: &[&str]) -> Self {
        let all = names.join(&b'/');
        let known = || PAGES.iter().filter(|(code, ..)| languages.contains(code));
        let mut best = (LAST, i64::MIN);
        for page in known().flat_map(|(_, pages, _)| *pages).chain([LAST]) {
            let Some(text) = convert(&all, page) else { continue };
            let worth = |c: char| match c.to_lowercase().next().unwrap_or(c) {
                c if c.is_ascii() => 0,
                c if known().any(|(code, _, letters)| letters.contains(c) || is_eastern(code, c)) => 1,
                c if c.is_alphabetic() => 0,
                // Frames, currencies and signs hardly ever stand in names
                _ => -1,
            };
            let worth = text.chars().map(worth).sum();
            if worth > best.1 {
                best = (page, worth);
            }
        }
        CodePage(best.0)
    }

    pub fn read(self, name: &[u8]) -> String {
        convert(name, self.0).unwrap_or_else(|| String::from_utf8_lossy(name).into_owned())
    }

    /// Whether a name was only guessed to be in the oldest page.
    pub fn is_last(name: &str, bytes: &[u8]) -> bool {
        convert(bytes, LAST).is_some_and(|guess| guess == name)
    }
}

fn convert(bytes: &[u8], page: &str) -> Option<String> {
    String::from_utf8(glib::convert(bytes, "UTF-8", page).ok()?.0.to_vec()).ok()
}

fn is_eastern(language: &str, c: char) -> bool {
    match language {
        "ja" => matches!(c, '\u{3041}'..='\u{30ff}' | '\u{4e00}'..='\u{9fff}'),
        "zh-Hans" => matches!(c, '\u{4e00}'..='\u{9fff}'),
        "ko" => matches!(c, '\u{ac00}'..='\u{d7a3}'),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_page_is_found_by_the_letters() {
        for (language, page, name) in [
            ("pl", "CP852", "Zażółć gęślą jaźń.txt"),
            ("pl", "WINDOWS-1250", "Zdjęcia/Święta – Kraków.jpg"),
            ("cs", "CP852", "Příliš žluťoučký kůň.txt"),
            ("de", "CP850", "Größe über Straße.doc"),
            ("de", "WINDOWS-1252", "Übersicht für Köln.doc"),
            ("pt", "CP850", "Relatório de ações.txt"),
            ("uk", "CP866", "Моя тека/Рахунки.txt"),
            ("uk", "WINDOWS-1251", "Світлини з моря.txt"),
            ("ja", "CP932", "写真/表示テスト.txt"),
            ("zh-Hans", "GB18030", "照片/新建文件夹.txt"),
            ("ko", "CP949", "사진/새 폴더.txt"),
        ] {
            let bytes = glib::convert(name.as_bytes(), page, "UTF-8").unwrap().0.to_vec();
            let found = CodePage::of(&[&bytes, b"plain.txt"], &[language]);
            assert_eq!((found, found.read(&bytes).as_str()), (CodePage(page), name));
        }
    }

    #[test]
    fn one_page_for_the_whole_archive() {
        // Alone the second name could be from both pages
        let names: [&[u8]; 2] = [b"za\xbe\xa2\x88\x86.txt", b"\xa2.txt"];
        let page = CodePage::of(&names, &["en", "pl"]);
        assert_eq!(names.map(|n| page.read(n)), ["zażółć.txt", "ó.txt"]);
        // Nothing fits, yet every name can be read
        assert_eq!(CodePage::of(&[b"\xb3\xb3"], &["en"]).read(b"\xb3"), "│");
    }
}
