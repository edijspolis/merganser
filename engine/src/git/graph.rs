//! Which commits there are, in what order they show, and how their lines run.
//!
//! Rows go from newest to oldest and a commit always comes before its parents. Each row knows the
//! lines that lead down to the next row, so the app can draw any window without seeing the rest.

use std::collections::{BinaryHeap, HashMap};

use gix::ObjectId;

/// A parent that isn't loaded: history was cut short, or the clone is shallow.
pub const MISSING: u32 = u32::MAX;

/// Lines further right than this are never drawn, so they aren't kept.
pub const DRAWN_LANES: usize = 32;

/// The default branch keeps the first colour, the branch you were on first keeps the second.
pub const MAIN_COLOR: u8 = 0;
pub const OWN_COLOR: u8 = 1;
pub const COLORS: u8 = 8;

/// Set on lines along the current branch's own past.
pub const OWN: u32 = 1;

/// Packs a line from one row to the next: lane here, lane there, colour, flags.
pub fn pack(from: usize, to: usize, color: u8, flags: u32) -> u32 {
    (from.min(255) as u32) | (to.min(255) as u32) << 8 | (color as u32) << 16 | flags << 24
}

#[derive(Default)]
pub struct Graph {
    pub ids: Vec<ObjectId>,
    pub times: Vec<i64>,
    pub rows: HashMap<ObjectId, u32, gix::hashtable::hash::Builder>,
    parent_starts: Vec<u32>,
    parents: Vec<u32>,
    pub lanes: Vec<u16>,
    pub colors: Vec<u8>,
    link_starts: Vec<u32>,
    links: Vec<u32>,
    /// The most lanes used side by side.
    pub widest: usize,
    /// Every commit reachable from the starting points is here.
    pub complete: bool,
}

/// Where each important line starts, as rows.
#[derive(Default)]
pub struct Anchors {
    /// Top of the default branch.
    pub main: Option<u32>,
    /// Top of the current branch, which is its upstream when that is further along.
    pub own_top: Option<u32>,
    /// The commit that is checked out.
    pub head: Option<u32>,
    pub own_color: u8,
    /// Colours of the branches that end at a row.
    pub tips: HashMap<u32, u8>,
}

impl Graph {
    pub fn len(&self) -> usize {
        self.ids.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }

    pub fn row(&self, id: &ObjectId) -> Option<u32> {
        self.rows.get(id).copied()
    }

    pub fn parents(&self, row: u32) -> &[u32] {
        let r = row as usize;
        &self.parents[self.parent_starts[r] as usize..self.parent_starts[r + 1] as usize]
    }

    /// The lines between this row and the one below it.
    pub fn links(&self, row: u32) -> &[u32] {
        let r = row as usize;
        &self.links[self.link_starts[r] as usize..self.link_starts[r + 1] as usize]
    }

    /// Collects commits from `tips`, newest first, stopping after `limit` commits.
    pub fn walk<E>(tips: impl IntoIterator<Item = ObjectId>, limit: usize, before: Option<&Graph>, mut load: impl FnMut(&ObjectId) -> Result<(i64, Vec<ObjectId>), E>) -> Result<Graph, E> {
        // what the last look already knows needn't be read again
        let mut look = |id: &ObjectId| -> Result<(i64, Vec<ObjectId>), E> {
            if let Some((g, row)) = before.and_then(|g| Some((g, g.row(id)?))) {
                let up = g.parents(row);
                if !up.contains(&MISSING) {
                    return Ok((g.times[row as usize], up.iter().map(|p| g.ids[*p as usize]).collect()));
                }
            }
            load(id)
        };
        let mut seen: HashMap<ObjectId, u32, gix::hashtable::hash::Builder> = HashMap::default();
        let mut queue = BinaryHeap::new();
        let mut held: Vec<Option<(ObjectId, Vec<ObjectId>)>> = Vec::new();
        for id in tips {
            if let std::collections::hash_map::Entry::Vacant(e) = seen.entry(id) {
                e.insert(MISSING);
                let (time, up) = look(&id)?;
                queue.push((time, std::cmp::Reverse(held.len())));
                held.push(Some((id, up)));
            }
        }
        let (mut ids, mut times, mut ups) = (Vec::new(), Vec::new(), Vec::new());
        while ids.len() < limit {
            let Some((time, std::cmp::Reverse(slot))) = queue.pop() else { break };
            let (id, up) = held[slot].take().expect("each slot is queued once");
            for p in &up {
                if let std::collections::hash_map::Entry::Vacant(e) = seen.entry(*p) {
                    e.insert(MISSING);
                    let (time, grand) = look(p)?;
                    queue.push((time, std::cmp::Reverse(held.len())));
                    held.push(Some((*p, grand)));
                }
            }
            seen.insert(id, ids.len() as u32);
            ids.push(id);
            times.push(time);
            ups.push(up);
        }
        let complete = queue.is_empty();
        let up: Vec<Vec<u32>> = ups.iter().map(|u| u.iter().map(|p| seen.get(p).copied().unwrap_or(MISSING)).collect()).collect();
        let order = children_first(&up, &times);
        let mut place = vec![0u32; ids.len()];
        order.iter().enumerate().for_each(|(row, old)| place[*old as usize] = row as u32);

        let mut g = Graph { complete, ..Default::default() };
        g.parent_starts.push(0);
        for old in order {
            let old = old as usize;
            g.rows.insert(ids[old], g.ids.len() as u32);
            g.ids.push(ids[old]);
            g.times.push(times[old]);
            g.parents.extend(up[old].iter().map(|p| if *p == MISSING { MISSING } else { place[*p as usize] }));
            g.parent_starts.push(g.parents.len() as u32);
        }
        Ok(g)
    }

    /// Gives every commit a lane and a colour, and works out the lines between rows.
    pub fn lay_out(&mut self, anchors: &Anchors) {
        let own = self.first_parents(anchors.head);
        let mut layout = Layout { lines: Vec::new(), freed: Vec::new(), joins: Vec::new(), next_color: 2, floor: 0 };
        if let Some(top) = anchors.main {
            layout.reserve(top, MAIN_COLOR);
            layout.floor = 1;
        }
        if let Some(top) = anchors.own_top.filter(|t| Some(*t) != anchors.main) {
            layout.reserve(top, anchors.own_color);
        }
        let n = self.len();
        (self.lanes, self.colors) = (Vec::with_capacity(n), Vec::with_capacity(n));
        (self.links, self.link_starts) = (Vec::with_capacity(n * 4), Vec::with_capacity(n + 1));
        self.link_starts.push(0);
        for row in 0..n as u32 {
            let is_own = own.get(row);
            let hit = layout.lines.iter().position(|l| l.as_ref().is_some_and(|l| l.want == row));
            let lane = hit.unwrap_or_else(|| layout.free_lane(row));
            if row > 0 {
                layout.draw(Some((row, lane)), &mut self.links);
                self.link_starts.push(self.links.len() as u32);
            }
            let line_color = hit.and_then(|l| layout.lines[l].as_ref().map(|l| l.color));
            let color = match (line_color, anchors.tips.get(&row)) {
                (Some(c), _) if lane == 0 && anchors.main.is_some() || is_own => c,
                (_, Some(tip)) => *tip,
                (Some(c), None) => c,
                (None, None) => layout.new_color(),
            };
            layout.end(row);
            let up = self.parents(row);
            if let Some(first) = up.first() {
                layout.put(lane, Line { want: *first, color, from: lane, own: is_own, ghost: false });
            }
            for p in up.iter().skip(1) {
                let joined = if *p == MISSING { None } else { layout.lines.iter().position(|l| l.as_ref().is_some_and(|l| l.want == *p)) };
                match joined {
                    Some(l) => {
                        let line = layout.lines[l].as_mut().expect("found by position");
                        if line.ghost {
                            line.ghost = false;
                            line.from = lane;
                        } else if l != lane {
                            layout.joins.push((lane, l));
                        }
                    }
                    None => {
                        let to = layout.free_lane(row);
                        let color = anchors.tips.get(p).copied().unwrap_or_else(|| layout.new_color());
                        layout.put(to, Line { want: *p, color, from: lane, own: false, ghost: false });
                    }
                }
            }
            self.widest = self.widest.max(layout.width()).max(lane + 1);
            self.lanes.push(lane.min(u16::MAX as usize) as u16);
            self.colors.push(color);
        }
        layout.draw(None, &mut self.links);
        self.link_starts.push(self.links.len() as u32);
    }

    /// Everything as bytes, for another computer. Rows are counted from each other, so that a commit on top changes
    /// little of what follows.
    pub fn pack(&self) -> Vec<Vec<u8>> {
        // without any commits, there is still an end of the first row's lines
        let counts = |starts: &[u32]| starts.windows(2).take(self.len()).flat_map(|w| (w[1] - w[0]).to_le_bytes()).collect();
        let up = (0..self.len() as u32).flat_map(|r| self.parents(r).iter().map(move |p| if *p == MISSING { MISSING } else { p.wrapping_sub(r) }));
        vec![
            self.ids.iter().flat_map(|id| id.as_bytes().iter().copied()).collect(),
            self.times.iter().flat_map(|t| t.to_le_bytes()).collect(),
            counts(&self.parent_starts),
            up.flat_map(u32::to_le_bytes).collect(),
            self.lanes.iter().flat_map(|l| l.to_le_bytes()).collect(),
            self.colors.clone(),
            counts(&self.link_starts),
            self.links.iter().flat_map(|l| l.to_le_bytes()).collect(),
            [&(self.widest as u32).to_le_bytes()[..], &[self.complete as u8]].concat(),
        ]
    }

    /// The opposite of [`Graph::pack`]. Nothing when the bytes don't fit together.
    pub fn unpack(parts: &[Vec<u8>]) -> Option<Graph> {
        let [ids, times, ups, parents, lanes, colors, links_of, links, rest] = parts else { return None };
        let u32s = |b: &[u8]| b.as_chunks::<4>().0.iter().map(|c| u32::from_le_bytes(*c)).collect::<Vec<_>>();
        let starts = |counts: &[u8], all: usize| {
            let mut at = 0u32;
            let mut out = vec![0];
            for n in u32s(counts) {
                at = at.checked_add(n)?;
                out.push(at);
            }
            (at as usize == all).then_some(out)
        };
        // their length depends on the repository
        let long = ids.len().checked_div(times.len() / 8).filter(|l| *l > 0).unwrap_or(20);
        let ids = ids.chunks(long).map(|b| ObjectId::try_from(b).ok()).collect::<Option<Vec<_>>>()?;
        let mut g = Graph {
            rows: ids.iter().enumerate().map(|(row, id)| (*id, row as u32)).collect(),
            times: times.as_chunks::<8>().0.iter().map(|c| i64::from_le_bytes(*c)).collect(),
            parent_starts: starts(ups, parents.len() / 4)?,
            parents: u32s(parents),
            lanes: lanes.as_chunks::<2>().0.iter().map(|c| u16::from_le_bytes(*c)).collect(),
            colors: colors.clone(),
            link_starts: starts(links_of, links.len() / 4)?,
            links: u32s(links),
            widest: u32::from_le_bytes(*rest.first_chunk()?) as usize,
            complete: rest.get(4) == Some(&1),
            ids,
        };
        let n = g.len();
        if [g.times.len(), g.lanes.len(), g.colors.len(), g.parent_starts.len() - 1, g.link_starts.len() - 1] != [n; 5] {
            return None;
        }
        for r in 0..n {
            let (from, to) = (g.parent_starts[r] as usize, g.parent_starts[r + 1] as usize);
            g.parents[from..to].iter_mut().filter(|p| **p != MISSING).for_each(|p| *p = p.wrapping_add(r as u32));
        }
        Some(g)
    }

    /// Marks `from` and its first parents.
    pub fn first_parents(&self, from: Option<u32>) -> Bits {
        let mut out = Bits::new(self.len());
        let mut at = from.filter(|r| *r != MISSING);
        while let Some(row) = at {
            out.set(row);
            at = self.parents(row).first().copied().filter(|p| *p != MISSING);
        }
        out
    }

    /// Marks everything reachable from `from`, itself included.
    pub fn reach(&self, from: impl IntoIterator<Item = u32>) -> Bits {
        let mut out = Bits::new(self.len());
        let mut todo: Vec<u32> = from.into_iter().collect();
        while let Some(row) = todo.pop() {
            if row != MISSING && !out.get(row) {
                out.set(row);
                todo.extend_from_slice(self.parents(row));
            }
        }
        out
    }

    /// Counts what is reachable from `from` but not marked in `known`.
    pub fn count_beyond(&self, from: u32, known: &Bits) -> u32 {
        self.beyond(from, known).len() as u32
    }

    /// The rows reachable from `from` but not marked in `known`.
    pub fn beyond(&self, from: u32, known: &Bits) -> std::collections::HashSet<u32> {
        let mut seen = std::collections::HashSet::new();
        let mut todo = vec![from];
        while let Some(row) = todo.pop() {
            if row != MISSING && !known.get(row) && seen.insert(row) {
                todo.extend_from_slice(self.parents(row));
            }
        }
        seen
    }

    /// Whether `below` lies on the first-parent line that starts at `top`.
    pub fn on_line(&self, top: u32, below: u32) -> bool {
        let mut at = top;
        loop {
            if at == below {
                return true;
            }
            // rows only grow on the way down
            match self.parents(at).first() {
                Some(p) if *p != MISSING && *p <= below => at = *p,
                _ => return false,
            }
        }
    }
}

/// Keeps the walk's order unless a wrong clock put a parent above its child.
fn children_first(up: &[Vec<u32>], times: &[i64]) -> Vec<u32> {
    let n = up.len() as u32;
    if up.iter().enumerate().all(|(i, u)| u.iter().all(|p| *p == MISSING || *p > i as u32)) {
        return (0..n).collect();
    }
    let mut waiting = vec![0u32; up.len()];
    up.iter().flatten().filter(|p| **p != MISSING).for_each(|p| waiting[*p as usize] += 1);
    let mut ready: BinaryHeap<_> = (0..n).filter(|i| waiting[*i as usize] == 0).map(|i| (times[i as usize], std::cmp::Reverse(i))).collect();
    let mut out = Vec::with_capacity(up.len());
    while let Some((_, std::cmp::Reverse(i))) = ready.pop() {
        out.push(i);
        for p in up[i as usize].iter().filter(|p| **p != MISSING) {
            waiting[*p as usize] -= 1;
            if waiting[*p as usize] == 0 {
                ready.push((times[*p as usize], std::cmp::Reverse(*p)));
            }
        }
    }
    out
}

/// A line on its way down to the commit it wants.
struct Line {
    want: u32,
    color: u8,
    /// Its lane at the row above; differs from its own lane right after it branches off a merge.
    from: usize,
    own: bool,
    /// A lane kept free for a branch that starts further down.
    ghost: bool,
}

struct Layout {
    lines: Vec<Option<Line>>,
    /// The row where each lane last ended.
    freed: Vec<u32>,
    /// Merges that flow into a line already on its way.
    joins: Vec<(usize, usize)>,
    next_color: u8,
    floor: usize,
}

impl Layout {
    fn reserve(&mut self, want: u32, color: u8) {
        self.lines.push(Some(Line { want, color, from: self.lines.len(), own: false, ghost: true }));
        self.freed.push(MISSING);
    }

    fn put(&mut self, lane: usize, line: Line) {
        while self.lines.len() <= lane {
            self.lines.push(None);
            self.freed.push(MISSING);
        }
        self.lines[lane] = Some(line);
    }

    /// The first lane nothing uses; one that ended on this very row would look like the same line going on.
    fn free_lane(&self, row: u32) -> usize {
        (self.floor..self.lines.len()).find(|l| self.lines[*l].is_none() && self.freed[*l] != row).unwrap_or(self.lines.len().max(self.floor))
    }

    fn width(&self) -> usize {
        self.lines.iter().rposition(|l| l.as_ref().is_some_and(|l| !l.ghost)).map_or(0, |l| l + 1)
    }

    /// Takes the next colour, passing over those on screen right now while there is a choice.
    fn new_color(&mut self) -> u8 {
        let used = |c: u8| self.lines.iter().flatten().any(|l| l.color == c && !l.ghost);
        let color = (0..COLORS - 2).map(|i| 2 + (self.next_color - 2 + i) % (COLORS - 2)).find(|c| !used(*c)).unwrap_or(self.next_color);
        self.next_color = 2 + (color - 1) % (COLORS - 2);
        color
    }

    /// Draws every line down to the next row, where `at` is the commit there and its lane.
    fn draw(&mut self, at: Option<(u32, usize)>, out: &mut Vec<u32>) {
        let lands = |line: &Line, lane: usize| match at {
            Some((row, to)) if line.want == row => to,
            _ => lane,
        };
        let mut push = |from: usize, to: usize, color, own| {
            if from.min(to) < DRAWN_LANES {
                out.push(pack(from, to, color, if own { OWN } else { 0 }));
            }
        };
        for (from, lane) in self.joins.drain(..) {
            if let Some(line) = &self.lines[lane] {
                push(from, lands(line, lane), line.color, false);
            }
        }
        for (lane, line) in self.lines.iter_mut().enumerate() {
            if let Some(line) = line.as_mut().filter(|l| !l.ghost) {
                push(line.from, lands(line, lane), line.color, line.own);
                line.from = lane;
            }
        }
    }

    fn end(&mut self, row: u32) {
        for (lane, line) in self.lines.iter_mut().enumerate() {
            if line.as_ref().is_some_and(|l| l.want == row) {
                *line = None;
                self.freed[lane] = row;
            }
        }
    }
}

/// A yes or no for each row.
#[derive(Clone, Default)]
pub struct Bits(Vec<u64>);

impl Bits {
    pub fn new(len: usize) -> Self {
        Bits(vec![0; len.div_ceil(64)])
    }

    pub fn get(&self, row: u32) -> bool {
        self.0.get(row as usize / 64).is_some_and(|w| w >> (row % 64) & 1 == 1)
    }

    pub fn set(&mut self, row: u32) {
        self.0[row as usize / 64] |= 1 << (row % 64);
    }

    pub fn pack(&self) -> Vec<u8> {
        self.0.iter().flat_map(|w| w.to_le_bytes()).collect()
    }

    pub fn unpack(bytes: &[u8]) -> Self {
        Bits(bytes.as_chunks::<8>().0.iter().map(|c| u64::from_le_bytes(*c)).collect())
    }

    pub fn count(&self) -> u32 {
        self.0.iter().map(|w| w.count_ones()).sum()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id(n: u8) -> ObjectId {
        let mut b = [0u8; 20];
        b[0] = n;
        b[19] = n;
        ObjectId::from_bytes_or_panic(&b)
    }

    /// Builds a graph from (id, time, parents).
    fn graph(commits: &[(u8, i64, &[u8])], tips: &[u8], limit: usize) -> Graph {
        let all: HashMap<ObjectId, (i64, Vec<ObjectId>)> = commits.iter().map(|(n, t, p)| (id(*n), (*t, p.iter().map(|p| id(*p)).collect()))).collect();
        Graph::walk(tips.iter().map(|t| id(*t)), limit, None, |i| Ok::<_, ()>(all[i].clone())).unwrap()
    }

    fn names(g: &Graph) -> Vec<u8> {
        g.ids.iter().map(|i| i.as_bytes()[0]).collect()
    }

    fn unpack(l: &u32) -> (u32, u32, u32, u32) {
        (l & 255, l >> 8 & 255, l >> 16 & 255, l >> 24)
    }

    #[test]
    fn newest_first_and_children_before_parents() {
        // 2 has a wrong clock: older than its own parent
        let g = graph(&[(1, 50, &[]), (2, 10, &[1]), (3, 60, &[2])], &[3], 99);
        assert_eq!(names(&g), [3, 2, 1]);
        assert!(g.complete);
    }

    #[test]
    fn stops_at_the_limit() {
        let g = graph(&[(1, 1, &[]), (2, 2, &[1]), (3, 3, &[2])], &[3], 2);
        assert_eq!(names(&g), [3, 2]);
        assert_eq!(g.parents(1), [MISSING]);
        assert!(!g.complete);
    }

    /// main: 1-2-5-6 where 5 merges 4; own: 2-3-7
    fn forked() -> Graph {
        let mut g = graph(&[(1, 1, &[]), (2, 2, &[1]), (3, 3, &[2]), (4, 4, &[2]), (5, 5, &[2, 4]), (6, 6, &[5]), (7, 7, &[3])], &[6, 7, 4], 99);
        let row = |g: &Graph, n| g.row(&id(n));
        let anchors =
            Anchors { main: row(&g, 6), own_top: row(&g, 7), head: row(&g, 7), own_color: 1, tips: HashMap::from([(row(&g, 4).unwrap(), 3), (row(&g, 6).unwrap(), 0), (row(&g, 7).unwrap(), 1)]) };
        g.lay_out(&anchors);
        g
    }

    #[test]
    fn main_and_your_branch_keep_the_first_two_lanes() {
        let g = forked();
        assert_eq!(names(&g), [7, 6, 5, 4, 3, 2, 1]);
        assert_eq!(g.lanes, [1, 0, 0, 2, 1, 0, 0]);
        assert_eq!(g.colors, [1, 0, 0, 3, 1, 0, 0]);
        assert_eq!(g.widest, 3);
    }

    #[test]
    fn lines_bend_only_next_to_the_commits_they_join() {
        let g = forked();
        // under 7 only its own line runs: main hasn't started
        assert_eq!(g.links(0).iter().map(unpack).collect::<Vec<_>>(), [(1, 1, 1, 1)]);
        // under the merge 5, the merged branch leaves lane 0 for lane 2
        assert!(g.links(2).iter().map(unpack).any(|l| l == (0, 2, 3, 0)));
        // above 2 both side lines come home to lane 0
        let into: Vec<_> = g.links(4).iter().map(unpack).collect();
        assert!(into.contains(&(0, 0, 0, 0)) && into.contains(&(1, 0, 1, 1)) && into.contains(&(2, 0, 3, 0)), "{into:?}");
        // from there your past follows main
        assert_eq!(g.links(5).iter().map(unpack).collect::<Vec<_>>(), [(0, 0, 0, 1)]);
    }

    #[test]
    fn counts_and_reach() {
        let g = forked();
        let row = |n| g.row(&id(n)).unwrap();
        let mine = g.reach([row(7)]);
        assert_eq!(mine.count(), 4);
        assert_eq!(g.count_beyond(row(6), &mine), 3);
        assert!(g.on_line(row(7), row(2)) && !g.on_line(row(7), row(4)));
    }

    #[test]
    fn a_second_look_reads_only_what_is_new() {
        let commits: Vec<(u8, i64, Vec<u8>)> = (1..=9).map(|n| (n, n as i64, if n == 1 { vec![] } else { vec![n - 1] })).collect();
        let all: HashMap<ObjectId, (i64, Vec<ObjectId>)> = commits.iter().map(|(n, t, p)| (id(*n), (*t, p.iter().map(|p| id(*p)).collect()))).collect();
        let first = Graph::walk([id(8)], 99, None, |i| Ok::<_, ()>(all[i].clone())).unwrap();
        let mut read = 0;
        let second = Graph::walk([id(9)], 99, Some(&first), |i| {
            read += 1;
            Ok::<_, ()>(all[i].clone())
        })
        .unwrap();
        assert_eq!((second.len(), read), (9, 1));
    }
}
