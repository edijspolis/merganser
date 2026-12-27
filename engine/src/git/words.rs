//! Which words changed within lines that were edited. Lines that went and lines that came are matched up first.

/// More pairs of lines than this aren't compared with each other.
const MANY: usize = 10_000;
/// Longer stretches of words aren't compared word by word.
const LONG: usize = 60_000;

/// What became of one line.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Edit {
    /// Which line on the other side it is a version of.
    pub mate: Option<usize>,
    /// The stretches that are different, as start and end by turns, in UTF-16 units as Dart counts them.
    pub marks: Vec<u32>,
}

/// Matches lines that were removed with those added in their place, both in order, and finds what is different
/// about them. With `loose`, spaces don't count.
pub fn edits(old: &[&str], new: &[&str], loose: bool) -> (Vec<Edit>, Vec<Edit>) {
    let mut out = (vec![Edit::default(); old.len()], vec![Edit::default(); new.len()]);
    if old.is_empty() || new.is_empty() {
        return out;
    }
    let (a, b): (Vec<_>, Vec<_>) = (old.iter().map(|l| Bag::of(l)).collect(), new.iter().map(|l| Bag::of(l)).collect());
    for (i, j) in pairs(&a, &b) {
        let (left, right) = marks(old[i], new[j], loose);
        out.0[i] = Edit { mate: Some(j), marks: left };
        out.1[j] = Edit { mate: Some(i), marks: right };
    }
    out
}

/// The words of a line, sorted, so that two of them are quick to compare. Spaces are left out.
struct Bag<'a> {
    words: Vec<&'a str>,
    size: usize,
}

impl<'a> Bag<'a> {
    fn of(line: &'a str) -> Self {
        let mut words: Vec<&str> = split(line).filter(|w| !blank(w)).collect();
        words.sort_unstable();
        Bag { size: words.iter().map(|w| w.len()).sum(), words }
    }

    /// How much of two lines is the same, from 0 to 1000.
    fn like(&self, other: &Bag) -> u32 {
        if self.size + other.size == 0 {
            return 0;
        }
        let (mut i, mut j, mut both) = (0, 0, 0);
        while let (Some(a), Some(b)) = (self.words.get(i), other.words.get(j)) {
            match a.cmp(b) {
                std::cmp::Ordering::Less => i += 1,
                std::cmp::Ordering::Greater => j += 1,
                std::cmp::Ordering::Equal => {
                    both += a.len();
                    (i, j) = (i + 1, j + 1);
                }
            }
        }
        (both * 2000 / (self.size + other.size)) as u32
    }
}

/// Lines need this much in common to be versions of each other.
const ALIKE: u32 = 450;

/// The pairs that have the most in common, without any that cross.
fn pairs(a: &[Bag], b: &[Bag]) -> Vec<(usize, usize)> {
    if a.len() * b.len() > MANY {
        return (0..a.len().min(b.len())).filter(|i| a[*i].like(&b[*i]) >= ALIKE).map(|i| (i, i)).collect();
    }
    let wide = b.len() + 1;
    let like: Vec<u32> = a.iter().flat_map(|a| b.iter().map(|b| Some(a.like(b)).filter(|l| *l >= ALIKE).unwrap_or(0))).collect();
    // the best there is from here on, for every place in both
    let mut best = vec![0u32; (a.len() + 1) * wide];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            let l = like[i * b.len() + j];
            let both = if l > 0 { l + best[(i + 1) * wide + j + 1] } else { 0 };
            best[i * wide + j] = both.max(best[(i + 1) * wide + j]).max(best[i * wide + j + 1]);
        }
    }
    let (mut i, mut j, mut out) = (0, 0, Vec::new());
    while i < a.len() && j < b.len() {
        let (l, now) = (like[i * b.len() + j], best[i * wide + j]);
        if l > 0 && now == l + best[(i + 1) * wide + j + 1] {
            out.push((i, j));
            (i, j) = (i + 1, j + 1);
        } else if now == best[(i + 1) * wide + j] {
            i += 1;
        } else {
            j += 1;
        }
    }
    out
}

/// Words, single spaces and single signs.
fn split(line: &str) -> impl Iterator<Item = &str> {
    let is_word = |c: char| c.is_alphanumeric() || c == '_';
    let mut rest = line;
    std::iter::from_fn(move || {
        let first = rest.chars().next()?;
        let end = if is_word(first) { rest.find(|c| !is_word(c)).unwrap_or(rest.len()) } else { first.len_utf8() };
        let (word, after) = rest.split_at(end);
        rest = after;
        Some(word)
    })
}

fn blank(word: &str) -> bool {
    word.chars().all(char::is_whitespace)
}

fn marks(old: &str, new: &str, loose: bool) -> (Vec<u32>, Vec<u32>) {
    let words = |line| split(line).filter(|w: &&str| !loose || !blank(w)).collect::<Vec<&str>>();
    let (a, b) = (words(old), words(new));
    let head = a.iter().zip(&b).take_while(|(a, b)| a == b).count();
    let tail = a[head..].iter().rev().zip(b[head..].iter().rev()).take_while(|(a, b)| a == b).count();
    let (x, y) = (&a[head..a.len() - tail], &b[head..b.len() - tail]);
    let (mut gone, mut came) = (vec![false; a.len()], vec![false; b.len()]);
    gone[head..head + x.len()].fill(true);
    came[head..head + y.len()].fill(true);
    if x.len() * y.len() <= LONG {
        // the longest row of words that both have
        let wide = y.len() + 1;
        let mut best = vec![0u16; (x.len() + 1) * wide];
        for i in (0..x.len()).rev() {
            for j in (0..y.len()).rev() {
                best[i * wide + j] = if x[i] == y[j] { best[(i + 1) * wide + j + 1] + 1 } else { best[(i + 1) * wide + j].max(best[i * wide + j + 1]) };
            }
        }
        let (mut i, mut j) = (0, 0);
        while i < x.len() && j < y.len() {
            if x[i] == y[j] {
                (gone[head + i], came[head + j]) = (false, false);
                (i, j) = (i + 1, j + 1);
            } else if best[(i + 1) * wide + j] >= best[i * wide + j + 1] {
                i += 1;
            } else {
                j += 1;
            }
        }
    }
    (stretches(old, &gone, loose), stretches(new, &came, loose))
}

/// Turns changed words into stretches of the line. Spaces between two changed words belong to them.
fn stretches(line: &str, changed: &[bool], loose: bool) -> Vec<u32> {
    let mut changed = changed.iter();
    let (mut out, mut at, mut words): (Vec<u32>, u32, bool) = (Vec::new(), 0, false);
    // where the last stretch ended, if only spaces came after it
    let mut near = false;
    for word in split(line) {
        let (space, end) = (blank(word), at + word.encode_utf16().count() as u32);
        // spaces weren't compared then
        let on = !(loose && space) && changed.next() == Some(&true);
        if on {
            let last = out.last_mut().filter(|e| **e == at || near && words && !space);
            match last {
                Some(e) => *e = end,
                None => out.extend([at, end]),
            }
            (near, words) = (true, !space);
        } else if !space {
            near = false;
        }
        at = end;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Both lines with their marks in brackets.
    fn show(old: &str, new: &str, loose: bool) -> String {
        let (a, b) = edits(&[old], &[new], loose);
        let one = |line: &str, e: &Edit| {
            let units: Vec<u16> = line.encode_utf16().collect();
            let (mut out, mut at) = (String::new(), 0);
            for m in e.marks.chunks(2) {
                let part = |a: u32, b: u32| String::from_utf16(&units[a as usize..b as usize]).unwrap();
                out += &format!("{}[{}]", part(at, m[0]), part(m[0], m[1]));
                at = m[1];
            }
            out + &String::from_utf16(&units[at as usize..]).unwrap()
        };
        format!("{} | {}", one(old, &a[0]), one(new, &b[0]))
    }

    #[test]
    fn marks_the_words_that_changed() {
        assert_eq!(show("const LEAD = 15;", "const LEAD = 40;", false), "const LEAD = [15]; | const LEAD = [40];");
        assert_eq!(show("alpha(one);", "beta(two);", false), "alpha(one); | beta(two);", "too little is the same");
        assert_eq!(show("return the one two of them;", "return the red blue of them;", false), "return the [one two] of them; | return the [red blue] of them;");
        assert_eq!(show("call(first)", "call(first, second)", false), "call(first) | call(first[, second])");
        assert_eq!(show("“Žagars” 🦆 swims", "“Žagars” 🦆 dives", false), "“Žagars” 🦆 [swims] | “Žagars” 🦆 [dives]");
    }

    #[test]
    fn spaces_count_unless_they_do_not() {
        assert_eq!(show("  go home();", "    go home();", false), "  go home(); |   [  ]go home();");
        assert_eq!(show("  go home(1);", "    go  home(2);", true), "  go home([1]); |     go  home([2]);");
        assert_eq!(show("  go home();", "    go  home();", true), "  go home(); |     go  home();");
    }

    #[test]
    fn finds_which_line_became_which() {
        let old = ["let first = 1;", "let second = 2;"];
        let new = ["// both of them count", "let first = 10;", "", "let second = 20;"];
        let (a, b) = edits(&old, &new, false);
        assert_eq!(a.iter().map(|e| e.mate).collect::<Vec<_>>(), [Some(1), Some(3)]);
        assert_eq!(b.iter().map(|e| e.mate).collect::<Vec<_>>(), [None, Some(0), None, Some(1)]);
        assert!(b[0].marks.is_empty());
    }

    #[test]
    fn stays_quick_with_a_lot_of_text() {
        let line = |n: usize| (0..600).map(|i| format!("w{} ", i * n % 97)).collect::<String>();
        let (old, new): (Vec<String>, Vec<String>) = (0..3000).map(|n| (line(n), line(n + 1))).unzip();
        let refs = |v: &[String]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let (old, new) = (refs(&old), refs(&new));
        let clock = std::time::Instant::now();
        edits(&old.iter().map(|s| s.as_str()).collect::<Vec<_>>(), &new.iter().map(|s| s.as_str()).collect::<Vec<_>>(), false);
        assert!(clock.elapsed().as_secs() < 5, "{:?}", clock.elapsed());
    }
}
