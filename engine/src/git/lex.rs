//! Colours code: keywords, strings, comments and numbers, for the languages people commit most.
//!
//! This is a light reader, not a parser. It only remembers whether a line starts inside a block comment or a long string.

use std::collections::HashSet;
use std::sync::OnceLock;

/// What a stretch of code is. The numbers are what the app receives.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Plain = 0,
    Text = 1,
    Comment = 2,
    Word = 3,
    Number = 4,
}

pub struct Lang {
    endings: &'static str,
    /// Comments that run to the end of the line.
    line: &'static [&'static str],
    block: &'static [(&'static str, &'static str)],
    /// Strings that may run over several lines.
    long: &'static [(&'static str, &'static str)],
    quotes: &'static str,
    words: &'static str,
    /// Keywords in any case, as in SQL.
    any_case: bool,
}

/// Where a line starts.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum State {
    #[default]
    Code,
    Block(u8),
    Long(u8),
}

const C_BLOCK: &[(&str, &str)] = &[("/*", "*/")];
const NONE: &[(&str, &str)] = &[];

#[rustfmt::skip]
static LANGS: &[Lang] = &[
    Lang { endings: "js jsx ts tsx mjs cjs mts cts vue svelte", line: &["//"], block: C_BLOCK, long: &[("`", "`")], quotes: "\"'", any_case: false,
        words: "abstract as async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface keyof let namespace new null of private protected public readonly return satisfies set static super switch this throw true try type typeof undefined var void while yield" },
    Lang { endings: "rs", line: &["//"], block: C_BLOCK, long: NONE, quotes: "\"", any_case: false,
        words: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while" },
    Lang { endings: "go", line: &["//"], block: C_BLOCK, long: &[("`", "`")], quotes: "\"'", any_case: false,
        words: "break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var" },
    Lang { endings: "c h cc cpp cxx hpp hh ino m mm glsl frag vert", line: &["//"], block: C_BLOCK, long: NONE, quotes: "\"'", any_case: false,
        words: "alignas alignof auto bool break case catch char class const constexpr continue decltype default define delete do double else endif enum explicit export extern false final float for friend goto if ifdef ifndef include inline int long mutable namespace new noexcept nullptr operator override pragma private protected public register return short signed sizeof static static_cast struct switch template this throw true try typedef typename union unsigned using virtual void volatile while" },
    Lang { endings: "java kt kts scala groovy gradle", line: &["//"], block: C_BLOCK, long: &[("\"\"\"", "\"\"\"")], quotes: "\"'", any_case: false,
        words: "abstract as assert boolean break by byte case catch char class companion const continue data def default do double else enum extends false final finally float for fun if implements import in init instanceof int interface internal is lateinit lazy long match native new null object open operator out override package private protected public record return sealed short static super suspend switch synchronized this throw throws trait true try val var void volatile when where while with yield" },
    Lang { endings: "cs", line: &["//"], block: C_BLOCK, long: NONE, quotes: "\"'", any_case: false,
        words: "abstract as async await base bool break case catch char class const continue decimal default delegate do double else enum event explicit extern false finally fixed float for foreach get if implicit in int interface internal is lock long namespace new null object operator out override params private protected public readonly record ref return sealed set short sizeof static string struct switch this throw true try typeof uint using var virtual void volatile where while yield" },
    Lang { endings: "swift", line: &["//"], block: C_BLOCK, long: &[("\"\"\"", "\"\"\"")], quotes: "\"", any_case: false,
        words: "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is lazy let nil open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while" },
    Lang { endings: "dart", line: &["//"], block: C_BLOCK, long: &[("\"\"\"", "\"\"\""), ("'''", "'''")], quotes: "\"'", any_case: false,
        words: "abstract as assert async await base break case catch class const continue covariant default deferred do dynamic else enum export extends extension external factory false final finally for get if implements import in interface is late library mixin new null on operator part required rethrow return sealed set static super switch sync this throw true try typedef var void when while with yield" },
    Lang { endings: "php", line: &["//", "#"], block: C_BLOCK, long: NONE, quotes: "\"'", any_case: true,
        words: "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while xor yield" },
    Lang { endings: "py pyi", line: &["#"], block: NONE, long: &[("\"\"\"", "\"\"\""), ("'''", "'''")], quotes: "\"'", any_case: false,
        words: "and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield" },
    Lang { endings: "rb rake gemspec", line: &["#"], block: &[("=begin", "=end")], long: NONE, quotes: "\"'", any_case: false,
        words: "alias and attr_accessor attr_reader begin break case class def defined do else elsif end ensure false for if in include module next nil not or private redo require require_relative rescue retry return self super then true undef unless until when while yield" },
    Lang { endings: "sh bash zsh fish", line: &["#"], block: NONE, long: NONE, quotes: "\"'", any_case: false,
        words: "break case continue do done echo elif else esac eval exec exit export fi for function if in local read readonly return set shift source then trap unset until while" },
    Lang { endings: "ps1 psm1", line: &["#"], block: &[("<#", "#>")], long: NONE, quotes: "\"'", any_case: true,
        words: "begin break catch class continue data do dynamicparam else elseif end exit filter finally for foreach from function if in param process return switch throw trap try until using while" },
    Lang { endings: "lua", line: &["--"], block: &[("--[[", "]]")], long: &[("[[", "]]")], quotes: "\"'", any_case: false,
        words: "and break do else elseif end false for function goto if in local nil not or repeat return then true until while" },
    Lang { endings: "sql", line: &["--"], block: C_BLOCK, long: NONE, quotes: "\"'", any_case: true,
        words: "add all alter and as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end exists false foreign from full function group having if in index inner insert into is join key left like limit not null offset on or order outer primary references replace returning right rollback select set table then transaction trigger true union unique update values view when where with" },
    Lang { endings: "css scss sass less", line: &["//"], block: C_BLOCK, long: NONE, quotes: "\"'", any_case: false,
        words: "charset container font-face import important include keyframes layer media mixin supports use" },
    Lang { endings: "html htm xml svg xhtml plist xaml", line: &[], block: &[("<!--", "-->")], long: NONE, quotes: "\"", any_case: false, words: "" },
    Lang { endings: "json jsonc json5", line: &["//"], block: C_BLOCK, long: NONE, quotes: "\"", any_case: false, words: "false null true" },
    Lang { endings: "yaml yml toml ini conf cfg properties env editorconfig gitconfig gitignore dockerignore", line: &["#", ";"], block: NONE, long: &[("\"\"\"", "\"\"\"")], quotes: "\"'", any_case: false, words: "false no null off on true yes" },
    Lang { endings: "dockerfile", line: &["#"], block: NONE, long: NONE, quotes: "\"'", any_case: true,
        words: "add arg cmd copy entrypoint env expose from healthcheck label onbuild run shell stopsignal user volume workdir" },
    Lang { endings: "makefile mk cmake", line: &["#"], block: NONE, long: NONE, quotes: "\"'", any_case: true, words: "define else endef endif endforeach endfunction export foreach function if ifdef ifeq ifndef ifneq include set" },
    Lang { endings: "ex exs", line: &["#"], block: NONE, long: &[("\"\"\"", "\"\"\"")], quotes: "\"'", any_case: false,
        words: "after alias and case catch cond def defimpl defmacro defmodule defp defprotocol defstruct do else end false fn for if import in nil not or quote raise receive require rescue try true unless unquote use when with" },
    Lang { endings: "hs elm", line: &["--"], block: &[("{-", "-}")], long: NONE, quotes: "\"", any_case: false,
        words: "as case class data deriving do else exposing hiding if import in infix instance let module newtype of port qualified then type where" },
    Lang { endings: "r jl", line: &["#"], block: NONE, long: &[("\"\"\"", "\"\"\"")], quotes: "\"'", any_case: false,
        words: "break do else elseif end export FALSE false for function global if import in let library local macro module mutable next NULL quote repeat return struct TRUE true try using while" },
    Lang { endings: "zig", line: &["//"], block: NONE, long: NONE, quotes: "\"", any_case: false,
        words: "and break catch comptime const continue defer else enum errdefer error export extern false fn for if inline null or orelse packed pub return struct switch test true try undefined union unreachable usingnamespace var while" },
];

impl Lang {
    /// Picks a language by file name.
    pub fn of(path: &str) -> Option<&'static Lang> {
        let name = path.rsplit('/').next()?.to_lowercase();
        let ending = name.rsplit('.').next()?;
        LANGS.iter().find(|l| l.endings.split(' ').any(|e| e == ending))
    }

    fn knows(&'static self, word: &str) -> bool {
        static SETS: OnceLock<Vec<HashSet<&'static str>>> = OnceLock::new();
        let sets = SETS.get_or_init(|| LANGS.iter().map(|l| l.words.split(' ').filter(|w| !w.is_empty()).collect()).collect());
        let at = LANGS.iter().position(|l| std::ptr::eq(l, self)).unwrap_or(0);
        if self.any_case {
            sets[at].contains(word.to_lowercase().as_str())
        } else {
            sets[at].contains(word)
        }
    }

    /// Reads one line and moves `state` on to the next.
    pub fn read(&'static self, line: &str, state: &mut State) -> Vec<(usize, Kind)> {
        let mut out: Vec<(usize, Kind)> = Vec::new();
        let mut push = |len: usize, kind: Kind| match out.last_mut() {
            _ if len == 0 => {}
            Some((l, k)) if *k == kind => *l += len,
            _ => out.push((len, kind)),
        };
        let mut i = 0;
        while i < line.len() {
            let rest = &line[i..];
            let (long, closer) = match *state {
                State::Block(n) => (Kind::Comment, Some(self.block[n as usize].1)),
                State::Long(n) => (Kind::Text, Some(self.long[n as usize].1)),
                State::Code => (Kind::Plain, None),
            };
            if let Some(closer) = closer {
                let len = match rest.find(closer) {
                    Some(at) => {
                        *state = State::Code;
                        at + closer.len()
                    }
                    None => rest.len(),
                };
                push(len, long);
                i += len;
                continue;
            }
            let c = rest.chars().next().expect("not at the end");
            let after_word = line[..i].chars().next_back().is_some_and(|p| p.is_alphanumeric() || p == '_');
            if let Some(n) = self.block.iter().position(|(open, _)| rest.starts_with(open)) {
                let open = self.block[n].0.len();
                push(open, Kind::Comment);
                (i, *state) = (i + open, State::Block(n as u8));
            } else if self.line.iter().any(|o| rest.starts_with(o) && (*o != "#" && *o != ";" || !after_word && !line[..i].ends_with(['$', '{', '\\', '&']))) {
                push(rest.len(), Kind::Comment);
                break;
            } else if let Some(n) = self.long.iter().position(|(open, _)| rest.starts_with(open)) {
                let open = self.long[n].0.len();
                push(open, Kind::Text);
                (i, *state) = (i + open, State::Long(n as u8));
            } else if self.quotes.contains(c) && !(c == '\'' && after_word) {
                // a quote that never closes on its line is an apostrophe or a typo, not a string
                let len = closing(rest, c);
                push(len.unwrap_or(1), if len.is_some() { Kind::Text } else { Kind::Plain });
                i += len.unwrap_or(1);
            } else if c.is_ascii_digit() && !after_word {
                let len = rest.find(|c: char| !(c.is_ascii_alphanumeric() || c == '_' || c == '.')).unwrap_or(rest.len());
                let len = rest[..len].trim_end_matches('.').len();
                push(len, Kind::Number);
                i += len;
            } else if c.is_alphabetic() || c == '_' {
                let len = rest.find(|c: char| !(c.is_alphanumeric() || c == '_')).unwrap_or(rest.len());
                // `.default` is a name, `default` a keyword
                let named = line[..i].ends_with('.') && !line[..i].ends_with("..");
                push(len, if !named && self.knows(&rest[..len]) { Kind::Word } else { Kind::Plain });
                i += len;
            } else {
                push(c.len_utf8(), Kind::Plain);
                i += c.len_utf8();
            }
        }
        out
    }
}

/// Length of a string that starts with `quote`, both quotes included.
fn closing(text: &str, quote: char) -> Option<usize> {
    let mut escaped = false;
    for (i, c) in text.char_indices().skip(1) {
        if escaped {
            escaped = false;
        } else if c == '\\' {
            escaped = true;
        } else if c == quote {
            return Some(i + c.len_utf8());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(path: &str, lines: &[&str]) -> Vec<Vec<(String, Kind)>> {
        let lang = Lang::of(path).unwrap();
        let mut state = State::Code;
        lines
            .iter()
            .map(|l| {
                let mut at = 0;
                lang.read(l, &mut state)
                    .into_iter()
                    .map(|(n, k)| {
                        at += n;
                        (l[at - n..at].to_string(), k)
                    })
                    .filter(|(_, k)| *k != Kind::Plain)
                    .collect()
            })
            .collect()
    }

    fn pair(s: &str, k: Kind) -> (String, Kind) {
        (s.to_string(), k)
    }

    #[test]
    fn typescript() {
        let got = read("a.ts", &["const LEAD = settings.lead ?? 30; // minutes", "import { x } from \"../time\";"]);
        assert_eq!(got[0], [pair("const", Kind::Word), pair("30", Kind::Number), pair("// minutes", Kind::Comment)]);
        assert_eq!(got[1], [pair("import", Kind::Word), pair("from", Kind::Word), pair("\"../time\"", Kind::Text)]);
    }

    #[test]
    fn comments_and_strings_run_over_lines() {
        let got = read("a.js", &["let a = `one", "two`; /* three", "four */ return 1"]);
        assert_eq!(got[1], [pair("two`", Kind::Text), pair("/* three", Kind::Comment)]);
        assert_eq!(got[2], [pair("four */", Kind::Comment), pair("return", Kind::Word), pair("1", Kind::Number)]);
    }

    #[test]
    fn apostrophes_and_lifetimes_are_not_strings() {
        assert_eq!(read("a.tsx", &["<p>Don't stop</p>"])[0], []);
        assert_eq!(read("a.rs", &["fn a<'a>(x: &'a str)"])[0], [pair("fn", Kind::Word)]);
        assert_eq!(read("a.sh", &["echo ${#list} # count"])[0], [pair("echo", Kind::Word), pair("# count", Kind::Comment)]);
    }

    #[test]
    fn lengths_add_up_even_with_wide_letters() {
        let line = "const ā = \"maré baixa\"; // 🦆 ok";
        let mut state = State::Code;
        assert_eq!(Lang::of("x.ts").unwrap().read(line, &mut state).iter().map(|s| s.0).sum::<usize>(), line.len());
    }

    #[test]
    fn unknown_files_stay_plain() {
        assert!(Lang::of("notes.txt").is_none());
        assert!(Lang::of("deploy/Dockerfile").is_some());
    }
}
