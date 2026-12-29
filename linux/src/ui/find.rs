//! Finding and replacing in a text.

use super::code::Span;
use gtk::glib::{GString, Regex, RegexCompileFlags, RegexMatchFlags};

#[derive(Clone, Default, PartialEq)]
pub struct Query {
    pub text: String,
    pub same_case: bool,
    pub whole_words: bool,
    pub is_regex: bool,
}

/// A place that was found, in characters for the screen and in bytes for the text.
#[derive(Clone)]
pub struct Found {
    pub span: Span,
    pub bytes: std::ops::Range<usize>,
}

impl Query {
    /// The words of the library when the pattern is not correct.
    pub fn regex(&self) -> Result<Regex, String> {
        let mut pattern = if self.is_regex { self.text.clone() } else { Regex::escape_string(self.text.as_str()).into() };
        if self.whole_words {
            pattern = format!(r"(?<!\w)(?:{pattern})(?!\w)");
        }
        let mut flags = RegexCompileFlags::OPTIMIZE | RegexCompileFlags::MULTILINE;
        if !self.same_case {
            flags |= RegexCompileFlags::CASELESS;
        }
        match Regex::new(&pattern, flags, RegexMatchFlags::empty()) {
            Ok(Some(regex)) => Ok(regex),
            Ok(None) => Err(String::new()),
            Err(e) => Err(e.message().to_string()),
        }
    }
}

/// Everything that the pattern finds inside `within` (in characters), or in the whole text.
pub fn find_all(regex: &Regex, text: &GString, within: Option<&Span>) -> Vec<Found> {
    let mut found = Vec::new();
    let Ok(m) = regex.match_full(text.as_gstr(), 0, RegexMatchFlags::empty()) else { return found };
    let (mut bytes, mut chars) = (0, 0);
    while m.matches() {
        if let Some((from, to)) = m.fetch_pos(0).filter(|(from, to)| *from >= 0 && to > from) {
            let (from, to) = (from as usize, to as usize);
            chars += text[bytes..from].chars().count() as i32;
            let end = chars + text[from..to].chars().count() as i32;
            if within.is_none_or(|w| w.start <= chars && end <= w.end) {
                found.push(Found { span: chars..end, bytes: from..to });
            }
            (bytes, chars) = (to, end);
        }
        if !m.next().unwrap_or(false) {
            break;
        }
    }
    found
}

/// What comes in the place of one that was found. In a pattern \1 stands for the first group.
pub fn replacement(regex: &Regex, text: &GString, found: &Found, with: &str, is_regex: bool) -> Result<String, String> {
    if !is_regex {
        return Ok(with.to_string());
    }
    let m = regex.match_full(text.as_gstr(), found.bytes.start as i32, RegexMatchFlags::ANCHORED).map_err(|e| e.message().to_string())?;
    match m.expand_references(with) {
        Ok(new) => Ok(new.map(Into::into).unwrap_or_default()),
        Err(e) => Err(e.message().to_string()),
    }
}

/// The part of the text from the first to the last place, with all of them replaced.
pub fn replace_all(regex: &Regex, text: &GString, found: &[Found], with: &str, is_regex: bool) -> Result<String, String> {
    let mut out = String::new();
    let mut at = found.first().map_or(0, |f| f.bytes.start);
    for place in found {
        out += &text[at..place.bytes.start];
        out += &replacement(regex, text, place, with, is_regex)?;
        at = place.bytes.end;
    }
    Ok(out)
}

/// Whether the text is one word, whose other places are worth showing.
pub fn is_word(text: &str) -> bool {
    text.len() <= 200 && text.chars().count() > 1 && text.chars().all(|c| c.is_alphanumeric() || c == '_')
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(query: Query, text: &str, with: &str) -> (usize, String) {
        let text = GString::from(text);
        let regex = query.regex().unwrap();
        let found = find_all(&regex, &text, None);
        (found.len(), replace_all(&regex, &text, &found, with, query.is_regex).unwrap())
    }

    #[test]
    fn finds_and_replaces() {
        let query = |text: &str| Query { text: text.into(), ..Default::default() };
        assert_eq!(run(query("żó"), "Żółw i żółty", "x"), (2, "xłw i x".into()));
        assert_eq!(run(Query { same_case: true, ..query("Ż") }, "Żółw i żółty Ż", "x"), (2, "xółw i żółty x".into()));
        assert_eq!(run(Query { whole_words: true, ..query("a.b") }, "a.b a.bc axb a.b", "-"), (2, "- a.bc axb -".into()));
        assert_eq!(run(Query { is_regex: true, ..query(r"(\w+)=(\d+)$") }, "a=1\nb=22\nc=", r"\2=\1"), (2, "1=a\n22=b".into()));
        assert!(Query { is_regex: true, ..query("(") }.regex().is_err());
        let text = GString::from("łłaa");
        let found = find_all(&query("a").regex().unwrap(), &text, Some(&(3..4)));
        assert_eq!(found.iter().map(|f| f.span.clone()).collect::<Vec<_>>(), [3..4]);
        assert!(find_all(&Query { is_regex: true, ..query("x*") }.regex().unwrap(), &text, None).is_empty());
    }
}
