//! What a Blu-ray says about itself, in the small XML files of BDMV/META:
//!
//!  - DL/bdmt_xxx.xml (xxx: a language): the disc's name, and which disc of
//!    how many it is;
//!  - TN/tnmt_xxx_nnnnn.xml: the names of playlist nnnnn's chapters. Few
//!    discs have them.
//!
//! Only element names are looked at (discs differ in their namespace
//! prefixes), and all of it is untrusted: sizes and counts are capped, and
//! nothing outside the file (entities, schemas) is ever followed.

use std::collections::HashMap;
use std::io;

use crate::discfs::DiscFs;

const MAX_XML: u64 = 256 << 10;
const MAX_FILES: usize = 64;
const MAX_NAME: usize = 200;
const MAX_CHAPTERS: usize = 999;

#[derive(Debug, Default, PartialEq)]
pub struct About {
    /// The disc's name, without "Blu-ray" and the like. Empty: none given.
    pub name: String,
    /// Which disc of how many, where there is more than one.
    pub set: Option<(u32, u32)>,
}

pub fn about(fs: &dyn DiscFs) -> io::Result<About> {
    let mut files = xml_files(fs, "DL", "bdmt_", 12)?;
    // English first: other languages' files often hold only a placeholder.
    files.sort_by_key(|n| (!n.to_ascii_lowercase().starts_with("bdmt_eng"), n.to_ascii_lowercase()));
    let mut out = About::default();
    for f in files {
        let Some(b) = fs.read(&["BDMV", "META", "DL", &f], MAX_XML).unwrap_or(None) else { continue };
        let a = parse_about(&text(&b));
        out.set = out.set.or(a.set);
        if !a.name.is_empty() {
            out.name = a.name;
            break;
        }
    }
    Ok(out)
}

/// The files of the pictures the disc gives for a player's own menu.
pub fn pictures(fs: &dyn DiscFs) -> io::Result<Vec<String>> {
    let mut out = Vec::new();
    for f in xml_files(fs, "DL", "bdmt_", 12)? {
        let Some(b) = fs.read(&["BDMV", "META", "DL", &f], MAX_XML).unwrap_or(None) else { continue };
        for tag in text(&b).split('<').filter(|t| t.split([' ', '>']).next().is_some_and(|n| n.rsplit(':').next() == Some("thumbnail"))) {
            let Some(v) = tag.split_once("href=").map(|t| t.1) else { continue };
            let Some(q) = v.chars().next().filter(|c| matches!(c, '"' | '\'')) else { continue };
            let Some(name) = v[1..].split(q).next().and_then(|n| n.rsplit('/').next()) else { continue };
            if !name.is_empty() && out.len() < 64 {
                out.push(plain(name));
            }
        }
    }
    Ok(out)
}

/// The chapters' names, by playlist.
pub fn chapter_names(fs: &dyn DiscFs) -> io::Result<HashMap<u32, Vec<String>>> {
    let mut files = xml_files(fs, "TN", "tnmt_", 18)?;
    files.sort_by_key(|n| (!n.to_ascii_lowercase().starts_with("tnmt_eng"), n.to_ascii_lowercase()));
    let mut out = HashMap::new();
    for f in files {
        let Some(n) = f.get(9..14).and_then(|n| n.parse::<u32>().ok()) else { continue };
        if out.contains_key(&n) {
            continue;
        }
        let Some(b) = fs.read(&["BDMV", "META", "TN", &f], MAX_XML).unwrap_or(None) else { continue };
        let names = parse_chapters(&text(&b));
        if !names.is_empty() {
            out.insert(n, names);
        }
    }
    Ok(out)
}

fn xml_files(fs: &dyn DiscFs, dir: &str, start: &str, len: usize) -> io::Result<Vec<String>> {
    Ok(fs.list(&["BDMV", "META", dir])?.unwrap_or_default().into_iter()
        .filter(|e| !e.is_dir && e.name.len() == len && e.name.is_ascii())
        .map(|e| e.name)
        .filter(|n| {
            let l = n.to_ascii_lowercase();
            l.starts_with(start) && l.ends_with(".xml")
        })
        .take(MAX_FILES).collect())
}

/// UTF-8, or UTF-16 where a byte order mark says so.
fn text(b: &[u8]) -> String {
    let wide = |b: &[u8], f: fn([u8; 2]) -> u16| {
        String::from_utf16_lossy(&b.chunks_exact(2).map(|c| f([c[0], c[1]])).collect::<Vec<_>>())
    };
    match b {
        [0xFF, 0xFE, r @ ..] => wide(r, u16::from_le_bytes),
        [0xFE, 0xFF, r @ ..] => wide(r, u16::from_be_bytes),
        [0xEF, 0xBB, 0xBF, r @ ..] => String::from_utf8_lossy(r).into_owned(),
        _ => String::from_utf8_lossy(b).into_owned(),
    }
}

/// Every element with text straight inside it: (its parent, its own name,
/// the text), without namespace prefixes.
fn elements(x: &str) -> Vec<(String, String, String)> {
    let mut out = Vec::new();
    let mut open: Vec<String> = Vec::new();
    let mut rest = x;
    while let Some(at) = rest.find('<') {
        rest = &rest[at..];
        // Comments may hold tags of their own.
        if let Some(r) = rest.strip_prefix("<!--") {
            let Some(e) = r.find("-->") else { break };
            rest = &r[e + 3..];
            continue;
        }
        let Some(end) = rest.find('>') else { break };
        let tag = &rest[1..end];
        rest = &rest[end + 1..];
        if tag.starts_with(['?', '!']) {
            continue;
        }
        if tag.starts_with('/') {
            open.pop();
            continue;
        }
        if tag.ends_with('/') {
            continue;
        }
        let full = tag.split_whitespace().next().unwrap_or("");
        let name = full.rsplit(':').next().unwrap_or("").to_string();
        if open.len() >= 32 || out.len() >= 4096 {
            break;
        }
        let inside = &rest[..rest.find('<').unwrap_or(rest.len())];
        if !inside.trim().is_empty() {
            out.push((open.last().cloned().unwrap_or_default(), name.clone(), plain(inside)));
        }
        open.push(name);
    }
    out
}

/// Text with XML's five named characters and numbered ones put back, runs
/// of space made one, and nothing unprintable.
fn plain(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    while let Some(at) = rest.find('&') {
        out += &rest[..at];
        rest = &rest[at..];
        let Some(end) = rest.char_indices().take(12).find(|c| c.1 == ';').map(|c| c.0) else {
            out.push('&');
            rest = &rest[1..];
            continue;
        };
        let known = match &rest[1..end] {
            "amp" => Some('&'), "lt" => Some('<'), "gt" => Some('>'), "quot" => Some('"'), "apos" => Some('\''),
            n => n.strip_prefix("#x").map(|h| u32::from_str_radix(h, 16).ok())
                .or_else(|| n.strip_prefix('#').map(|d| d.parse().ok())).flatten().and_then(char::from_u32),
        };
        match known {
            Some(c) => out.push(c),
            None => out += &rest[..=end],
        }
        rest = &rest[end + 1..];
    }
    out += rest;
    let out: String = out.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    out.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(MAX_NAME).collect()
}

fn parse_about(x: &str) -> About {
    let all = elements(x);
    let get = |parent: &str, name: &str| all.iter().filter(|e| e.0 == parent && e.1 == name).map(|e| e.2.as_str()).next();
    let number = |n| get("title", n).and_then(|v| v.parse::<u32>().ok());
    // On some discs only the table of contents has the title.
    let name = [get("title", "name"), get("tableOfContents", "titleName")].into_iter().flatten()
        .map(clean).find(|n| !n.is_empty()).unwrap_or_default();
    let set = match (number("setNumber"), number("numSets")) {
        (Some(n), Some(of)) if of > 1 && of < 1000 && (1..=of).contains(&n) => Some((n, of)),
        _ => None,
    };
    About { name, set }
}

fn parse_chapters(x: &str) -> Vec<String> {
    let v: Vec<String> = elements(x).into_iter().filter(|e| e.0 == "chapters" && e.1 == "name").map(|e| e.2).take(MAX_CHAPTERS).collect();
    // "Chapter 1", "01": numbers aren't names.
    let real = |n: &String| {
        let l = n.to_lowercase();
        let l = l.strip_prefix("chapter").unwrap_or(&l);
        l.chars().any(|c| c.is_alphabetic())
    };
    if v.iter().any(real) { v } else { Vec::new() }
}

/// A disc's name without what kind of disc it is ("Film - Blu-ray™"). Empty
/// if that was all of it: many discs' files were never filled in.
fn clean(s: &str) -> String {
    const KINDS: [&str; 9] = ["blu-ray disc", "blu-ray 3d", "blu-ray", "bluray", "ultra hd", "4k", "uhd", "bd-rom", "bd"];
    const EDGE: [char; 12] = [' ', '-', '–', '—', ':', ',', '|', '™', '®', '(', '[', '/'];
    let mut t = s.trim();
    loop {
        // A closing bracket goes only with the kind of disc inside it.
        let bare = t.trim_end_matches(['™', '®', ')', ']', ' ']);
        let cut = KINDS.iter().find_map(|k| {
            let at = bare.len().checked_sub(k.len())?;
            let end = bare.get(at..)?;
            let alone = bare[..at].chars().last().is_none_or(|c| EDGE.contains(&c));
            (end.eq_ignore_ascii_case(k) && alone).then_some(at)
        });
        match cut {
            Some(at) => t = bare[..at].trim_end_matches(EDGE),
            None => break,
        }
    }
    let l = t.to_lowercase();
    if matches!(l.as_str(), "title" | "untitled" | "disc" | "disc title" | "disc name" | "no title" | "movie" | "main") || !t.chars().any(char::is_alphanumeric) {
        return String::new();
    }
    t.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    const XML: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<disclib xmlns="urn:BDA:bdmv;disclib"><di:discinfo xmlns:di="urn:BDA:bdmv;discinfo">
 <!-- <di:title><di:name>Not this</di:name></di:title> -->
 <di:title><di:name>One &amp; Two: The &#xC9;nd - Blu-ray™</di:name><di:numSets>3</di:numSets><di:setNumber>2</di:setNumber></di:title>
 <di:description><di:tableOfContents><di:titleName titleNumber="1">Other</di:titleName></di:tableOfContents><di:thumbnail href="a.jpg" /></di:description>
</di:discinfo></disclib>"#;

    #[test]
    fn disc_name() {
        assert_eq!(parse_about(XML), About { name: "One & Two: The Énd".into(), set: Some((2, 3)) });
        // Any prefix, or none; UTF-16.
        let x = XML.replace("di:", "").replace("One", "Ōne");
        let mut b = vec![0xFF, 0xFE];
        b.extend(x.encode_utf16().flat_map(u16::to_le_bytes));
        assert_eq!(parse_about(&text(&b)).name, "Ōne & Two: The Énd");
        // A placeholder, but the table of contents has it.
        assert_eq!(parse_about(&XML.replace("One &amp; Two: The &#xC9;nd - ", "")).name, "Other");
        // One disc isn't a set.
        assert_eq!(parse_about(&XML.replace(">3<", ">1<").replace(">2<", ">1<")).set, None);
    }

    #[test]
    fn names_without_the_format() {
        for (from, to) in [
            ("Some Film", "Some Film"), ("Some Film (Blu-ray)", "Some Film"), ("Some Film - 4K Ultra HD Blu-ray Disc", "Some Film"),
            ("Some Film (Extended)", "Some Film (Extended)"), ("Blu-ray", ""), ("Blu-ray™ Disc", "Blu-ray™ Disc"),
            ("Title", ""), ("ABCBD", "ABCBD"), ("", ""), ("映画 Blu-ray", "映画"), ("300", "300"),
        ] {
            assert_eq!(clean(from), to, "{from}");
        }
    }

    #[test]
    fn chapters() {
        let x = "<d><chapters><name>Dawn</name><name>Chapter 2</name></chapters></d>";
        assert_eq!(parse_chapters(x), ["Dawn", "Chapter 2"]);
        assert!(parse_chapters("<d><chapters><name>Chapter 1</name><name>02</name></chapters></d>").is_empty());
    }

    #[test]
    fn broken_files_dont_panic() {
        for n in 0..XML.len() {
            parse_about(&String::from_utf8_lossy(&XML.as_bytes()[..n]));
            parse_about(&String::from_utf8_lossy(&XML.as_bytes()[n..]));
        }
        for s in ["<", "&", "<a>&#x110000;&;&#;é&éééééééé;", "</></><a/><><b>x", "<!--", "<a><b"] {
            parse_about(s);
            parse_chapters(s);
            clean(s);
        }
        elements(&"<a>x".repeat(10000));
    }
}
