//! The lines of the history. A commit always comes before those that it was made from, so one pass is enough.

/// Lines of one row, each with its place from the left and its color. No line ever moves to another place.
#[derive(Clone, Default, Debug, PartialEq)]
pub struct Row {
    pub lane: usize,
    pub color: usize,
    /// From above into the commit
    pub above: Vec<(usize, usize)>,
    /// From the commit down
    pub below: Vec<(usize, usize)>,
    /// Past the commit
    pub past: Vec<(usize, usize)>,
}

impl Row {
    /// How many places it takes.
    pub fn width(&self) -> usize {
        self.above.iter().chain(&self.below).chain(&self.past).map(|l| l.0).chain([self.lane]).max().unwrap_or(0) + 1
    }
}

pub const COLORS: usize = 6;

struct Lane {
    /// The commit that the line leads to
    to: String,
    color: usize,
}

#[derive(Default)]
pub struct Lanes {
    lanes: Vec<Option<Lane>>,
    /// The last commit of the present branch, whose line has the first color
    head: String,
}

impl Lanes {
    pub fn new(head: &str) -> Self {
        Lanes { lanes: Vec::new(), head: head.into() }
    }

    /// The first free place, with a color that is not next to it. The first color is kept for the present branch.
    fn free(&self) -> (usize, usize) {
        let place = self.lanes.iter().position(Option::is_none).unwrap_or(self.lanes.len());
        let color = |n: Option<usize>| n.and_then(|n| self.lanes.get(n)).and_then(Option::as_ref).map(|l| l.color);
        let near = [color(place.checked_sub(1)), color(Some(place + 1))];
        let is_used = |c: usize| self.lanes.iter().flatten().any(|l| l.color == c);
        let colors = (0..COLORS - 1).map(|n| 1 + (place + n) % (COLORS - 1));
        let color = colors.clone().find(|c| !is_used(*c)).or(colors.clone().find(|c| !near.contains(&Some(*c)))).unwrap_or(1);
        (place, color)
    }

    fn put(&mut self, place: usize, to: &str, color: usize) {
        if place == self.lanes.len() {
            self.lanes.push(None);
        }
        self.lanes[place] = Some(Lane { to: to.into(), color });
    }

    /// The next commit from the top.
    pub fn next(&mut self, id: &str, parents: &[String]) -> Row {
        let mut row = Row::default();
        for (n, lane) in self.lanes.iter_mut().enumerate() {
            if let Some(line) = lane.take_if(|l| l.to == id) {
                row.above.push((n, line.color));
            }
        }
        let is_present = id == self.head || row.above.iter().any(|a| a.1 == 0);
        (row.lane, row.color) = row.above.first().copied().unwrap_or_else(|| self.free());
        if is_present {
            row.color = 0;
        }
        row.past = self.lanes.iter().enumerate().filter_map(|(n, l)| Some((n, l.as_ref()?.color))).collect();
        for (n, parent) in parents.iter().enumerate() {
            let (place, color) = if n == 0 {
                (row.lane, row.color)
            } else if let Some(line) = self.lanes.iter().enumerate().find_map(|(n, l)| l.as_ref().filter(|l| l.to == *parent).map(|l| (n, l.color))) {
                // One line is enough to the same commit
                row.below.push(line);
                continue;
            } else {
                self.free()
            };
            self.put(place, parent, color);
            row.below.push((place, color));
        }
        while self.lanes.last().is_some_and(Option::is_none) {
            self.lanes.pop();
        }
        row
    }
}
