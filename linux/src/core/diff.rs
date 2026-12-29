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

/// Finds the longest common sequence of lines, so one new line does not make all the following ones differ.
/// The same beginning and end are set aside first; a very large middle is compared line by line.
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
    middle(&a[start..a.len() - end], &b[start..b.len() - end], start, &mut rows);
    rows.extend((0..end).map(|i| same(a.len() - end + i, b.len() - end + i)));
    rows
}

fn middle(a: &[u32], b: &[u32], start: usize, rows: &mut Vec<Row>) {
    let (n, m) = (a.len(), b.len());
    if n * m > MOST {
        rows.extend((0..n.max(m)).map(|k| Row {
            left: (k < n).then_some(start + k),
            right: (k < m).then_some(start + k),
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
            flush(&mut only_left, &mut only_right, Some(Row { left: Some(start + x), right: Some(start + y), kind: Kind::Same }));
            (x, y) = (x + 1, y + 1);
        } else if y >= m || x < n && common[(x + 1) * width + y] >= common[x * width + y + 1] {
            only_left.push(start + x);
            x += 1;
        } else {
            only_right.push(start + y);
            y += 1;
        }
    }
    flush(&mut only_left, &mut only_right, None);
}
