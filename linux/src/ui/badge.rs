//! The branch of a Git repository, shown after the path: its name, how many files changed, what waits to be sent
//! and fetched, and where the repository lives. Websites have theirs too, with a switch in it.

use super::icons::draw_symbol;
use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::{graphene, gsk, pango};
use margib_core::names::grouped;
use margib_core::text::{t, tf};
use margib_core::theme::Color;

/// The height and the space between the parts.
const HEIGHT: f64 = 24.0;
const GAP: f64 = 5.0;
const SIDE: f64 = 8.0;
const ICON: f64 = 13.0;
/// The name of a branch is never shorter than this, it rather disappears
const SHORTEST_NAME: usize = 8;

#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub enum Guard {
    #[default]
    None,
    /// The settings of the repository start programs, and nobody has allowed them yet
    Unusual,
    /// The folder belongs to somebody else
    Foreign,
}

#[derive(Clone, PartialEq, Default, Debug)]
pub struct Badge {
    pub branch: String,
    /// None until Git has answered
    pub changes: Option<usize>,
    /// Too many files to count them
    pub is_large: bool,
    pub ahead: usize,
    pub behind: usize,
    /// On a server, not only on this computer
    pub is_remote: bool,
    pub guard: Guard,
    /// A version of the past, which has only its identifier
    pub is_past: bool,
    /// An archive in place of a repository: how many files it has, and whether it needs a password
    pub archive: Option<(usize, bool)>,
    /// A website in place of a repository
    pub web: Option<WebBadge>,
}

#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub enum Mood {
    #[default]
    Fine,
    /// It waits for the user
    Paused,
    Lost,
}

#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub struct WebBadge {
    /// Changes are sent at once
    pub is_on: bool,
    pub up: usize,
    pub down: usize,
    /// Files that the user has to decide about
    pub both: usize,
    /// Both sides were compared
    pub is_known: bool,
    pub mood: Mood,
}

enum Part {
    Symbol(&'static str, Color),
    Text(String, bool, Color),
    Dot(Color),
    Switch(bool, Color),
}

/// The width and the height of a switch
const SWITCH: (f64, f64) = (25.0, 14.0);

/// Parts leave in this order when there is little room.
#[derive(Clone, Copy, PartialEq, PartialOrd)]
enum Step {
    Whole,
    NoWords,
    ShortName,
    NoPlace,
    OnlySign,
}
const STEPS: [Step; 5] = [Step::Whole, Step::NoWords, Step::ShortName, Step::NoPlace, Step::OnlySign];

/// "feature/very-long-name" with its middle left out.
fn shorten(name: &str, most: usize) -> String {
    let letters: Vec<char> = name.chars().collect();
    if letters.len() <= most {
        return name.into();
    }
    let end = (most - 1) / 2;
    letters[..most - 1 - end].iter().chain(&['…']).chain(&letters[letters.len() - end..]).collect()
}

impl Badge {
    fn parts(&self, step: Step) -> Vec<Part> {
        let c = &theme().color;
        let name_color = self.color().readable(self.background(false), 4.5);
        let quiet = c.dim.readable(self.background(false), 4.5);
        let warn = c.warn.readable(self.background(false), 4.5);
        if let Some(web) = &self.web {
            return web.parts(step, name_color, quiet);
        }
        if let Some((files, is_locked)) = self.archive {
            let mut parts = vec![Part::Symbol("pack", name_color)];
            if step < Step::OnlySign {
                parts.push(Part::Text(self.branch.clone(), true, name_color));
            }
            if step == Step::Whole {
                parts.push(Part::Text(tf("files: {0}", &[&grouped(files as i64)]), false, quiet));
            }
            if is_locked {
                parts.push(Part::Symbol("encrypt", name_color));
            }
            return parts;
        }
        let mut parts = vec![Part::Symbol("gitWindow", name_color)];
        let changes = self.changes.unwrap_or(0);
        if step == Step::OnlySign {
            if changes > 0 || self.is_large {
                parts.push(Part::Dot(warn));
            }
            return parts;
        }
        let name = if step >= Step::ShortName { shorten(&self.branch, SHORTEST_NAME) } else { self.branch.clone() };
        parts.push(Part::Text(name, true, name_color));
        match self.guard {
            Guard::Unusual => parts.push(Part::Symbol("shield", warn)),
            Guard::Foreign => parts.push(Part::Symbol("encrypt", warn)),
            Guard::None => {}
        }
        if self.is_large {
            parts.extend([Part::Dot(warn), Part::Text(t("large repository").into(), false, warn)]);
        } else if changes > 0 {
            parts.extend([Part::Dot(warn), Part::Text(changes.to_string(), false, warn)]);
        } else if self.changes.is_some() && self.ahead + self.behind == 0 && step == Step::Whole {
            parts.push(Part::Text(t("no changes").into(), false, quiet));
        }
        for (arrow, count) in [('↑', self.ahead), ('↓', self.behind)] {
            if count > 0 {
                parts.push(Part::Text(format!("{arrow}{count}"), false, name_color));
            }
        }
        if self.is_past {
            parts.push(Part::Symbol("gitHistory", name_color));
        } else if step < Step::NoPlace {
            parts.push(Part::Symbol(if self.is_remote { "cloud" } else { "computer" }, quiet));
        }
        parts
    }

    /// How much of the badge, counted from the left, turns the switch.
    pub fn switch_end(&self) -> Option<f64> {
        self.web.filter(|w| w.mood != Mood::Paused).map(|_| SIDE + SWITCH.0 + GAP / 2.0)
    }

    fn color(&self) -> Color {
        let c = &theme().color;
        match self.web.map(|w| w.mood) {
            Some(Mood::Paused) => return c.warn,
            Some(Mood::Lost) => return c.bad,
            _ => {}
        }
        if self.is_past { theme().past() } else { theme().color.accent }
    }

    fn background(&self, hover: bool) -> Color {
        let c = &theme().color;
        c.bg.mix(self.color(), if hover { 0.2 } else { 0.1 })
    }

    /// The width and the number of the fullest form that fits.
    pub fn width_within(&self, layout: &pango::Layout, room: f64) -> (f64, usize) {
        let widths = STEPS.map(|step| self.width(layout, step));
        let step = widths.iter().position(|w| *w <= room).unwrap_or(STEPS.len() - 1);
        (widths[step], step)
    }

    pub fn smallest(&self, layout: &pango::Layout) -> f64 {
        self.width(layout, Step::ShortName)
    }

    pub fn largest(&self, layout: &pango::Layout) -> f64 {
        self.width(layout, Step::Whole)
    }

    fn width(&self, layout: &pango::Layout, step: Step) -> f64 {
        let parts = self.parts(step);
        let inside: f64 = parts.iter().map(|p| measure(layout, p)).sum();
        inside + GAP * (parts.len() - 1) as f64 + SIDE * 2.0
    }

    pub fn draw(&self, snapshot: &gtk::Snapshot, layout: &pango::Layout, x: f64, width: f64, middle: f64, step: usize, hover: bool) {
        let c = &theme().color;
        let area = graphene::Rect::new(x as f32, (middle - HEIGHT / 2.0) as f32, width as f32, HEIGHT as f32);
        let shape = gsk::RoundedRect::from_rect(area, HEIGHT as f32 / 2.0);
        snapshot.push_rounded_clip(&shape);
        snapshot.append_color(&rgba(self.background(hover)), &area);
        snapshot.pop();
        let line = rgba(c.bg.mix(self.color(), 0.45));
        snapshot.append_border(&shape, &[1.0; 4], &[line; 4]);
        let mut x = x + SIDE;
        for part in self.parts(STEPS[step]) {
            let wide = measure(layout, &part);
            match part {
                Part::Symbol(name, color) => draw_symbol(snapshot, name, x as f32, (middle - ICON / 2.0) as f32, ICON as f32, &rgba(color)),
                Part::Switch(is_on, color) => draw_switch(snapshot, x, middle, is_on, color),
                Part::Dot(color) => {
                    let area = graphene::Rect::new(x as f32, (middle - wide / 2.0) as f32, wide as f32, wide as f32);
                    snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, wide as f32 / 2.0));
                    snapshot.append_color(&rgba(color), &area);
                    snapshot.pop();
                }
                Part::Text(_, _, color) => {
                    snapshot.save();
                    snapshot.translate(&graphene::Point::new(x as f32, (middle - layout.pixel_size().1 as f64 / 2.0).round() as f32));
                    snapshot.append_layout(layout, &rgba(color));
                    snapshot.restore();
                }
            }
            x += wide + GAP;
        }
    }
}

impl WebBadge {
    fn parts(&self, step: Step, color: Color, quiet: Color) -> Vec<Part> {
        let mut parts = match self.mood {
            Mood::Paused => vec![Part::Symbol("pause", color)],
            _ => vec![Part::Switch(self.is_on, color)],
        };
        let words = match self.mood {
            Mood::Paused => "Paused",
            Mood::Lost => "No connection",
            Mood::Fine => "At once",
        };
        if step == Step::Whole {
            parts.push(Part::Text(t(words).into(), true, color));
        }
        let counts = [(Step::NoPlace, '↑', self.up), (Step::ShortName, '↓', self.down), (Step::OnlySign, '!', self.both)];
        for (leaves, sign, count) in counts {
            if count > 0 && step < leaves {
                parts.push(Part::Text(format!("{sign} {}", grouped(count as i64)), true, color));
            }
        }
        if self.up + self.down + self.both == 0 && self.is_known && self.mood == Mood::Fine && step <= Step::NoWords {
            parts.push(Part::Text(t("all sent").into(), false, quiet));
        }
        parts
    }
}

fn draw_switch(snapshot: &gtk::Snapshot, x: f64, middle: f64, is_on: bool, color: Color) {
    let (width, height) = SWITCH;
    let shape = |x: f64, y: f64, width: f64, height: f64| gsk::RoundedRect::from_rect(graphene::Rect::new(x as f32, y as f32, width as f32, height as f32), height as f32 / 2.0);
    let fill = |shape: gsk::RoundedRect, color: Color| {
        snapshot.push_rounded_clip(&shape);
        snapshot.append_color(&rgba(color), shape.bounds());
        snapshot.pop();
    };
    let c = &theme().color;
    let back = if is_on { color } else { c.muted };
    fill(shape(x, middle - height / 2.0, width, height), back);
    let knob = height - 4.0;
    fill(shape(if is_on { x + width - knob - 2.0 } else { x + 2.0 }, middle - knob / 2.0, knob, knob), c.bg);
}

/// Leaves the text in the layout, ready to be drawn.
fn measure(layout: &pango::Layout, part: &Part) -> f64 {
    match part {
        Part::Symbol(..) => ICON,
        Part::Dot(_) => 7.0,
        Part::Switch(..) => SWITCH.0,
        Part::Text(text, bold, _) => {
            let mut font = layout.context().font_description().unwrap_or_default();
            font.set_weight(if *bold { pango::Weight::Semibold } else { pango::Weight::Normal });
            layout.set_font_description(Some(&font));
            layout.set_width(-1);
            layout.set_text(text);
            layout.pixel_size().0 as f64
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn long_names_lose_their_middle() {
        assert_eq!(super::shorten("main", 8), "main");
        assert_eq!(super::shorten("gałąź-bardzo-długa", 8), "gałą…uga");
    }
}
