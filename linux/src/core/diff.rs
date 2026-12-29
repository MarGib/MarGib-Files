//! What differs between two texts, line by line.

use std::collections::HashMap;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Same,
    Changed,
    OnlyLeft,
    OnlyRight,
}

/// Numbers of the lines from 0, None where one side has nothing.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Row {
    pub left: Option<usize>,
    pub right: Option<usize>,
    pub kind: Kind,
}

/// More work than this would take too long, and is done in a simpler way
const MOST: usize = 25_000_000;
/// Words are not compared in lines longer than this
const LONGEST: usize = 2_000;

/// Finds the longest common sequence of lines, so one new line does not make all the following ones differ.
/// The same beginning and end are set aside first; a very large middle is divided at lines that are there only once.
pub fn compare(left: &[&str], right: &[&str]) -> Vec<Row> {
    // Numbers in place of lines make each comparison one step
    let mut known: HashMap<&str, u32> = HashMap::new();
    let mut numbers = Vec::with_capacity(left.len() + right.len());
    for line in left.iter().chain(right) {
        let next = known.len() as u32;
        numbers.push(*known.entry(line).or_insert(next));
    }
    let (a, b) = numbers.split_at(left.len());
    let start = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let end = a[start..].iter().rev().zip(b[start..].iter().rev()).take_while(|(x, y)| x == y).count();
    let same = |l: usize, r: usize| Row { left: Some(l), right: Some(r), kind: Kind::Same };

    let mut rows: Vec<Row> = (0..start).map(|i| same(i, i)).collect();
    middle(&a[start..a.len() - end], &b[start..b.len() - end], (start, start), &mut rows);
    rows.extend((0..end).map(|i| same(a.len() - end + i, b.len() - end + i)));
    rows
}

fn middle(a: &[u32], b: &[u32], start: (usize, usize), rows: &mut Vec<Row>) {
    let (n, m) = (a.len(), b.len());
    if n * m > MOST {
        let fixed = landmarks(a, b);
        if !fixed.is_empty() {
            let (mut x, mut y) = (0, 0);
            for (l, r) in fixed {
                middle(&a[x..l], &b[y..r], (start.0 + x, start.1 + y), rows);
                rows.push(Row { left: Some(start.0 + l), right: Some(start.1 + r), kind: Kind::Same });
                (x, y) = (l + 1, r + 1);
            }
            return middle(&a[x..], &b[y..], (start.0 + x, start.1 + y), rows);
        }
        rows.extend((0..n.max(m)).map(|k| Row {
            left: (k < n).then_some(start.0 + k),
            right: (k < m).then_some(start.1 + k),
            kind: match (a.get(k), b.get(k)) {
                (Some(x), Some(y)) if x == y => Kind::Same,
                (Some(_), Some(_)) => Kind::Changed,
                (Some(_), None) => Kind::OnlyLeft,
                _ => Kind::OnlyRight,
            },
        }));
        return;
    }
    // The shorter side has at most 5000 lines here, so 16 bits are enough
    let width = m + 1;
    let mut common = vec![0u16; (n + 1) * width];
    for i in (0..n).rev() {
        for j in (0..m).rev() {
            common[i * width + j] = if a[i] == b[j] { common[(i + 1) * width + j + 1] + 1 } else { common[(i + 1) * width + j].max(common[i * width + j + 1]) };
        }
    }
    let (mut only_left, mut only_right) = (Vec::new(), Vec::new());
    let mut flush = |only_left: &mut Vec<usize>, only_right: &mut Vec<usize>, same: Option<Row>| {
        // A removed and an added line next to each other are one changed line
        for k in 0..only_left.len().max(only_right.len()) {
            let (left, right) = (only_left.get(k).copied(), only_right.get(k).copied());
            let kind = if left.is_none() {
                Kind::OnlyRight
            } else if right.is_none() {
                Kind::OnlyLeft
            } else {
                Kind::Changed
            };
            rows.push(Row { left, right, kind });
        }
        only_left.clear();
        only_right.clear();
        rows.extend(same);
    };
    let (mut x, mut y) = (0, 0);
    while x < n || y < m {
        if x < n && y < m && a[x] == b[y] {
            flush(&mut only_left, &mut only_right, Some(Row { left: Some(start.0 + x), right: Some(start.1 + y), kind: Kind::Same }));
            (x, y) = (x + 1, y + 1);
        } else if y >= m || x < n && common[(x + 1) * width + y] >= common[x * width + y + 1] {
            only_left.push(start.0 + x);
            x += 1;
        } else {
            only_right.push(start.1 + y);
            y += 1;
        }
    }
    flush(&mut only_left, &mut only_right, None);
}

/// Lines that are there exactly once on both sides, as many of them as follow in the same order.
fn landmarks(a: &[u32], b: &[u32]) -> Vec<(usize, usize)> {
    // How often a line is on each side, and where
    let mut seen: HashMap<u32, [(u32, usize); 2]> = HashMap::new();
    for (side, lines) in [a, b].into_iter().enumerate() {
        for (at, line) in lines.iter().enumerate() {
            let place = &mut seen.entry(*line).or_default()[side];
            *place = (place.0 + 1, at);
        }
    }
    let pairs: Vec<(usize, usize)> = a.iter().enumerate().filter_map(|(l, line)| matches!(seen[line], [(1, _), (1, _)]).then(|| (l, seen[line][1].1))).collect();
    // The longest row of places that only grow: the ends of the best rows of each length, and what was before each pair
    let mut ends: Vec<usize> = Vec::new();
    let mut before = vec![None; pairs.len()];
    for (n, pair) in pairs.iter().enumerate() {
        let length = ends.partition_point(|e| pairs[*e].1 < pair.1);
        before[n] = length.checked_sub(1).map(|l| ends[l]);
        if length == ends.len() { ends.push(n) } else { ends[length] = n }
    }
    let mut row: Vec<_> = std::iter::successors(ends.last().copied(), |n| before[*n]).map(|n| pairs[n]).collect();
    row.reverse();
    row
}

/// Bytes from the beginning of a line.
pub type Part = std::ops::Range<usize>;

/// Words, and every other character by itself.
fn pieces(line: &str) -> Vec<&str> {
    let mut pieces = Vec::new();
    let mut rest = line;
    while let Some(first) = rest.chars().next() {
        let is_word = |c: char| c.is_alphanumeric() || c == '_';
        let end = if is_word(first) { rest.find(|c| !is_word(c)).unwrap_or(rest.len()) } else { first.len_utf8() };
        let (piece, after) = rest.split_at(end);
        pieces.push(piece);
        rest = after;
    }
    pieces
}

/// The parts of two versions of a line that differ. None when the lines have too little in common to be versions of each other.
pub fn words(left: &str, right: &str) -> Option<[Vec<Part>; 2]> {
    if left.len().max(right.len()) > LONGEST {
        return None;
    }
    let (a, b) = (pieces(left), pieces(right));
    let mut is_same = [vec![false; a.len()], vec![false; b.len()]];
    let mut common = 0;
    for row in compare(&a, &b) {
        if let (Some(l), Some(r), Kind::Same) = (row.left, row.right, row.kind) {
            (is_same[0][l], is_same[1][r]) = (true, true);
            common += a[l].trim().len();
        }
    }
    let whole = left.trim().len().max(right.trim().len());
    if common * 4 < whole {
        return None;
    }
    let parts = |pieces: &[&str], is_same: &[bool]| {
        let mut parts: Vec<Part> = Vec::new();
        let mut at = 0;
        for (n, piece) in pieces.iter().enumerate() {
            let next = at + piece.len();
            // A space between two words that differ belongs to them
            let is_between = n > 0 && piece.trim().is_empty() && !is_same[n - 1] && is_same.get(n + 1) == Some(&false);
            if !is_same[n] || is_between {
                match parts.last_mut() {
                    Some(last) if last.end == at => last.end = next,
                    _ => parts.push(at..next),
                }
            }
            at = next;
        }
        parts
    };
    Some([parts(&a, &is_same[0]), parts(&b, &is_same[1])])
}
