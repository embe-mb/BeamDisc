//! The text a DVD can carry about itself (the "text data" table of
//! VIDEO_TS.IFO): the disc's name, its titles' and their chapters'. Few discs
//! have it, and most of those name only the disc. What is used here is the
//! chapter names, where someone wrote real ones.
//!
//! Layout, offsets big-endian:
//!  - table: 12-byte name, u16, u16 number of languages, u32 last byte, then
//!    8 bytes per language: code (2), 0, character set, u32 where it starts;
//!  - language: u32 last byte, then 100 u16 offsets, where the entries of the
//!    disc (0) and of titles 1 to 99 start (0: none);
//!  - entry, 8 bytes: kind (1 disc, 2 title, 4 chapter, others are notes and
//!    the authoring program's own), 5 bytes, u16 where its text is, counted
//!    from the end of the offsets. A text ends with a tab. A title's entry is
//!    followed by its chapters', in order.

use std::collections::HashMap;

const TITLE: u8 = 2;
const CHAPTER: u8 = 4;
const OFFSETS: usize = 4;
const TEXTS: usize = OFFSETS + 200;
const LONGEST: usize = 120;

fn be16(b: &[u8], at: usize) -> Option<usize> {
    Some(u16::from_be_bytes(b.get(at..at + 2)?.try_into().ok()?) as usize)
}

fn be32(b: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?) as usize)
}

/// The chapter names in the text table at the start of `b`, by title number.
/// A chapter without a real name is an empty string; a title with none at all
/// is left out. English when the disc has it, else its first language.
pub fn chapter_names(b: &[u8]) -> HashMap<u32, Vec<String>> {
    let mut found = Vec::new();
    for i in 0..be16(b, 14).unwrap_or(0).min(16) {
        let e = 20 + i * 8;
        let (Some(code), Some(&set), Some(at)) = (b.get(e..e + 2), b.get(e + 3), be32(b, e + 4)) else { break };
        let names = b.get(at..).map(|unit| language(unit, set)).unwrap_or_default();
        if !names.is_empty() {
            found.push((code != b"en", names));
        }
    }
    found.sort_by_key(|f| f.0);
    found.into_iter().next().map(|f| f.1).unwrap_or_default()
}

fn language(unit: &[u8], set: u8) -> HashMap<u32, Vec<String>> {
    let starts: Vec<usize> = (0..100).map(|k| be16(unit, OFFSETS + k * 2).unwrap_or(0)).collect();
    let mut out = HashMap::new();
    for (n, &start) in starts.iter().enumerate().skip(1) {
        if start < TEXTS || unit.get(start) != Some(&TITLE) {
            continue;
        }
        let mut names = Vec::new();
        // The title's entries end where another title's start, or the texts.
        let mut end = starts.iter().copied().filter(|&s| s > start).min().unwrap_or(unit.len());
        let mut at = start;
        while at + 8 <= end.min(unit.len()) && names.len() < 999 {
            let text = be16(unit, at + 6).unwrap_or(0);
            if text > 0 && TEXTS + text > at {
                end = end.min(TEXTS + text);
            }
            match unit[at] {
                TITLE if at > start => break,
                CHAPTER => names.push(if text > 0 { read_text(unit, TEXTS + text, set) } else { String::new() }),
                _ => {}
            }
            at += 8;
        }
        while names.last().is_some_and(|s: &String| s.is_empty()) {
            names.pop();
        }
        // A stray word or two among numbers is a label, not a chapter list.
        if names.iter().filter(|s| !s.is_empty()).count() * 2 > names.len() {
            out.insert(n as u32, names);
        }
    }
    out
}

/// The text at `at`, or an empty string for one that says nothing a chapter
/// number doesn't ("Chapter 4"), is a file label ("intro_02"), or is in letters not known here.
fn read_text(unit: &[u8], at: usize, set: u8) -> String {
    let raw = unit.get(at..).unwrap_or(&[]);
    let raw = &raw[..raw.iter().position(|&c| c == 9 || c == 0).unwrap_or(raw.len())];
    // Character sets 1 (plain) and 0x11 (Latin-1) are one byte a letter. The
    // others are Unicode or Japanese: only plain letters are certain there.
    if raw.len() > LONGEST || !(matches!(set, 1 | 0x11) || raw.is_ascii()) {
        return String::new();
    }
    let s: String = raw.iter().map(|&c| c as char).filter(|c| !c.is_control()).collect();
    let s = s.trim();
    let word: String = s.chars().filter(|c| c.is_alphabetic()).collect::<String>().to_lowercase();
    let label = s.contains('_') && !s.contains(' ');
    if label || matches!(word.as_str(), "" | "chapter" | "ch" | "chap" | "chp") { String::new() } else { s.into() }
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// A table with one unit per language: (code, character set, for each
    /// title its entries as (kind, text)).
    pub fn table(langs: &[(&[u8; 2], u8, &[&[(u8, &[u8])]])]) -> Vec<u8> {
        let mut head = vec![0u8; 20];
        head[15] = langs.len() as u8;
        let (mut units, base) = (Vec::new(), 20 + langs.len() * 8);
        for (code, set, titles) in langs {
            head.extend_from_slice(&code[..]);
            head.extend_from_slice(&[0, *set]);
            head.extend_from_slice(&((base + units.len()) as u32).to_be_bytes());
            let count: usize = titles.iter().map(|t| t.len()).sum();
            let (mut offs, mut entries, mut texts) = (vec![0u8; TEXTS], Vec::new(), Vec::new());
            for (k, t) in titles.iter().enumerate() {
                offs[OFFSETS + (k + 1) * 2..][..2].copy_from_slice(&((TEXTS + 4 + entries.len()) as u16).to_be_bytes());
                for (kind, s) in t.iter() {
                    entries.extend_from_slice(&[*kind, 0, 0, 0, 0x30, 0]);
                    entries.extend_from_slice(&((4 + count * 8 + texts.len()) as u16).to_be_bytes());
                    texts.extend_from_slice(s);
                    texts.push(9);
                }
            }
            units.extend([offs, vec![0; 4], entries, texts].concat());
        }
        [head, units].concat()
    }

    #[test]
    fn names_go_to_their_titles_and_chapters() {
        let b = table(&[(b"en", 1, &[
            &[(2, b"Feature"), (4, b"The Start"), (0x2e, b"tag"), (4, b"Chapter 2"), (4, b"Caf\xe9"), (4, b"ch_04")],
            &[(2, b"Trailer"), (4, b"Chapter 1")],
            &[(2, b"Gallery"), (4, b"Drawings")],
            &[(2, b"Extra"), (4, b"intro_02"), (4, b"end")],
        ])]);
        let n = chapter_names(&b);
        assert_eq!(n[&1], ["The Start", "", "Café"]); // the note is no chapter
        assert_eq!(n.get(&2), None); // only numbers
        assert_eq!(n[&3], ["Drawings"]);
        assert_eq!(n.get(&4), None); // file labels
    }

    #[test]
    fn english_first_and_unknown_letters_left_out() {
        let ja: &[&[(u8, &[u8])]] = &[&[(2, b"x"), (4, b"\x83\x65"), (4, b"Plain"), (4, b"Words")]];
        let b = table(&[(b"ja", 0x12, ja), (b"en", 1, &[&[(2, b"x"), (4, b"One Fine Day")]])]);
        assert_eq!(chapter_names(&b)[&1], ["One Fine Day"]);
        assert_eq!(chapter_names(&table(&[(b"ja", 0x12, ja)]))[&1], ["", "Plain", "Words"]);
    }

    #[test]
    fn damaged_tables_dont_panic() {
        let b = table(&[(b"en", 1, &[&[(2, b"Feature"), (4, b"The Start"), (4, b"The End")]])]);
        for n in 0..b.len() {
            chapter_names(&b[..n]);
            for v in [0, 0x7f, 0xff] {
                let mut c = b.clone();
                c[n] = v;
                chapter_names(&c);
            }
        }
        chapter_names(&[0xff; 4096]);
    }
}
