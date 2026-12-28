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
    pub auto_sizes: bool,
    pub check_updates: bool,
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
            auto_sizes: s.flag("autoSizes", true),
            check_updates: s.flag("checkUpdates", true),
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

    pub fn save(&self, s: &mut Settings) {
        for (key, value) in [("theme2", &self.theme), ("lang", &self.language), ("toolbarIcons", &self.icons), ("defaultSort", &self.default_sort)] {
            s.set(key, value);
        }
        for (key, value) in [
            ("hidden", self.hidden),
            ("confirmDelete", self.confirm_delete),
            ("foldersFirst", self.folders_first),
            ("typingFilters", self.typing_filters),
            ("autoSizes", self.auto_sizes),
            ("checkUpdates", self.check_updates),
            ("attributes", self.attributes),
            ("sidebar", self.sidebar),
            ("preview", self.preview),
            ("commandLine", self.command_line),
            ("keyBar", self.key_bar),
            ("toolbar", self.toolbar),
            ("editorNumbers", self.code.numbers),
            ("editorColors", self.code.colors),
            ("editorWrap", self.code.wrap),
            ("editorSpaces", self.code.spaces),
        ] {
            s.set_flag(key, value);
        }
        s.set("speedLimit", self.speed_limit.to_string());
        s.set("fontSize", self.font_size.to_string());
        s.set("editorSize", self.code.size.to_string());
        s.set("tooltipDelay", self.tip_delay.to_string());
        s.set("columns", self.columns.map(|c| c.round().to_string()).join(","));
        s.set("hiddenButtons", self.hidden_buttons.join(","));
        s.set("toolbarOrder", self.button_order.join(","));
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
        let mut settings = Settings::default();
        Options::load(&settings).save(&mut settings);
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
                assert_eq!(settings.text(key), Some(wanted.as_str()), "{key}");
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
}
