//! Everything that the settings window and the View menu change. The keys in the file are the same as on Windows.

use super::list::WIDTHS;
use super::style::ICON_STYLES;
use margib_core::folder::{By, Sort};
use margib_core::store::Settings;
use margib_core::theme;

#[derive(Clone, PartialEq)]
pub struct Options {
    pub theme: String,
    /// Empty until one is chosen, then the language of the system is used
    pub language: String,
    pub icons: String,
    pub default_sort: String,
    pub hidden: bool,
    pub confirm_delete: bool,
    pub folders_first: bool,
    pub typing_filters: bool,
    pub remember_folders: bool,
    pub remember_books: bool,
    /// Three keys as in Total Commander
    pub commander_keys: bool,
    pub auto_sizes: bool,
    pub check_updates: bool,
    /// Whether problems are written down on this computer
    pub problem_log: bool,
    /// Where to look for new versions
    pub update_from_server: bool,
    pub update_from_github: bool,
    pub update_from_own: bool,
    /// As it was typed
    pub update_own: String,
    pub attributes: bool,
    pub sidebar: bool,
    pub preview: bool,
    pub command_line: bool,
    pub key_bar: bool,
    pub toolbar: bool,
    pub speed_limit: f64,
    pub font_size: f64,
    pub tip_delay: u32,
    pub columns: [f64; 5],
    pub hidden_buttons: Vec<String>,
    /// The branch above the list and the signs in it
    pub git: bool,
    /// Names that Git ignores are pale
    pub git_ignored: bool,
    /// The order of the toolbar, empty for the first one
    pub button_order: Vec<String>,
    pub code: CodeOptions,
}

/// How texts are shown in the preview and the editor.
#[derive(Clone, Copy, PartialEq)]
pub struct CodeOptions {
    pub numbers: bool,
    pub colors: bool,
    pub wrap: bool,
    pub spaces: bool,
    pub size: f64,
}

impl CodeOptions {
    pub const SIZE: f64 = 13.0;
}

/// Versions before 3.2.4 wrote down every setting, chosen or not. Those that still have the old start value get the new one, once.
pub fn upgrade(s: &mut Settings) {
    if s.text("startValues").is_none() {
        for (key, old) in [("attributes", "1"), ("tooltipDelay", "1800")] {
            if s.text(key) == Some(old) {
                s.set(key, "");
            }
        }
        s.set("startValues", "1");
    }
}

impl Options {
    pub fn load(s: &Settings) -> Self {
        let text = |key: &str, otherwise: &str| s.text(key).unwrap_or(otherwise).to_string();
        let list = |key: &str| text(key, "").split(',').filter(|b| !b.is_empty()).map(str::to_string).collect();
        let mut columns = WIDTHS;
        for (width, saved) in columns.iter_mut().zip(text("columns", "").split(',')).skip(1) {
            *width = saved.parse().ok().filter(|w| (36.0..=400.0).contains(w)).unwrap_or(*width);
        }
        let mut o = Options {
            theme: text("theme2", "system"),
            language: text("lang", ""),
            icons: text("toolbarIcons", "color"),
            default_sort: text("defaultSort", "date_desc"),
            hidden: s.flag("hidden", false),
            confirm_delete: s.flag("confirmDelete", false),
            folders_first: s.flag("foldersFirst", true),
            typing_filters: s.flag("typingFilters", true),
            remember_folders: s.flag("rememberFolders", true),
            remember_books: s.flag("bookPlaces", true),
            commander_keys: s.flag("commanderKeys", false),
            auto_sizes: s.flag("autoSizes", true),
            check_updates: s.flag("checkUpdates", true),
            problem_log: s.flag("problemLog", true),
            update_from_server: s.flag("updateFromServer", true),
            update_from_github: s.flag("updateFromGitHub", false),
            update_from_own: s.flag("updateFromOwnServer", false),
            update_own: text("updateOwnServer", ""),
            attributes: s.flag("attributes", false),
            sidebar: s.flag("sidebar", true),
            preview: s.flag("preview", false),
            command_line: s.flag("commandLine", true),
            key_bar: s.flag("keyBar", true),
            toolbar: s.flag("toolbar", true),
            speed_limit: s.number("speedLimit", 0.0, 0.0, 10_000.0),
            font_size: s.number("fontSize", 12.0, 10.0, 20.0),
            tip_delay: s.number("tooltipDelay", 400.0, 100.0, 10_000.0) as u32,
            columns,
            hidden_buttons: list("hiddenButtons"),
            button_order: list("toolbarOrder"),
            git: s.flag("git", true),
            git_ignored: s.flag("gitIgnored", true),
            code: CodeOptions {
                numbers: s.flag("editorNumbers", true),
                colors: s.flag("editorColors", true),
                wrap: s.flag("editorWrap", false),
                spaces: s.flag("editorSpaces", false),
                size: s.number("editorSize", CodeOptions::SIZE, 8.0, 32.0),
            },
        };
        if !theme::is_known(&o.theme) {
            o.theme = "system".into();
        }
        if !ICON_STYLES.iter().any(|i| i.1 == o.icons) {
            o.icons = "color".into();
        }
        o
    }

    /// Writes what the user has chosen. What was never touched stays out, so a later version may start with something better.
    pub fn save(&self, s: &mut Settings) {
        for ((key, value), (_, start)) in self.values().into_iter().zip(Options::load(&Settings::default()).values()) {
            if value != start || s.text(key).is_some() {
                s.set(key, value);
            }
        }
    }

    fn values(&self) -> [(&'static str, String); 37] {
        let flag = |on: bool| if on { "1" } else { "0" }.to_string();
        [
            ("theme2", self.theme.clone()),
            ("lang", self.language.clone()),
            ("toolbarIcons", self.icons.clone()),
            ("defaultSort", self.default_sort.clone()),
            ("hidden", flag(self.hidden)),
            ("confirmDelete", flag(self.confirm_delete)),
            ("foldersFirst", flag(self.folders_first)),
            ("typingFilters", flag(self.typing_filters)),
            ("rememberFolders", flag(self.remember_folders)),
            ("bookPlaces", flag(self.remember_books)),
            ("commanderKeys", flag(self.commander_keys)),
            ("autoSizes", flag(self.auto_sizes)),
            ("checkUpdates", flag(self.check_updates)),
            ("problemLog", flag(self.problem_log)),
            ("updateFromServer", flag(self.update_from_server)),
            ("updateFromGitHub", flag(self.update_from_github)),
            ("updateFromOwnServer", flag(self.update_from_own)),
            ("updateOwnServer", self.update_own.clone()),
            ("attributes", flag(self.attributes)),
            ("sidebar", flag(self.sidebar)),
            ("preview", flag(self.preview)),
            ("commandLine", flag(self.command_line)),
            ("keyBar", flag(self.key_bar)),
            ("toolbar", flag(self.toolbar)),
            ("git", flag(self.git)),
            ("gitIgnored", flag(self.git_ignored)),
            ("editorNumbers", flag(self.code.numbers)),
            ("editorColors", flag(self.code.colors)),
            ("editorWrap", flag(self.code.wrap)),
            ("editorSpaces", flag(self.code.spaces)),
            ("speedLimit", self.speed_limit.to_string()),
            ("fontSize", self.font_size.to_string()),
            ("editorSize", self.code.size.to_string()),
            ("tooltipDelay", self.tip_delay.to_string()),
            ("columns", self.columns.map(|c| c.round().to_string()).join(",")),
            ("hiddenButtons", self.hidden_buttons.join(",")),
            ("toolbarOrder", self.button_order.join(",")),
        ]
    }

    /// The order of folders that are opened for the first time.
    pub fn sort(&self) -> Sort {
        let (by, descending) = match self.default_sort.as_str() {
            "date_asc" => (By::Modified, false),
            "name_asc" => (By::Name, false),
            "ext_asc" => (By::Extension, false),
            "size_desc" => (By::Size, true),
            _ => (By::Modified, true),
        };
        Sort { by, descending, folders_first: self.folders_first }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use tinyjson::JsonValue;

    /// The same values on every system, from a file they share.
    #[test]
    fn start_values_are_the_shared_ones() {
        let file: JsonValue = include_str!("../../tests/data/start-values.json").parse().unwrap();
        let start = Options::load(&Settings::default()).values();
        let mut seen = 0;
        for value in file["values"].get::<Vec<_>>().unwrap() {
            let one = value.get::<HashMap<String, JsonValue>>().unwrap();
            // Git comes with the next version
            let Some(key) = one["stored"]["linux"].get::<HashMap<String, JsonValue>>().map(|s| s["key"].get::<String>().unwrap()).filter(|k| !k.starts_with("git")) else {
                continue;
            };
            let wanted = one.get("value").unwrap_or_else(|| &one["perSystem"]["linux"]);
            let wanted = match wanted {
                JsonValue::Boolean(on) => if *on { "1" } else { "0" }.to_string(),
                JsonValue::Number(n) => n.to_string(),
                JsonValue::String(text) => text.clone(),
                _ => panic!("{key}"),
            };
            let place = |key: &str| key == "width" || key == "height";
            if !place(key) {
                assert_eq!(start.iter().find(|v| v.0 == key).map(|v| &v.1), Some(&wanted), "{key}");
                seen += 1;
            }
        }
        assert!(seen > 18, "{seen}");
        let bar: Vec<_> = super::super::commands::KEY_BAR.iter().map(|k| k.0).collect();
        let shared = file["values"].get::<Vec<JsonValue>>().unwrap().iter().find(|v| v["id"].get::<String>().unwrap() == "keyBar").unwrap();
        let shared: Vec<_> = shared["value"].get::<Vec<JsonValue>>().unwrap().iter().map(|k| k.get::<String>().unwrap().as_str()).collect();
        assert_eq!(bar, shared);
    }

    #[test]
    fn own_choices_win() {
        let mut settings = Settings::default();
        settings.set("attributes", "1");
        settings.set("tooltipDelay", "1800");
        let options = Options::load(&settings);
        assert!(options.attributes && options.tip_delay == 1800);
    }

    #[test]
    fn only_choices_are_written() {
        let mut settings = Settings::default();
        let mut options = Options::load(&settings);
        options.save(&mut settings);
        assert_eq!(settings.text("preview"), None);
        // Chosen, and then changed back: that is a choice as well
        for on in [true, false] {
            options.preview = on;
            options.save(&mut settings);
            assert_eq!(settings.flag("preview", !on), on);
        }
        assert_eq!(settings.text("preview"), Some("0"));
        assert_eq!(settings.text("fontSize"), None);
    }

    #[test]
    fn old_start_values_go_once() {
        let file: JsonValue = include_str!("../../tests/data/start-values.json").parse().unwrap();
        let mut settings = Settings::default();
        settings.set("fontSize", "15");
        let text = |v: &JsonValue| v.get::<bool>().map_or_else(|| v.stringify().unwrap(), |on| if *on { "1" } else { "0" }.into());
        let mut keys = Vec::new();
        for change in file["upgrade"]["changes"].get::<Vec<JsonValue>>().unwrap().iter().filter(|c| c["system"].get::<String>().unwrap() == "linux") {
            let key = if change["id"].get::<String>().unwrap() == "attributesShown" { "attributes" } else { "tooltipDelay" };
            settings.set(key, text(&change["from"]));
            keys.push(key);
        }
        assert_eq!(keys.len(), 2);
        upgrade(&mut settings);
        let options = Options::load(&settings);
        assert!(!options.attributes && options.tip_delay == 400 && options.font_size == 15.0);
        // Put back by the user, it stays
        settings.set("attributes", "1");
        settings.set("tooltipDelay", "800");
        upgrade(&mut settings);
        assert!(Options::load(&settings).attributes);
        // Another value was the user's own from the beginning
        let mut own = Settings::default();
        own.set("tooltipDelay", "800");
        upgrade(&mut own);
        assert_eq!(Options::load(&own).tip_delay, 800);
    }
}
