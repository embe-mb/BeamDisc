//! HD DVD-Video: its titles from the disc's playlist, and each title as one
//! stream a player can open.
//!
//! An HD DVD keeps its video in HVDVD_TS and what drives it in ADV_OBJ:
//!
//!  - ADV_OBJ/VPLSTnnn.XPL, the playlist, is XML: the titles, the clips each
//!    plays and when, its chapters, and its tracks with their languages.
//!  - HVDVD_TS/*.EVO are the clips: MPEG program streams in packs of 2048
//!    bytes, like a DVD's, with further kinds of video and sound.
//!  - HVDVD_TS/*.MAP has a clip's time map: for each group of pictures how
//!    many packs it has (the low 13 bits) and how long it lasts, in fields
//!    (the 8 bits above). A map starts with "HDDVD_TMAP"; where its entries
//!    are and how many there are is at 0x180.
//!  - HVDVD_TS/*.VTI ("ADVANCED-VTS") lists every clip with the time stamps
//!    it starts and ends at, and its packs. The block its table starts at is
//!    at 0xBC.
//!
//! A long film is two clips, one on each layer of the disc, and each may
//! start its clock again. [`Source`] hands a title out as one stream whose
//! clock runs on.
//!
//! The playlist's times count 60 to a second but stand for the fields of
//! 59.94 Hz video, so they last 1001/1000 as long as they say.
//!
//! The first discs could do without a playlist, and have menus like a DVD's in
//! tables whose layout isn't public ("Standard Content"). Their films can
//! still be played: [`HdDvd::from_clips`].
//!
//! Everything on the disc is untrusted: sizes, counts and nesting are
//! bounded, and what doesn't add up leaves a title out.

use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use crate::discfs::DiscFs;
use crate::http::RangeSource;
use crate::structure::{be16, be32};

pub const PACK: usize = 2048;
const MAX_XPL: u64 = 4 << 20;
const MAX_TABLE: u64 = 8 << 20;
const MAX_PLAYLISTS: usize = 32;
const MAX_NODES: usize = 100_000;
const MAX_DEPTH: usize = 64;
const MAX_TITLES: usize = 1000;
const MAX_CLIPS: usize = 1000;
const MAX_TRACKS: usize = 64;
const MAX_CHAPTERS: usize = 1000;
const MAX_OBJECTS: usize = 4000;
/// The time stamps' clock, and where it wraps round.
const HZ: f64 = 90000.0;
const CLOCK: u64 = (1 << 33) - 1;
/// The time stamp a title starts at, so no clock before it is negative.
const START: u64 = 90000;
/// Clips this close to following on from each other do.
const JOIN: f64 = 0.05;

// ---- XML ---------------------------------------------------------------------

/// An element: its name without a prefix, its attributes, what's in it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Node {
    pub name: String,
    pub attrs: Vec<(String, String)>,
    pub children: Vec<Node>,
}

impl Node {
    pub fn get(&self, name: &str) -> Option<&str> {
        self.attrs.iter().find(|(n, _)| n == name).map(|(_, v)| v.as_str())
    }
    fn all<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Node> {
        self.children.iter().filter(move |c| c.name == name)
    }
    fn first(&self, name: &str) -> Option<&Node> {
        self.children.iter().find(|c| c.name == name)
    }
}

/// Text as UTF-8, from a file in that or UTF-16 with its mark in front.
fn text(b: &[u8]) -> String {
    let wide = |b: &[u8], f: fn([u8; 2]) -> u16| {
        String::from_utf16_lossy(&b.chunks_exact(2).map(|c| f([c[0], c[1]])).collect::<Vec<_>>())
    };
    match b {
        [0xFF, 0xFE, r @ ..] => wide(r, u16::from_le_bytes),
        [0xFE, 0xFF, r @ ..] => wide(r, u16::from_be_bytes),
        _ => String::from_utf8_lossy(b).into_owned(),
    }
}

fn unescape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let end = rest.char_indices().take(12).find(|(_, c)| *c == ';').map(|(i, _)| i);
        let c = end.and_then(|e| match &rest[1..e] {
            "amp" => Some('&'), "lt" => Some('<'), "gt" => Some('>'), "quot" => Some('"'), "apos" => Some('\''),
            n => n.strip_prefix("#x").and_then(|h| u32::from_str_radix(h, 16).ok())
                .or_else(|| n.strip_prefix('#')?.parse().ok()).and_then(char::from_u32),
        });
        match (c, end) {
            (Some(c), Some(e)) => { out.push(c); rest = &rest[e + 1..]; }
            _ => { out.push('&'); rest = &rest[1..]; }
        }
    }
    out + rest
}

/// The document's root element. Text between elements isn't kept: a
/// playlist has none. Lenient about what an old player would have been too.
pub fn xml(s: &str) -> Option<Node> {
    let mut open: Vec<Node> = vec![Node::default()];
    let mut rest = s;
    let mut count = 0;
    while let Some(i) = rest.find('<') {
        rest = &rest[i..];
        if let Some(r) = rest.strip_prefix("<!--") {
            rest = &r[r.find("-->")? + 3..];
        } else if rest.starts_with("<?") || rest.starts_with("<!") {
            rest = &rest[rest.find('>')? + 1..];
        } else if rest.starts_with("</") {
            rest = &rest[rest.find('>')? + 1..];
            if open.len() < 2 {
                return None;
            }
            let done = open.pop()?;
            open.last_mut()?.children.push(done);
        } else {
            count += 1;
            if count > MAX_NODES || open.len() > MAX_DEPTH {
                return None;
            }
            rest = &rest[1..];
            let bare = |n: &str| n.rsplit(':').next().unwrap_or(n).to_string();
            let end = rest.find(|c: char| c.is_whitespace() || c == '/' || c == '>')?;
            let mut node = Node { name: bare(&rest[..end]), ..Default::default() };
            rest = &rest[end..];
            let closed = loop {
                rest = rest.trim_start();
                if let Some(r) = rest.strip_prefix("/>") {
                    rest = r;
                    break true;
                }
                if let Some(r) = rest.strip_prefix('>') {
                    rest = r;
                    break false;
                }
                let eq = rest.find('=')?;
                let name = rest[..eq].trim();
                let value = rest[eq + 1..].trim_start();
                let quote = value.chars().next().filter(|c| *c == '"' || *c == '\'')?;
                let end = value[1..].find(quote)? + 1;
                if name.is_empty() || name.contains(['<', '>']) || node.attrs.len() > 64 {
                    return None;
                }
                node.attrs.push((name.to_string(), unescape(&value[1..end])));
                rest = &value[end + 1..];
            };
            if closed {
                open.last_mut()?.children.push(node);
            } else {
                open.push(node);
            }
        }
    }
    (open.len() == 1).then(|| open.pop()?.children.into_iter().next())?
}

// ---- the tables --------------------------------------------------------------

/// A clip's line in the .VTI.
#[derive(Clone, Copy, Debug, PartialEq)]
struct ClipInfo {
    /// Its first and last time stamp.
    start: u64,
    end: u64,
    packs: u64,
}

/// The clips a .VTI lists, by name in capitals ("FEATURE_1.EVO").
fn read_vti(b: &[u8]) -> Option<HashMap<String, ClipInfo>> {
    if !b.starts_with(b"ADVANCED-VTS") {
        return None;
    }
    let table = b.get((be32(b, 0xBC)? as usize).checked_mul(PACK)?..)?;
    let count = (be32(table, 0)? as usize).min(4096);
    let mut out = HashMap::new();
    for i in 0..count {
        let Some(r) = be32(table, 8 + 4 * i).and_then(|o| table.get(o as usize..)) else { break };
        let Some(name) = r.get(2..0x101) else { break };
        let name = &name[..name.iter().position(|c| *c == 0).unwrap_or(name.len())];
        let (Some(start), Some(end), Some(packs)) = (be32(r, 0x10A), be32(r, 0x10E), be32(r, 0x112)) else { break };
        if let (Ok(name), true) = (std::str::from_utf8(name), start < end) {
            out.insert(name.to_ascii_uppercase(), ClipInfo { start: start as u64, end: end as u64, packs: packs as u64 });
        }
    }
    Some(out)
}

/// A clip's time map: for each group of pictures its packs and its fields.
fn read_map(b: &[u8]) -> Option<Vec<(u32, u32)>> {
    if !b.starts_with(b"HDDVD_TMAP") {
        return None;
    }
    let (at, count) = (be32(b, 0x180)? as usize, be16(b, 0x186)? as usize);
    let list = b.get(at..at.checked_add(count * 4)?)?;
    Some(list.chunks_exact(4).map(|c| {
        let v = u32::from_be_bytes([c[0], c[1], c[2], c[3]]);
        (v & 0x1FFF, v >> 13 & 0xFF)
    }).collect())
}

// ---- the disc ----------------------------------------------------------------

/// Where a clip's bytes are: a file, and the stretches of it in order.
#[derive(Clone, Debug)]
struct Place {
    file: PathBuf,
    /// (first byte in the file, how many)
    runs: Vec<(u64, u64)>,
    size: u64,
}

/// Part of a clip as a title plays it.
#[derive(Clone, Debug)]
struct Span {
    clip: usize,
    /// First pack in the clip, how many, and the first in the title.
    from: u64,
    packs: u64,
    at: u64,
    /// What to add to its clock (modulo 2^33).
    by: u64,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Sound {
    /// "ac3", "eac3", "dts", "lpcm" or "truehd".
    pub codec: &'static str,
    pub lang: String,
    /// What it's for, numbered as on a DVD (3: commentary).
    pub purpose: u8,
    /// The number of its stream.
    pub id: u16,
    pub description: String,
}

#[derive(Clone, Debug)]
pub struct Title {
    pub n: u32,
    pub id: String,
    pub seconds: f64,
    pub chapters: Vec<(f64, String)>,
    /// "AVC", "VC-1" or "MPEG-2".
    pub video: String,
    pub audio: Vec<Sound>,
    pub subs: Vec<Sound>,
    /// It has a small second picture.
    pub pip: bool,
    spans: Vec<Span>,
}

impl Title {
    pub fn packs(&self) -> u64 {
        self.spans.last().map_or(0, |s| s.at + s.packs)
    }
    /// Plays the same video as another title.
    fn same_film(&self, o: &Title) -> bool {
        self.spans.len() == o.spans.len() && self.spans.iter().zip(&o.spans).all(|(a, b)| (a.clip, a.from, a.packs) == (b.clip, b.from, b.packs))
    }
}

#[derive(Debug)]
pub struct HdDvd {
    pub titles: Vec<Title>,
    /// Titles with another's video: (its number, that one's).
    pub same: Vec<(u32, u32)>,
    /// The disc's name for itself, or empty.
    pub name: String,
    /// What plays before anything else, if the disc has such a title.
    pub first: Option<Title>,
    /// The file these came from.
    pub playlist: String,
    clips: Vec<Place>,
    /// The files in ADV_OBJ: what the menus are made of.
    objects: Vec<(String, Place)>,
    stamps: Vec<(PathBuf, u64, Option<SystemTime>)>,
}

/// The number of seconds in a time like 01:02:03:45, counted at `base` to a second.
fn seconds(s: &str, base: f64) -> Option<f64> {
    let p: Vec<u32> = s.trim().split(':').map(|x| x.parse().ok()).collect::<Option<_>>()?;
    let (h, m, sec, f) = match p[..] { [h, m, s, f] => (h, m, s, f), [m, s, f] => (0, m, s, f), _ => return None };
    if h > 99 || m > 59 || sec > 59 || f as f64 >= base {
        return None;
    }
    let t = (h * 3600 + m * 60 + sec) as f64 + f as f64 / base;
    Some(if base % 25.0 == 0.0 { t } else { t * 1.001 })
}

impl HdDvd {
    /// Read a disc: an image, or a folder with HVDVD_TS in it.
    pub fn open(path: &Path, is_iso: bool) -> io::Result<HdDvd> {
        let fs = crate::discfs::open(path, is_iso)?;
        Self::read(fs.as_ref(), path)?.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "not an HD DVD with a playlist"))
    }

    fn read(fs: &dyn DiscFs, image: &Path) -> io::Result<Option<HdDvd>> {
        let Some(files) = fs.list(&["HVDVD_TS"])? else { return Ok(None) };
        let mut known = HashMap::new();
        for e in files.iter().filter(|e| e.name.to_ascii_uppercase().ends_with(".VTI")).take(8) {
            let bup = format!("{}BUP", &e.name[..e.name.len() - 3]);
            for name in [&e.name, &bup] {
                if let Some(v) = fs.read(&["HVDVD_TS", name], MAX_TABLE).ok().flatten().and_then(|b| read_vti(&b)) {
                    known.extend(v);
                    break;
                }
            }
        }
        let mut lists: Vec<String> = fs.list(&["ADV_OBJ"])?.unwrap_or_default().into_iter().map(|e| e.name)
            .filter(|n| { let u = n.to_ascii_uppercase(); u.len() == 12 && u.starts_with("VPLST") && u.ends_with(".XPL") }).collect();
        lists.sort();
        // A disc may have one playlist to start with and one for the film:
        // the one with the longest title is the one people came for.
        let mut best: Option<HdDvd> = None;
        for name in lists.iter().take(MAX_PLAYLISTS) {
            let Some(b) = fs.read(&["ADV_OBJ", name], MAX_XPL).ok().flatten() else { continue };
            let s = text(&b);
            // (Protected discs put a header in front.)
            let Some(root) = s.find("<?xml").or_else(|| s.find("<Playlist")).and_then(|i| xml(&s[i..])) else { continue };
            if root.name != "Playlist" {
                continue;
            }
            let d = Self::from_playlist(&root, fs, image, &files, &known);
            let longest = |d: &HdDvd| d.titles.iter().fold(0.0, |m: f64, t| m.max(t.seconds));
            if best.as_ref().is_none_or(|b| longest(&d) > longest(b)) {
                best = Some(HdDvd { playlist: name.clone(), ..d });
            }
        }
        if lists.is_empty() {
            best = Some(Self::from_clips(fs, image, &files));
        }
        let Some(mut d) = best.filter(|d| !d.titles.is_empty()) else { return Ok(None) };
        for e in fs.list(&["ADV_OBJ"])?.unwrap_or_default().into_iter().filter(|e| !e.is_dir).take(MAX_OBJECTS) {
            if let Some((file, runs)) = fs.place(&["ADV_OBJ", &e.name]).ok().flatten() {
                let size = runs.iter().map(|r| r.1).sum();
                d.objects.push((e.name, Place { file: file.unwrap_or_else(|| image.to_path_buf()), runs, size }));
            }
        }
        let mut paths: Vec<&PathBuf> = d.clips.iter().chain(d.objects.iter().map(|o| &o.1)).map(|c| &c.file).collect();
        paths.sort();
        paths.dedup();
        d.stamps = paths.into_iter().map(|p| {
            let m = std::fs::metadata(p)?;
            Ok((p.clone(), m.len(), m.modified().ok()))
        }).collect::<io::Result<_>>()?;
        Ok(Some(d))
    }

    fn from_playlist(root: &Node, fs: &dyn DiscFs, image: &Path, files: &[crate::discfs::Entry], known: &HashMap<String, ClipInfo>) -> HdDvd {
        let mut d = HdDvd { titles: Vec::new(), same: Vec::new(), name: root.get("displayName").unwrap_or("").trim().to_string(), first: None, playlist: String::new(), clips: Vec::new(), objects: Vec::new(), stamps: Vec::new() };
        let Some(set) = root.first("TitleSet") else { return d };
        let base = set.get("timeBase").and_then(|b| b.trim_end_matches("fps").parse::<f64>().ok())
            .filter(|b| (1.0..=120.0).contains(b)).unwrap_or(60.0);
        let codec = |kind: &str, n: Option<&str>| -> String {
            let list = root.first("MediaAttributeList");
            list.and_then(|l| l.all(kind).find(|a| a.get("index") == n)).and_then(|a| a.get("codec")).unwrap_or("").to_string()
        };
        let mut places: HashMap<String, Option<usize>> = HashMap::new();
        let first = set.first("FirstPlayTitle").into_iter().map(|t| (0, t));
        let titles = set.all("Title").take(MAX_TITLES).enumerate().map(|(i, t)| (t.get("titleNumber").and_then(|n| n.parse().ok()).filter(|n| *n > 0).unwrap_or(i as u32 + 1), t));
        for (n, t) in first.chain(titles) {
            if d.titles.iter().any(|t| t.n == n) || d.same.iter().any(|s| s.0 == n) {
                continue;
            }
            let time = |s: Option<&str>| s.and_then(|s| seconds(s, base));
            let mut title = Title {
                n, id: t.get("id").unwrap_or("").to_string(), seconds: 0.0, chapters: Vec::new(), video: String::new(),
                audio: Vec::new(), subs: Vec::new(), pip: false, spans: Vec::new(),
            };
            let mut whole = true;
            let mut last_end = None::<(f64, u64)>; // on the title's time line; as a stamp handed out
            for c in t.all("PrimaryAudioVideoClip").take(MAX_CLIPS) {
                let Some(stem) = c.get("src").and_then(|s| s.rsplit('/').next()).and_then(|f| f.rsplit_once('.')).map(|(s, _)| s) else { continue };
                let evo = format!("{stem}.EVO").to_ascii_uppercase();
                let clip = *places.entry(evo.clone()).or_insert_with(|| {
                    let f = files.iter().find(|f| !f.is_dir && f.name.to_ascii_uppercase() == evo)?;
                    let (file, runs) = fs.place(&["HVDVD_TS", &f.name]).ok()??;
                    let size: u64 = runs.iter().map(|r| r.1).sum();
                    if size < PACK as u64 {
                        return None;
                    }
                    d.clips.push(Place { file: file.unwrap_or_else(|| image.to_path_buf()), runs, size });
                    Some(d.clips.len() - 1)
                });
                let (Some(clip), Some(begin), Some(end)) = (clip, time(c.get("titleTimeBegin")), time(c.get("titleTimeEnd"))) else {
                    whole = false; // the disc doesn't have all of it
                    continue;
                };
                let packs = d.clips[clip].size / PACK as u64;
                let Some(info) = known.get(&evo).copied() else { whole = false; continue };
                if end <= begin {
                    continue;
                }
                let skip = time(c.get("clipTimeBegin")).unwrap_or(0.0);
                let long = (info.end - info.start) as f64 / HZ;
                // Its own part of the clip, by the groups of pictures in it.
                let (mut from, mut to, mut to_time) = (0, packs, info.end);
                if skip > JOIN || skip + end - begin < long - 0.5 {
                    let map = fs.read(&["HVDVD_TS", &format!("{stem}.MAP")], MAX_TABLE).ok().flatten().and_then(|b| read_map(&b)).unwrap_or_default();
                    let (mut at, mut fields) = (0u64, 0u64);
                    to = if map.is_empty() { packs } else { 0 };
                    for (p, f) in map {
                        let t = fields as f64 * 1.001 / 60.0;
                        if t <= skip + 0.001 {
                            from = at;
                        }
                        if t < skip + end - begin - 0.001 {
                            to = at + p as u64;
                            to_time = info.start + ((fields + f as u64) as f64 * 1.001 / 60.0 * HZ) as u64;
                        }
                        at += p as u64;
                        fields += f as u64;
                    }
                }
                let to = to.min(packs);
                if from >= to {
                    continue;
                }
                // The stamp its start gets: right after what came before it,
                // or by the playlist where that leaves a gap.
                let first = info.start + (skip * HZ).round() as u64;
                let starts_at = match last_end {
                    Some((e, stamp)) if (begin - e).abs() < JOIN => stamp,
                    _ => START + (begin * HZ).round() as u64,
                };
                let by = starts_at.wrapping_sub(first) & CLOCK;
                last_end = Some((end, starts_at + (((end - begin) * HZ).round() as u64).min(to_time.saturating_sub(first).max(1))));
                title.spans.push(Span { clip, from, packs: to - from, at: title.packs(), by });
                title.seconds = title.seconds.max(end);
                if title.spans.len() == 1 {
                    title.video = codec("VideoAttributeItem", c.first("Video").and_then(|v| v.get("mediaAttr")));
                    title.pip = c.first("SubVideo").is_some();
                    title.audio = c.all("Audio").take(MAX_TRACKS).filter_map(|a| {
                        let s = a.get("streamNumber").and_then(|n| n.parse::<u16>().ok()).filter(|n| (1..=8).contains(n))? - 1;
                        let (codec, base) = match codec("AudioAttributeItem", a.get("mediaAttr")).to_ascii_uppercase().as_str() {
                            "DD+" => ("eac3", 0xC0), "DTS" | "DTS-HD" => ("dts", 0x88), "LPCM" => ("lpcm", 0xA0),
                            "MLP" | "TRUEHD" => ("truehd", 0xB0), "DD" | "AC-3" => ("ac3", 0x80), _ => return None,
                        };
                        Some(track(t, "AudioTrack", a, codec, base + s))
                    }).collect();
                    title.subs = c.all("Subtitle").take(MAX_TRACKS).filter_map(|a| {
                        let s = a.get("streamNumber").and_then(|n| n.parse::<u16>().ok()).filter(|n| (1..=32).contains(n))? - 1;
                        Some(track(t, "SubtitleTrack", a, "dvdsub", 0x20 + s))
                    }).collect();
                }
            }
            if title.spans.is_empty() || !whole && title.seconds < 1.0 {
                continue;
            }
            title.chapters = t.first("ChapterList").into_iter().flat_map(|l| l.all("Chapter")).take(MAX_CHAPTERS)
                .filter_map(|c| Some((time(c.get("titleTimeBegin"))?, c.get("displayName").unwrap_or("").trim().to_string())))
                .filter(|c| c.0 < title.seconds).collect();
            title.chapters.sort_by(|a, b| a.0.total_cmp(&b.0));
            if n == 0 {
                d.first = Some(title);
                continue;
            }
            match d.titles.iter().find(|o| o.same_film(&title)).map(|o| o.n) {
                Some(o) => d.same.push((n, o)),
                None => d.titles.push(title),
            }
        }
        d
    }

    /// The films of a disc without a playlist: each clip is a title, or a few
    /// that are one film in parts (NAME_1, NAME_2). Their length and tracks are
    /// what the video itself shows; languages and chapters aren't known.
    fn from_clips(fs: &dyn DiscFs, image: &Path, files: &[crate::discfs::Entry]) -> HdDvd {
        const LOOK: u64 = 256; // packs
        let mut d = HdDvd { titles: Vec::new(), same: Vec::new(), name: String::new(), first: None, playlist: String::new(), clips: Vec::new(), objects: Vec::new(), stamps: Vec::new() };
        let mut names: Vec<&String> = files.iter().filter(|f| !f.is_dir && f.name.to_ascii_uppercase().ends_with(".EVO")).map(|f| &f.name).collect();
        names.sort();
        // (What a part's name begins with, and its number.)
        let part = |n: &str| n[..n.len() - 4].rsplit_once('_').and_then(|(a, b)| Some((a.to_ascii_uppercase(), b.parse::<u32>().ok()?)));
        let mut last: Option<(String, u32)> = None;
        for name in names.into_iter().take(MAX_CLIPS) {
            let Some((file, runs)) = fs.place(&["HVDVD_TS", name]).ok().flatten() else { continue };
            let size: u64 = runs.iter().map(|r| r.1).sum();
            let place = Place { file: file.unwrap_or_else(|| image.to_path_buf()), runs, size };
            let packs = size / PACK as u64;
            let Ok(f) = File::open(&place.file) else { continue };
            let read = |at: u64| {
                let mut b = vec![0; (LOOK.min(packs) as usize) * PACK];
                read_place(&f, &place, at.min(packs.saturating_sub(LOOK)) * PACK as u64, &mut b).is_ok().then_some(b).unwrap_or_default()
            };
            let start = read(0).chunks_exact(PACK).find_map(clock);
            let end = read(packs).chunks_exact(PACK).rev().find_map(clock);
            let (Some(start), Some(end)) = (start, end) else { continue };
            let long = (end.wrapping_sub(start) & CLOCK) as f64 / HZ;
            if !(0.2..43_200.0).contains(&long) {
                continue;
            }
            let (mut ids, mut video, mut pip) = (Vec::new(), "", false);
            for i in 0..16 {
                for b in read(packs / 16 * i).chunks_exact(PACK) {
                    for (id, at, end) in packets(b) {
                        match id {
                            0xE0 => video = "MPEG-2",
                            0xE2 => video = "AVC",
                            0xFD if extension(&b[at..end]) == Some(0x55) => video = "VC-1",
                            0xFD if extension(&b[at..end]).is_some() => pip = true,
                            0xBD => ids.extend(b.get(at + 8).and_then(|n| b[..end].get(at + 9 + *n as usize)).map(|s| *s as u16)),
                            _ => {}
                        }
                    }
                }
            }
            if video.is_empty() {
                continue;
            }
            ids.sort();
            ids.dedup();
            let track = |codec, id| Sound { codec, id, ..Default::default() };
            let audio = ids.iter().filter_map(|&id| Some(track(match id {
                0x80..=0x87 => "ac3", 0x88..=0x8F => "dts", 0xA0..=0xA7 => "lpcm", 0xB0..=0xB7 => "truehd", 0xC0..=0xC7 => "eac3", _ => return None,
            }, id))).take(MAX_TRACKS).collect::<Vec<_>>();
            let subs = ids.iter().filter(|id| (0x20..0x40).contains(*id)).map(|&id| track("dvdsub", id)).collect::<Vec<_>>();

            d.clips.push(place);
            let clip = d.clips.len() - 1;
            let now = part(name);
            let follows = matches!((&last, &now), (Some(a), Some(b)) if a.0 == b.0 && a.1 + 1 == b.1);
            last = now;
            if let Some(t) = d.titles.last_mut().filter(|_| follows) {
                let by = (START + (t.seconds * HZ).round() as u64).wrapping_sub(start) & CLOCK;
                t.spans.push(Span { clip, from: 0, packs, at: t.packs(), by });
                t.seconds += long;
                continue;
            }
            d.titles.push(Title {
                n: d.titles.len() as u32 + 1, id: String::new(), seconds: long, chapters: Vec::new(), video: video.into(), audio, subs, pip,
                spans: vec![Span { clip, from: 0, packs, at: 0, by: START.wrapping_sub(start) & CLOCK }],
            });
        }
        d
    }

    /// A title by its number, or the one whose video it shares.
    pub fn title(&self, n: u32) -> Option<&Title> {
        if n == 0 {
            return self.first.as_ref();
        }
        let n = self.same.iter().find(|s| s.0 == n).map_or(n, |s| s.1);
        self.titles.iter().find(|t| t.n == n)
    }

    /// The files the menus are made of, for the app that runs them: the
    /// playlist they go with, and names and sizes.
    pub fn objects_json(&self) -> String {
        let q = crate::json::string;
        let v: Vec<String> = self.objects.iter().map(|(n, p)| format!("{{\"name\":{},\"size\":{}}}", q(n), p.size)).collect();
        format!("{{\"playlist\":{},\"files\":[{}]}}", q(&self.playlist), v.join(","))
    }

    /// One of them, by its place in that list.
    pub fn object(&self, i: usize) -> io::Result<Option<Object>> {
        let Some((_, p)) = self.objects.get(i) else { return Ok(None) };
        Ok(Some(Object { file: File::open(&p.file)?, place: p.clone() }))
    }

    pub fn unchanged(&self) -> bool {
        self.stamps.iter().all(|(p, len, t)| std::fs::metadata(p).is_ok_and(|m| m.len() == *len && m.modified().ok() == *t))
    }

    /// Whether the film's packs are encrypted.
    pub fn encrypted(&self) -> io::Result<bool> {
        let Some(t) = self.titles.iter().max_by(|a, b| a.seconds.total_cmp(&b.seconds)) else { return Ok(false) };
        let (mut av, mut hidden) = (0, 0);
        for s in &t.spans {
            let place = &self.clips[s.clip];
            let f = File::open(&place.file)?;
            for k in 0..64 {
                let mut b = [0; PACK];
                if read_place(&f, place, (s.from + s.packs * k / 64) * PACK as u64, &mut b).is_err() {
                    continue;
                }
                if let Some(x) = scrambled(&b) {
                    av += 1;
                    hidden += x as usize;
                }
            }
        }
        Ok(hidden * 4 > av)
    }

    /// A title's chapters, as a file for the player (FFmpeg's metadata format).
    pub fn chapter_file(&self, n: u32) -> Option<String> {
        let t = self.title(n)?;
        let mut s = String::from(";FFMETADATA1\n");
        for (i, (at, name)) in t.chapters.iter().enumerate() {
            let end = t.chapters.get(i + 1).map_or(t.seconds, |c| c.0);
            s += &format!("[CHAPTER]\nTIMEBASE=1/1000\nSTART={:.0}\nEND={:.0}\n", at * 1000.0, end * 1000.0);
            let name: String = name.chars().filter(|c| !c.is_control()).flat_map(|c| ['\\'].into_iter().filter(move |_| "=;#\\".contains(c)).chain([c])).collect();
            if !name.is_empty() {
                s += &format!("title={name}\n");
            }
        }
        Some(s)
    }
}

/// A track of a clip, with the language the title gives it ("en:03": English,
/// and what it's for).
fn track(title: &Node, kind: &str, t: &Node, codec: &'static str, id: u16) -> Sound {
    let n = t.get("track");
    let list = title.first("TrackNavigationList");
    let nav = list.and_then(|l| l.all(kind).find(|a| a.get("track") == n));
    let (lang, purpose) = nav.and_then(|a| a.get("langcode")).and_then(|c| c.split_once(':')).unwrap_or(("", ""));
    let forced = nav.and_then(|a| a.get("forced")) == Some("true");
    Sound {
        codec, id,
        lang: if lang.len() == 2 && lang.bytes().all(|b| b.is_ascii_alphabetic()) { lang.to_ascii_lowercase() } else { String::new() },
        purpose: if forced { 9 } else { u8::from_str_radix(purpose, 16).unwrap_or(0) },
        description: t.get("description").or_else(|| nav.and_then(|a| a.get("description"))).unwrap_or("").trim().to_string(),
    }
}

// ---- packs -------------------------------------------------------------------

/// The packets in a pack: (stream id, where it starts, where it ends).
fn packets(b: &[u8]) -> Vec<(u8, usize, usize)> {
    let mut v = Vec::new();
    if b.len() < 14 || b[..4] != [0, 0, 1, 0xBA] {
        return v;
    }
    let mut p = 14 + (b[13] & 7) as usize;
    while p + 6 <= b.len() && b[p..p + 3] == [0, 0, 1] {
        let end = p + 6 + ((b[p + 4] as usize) << 8 | b[p + 5] as usize);
        if end > b.len() {
            break;
        }
        v.push((b[p + 3], p, end));
        p = end;
    }
    v
}

/// Whether a packet has the usual header, with time stamps.
fn timed(id: u8) -> bool {
    id == 0xBD || id >= 0xC0 && !matches!(id, 0xF0..=0xF2 | 0xF8 | 0xFF)
}

/// Whether a pack is encrypted (None: it has no video or sound).
fn scrambled(b: &[u8]) -> Option<bool> {
    packets(b).iter().find(|p| timed(p.0)).and_then(|p| b.get(p.1 + 6)).map(|f| f & 0x30 != 0)
}

/// The kind of stream an 0xFD packet carries: 0x55 is the film's VC-1.
pub fn extension(p: &[u8]) -> Option<u8> {
    let flags = *p.get(7)?;
    let mut at = 9;
    for (bit, n) in [(0x80, 5), (0x40, 5), (0x20, 6), (0x10, 3), (8, 1), (4, 1), (2, 2)] {
        at += if flags & bit != 0 { n } else { 0 };
    }
    if flags & 1 == 0 {
        return None;
    }
    let more = *p.get(at)?;
    at += 1 + if more & 0x80 != 0 { 16 } else { 0 };
    if more & 0x40 != 0 {
        at += 1 + *p.get(at)? as usize;
    }
    at += if more & 0x20 != 0 { 2 } else { 0 } + if more & 0x10 != 0 { 2 } else { 0 };
    (more & 1 != 0).then(|| p.get(at + 1)).flatten().filter(|x| **x & 0x80 == 0).copied()
}

fn stamp(b: &[u8]) -> u64 {
    (b[0] as u64 >> 1 & 7) << 30 | (b[1] as u64) << 22 | (b[2] as u64 >> 1) << 15 | (b[3] as u64) << 7 | b[4] as u64 >> 1
}

fn put_stamp(b: &mut [u8], v: u64) {
    b[0] = b[0] & 0xF1 | (v >> 30 & 7) as u8 * 2;
    b[1] = (v >> 22) as u8;
    b[2] = b[2] & 1 | (v >> 14) as u8 & 0xFE;
    b[3] = (v >> 7) as u8;
    b[4] = b[4] & 1 | (v << 1) as u8;
}

/// A pack's clock (it says when the pack is due, a little before its picture
/// is shown).
fn clock(b: &[u8]) -> Option<u64> {
    if b.len() < 14 || b[..4] != [0, 0, 1, 0xBA] || b[4] & 0xC0 != 0x40 {
        return None;
    }
    let c = b[4..10].iter().fold(0u64, |v, x| v << 8 | *x as u64);
    Some((c >> 43 & 7) << 30 | (c >> 27 & 0x7FFF) << 15 | c >> 11 & 0x7FFF)
}

/// How many pictures a second these packs have, between the first and the last
/// that begin a group of pictures.
fn rate(b: &[u8]) -> Option<f64> {
    let (mut first, mut last) = (None, None);
    let (mut count, mut state) = (0u32, !0u32);
    let mut group = false;
    for p in b.chunks_exact(PACK) {
        for (id, at, end) in packets(p) {
            group |= id == 0xBB;
            // How each kind of video marks a picture's start: VC-1, H.264, MPEG-2.
            let mark = match id {
                0xFD if extension(&p[at..end]) == Some(0x55) => 0x10D,
                0xE2 => 0x109,
                0xE0 => 0x100,
                _ => continue,
            };
            let Some(from) = p.get(at + 8).map(|n| at + 9 + *n as usize).filter(|f| *f <= end) else { continue };
            if group && p[at + 7] & 0x80 != 0 && from >= at + 14 {
                group = false;
                let t = stamp(&p[at + 9..]);
                first.get_or_insert(t);
                last = Some((t, if first == Some(t) { count = 0; 0 } else { count }));
            }
            for x in &p[from..end] {
                state = state << 8 | *x as u32;
                // (H.264 has its kind in the low five bits.)
                count += (state == mark || mark == 0x109 && state & !0xE0 == mark) as u32;
            }
        }
    }
    let (t, n) = last?;
    let seconds = t.wrapping_sub(first?) as f64 / HZ;
    (0.5..60.0).contains(&seconds).then(|| n as f64 / seconds)
}

/// Whether a pack has something of the film's picture, or of the sound or
/// subtitle streams in `ids`. The small second picture isn't the film's.
fn carries(b: &[u8], ids: &[u16]) -> bool {
    packets(b).iter().any(|&(id, at, end)| match id {
        0xE0 | 0xE2 => true,
        0xFD => extension(&b[at..end]) == Some(0x55),
        0xBD => b.get(at + 8).and_then(|n| b[..end].get(at + 9 + *n as usize)).is_some_and(|s| ids.contains(&(*s as u16))),
        _ => false,
    })
}

/// Move a pack's clock and time stamps on by `by`.
fn move_on(b: &mut [u8], by: u64) {
    let all = packets(b);
    if by == 0 || b.len() < 14 || b[..4] != [0, 0, 1, 0xBA] || b[4] & 0xC0 != 0x40 {
        return;
    }
    // 01 aaa 1 b*15 1 c*15 1 e*9 1
    let c = b[4..10].iter().fold(0u64, |v, x| v << 8 | *x as u64);
    let v = ((c >> 43 & 7) << 30 | (c >> 27 & 0x7FFF) << 15 | c >> 11 & 0x7FFF).wrapping_add(by) & CLOCK;
    let keep = c & !(7 << 43 | 0x7FFF << 27 | 0x7FFF << 11);
    let c = keep | (v >> 30) << 43 | (v >> 15 & 0x7FFF) << 27 | (v & 0x7FFF) << 11;
    b[4..10].copy_from_slice(&c.to_be_bytes()[2..]);
    for (id, at, end) in all {
        if !timed(id) || at + 9 > end || b[at + 6] & 0xC0 != 0x80 {
            continue;
        }
        let n = match b[at + 7] >> 6 { 2 => 1, 3 => 2, _ => 0 };
        for i in (0..n).map(|i| at + 9 + 5 * i).filter(|i| i + 5 <= end) {
            let v = stamp(&b[i..]).wrapping_add(by) & CLOCK;
            put_stamp(&mut b[i..i + 5], v);
        }
    }
}

fn read_place(f: &File, p: &Place, mut at: u64, mut buf: &mut [u8]) -> io::Result<()> {
    for &(from, len) in &p.runs {
        if at >= len {
            at -= len;
            continue;
        }
        let n = (len - at).min(buf.len() as u64) as usize;
        let (now, rest) = buf.split_at_mut(n);
        crate::isoprobe::read_exact_at(f, now, from + at)?;
        buf = rest;
        at = 0;
        if buf.is_empty() {
            return Ok(());
        }
    }
    Err(io::ErrorKind::UnexpectedEof.into())
}

/// A pack that only says a stream of sound or subtitles exists. Players list
/// one when they first meet it, which can be many minutes into a film for
/// subtitles, and begin with the sound they meet first: this is the disc's
/// order.
fn announce(id: u16) -> [u8; PACK] {
    let mut b = [0xFF; PACK];
    let c = 1u64 << 46 | (START >> 15 & 0x7FFF) << 27 | (START & 0x7FFF) << 11 | 1 << 42 | 1 << 26 | 1 << 10 | 1;
    b[..4].copy_from_slice(&[0, 0, 1, 0xBA]);
    b[4..10].copy_from_slice(&c.to_be_bytes()[2..]);
    b[10..14].copy_from_slice(&[1, 0x89, 0xC3, 0xF8]);
    // Sound has a few bytes of its own before its data.
    let more = match id { 0xB0..=0xBF => 4, 0x80.. => 3, _ => 0 };
    let end = 24 + more;
    b[14..24].copy_from_slice(&[0, 0, 1, 0xBD, 0, 4 + more as u8, 0x81, 0, 0, id as u8]);
    b[24..end].fill(0);
    b[end..end + 4].copy_from_slice(&[0, 0, 1, 0xBE]);
    b[end + 4..end + 6].copy_from_slice(&((PACK - end - 6) as u16).to_be_bytes());
    b
}

/// A file of the menus, for one request.
pub struct Object {
    file: File,
    place: Place,
}

impl Object {
    /// Another disc's file: `runs` are its stretches in `file`.
    pub fn open(file: &Path, runs: Vec<(u64, u64)>) -> io::Result<Object> {
        let size = runs.iter().map(|r| r.1).sum();
        Ok(Object { file: File::open(file)?, place: Place { file: file.to_path_buf(), runs, size } })
    }
}

impl RangeSource for Object {
    fn size(&self) -> u64 {
        self.place.size
    }

    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        read_place(&self.file, &self.place, offset, buf)
    }
}

/// A title as one stream, for one request.
pub struct Source {
    /// What comes before the clips.
    front: Vec<u8>,
    disc: Arc<HdDvd>,
    spans: Vec<Span>,
    files: HashMap<PathBuf, File>,
}

impl Source {
    pub fn new(disc: Arc<HdDvd>, n: u32) -> io::Result<Option<Source>> {
        let Some(t) = disc.title(n) else { return Ok(None) };
        let spans = t.spans.clone();
        let front = t.audio.iter().chain(&t.subs).flat_map(|s| announce(s.id)).collect();
        let mut files = HashMap::new();
        for s in &spans {
            let p = &disc.clips[s.clip].file;
            if !files.contains_key(p) {
                files.insert(p.clone(), File::open(p)?);
            }
        }
        Ok(Some(Source { front, spans, files, disc }))
    }
}

impl Source {
    /// Only what says which of these streams there are, for a reader that
    /// starts in the middle.
    pub fn front(&self, ids: &[u16]) -> Vec<u8> {
        self.front.chunks_exact(PACK).filter(|b| carries(b, ids)).flatten().copied().collect()
    }

    /// Where a reader can start for what's due at `seconds` of the title or a
    /// little later: a pack that begins a group of pictures. (These have the
    /// disc's navigation data, after a system header.)
    pub fn start_at(&self, seconds: f64) -> io::Result<u64> {
        if seconds <= 0.0 {
            return Ok(0);
        }
        let first = self.pack_at(seconds)?;
        let all = self.spans.last().map_or(0, |s| s.at + s.packs);
        // Eight seconds at an HD DVD's highest rate.
        const FAR: u64 = 16_384;
        let mut b = vec![0; 256 * PACK];
        for at in (first..all.min(first + FAR)).step_by(256) {
            let n = (all - at).min(256) as usize * PACK;
            self.read_exact_at(self.front.len() as u64 + at * PACK as u64, &mut b[..n])?;
            if let Some(i) = b[..n].chunks_exact(PACK).position(|p| packets(p).first().is_some_and(|p| p.0 == 0xBB)) {
                return Ok(at + i as u64);
            }
        }
        Ok(first)
    }

    /// Whether the title is film: 24 pictures a second. Discs say 30 and have
    /// the player repeat some, so they are counted, in a few places.
    pub fn is_film(&self) -> io::Result<bool> {
        let all = self.spans.last().map_or(0, |s| s.at + s.packs);
        let mut b = vec![0; 4096.min(all as usize) * PACK];
        let (mut film, mut other) = (0, 0);
        for k in 1..=5 {
            let at = (all / 6 * k).min(all - (b.len() / PACK) as u64);
            self.read_exact_at(self.front.len() as u64 + at * PACK as u64, &mut b)?;
            match rate(&b) {
                Some(r) if (23.0..25.0).contains(&r) => film += 1,
                Some(_) => other += 1,
                None => {}
            }
        }
        Ok(film >= 2 && other * 5 <= film)
    }

    /// The first pack due at `seconds` of the title or later.
    fn pack_at(&self, seconds: f64) -> io::Result<u64> {
        let want = START + (seconds.max(0.0) * HZ) as u64;
        let (mut from, mut to) = (0, self.spans.last().map_or(0, |s| s.at + s.packs));
        let mut b = [0; PACK];
        while from < to {
            let mid = from + (to - from) / 2;
            self.read_exact_at(self.front.len() as u64 + mid * PACK as u64, &mut b)?;
            // One from just before nought has wrapped round.
            match clock(&b) {
                Some(c) if c < want || c > CLOCK - 600 * START => from = mid + 1,
                _ => to = mid,
            }
        }
        Ok(from)
    }

    /// Add the packs from `pack` on that have the film's picture or one of
    /// the streams in `ids`, out of the next `n`. False: the title ends there.
    pub fn packs(&self, pack: u64, n: u64, ids: &[u16], out: &mut Vec<u8>) -> io::Result<bool> {
        let all = self.spans.last().map_or(0, |s| s.at + s.packs);
        let end = all.min(pack.saturating_add(n));
        let mut b = vec![0; (end.saturating_sub(pack) as usize) * PACK];
        self.read_exact_at(self.front.len() as u64 + pack * PACK as u64, &mut b)?;
        for p in b.chunks_exact(PACK).filter(|p| carries(p, ids)) {
            out.extend_from_slice(p);
        }
        Ok(end < all)
    }
}

impl RangeSource for Source {
    fn size(&self) -> u64 {
        self.front.len() as u64 + self.spans.last().map_or(0, |s| (s.at + s.packs) * PACK as u64)
    }

    fn read_exact_at(&self, mut offset: u64, mut buf: &mut [u8]) -> io::Result<()> {
        let front = self.front.get(offset.min(usize::MAX as u64) as usize..).unwrap_or(&[]);
        let n = front.len().min(buf.len());
        buf[..n].copy_from_slice(&front[..n]);
        buf = &mut buf[n..];
        offset = (offset + n as u64).saturating_sub(self.front.len() as u64);
        for (p, len, t) in &self.disc.stamps {
            if let Some(m) = self.files.get(p).map(|f| f.metadata()).transpose()? {
                if m.len() != *len || m.modified().ok() != *t {
                    return Err(io::Error::other("disc changed while being served"));
                }
            }
        }
        const P: u64 = PACK as u64;
        let mut done = 0;
        let mut b = Vec::new();
        while done < buf.len() {
            let at = offset + done as u64;
            let pack = at / P;
            let i = self.spans.partition_point(|s| s.at + s.packs <= pack);
            let s = self.spans.get(i).ok_or(io::ErrorKind::UnexpectedEof)?;
            let place = &self.disc.clips[s.clip];
            let skip = (at % P) as usize;
            let n = ((skip + buf.len() - done) as u64).div_ceil(P).min(s.at + s.packs - pack).min(128);
            b.resize((n * P) as usize, 0);
            read_place(&self.files[&place.file], place, (s.from + pack - s.at) * P, &mut b)?;
            for x in b.chunks_exact_mut(PACK) {
                move_on(x, s.by);
            }
            let take = (b.len() - skip).min(buf.len() - done);
            buf[done..done + take].copy_from_slice(&b[skip..skip + take]);
            done += take;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIST: &str = r#"<?xml version="1.0"?><!-- a > b -->
<Playlist displayName="A &amp; B"><MediaAttributeList>
<VideoAttributeItem index = "1" codec = "VC-1"/><AudioAttributeItem index="1" codec="DD+"/><AudioAttributeItem index="2" codec="DTS-HD"/>
</MediaAttributeList><TitleSet timeBase="60fps">
<Title titleNumber="1" id="film">
<PrimaryAudioVideoClip src="file:///dvddisc/HVDVD_TS/ONE.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:10:00">
<Video track="1" mediaAttr="1"/><Audio track="1" streamNumber="1" mediaAttr="1"/><Audio track="2" streamNumber="2" mediaAttr="2"/><Subtitle track="1" streamNumber="3" mediaAttr="1"/><SubVideo/>
</PrimaryAudioVideoClip>
<PrimaryAudioVideoClip src="file:///dvddisc/HVDVD_TS/TWO.MAP" titleTimeBegin="00:00:10:00" titleTimeEnd="00:00:20:00"/>
<ChapterList><Chapter titleTimeBegin="00:00:00:00" displayName="One=1"/><Chapter titleTimeBegin="00:00:12:00"/></ChapterList>
<TrackNavigationList><AudioTrack track="1" langcode="en:01"/><AudioTrack track="2" langcode="fr:03"/><SubtitleTrack track="1" langcode="de:01" forced="true"/></TrackNavigationList>
</Title>
<Title titleNumber="2"><PrimaryAudioVideoClip src="ONE.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:05:00" clipTimeBegin="00:00:05:00"/></Title>
<Title titleNumber="3"><PrimaryAudioVideoClip src="GONE.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:05:00"/></Title>
</TitleSet></Playlist>"#;

    fn put32(b: &mut [u8], at: usize, v: u32) {
        b[at..at + 4].copy_from_slice(&v.to_be_bytes());
    }

    /// A pack with one video packet: its clock and both stamps are `t`.
    fn pack(t: u64, tag: u8, hidden: bool) -> Vec<u8> {
        let mut b = vec![0xFF; PACK];
        b[..4].copy_from_slice(&[0, 0, 1, 0xBA]);
        let c = 1u64 << 46 | (t >> 30 & 7) << 43 | 1 << 42 | (t >> 15 & 0x7FFF) << 27 | 1 << 26 | (t & 0x7FFF) << 11 | 1 << 10 | 1;
        b[4..10].copy_from_slice(&c.to_be_bytes()[2..]);
        b[13] = 0xF8;
        b[14..18].copy_from_slice(&[0, 0, 1, 0xE2]);
        b[18..20].copy_from_slice(&((PACK - 20) as u16).to_be_bytes());
        b[20] = if hidden { 0xB0 } else { 0x80 };
        b[21] = 0xC0;
        b[22] = 10;
        b[23..33].copy_from_slice(&[0x31, 0, 1, 0, 1, 0x11, 0, 1, 0, 1]);
        put_stamp(&mut b[23..28], t);
        put_stamp(&mut b[28..33], t);
        b[33] = tag;
        b
    }

    struct Dir(PathBuf);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// Two clips of ten packs, a second each, whose clocks both start at 1000.
    fn disc(name: &str, hidden: bool) -> Dir {
        let d = Dir(std::env::temp_dir().join(format!("beamdisc-hddvd-{}-{name}", std::process::id())));
        let _ = std::fs::remove_dir_all(&d.0);
        let (v, a) = (d.0.join("HVDVD_TS"), d.0.join("ADV_OBJ"));
        std::fs::create_dir_all(&v).unwrap();
        std::fs::create_dir_all(&a).unwrap();
        std::fs::write(a.join("VPLST000.XPL"), LIST).unwrap();
        let mut vti = vec![0; 3 * PACK];
        vti[..12].copy_from_slice(b"ADVANCED-VTS");
        put32(&mut vti, 0xBC, 1);
        put32(&mut vti, PACK, 2);
        for (i, n) in ["ONE", "TWO"].iter().enumerate() {
            let evo: Vec<u8> = (0..10).flat_map(|k| pack(1000 + k * 90090, (10 * i as u64 + k) as u8, hidden)).collect();
            std::fs::write(v.join(format!("{n}.EVO")), evo).unwrap();
            let o = 0x20 + i * 0x140;
            put32(&mut vti, PACK + 8 + 4 * i, o as u32);
            let r = PACK + o;
            vti[r + 2..r + 9].copy_from_slice(format!("{n}.EVO").as_bytes());
            put32(&mut vti, r + 0x10A, 1000);
            put32(&mut vti, r + 0x10E, 1000 + 900900);
            put32(&mut vti, r + 0x112, 10);
            let mut map = vec![0; 0x200];
            map[..12].copy_from_slice(b"HDDVD_TMAP00");
            put32(&mut map, 0x180, 0x1A0);
            put32(&mut map, 0x184, 10);
            for k in 0..10 {
                put32(&mut map, 0x1A0 + 4 * k, 60 << 13 | 1);
            }
            std::fs::write(v.join(format!("{n}.MAP")), map).unwrap();
        }
        std::fs::write(v.join("HVA00001.VTI"), vti).unwrap();
        d
    }

    #[test]
    fn times() {
        assert!((seconds("01:00:00:30", 60.0).unwrap() - 3600.5 * 1.001).abs() < 1e-6);
        assert_eq!(seconds("00:00:02:25", 50.0), Some(2.5));
        for bad in ["", "1:2", "00:61:00:00", "00:00:00:60", "a:b:c:d"] {
            assert_eq!(seconds(bad, 60.0), None, "{bad}");
        }
    }

    #[test]
    fn odd_xml() {
        assert_eq!(xml("<a x = '1&#65;&lt;&bad;'><p:b/></a>").unwrap(), Node {
            name: "a".into(), attrs: vec![("x".into(), "1A<&bad;".into())],
            children: vec![Node { name: "b".into(), ..Default::default() }],
        });
        for bad in ["", "<", "<a", "<a>", "</a>", "<a b></a>", "<a b=1/>", "<a b='", "<!--"] {
            assert!(xml(bad).is_none(), "{bad}");
        }
        assert!(xml(&"<a>".repeat(100_000)).is_none());
    }

    #[test]
    fn hands_out_the_menus() {
        let d = disc("menus", false);
        std::fs::write(d.0.join("ADV_OBJ").join("Menu one.aca"), b"HDDVDACA....").unwrap();
        std::fs::create_dir(d.0.join("ADV_OBJ").join("more")).unwrap();
        let v = HdDvd::open(&d.0, false).unwrap();
        assert_eq!(v.playlist, "VPLST000.XPL");
        let i = v.objects.iter().position(|o| o.0 == "Menu one.aca").unwrap();
        assert!(v.objects_json().starts_with("{\"playlist\":\"VPLST000.XPL\",\"files\":[{"));
        assert!(v.objects_json().contains("{\"name\":\"Menu one.aca\",\"size\":12}"));
        assert_eq!(v.objects.len(), 2);
        let o = v.object(i).unwrap().unwrap();
        let mut b = [0; 4];
        o.read_exact_at(5, &mut b).unwrap();
        assert_eq!((o.size(), &b), (12, b"ACA."));
        assert!(o.read_exact_at(10, &mut b).is_err());
        assert!(v.object(2).unwrap().is_none());
        assert!(v.first.is_none() && v.title(0).is_none());
        // One that plays first has the number 0, and is none of the titles.
        let list = LIST.replacen("<Title ", "<FirstPlayTitle titleDuration=\"00:00:05:00\"><PrimaryAudioVideoClip src=\"TWO.MAP\" titleTimeBegin=\"00:00:00:00\" titleTimeEnd=\"00:00:05:00\"/></FirstPlayTitle><Title ", 1);
        std::fs::write(d.0.join("ADV_OBJ").join("VPLST000.XPL"), list).unwrap();
        let v = HdDvd::open(&d.0, false).unwrap();
        assert_eq!(v.title(0).unwrap().packs(), 5);
        assert!(v.titles.iter().all(|t| t.n > 0));
    }

    #[test]
    fn counts_pictures() {
        // Groups of pictures half a second apart, 12 or 15 pictures in each.
        let packs = |n: usize, code: u8| (0..5).flat_map(|g| {
            let mut b = pack(5000 + 45045 * g, 0, false);
            let v = b[14..].to_vec();
            b[14..20].copy_from_slice(&[0, 0, 1, 0xBB, 0, 2]);
            b[22..].copy_from_slice(&v[..PACK - 22]);
            b[26..28].copy_from_slice(&((PACK - 28) as u16).to_be_bytes());
            for k in 0..n {
                b[100 + 40 * k..104 + 40 * k].copy_from_slice(&[0, 0, 1, code]);
            }
            b
        }).collect::<Vec<u8>>();
        assert!((rate(&packs(12, 9)).unwrap() - 23.976).abs() < 0.01);
        assert!((rate(&packs(15, 0x69 & 0x1F | 0x20)).unwrap() - 29.97).abs() < 0.01);
        assert_eq!(rate(&packs(12, 5)), Some(0.0));
        assert_eq!(rate(&packs(12, 9)[..PACK]), None);
        assert_eq!(rate(&[]), None);
    }

    #[test]
    fn a_title_from_the_middle() {
        let dir = disc("middle", false);
        let s = Source::new(Arc::new(HdDvd::open(&dir.0, false).unwrap()), 1).unwrap().unwrap();
        assert_eq!([0.0, -3.0, 0.5, 5.0, 14.5, 99.0].map(|t| s.pack_at(t).unwrap()), [0, 0, 1, 5, 15, 20]);
        // None of these begins a group of pictures.
        assert_eq!([-1.0, 5.0, 99.0].map(|t| s.start_at(t).unwrap()), [0, 5, 20]);
        // One announced for each stream asked for.
        assert_eq!(s.front(&[0xC0, 0x22]).len(), 2 * PACK);
        assert_eq!(s.front(&[]).len(), 0);
        let mut out = Vec::new();
        assert!(s.packs(8, 4, &[], &mut out).unwrap());
        assert_eq!(out.chunks_exact(PACK).map(|p| p[33]).collect::<Vec<_>>(), [8, 9, 10, 11]);
        assert!(!s.packs(18, 9, &[], &mut out).unwrap());
        assert!(!s.packs(20, 9, &[], &mut out).unwrap());
        assert_eq!(out.len(), 6 * PACK);
        assert!(!s.is_film().unwrap());
        // Cut short anywhere, a pack is never read past its end.
        let b = announce(0x21);
        for n in 0..b.len() {
            carries(&b[..n], &[0x21]);
            clock(&b[..n]);
        }
        assert!(carries(&b, &[0x21]) && !carries(&b, &[0x20]));
    }

    #[test]
    fn joins_the_clips() {
        let dir = disc("join", false);
        let d = Arc::new(HdDvd::open(&dir.0, false).unwrap());
        assert_eq!(d.name, "A & B");
        assert_eq!(d.titles.iter().map(|t| t.n).collect::<Vec<_>>(), [1, 2]);
        let t = &d.titles[0];
        assert!((t.seconds - 20.02).abs() < 1e-6 && t.pip && t.video == "VC-1" && t.packs() == 20);
        assert_eq!(t.audio.iter().map(|a| (a.codec, a.lang.as_str(), a.purpose, a.id)).collect::<Vec<_>>(), [("eac3", "en", 1, 0xC0), ("dts", "fr", 3, 0x89)]);
        assert_eq!((t.subs[0].id, t.subs[0].purpose), (0x22, 9));
        let s = Source::new(d.clone(), 1).unwrap().unwrap();
        let mut all = vec![0; s.size() as usize];
        s.read_exact_at(0, &mut all).unwrap();
        // First every track: two of sound, one of subtitles.
        assert_eq!(packets(&all[..PACK]), [(0xBD, 14, 27), (0xBE, 27, PACK)]);
        assert_eq!(packets(&all[2 * PACK..3 * PACK]), [(0xBD, 14, 24), (0xBE, 24, PACK)]);
        assert_eq!((all[23], all[PACK + 23], all[2 * PACK + 23]), (0xC0, 0x89, 0x22));
        assert_eq!((clock(&all).unwrap(), s.size()), (START, 23 * PACK as u64));
        for (k, b) in all[3 * PACK..].chunks_exact(PACK).enumerate() {
            let want = START + k as u64 * 90090;
            assert_eq!((b[33], clock(b).unwrap(), stamp(&b[23..]), stamp(&b[28..])), (k as u8, want, want, want));
        }
        // From anywhere, in any amount, it's the same.
        for (at, n) in [(1, 5), (2047, 2), (10 * PACK - 3, 4000), (19 * PACK, PACK), (5000, 30000)] {
            let mut b = vec![0; n];
            s.read_exact_at(at as u64, &mut b).unwrap();
            assert!(b == all[at..at + n], "{at} {n}");
        }
        assert!(s.read_exact_at(s.size() - 1, &mut [0; 2]).is_err());
        let c = d.chapter_file(1).unwrap();
        assert!(c.contains("START=12012\nEND=20020\n") && c.contains("title=One\\=1\n"), "{c}");
        assert!(!d.encrypted().unwrap());
        assert!(HdDvd::open(&disc("hidden", true).0, false).unwrap().encrypted().unwrap());
    }

    #[test]
    fn films_without_a_playlist() {
        let dir = disc("plain", false);
        std::fs::remove_file(dir.0.join("ADV_OBJ").join("VPLST000.XPL")).unwrap();
        let v = dir.0.join("HVDVD_TS");
        for (from, to) in [("ONE", "FILM_1"), ("TWO", "FILM_2")] {
            std::fs::copy(v.join(format!("{from}.EVO")), v.join(format!("{to}.EVO"))).unwrap();
        }
        std::fs::write(v.join("JUNK.EVO"), vec![7; 5 * PACK]).unwrap();
        std::fs::write(v.join("EMPTY.EVO"), b"").unwrap();
        // One of its packs has a sound and a subtitle stream.
        let mut b = std::fs::read(v.join("ONE.EVO")).unwrap();
        for (i, id) in [(3, 0x81u8), (4, 0x21)] {
            let p = &mut b[i * PACK..][..PACK];
            p[17] = 0xBD;
            p[33] = id;
        }
        std::fs::write(v.join("ONE.EVO"), b).unwrap();
        let d = Arc::new(HdDvd::open(&dir.0, false).unwrap());
        // FILM_1 and FILM_2 are one; then ONE and TWO.
        assert_eq!(d.titles.iter().map(|t| (t.n, t.packs(), t.video.as_str())).collect::<Vec<_>>(), [(1, 20, "AVC"), (2, 10, "AVC"), (3, 10, "AVC")]);
        assert!((d.titles[0].seconds - 2.0 * 9.009).abs() < 1e-6, "{}", d.titles[0].seconds);
        assert_eq!((d.titles[1].audio[0].codec, d.titles[1].audio[0].id, d.titles[1].subs[0].id), ("ac3", 0x81, 0x21));
        let s = Source::new(d.clone(), 1).unwrap().unwrap();
        let mut all = vec![0; s.size() as usize];
        s.read_exact_at(0, &mut all).unwrap();
        let clocks: Vec<u64> = all.chunks_exact(PACK).map(|b| clock(b).unwrap()).collect();
        assert!(clocks.windows(2).all(|w| w[0] <= w[1]) && clocks[0] == START, "{clocks:?}");
        assert!(d.unchanged() && d.objects_json().contains("\"playlist\":\"\""));
    }

    #[test]
    fn part_of_a_clip() {
        let dir = disc("part", false);
        let d = Arc::new(HdDvd::open(&dir.0, false).unwrap());
        assert_eq!(d.title(2).unwrap().packs(), 5);
        let s = Source::new(d, 2).unwrap().unwrap();
        let mut b = vec![0; PACK];
        assert_eq!(s.size(), 5 * PACK as u64);
        s.read_exact_at(0, &mut b).unwrap();
        assert_eq!((b[33], stamp(&b[23..])), (5, START));
    }

    #[test]
    fn broken_tables_are_harmless() {
        for n in 0..0x220 {
            let mut m = b"HDDVD_TMAP00".to_vec();
            m.resize(12.max(n), 0xFF);
            read_map(&m);
            let mut v = b"ADVANCED-VTS".to_vec();
            v.resize(12.max(n), 0);
            read_vti(&v);
            let mut p = pack(5, 1, false);
            p.truncate(n);
            move_on(&mut p, 9);
            extension(&p);
            scrambled(&p);
        }
        for k in 0..64 {
            let mut p = pack(5, 1, false);
            p[k] ^= 0xFF;
            move_on(&mut p, 9);
        }
    }
}
