//! The same themes as on macOS and Windows, and the measure of contrast that keeps every text readable.

use crate::syntax::Role;
use crate::text::t;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Color {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

/// Every color that the program draws with. The style sheet uses the same names.
#[derive(Clone, Default)]
pub struct Colors {
    pub bg: Color,
    pub chrome: Color,
    pub surface: Color,
    pub hover: Color,
    pub chrome_hover: Color,
    pub input: Color,
    pub stripe: Color,
    pub row_hover: Color,
    pub popup: Color,
    pub border: Color,
    pub control: Color,
    pub grid: Color,
    pub text: Color,
    pub dim: Color,
    pub muted: Color,
    pub accent: Color,
    pub info: Color,
    pub good: Color,
    pub warn: Color,
    pub bad: Color,
    pub selection: Color,
    pub selection_text: Color,
    pub selection_idle: Color,
    pub size_bar: Color,
    pub button: Color,
    pub button_hover: Color,
    pub button_text: Color,
    pub unique: Color,
    pub newer: Color,
    pub different: Color,
}

impl Colors {
    pub fn named(&self) -> [(&'static str, Color); 30] {
        [
            ("bg", self.bg),
            ("chrome", self.chrome),
            ("surface", self.surface),
            ("hover", self.hover),
            ("chrome_hover", self.chrome_hover),
            ("input", self.input),
            ("stripe", self.stripe),
            ("row_hover", self.row_hover),
            ("popup", self.popup),
            ("border", self.border),
            ("control", self.control),
            ("grid", self.grid),
            ("text", self.text),
            ("dim", self.dim),
            ("muted", self.muted),
            ("accent", self.accent),
            ("info", self.info),
            ("good", self.good),
            ("warn", self.warn),
            ("bad", self.bad),
            ("selection", self.selection),
            ("selection_text", self.selection_text),
            ("selection_idle", self.selection_idle),
            ("size_bar", self.size_bar),
            ("button", self.button),
            ("button_hover", self.button_hover),
            ("button_text", self.button_text),
            ("unique", self.unique),
            ("newer", self.newer),
            ("different", self.different),
        ]
    }
}

impl Colors {
    /// Behind a line that was added or removed, or a commit that is chosen: every color of a program stays readable on it.
    pub fn line(&self, sign: Color) -> Color {
        self.bg.mix(sign, 0.10)
    }

    /// Behind the words of a line that differ. They are written with the color of texts.
    pub fn words(&self, sign: Color) -> Color {
        self.bg.mix(sign, 0.28)
    }

    /// Behind what a search has found, written with the color of texts.
    pub fn found(&self) -> Color {
        self.bg.mix(self.warn, 0.35)
    }
}

/// Kinds of files, each with its own color and drawing.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
#[repr(u8)]
pub enum Kind {
    Dir,
    Exe,
    Img,
    Pdf,
    Doc,
    Sheet,
    Zip,
    Audio,
    Video,
    Code,
    Link,
    Text,
    Other,
    Book,
}

const KINDS: usize = Kind::Link as usize + 1;

#[derive(Clone, Default)]
pub struct Theme {
    pub id: &'static str,
    pub dark: bool,
    /// Its colors were chosen one by one, and icons have one color each.
    pub exact: bool,
    pub color: Colors,
    kinds: [Color; KINDS],
}

/// Colors of programs and settings in the text editor, chosen so that all of them can be told apart:
/// keyword, string, number, type, function, error.
const CODE: [(&str, [u32; 6]); 15] = [
    ("light", [0x9b2393, 0x1c6b2e, 0x9a4a00, 0x1f5fb4, 0x4a4aa8, 0xb3261e]),
    ("samurai", [0x8c1c24, 0x225238, 0x6a400a, 0x573868, 0x2b3f86, 0x7d2c54]),
    ("bamboo", [0x1d5436, 0x56482b, 0x763900, 0x22437a, 0x4f3e69, 0x862923]),
    ("sakura", [0xa33057, 0x2d6546, 0x74503a, 0x35568f, 0x54489c, 0x94410a]),
    ("sepia", [0x9d4629, 0x46632f, 0x7e500c, 0x2a6260, 0x47558a, 0x8f3b52]),
    ("fjord", [0x17608c, 0x1e6650, 0x7c4e08, 0x64468f, 0x3a4da0, 0x9c2a34]),
    ("lavender", [0x6a42b8, 0x276446, 0x824a0c, 0x1a6076, 0x454cae, 0x9e2647]),
    ("dark", [0xff7ab2, 0x7fd88f, 0xffb55a, 0x6cc7f5, 0xb9a5ff, 0xff8a80]),
    ("ocean", [0x38bdf8, 0x7ee2a8, 0xfbbf6b, 0xc4b5fd, 0xf9a8d4, 0xff8f8f]),
    ("dracula", [0xff79c6, 0xf1fa8c, 0xbd93f9, 0x8be9fd, 0x50fa7b, 0xff8a8a]),
    ("solarized", [0xa5b825, 0x3fbfb2, 0xe08a5a, 0x5fb0e8, 0xd9a92b, 0xf0837f]),
    ("contrast", [0xffd60a, 0x5cff7a, 0xffa94d, 0x6fd3ff, 0xe0a6ff, 0xff8a80]),
    ("matrix", [0x00ff41, 0xb6e36a, 0xffb52e, 0x5cc8ff, 0x7ce0a0, 0xff7a6b]),
    ("orange", [0xff8a1f, 0x9bd45a, 0xc6c94f, 0x6fc3ff, 0xff9e80, 0xff7466]),
    ("sahara", [0x0c464e, 0x2d481a, 0x6e2a08, 0x253e76, 0x5a2c58, 0x7a2030]),
];

/// The older themes are a handful of base colors, everything else is mixed from them.
/// The newer ones have their colors chosen one by one and use them as they are.
struct Palette {
    id: &'static str,
    dark: bool,
    /// Background, surface, chrome, text, dim, accent
    base: [u32; 6],
    /// Stripe, hover, selection and its text, idle selection, border; good, info, warn, bad;
    /// unique, newer, different; then kinds from folders to links.
    own: Option<[u32; 13 + KINDS]>,
}

const PALETTES: [Palette; 15] = [
    Palette { id: "light", dark: false, base: [0xffffff, 0xf3f5f8, 0xeceff3, 0x0f172a, 0x475569, 0x0369a1], own: None },
    Palette {
        id: "samurai",
        dark: false,
        base: [0xc9cdd2, 0xbbc1c8, 0xb5bbc3, 0x141c2c, 0x37415a, 0x8c1c24],
        own: Some([
            0xc1c6cc, 0xbec2c8, 0x22355c, 0xffffff, 0xb7bbc1, 0x969ba4, 0x225238, 0x22437a, 0x6a400a, 0x8c1c24, 0xabccba, 0xaabdd9, 0xd4c2a8, 0x8c1c24, 0x5a4630, 0x573868,
            0x8e1b24, 0x22437a, 0x225238, 0x6a400a, 0x7d2c54, 0x1a515d, 0x2b3f86, 0x434a57,
        ]),
    },
    Palette {
        id: "bamboo",
        dark: false,
        base: [0xc9cdd2, 0xbbc1c8, 0xb5bbc3, 0x14211c, 0x36483f, 0x1d5436],
        own: Some([
            0xc1c6cc, 0xbec3c7, 0x1f4d35, 0xffffff, 0xb7bcc0, 0x969d9f, 0x1d5436, 0x22437a, 0x65430c, 0x862923, 0xabccba, 0xaabdd9, 0xd4c2a8, 0x1d5436, 0x56482b, 0x4f3e69,
            0x862923, 0x22437a, 0x365111, 0x65430c, 0x74334f, 0x145154, 0x2a4580, 0x434c48,
        ]),
    },
    Palette {
        id: "sakura",
        dark: false,
        base: [0xf6e8ec, 0xebd5dd, 0xe7cfd8, 0x3a1a2c, 0x6c475b, 0xa33057],
        own: Some([
            0xf0dee4, 0xebdce0, 0x7b2b50, 0xffffff, 0xe3d3d9, 0xc1aeb6, 0x2d6546, 0x35568f, 0x8a4b0c, 0xa3222e, 0xcfe1cf, 0xced3ee, 0xf8d7bd, 0xa33057, 0x74503a, 0x7a3b92,
            0xa3222e, 0x35568f, 0x2d6546, 0x8a4b0c, 0xa12d66, 0x1d646e, 0x54489c, 0x675760,
        ]),
    },
    Palette {
        id: "sepia",
        dark: false,
        base: [0xf5f1e7, 0xe6e0d1, 0xe2dbcb, 0x1f1d19, 0x5c574c, 0x9d4629],
        own: Some([
            0xede8db, 0xe8e4db, 0x9c4526, 0xffffff, 0xe0dcd2, 0xb9b6ad, 0x46632f, 0x3a5a78, 0x7e500c, 0x98291f, 0xcee9cb, 0xcddaea, 0xf7dfb9, 0x9d4629, 0x6b5540, 0x74476b,
            0x98291f, 0x3a5a78, 0x46632f, 0x7e500c, 0x8f3b52, 0x2a6260, 0x47558a, 0x5f5a4f,
        ]),
    },
    Palette {
        id: "fjord",
        dark: false,
        base: [0xe7eff5, 0xd2dfe9, 0xc9d8e4, 0x10273a, 0x41566a, 0x17608c],
        own: Some([
            0xdce7ef, 0xdae3ea, 0x1b4b6e, 0xffffff, 0xd2dbe2, 0xabb7c1, 0x1e6650, 0x1d5796, 0x7c4e08, 0x9c2a34, 0xc3e7d6, 0xc2d8f5, 0xecddc4, 0x17608c, 0x5e5140, 0x64468f,
            0x9c2a34, 0x1d5796, 0x1e6650, 0x7c4e08, 0x8b3568, 0x0e6672, 0x3a4da0, 0x4e5c69,
        ]),
    },
    Palette {
        id: "lavender",
        dark: false,
        base: [0xf1ecfa, 0xdfd6f0, 0xdacfec, 0x271b44, 0x584a7a, 0x6a42b8],
        own: Some([
            0xe8e1f5, 0xe5dfef, 0x523399, 0xffffff, 0xddd7e8, 0xb8b1c7, 0x276446, 0x3454a6, 0x824a0c, 0x9e2647, 0xcbe5da, 0xcad6f9, 0xf4dbc8, 0x6a42b8, 0x6a4b45, 0x8a2f96,
            0x9e2647, 0x3454a6, 0x276446, 0x824a0c, 0x9d2b6f, 0x1a6076, 0x454cae, 0x5d5670,
        ]),
    },
    Palette { id: "dark", dark: true, base: [0x1c1c1e, 0x28282b, 0x161618, 0xf2f2f4, 0xa6a6ad, 0x4da3ff], own: None },
    Palette { id: "ocean", dark: true, base: [0x0f172a, 0x17233a, 0x0b1222, 0xe8edf5, 0x94a3bc, 0x38bdf8], own: None },
    Palette { id: "dracula", dark: true, base: [0x282a36, 0x343746, 0x21222c, 0xf8f8f2, 0xa3aed6, 0xbd93f9], own: None },
    Palette { id: "solarized", dark: true, base: [0x002b36, 0x073b48, 0x00232c, 0xd3dddd, 0x93a9ae, 0x2aa198], own: None },
    Palette { id: "contrast", dark: true, base: [0x000000, 0x141414, 0x000000, 0xffffff, 0xd8d8d8, 0xffd60a], own: None },
    Palette {
        id: "matrix",
        dark: true,
        base: [0x030b06, 0x0c2112, 0x010502, 0x6df58c, 0x48b867, 0x00ff41],
        own: Some([
            0x07150b, 0x0e2213, 0x00b43c, 0x000000, 0x14301b, 0x214d2c, 0x00ff41, 0x5cc8ff, 0xffb52e, 0xff7a6b, 0x023c12, 0x153138, 0x352d0e, 0x00e63a, 0xb6e36a, 0x7df0c0,
            0xff8f7a, 0x7ce0a0, 0x3ddc6a, 0xd8e04a, 0x9cf59c, 0x3fe0c8, 0x00ff9c, 0x5fb878,
        ]),
    },
    Palette {
        id: "orange",
        dark: true,
        base: [0x0d0703, 0x23140a, 0x060301, 0xffb866, 0xcf8947, 0xff8a1f],
        own: Some([
            0x170d06, 0x25190d, 0xee7f1c, 0x000000, 0x342313, 0x51391f, 0x9bd45a, 0x6fc3ff, 0xffc23d, 0xff7466, 0x293014, 0x212d35, 0x3d2c0f, 0xff8a1f, 0xd9a679, 0xff9e80,
            0xff7466, 0xffcb8f, 0xc6c94f, 0xffc23d, 0xff9a9a, 0xe8c08a, 0xffa64d, 0xb98f69,
        ]),
    },
    Palette {
        id: "sahara",
        dark: false,
        base: [0xd8b992, 0xe2caa8, 0xcaa980, 0x251a10, 0x483420, 0x0c464e],
        own: Some([
            0xd0b088, 0xcdaf8a, 0x0e4a52, 0xffffff, 0xc6a985, 0xa68c6e, 0x2d481a, 0x253e76, 0x5c3a06, 0x7a2030, 0xb7bc87, 0xb6ada6, 0xe0b275, 0x0c464e, 0x523a1e, 0x5a2c58,
            0x7a2030, 0x26407a, 0x2f4c1c, 0x5f3a05, 0x74264a, 0x0e4d48, 0x34357e, 0x443f34,
        ]),
    },
];

/// For light and for dark themes, from folders to links.
const KIND_COLORS: [(u32, u32); KINDS] = [
    (0x92600a, 0xfbbf24),
    (0x15803d, 0x4ade80),
    (0x0369a1, 0x38bdf8),
    (0xb91c1c, 0xf87171),
    (0x1d4ed8, 0x60a5fa),
    (0x15803d, 0x4ade80),
    (0x7e22ce, 0xc084fc),
    (0xbe185d, 0xf472b6),
    (0xc2410c, 0xfb923c),
    (0x0f766e, 0x2dd4bf),
    (0x64748b, 0x94a3b8),
];

/// Groups in the order of the lists: like the system, the light ones, the dark ones, and those in between.
pub const GROUPS: [&[&str]; 4] =
    [&["system"], &["light", "samurai", "bamboo", "sakura", "sepia", "fjord", "lavender"], &["dark", "ocean", "dracula", "solarized", "contrast", "matrix", "orange"], &["sahara"]];

pub fn is_known(id: &str) -> bool {
    GROUPS.iter().any(|g| g.contains(&id))
}

pub fn title(id: &str) -> &'static str {
    match id {
        "system" => t("Like the system"),
        "light" => t("Light"),
        "dark" => t("Dark"),
        "ocean" => t("Dark Ocean"),
        "samurai" => t("Samurai"),
        "bamboo" => t("Bamboo"),
        "sakura" => t("Sakura"),
        "sepia" => t("Sepia"),
        "fjord" => t("Fjord"),
        "lavender" => t("Lavender"),
        "sahara" => t("Sahara"),
        "contrast" => t("High Contrast"),
        "dracula" => "Dracula",
        "solarized" => "Solarized Dark",
        "matrix" => "Matrix",
        _ => "Orange",
    }
}

const TEXT_CONTRAST: f64 = 4.5;
const WHITE: Color = Color::hex(0xffffff);
const BLACK: Color = Color::hex(0);

impl Color {
    pub const fn hex(rgb: u32) -> Self {
        Color { r: (rgb >> 16) as u8, g: (rgb >> 8) as u8, b: rgb as u8 }
    }

    pub fn css(self) -> String {
        format!("#{:02x}{:02x}{:02x}", self.r, self.g, self.b)
    }

    pub fn mix(self, other: Color, amount: f64) -> Color {
        let between = |a: u8, b: u8| (a as f64 + (b as f64 - a as f64) * amount).round_ties_even() as u8;
        Color { r: between(self.r, other.r), g: between(self.g, other.g), b: between(self.b, other.b) }
    }

    fn luminance(self) -> f64 {
        let channel = |v: u8| {
            let s = v as f64 / 255.0;
            if s <= 0.03928 { s / 12.92 } else { ((s + 0.055) / 1.055).powf(2.4) }
        };
        0.2126 * channel(self.r) + 0.7152 * channel(self.g) + 0.0722 * channel(self.b)
    }

    /// As defined by WCAG, from 1 to 21.
    pub fn contrast(self, other: Color) -> f64 {
        let (a, b) = (self.luminance(), other.luminance());
        (a.max(b) + 0.05) / (a.min(b) + 0.05)
    }

    /// Whether one of the two would hardly be seen on the other.
    pub fn is_like(self, other: Color) -> bool {
        const NEAR: u32 = 120;
        [(self.r, other.r), (self.g, other.g), (self.b, other.b)].iter().map(|(a, b)| u32::from(a.abs_diff(*b))).sum::<u32>() < NEAR
    }

    /// The same color, moved toward white or black until it is readable on the background.
    pub fn readable(self, background: Color, ratio: f64) -> Color {
        let target = if background.luminance() < 0.18 { WHITE } else { BLACK };
        let mut color = self;
        for _ in 0..40 {
            if color.contrast(background) >= ratio {
                break;
            }
            color = color.mix(target, 0.05);
        }
        color
    }
}

impl Theme {
    /// "system" has to be replaced with "light" or "dark" before.
    pub fn build(id: &str) -> Theme {
        let palette = PALETTES.iter().find(|p| p.id == id).unwrap_or(&PALETTES[0]);
        match &palette.own {
            Some(own) => exact(palette, own),
            None => mixed(&Base { id: palette.id, dark: palette.dark, base: palette.base.map(Color::hex) }),
        }
    }

    /// What surrounds a page of a book: everything in the colors of its paper, its text and its links.
    /// Around a white one it is the light theme of the program.
    pub fn around([back, text, dim, link]: [Color; 4]) -> Theme {
        if back == WHITE {
            return Theme { id: "page", ..Theme::build("light") };
        }
        let dark = back.contrast(WHITE) > back.contrast(BLACK);
        let (surface, chrome) = if dark { (0.11, 0.05) } else { (0.05, 0.08) };
        let mut theme = mixed(&Base { id: "page", dark, base: [back, back.mix(text, surface), back.mix(text, chrome), text, dim, link] });
        let color = &mut theme.color;
        if !dark {
            (color.selection, color.selection_text) = (link, WHITE);
        }
        (color.button, color.button_text) = (color.selection, color.selection_text);
        color.button_hover = color.button.mix(if dark { WHITE } else { BLACK }, 0.14);
        theme
    }

    /// Texts and unknown files share the color of links, books that of documents.
    pub fn kind(&self, kind: Kind) -> Color {
        let kind = if kind == Kind::Book { Kind::Doc } else { kind };
        self.kinds[(kind as usize).min(KINDS - 1)]
    }

    /// Color of a part of a program in the text editor.
    pub fn code(&self, role: Role) -> Color {
        let own = CODE.iter().find(|c| c.0 == self.id);
        match (role, own) {
            (Role::Comment, _) | (_, None) => self.color.dim,
            (role, Some((_, colors))) => Color::hex(colors[role as usize - 1]),
        }
    }

    /// Colors of the lines in a history and of people. The first one belongs to the present branch.
    pub fn lane(&self, n: usize) -> Color {
        const ROLES: [Role; 6] = [Role::Function, Role::String, Role::Type, Role::Number, Role::Keyword, Role::Error];
        self.code(ROLES[n % ROLES.len()])
    }

    /// Of a version of the past
    pub fn past(&self) -> Color {
        Color::hex(0x7c3aed).readable(self.color.bg, 4.5)
    }

    /// The same color, clear enough for an icon on the bars of the window.
    pub fn icon(&self, color: Color) -> Color {
        color.readable(self.color.chrome, 3.2)
    }
}

fn exact(p: &Palette, own: &[u32; 13 + KINDS]) -> Theme {
    let [bg, surface, chrome, text, dim, accent] = p.base.map(Color::hex);
    let own = own.map(Color::hex);
    let [stripe, row_hover, selection, selection_text, selection_idle, border, good, info, warn, bad, unique, newer, different, ..] = own;
    let texts = [text, dim, accent, good, info, warn, bad];
    // A button that is pointed at differs as much as the texts on it allow
    let mut pointed = (1..=12).rev().map(|n| surface.mix(text, n as f64 / 100.0));
    let hover = pointed.clone().find(|b| texts.iter().all(|t| t.contrast(*b) >= TEXT_CONTRAST)).or(pointed.next_back()).unwrap_or(surface);
    let color = Colors {
        bg,
        chrome,
        surface,
        hover,
        // On the darker bars of light themes a lighter color stands out, and texts on it are even clearer
        chrome_hover: if p.dark { hover } else { chrome.mix(WHITE, 0.45) },
        input: bg,
        stripe,
        row_hover,
        popup: bg,
        border,
        control: border,
        grid: bg.mix(border, 0.5),
        text,
        dim,
        muted: dim,
        accent,
        info,
        good,
        warn,
        bad,
        selection,
        selection_text,
        selection_idle,
        size_bar: bg.mix(accent, 0.6),
        button: selection,
        button_hover: selection.mix(if p.dark { WHITE } else { BLACK }, 0.14),
        button_text: selection_text,
        unique,
        newer,
        different,
    };
    Theme { id: p.id, dark: p.dark, exact: true, color, kinds: std::array::from_fn(|k| own[13 + k]) }
}

/// The colors from which all others are mixed, in the order of `Palette`
struct Base {
    id: &'static str,
    dark: bool,
    base: [Color; 6],
}

fn mixed(p: &Base) -> Theme {
    let [bg, surface, chrome, text, base_dim, base_accent] = p.base;
    let (dark, strong) = (p.dark, p.id == "contrast");
    let pick = |light: f64, for_dark: f64| if dark { for_dark } else { light };
    let toward = |amount: f64| bg.mix(text, amount);
    // The hardest background on which secondary text and links appear
    let hover = surface.mix(text, pick(0.07, 0.10));
    let dim = base_dim.readable(hover, TEXT_CONTRAST);
    let accent = base_accent.readable(hover, TEXT_CONTRAST);

    // A light accent carries dark letters; a dark one is deepened until white letters are clear on it
    let (mut selection, mut selection_text) = (Color::hex(0x1d4ed8), WHITE);
    if dark {
        selection = base_accent;
        if WHITE.contrast(selection) < TEXT_CONTRAST {
            selection_text = Color::hex(0x06121f);
        }
        if selection_text.contrast(selection) < TEXT_CONTRAST {
            selection = selection.readable(selection_text, TEXT_CONTRAST);
        }
    }
    let signal = |light: u32, for_dark: u32| Color::hex(if dark { for_dark } else { light }).readable(hover, TEXT_CONTRAST);
    // Rows marked by comparing also carry secondary text
    let row = |mut color: Color| {
        for _ in 0..20 {
            if dim.contrast(color) >= TEXT_CONTRAST {
                break;
            }
            color = color.mix(bg, 0.1);
        }
        color
    };
    let tint = |rgb: u32, light: f64, for_dark: f64| row(bg.mix(Color::hex(rgb), pick(light, for_dark)));
    let color = Colors {
        bg,
        chrome,
        surface,
        hover,
        chrome_hover: hover,
        input: if dark { bg.mix(BLACK, 0.18) } else { bg },
        stripe: toward(pick(0.03, 0.035)),
        row_hover: toward(0.075),
        popup: if dark { bg.mix(surface, 0.5) } else { bg },
        border: toward(if strong { 0.45 } else { 0.14 }),
        control: toward(if strong { 0.75 } else { pick(0.28, 0.26) }),
        grid: toward(0.08),
        text,
        dim,
        muted: base_dim.mix(bg, 0.12).readable(hover, TEXT_CONTRAST),
        accent,
        info: signal(0x4338ca, 0xa5b4fc),
        good: signal(0x15803d, 0x4ade80),
        warn: signal(0xb45309, 0xfbbf24),
        bad: signal(0xb91c1c, 0xf87171),
        selection,
        selection_text,
        selection_idle: row(toward(pick(0.12, 0.16))),
        size_bar: bg.mix(base_accent, 0.6),
        button: Color::hex(if strong { 0xffd60a } else { 0x2563eb }),
        button_hover: Color::hex(if strong { 0xffe45c } else { 0x1d4ed8 }),
        button_text: if strong { BLACK } else { WHITE },
        unique: tint(0x22c55e, 0.18, 0.22),
        newer: tint(0x3b82f6, 0.20, 0.30),
        different: tint(0xf59e0b, 0.20, 0.22),
    };
    let kinds = KIND_COLORS.map(|(light, for_dark)| {
        let color = Color::hex(if dark { for_dark } else { light });
        color.readable(bg.mix(color, 0.15), TEXT_CONTRAST)
    });
    Theme { id: p.id, dark, exact: false, color, kinds }
}
