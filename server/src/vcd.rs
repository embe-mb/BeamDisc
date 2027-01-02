//! Video CDs and Super Video CDs, backed up as BIN/CUE.
//!
//! A Video CD keeps its films outside the disc's file system, in CD tracks of
//! their own (track 2 and up), as MPEG-1 packs of 2324 bytes. That's more than
//! the 2048 of an .iso, so only a copy with whole CD sectors holds them.
//!
//! [`Source`] hands out the films as one plain MPEG file: the packs of every
//! track, one track after another, without the CD's own framing. Each track's
//! clock starts from zero on the disc; here they're moved on to follow each
//! other, so a player sees one film it can skip around in, whatever it is.
//!
//! The files are untrusted: every offset is checked against their real sizes,
//! and the amount read to look at a disc is fixed.
//!
//! Layout: INFO.VCD and ENTRIES.VCD are always at 00:04:00 and 00:04:01 of the
//! disc. Everything in them is big-endian, times in BCD. The first karaoke
//! discs have neither, only the MPEGAV folder that lists the films.
//!
//! Menus (Playback Control) are a list of steps in PSD.VCD: play this, or show
//! that and wait for a number. What they play are "items": a track, a track
//! from an entry point on, or a "segment", a still or short clip on track 1.
//! [`Vcd::menu`] is that program as JSON; the player runs it.
//!
//! Super Video CDs have the same layout with other names, and MPEG-2.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use crate::http::RangeSource;
use crate::structure::be16;

/// What a CD sector carries of a film.
pub const PACK: usize = 2324;
/// INFO.VCD, counted from the start of the first track.
const INFO: u64 = 150;
const MAX_CUE: u64 = 64 * 1024;
/// Sectors looked at to find where a track's packs, or its times, begin.
const LOOK: u64 = 300;
/// The clock is 33 bits of 90 kHz.
const CLOCK: u64 = (1 << 33) - 1;

#[derive(Debug, PartialEq)]
pub enum Error {
    /// Some other CD: music, a game, data.
    NotVideoCd,
    Io(String),
}

impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        Error::Io(e.to_string())
    }
}

pub fn is_cue_name(name: &str) -> bool {
    name.len() > 4 && name.as_bytes()[name.len() - 4..].eq_ignore_ascii_case(b".cue")
}

// ---- the cue sheet -----------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
struct CueTrack {
    file: usize,
    n: u8,
    /// Bytes a sector takes in the file (0: not video, music for one).
    raw: u64,
    index0: Option<u64>,
    index1: u64,
    /// Sectors before it that the disc has and the file doesn't.
    pregap: u64,
}

/// "mm:ss:ff" in sectors.
fn msf(s: &str) -> Option<u64> {
    let mut p = s.split(':').map(|x| x.parse::<u64>().ok().filter(|n| *n < 1000));
    let (m, s, f) = (p.next()??, p.next()??, p.next()??);
    (p.next().is_none() && s < 60 && f < 75).then_some((m * 60 + s) * 75 + f)
}

/// The files a cue sheet names, and its tracks.
fn parse_cue(text: &str) -> Option<(Vec<String>, Vec<CueTrack>)> {
    let (mut files, mut tracks) = (Vec::new(), Vec::<CueTrack>::new());
    let mut whole = false; // the last track has its INDEX 01
    for line in text.trim_start_matches('\u{feff}').lines() {
        let line = line.trim();
        let (word, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let rest = rest.trim();
        match word.to_ascii_uppercase().as_str() {
            "FILE" => {
                let name = match rest.strip_prefix('"') {
                    Some(r) => r.split('"').next()?,
                    None => rest.rsplit_once(char::is_whitespace)?.0.trim(),
                };
                if files.len() >= 99 {
                    return None;
                }
                files.push(name.to_string());
            }
            "TRACK" => {
                let (n, mode) = rest.split_once(char::is_whitespace)?;
                if !(whole || tracks.is_empty()) || files.is_empty() || tracks.len() >= 99 {
                    return None;
                }
                let raw = match mode.trim().to_ascii_uppercase().as_str() {
                    "MODE2/2352" | "CDI/2352" => 2352,
                    "MODE2/2336" | "CDI/2336" => 2336,
                    _ => 0,
                };
                tracks.push(CueTrack { file: files.len() - 1, n: n.parse().ok()?, raw, index0: None, index1: 0, pregap: 0 });
                whole = false;
            }
            "INDEX" => {
                let (n, at) = rest.split_once(char::is_whitespace)?;
                let (t, at) = (tracks.last_mut()?, msf(at.trim())?);
                match n.parse::<u8>().ok()? {
                    0 => t.index0 = Some(at),
                    1 => (t.index1, whole) = (at, true),
                    _ => {}
                }
            }
            "PREGAP" => tracks.last_mut()?.pregap = msf(rest)?,
            _ => {}
        }
    }
    (whole && !tracks.is_empty()).then_some((files, tracks))
}

fn read_cue(cue: &Path) -> Option<(Vec<PathBuf>, Vec<CueTrack>)> {
    let m = fs::symlink_metadata(cue).ok()?;
    if !m.is_file() || m.len() > MAX_CUE {
        return None;
    }
    let bytes = fs::read(cue).ok()?;
    let (names, tracks) = parse_cue(&String::from_utf8_lossy(&bytes))?;
    let dir = cue.parent()?;
    let single = names.len() == 1;
    let paths = names.iter().map(|n| {
        // Only a file next to the cue sheet: a path in it could point
        // anywhere. (Sheets made elsewhere often carry one: its last part.)
        let own = n.rsplit(['/', '\\']).next().unwrap_or("");
        let p = dir.join(own);
        if !own.is_empty() && own != ".." && !own.contains(':') && is_file(&p) {
            return Some(p);
        }
        // Renamed since: the .bin with the cue sheet's own name.
        ["bin", "BIN"].iter().map(|x| cue.with_extension(x)).find(|p| single && is_file(p))
    }).collect::<Option<Vec<_>>>()?;
    Some((paths, tracks))
}

fn is_file(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok_and(|m| m.is_file())
}

/// The files that make up the disc of a cue sheet, without the sheet.
pub fn files(cue: &Path) -> Option<Vec<PathBuf>> {
    read_cue(cue).map(|(f, _)| f)
}

// ---- packs -------------------------------------------------------------------

/// The clock of an MPEG-2 pack, without its finer part.
fn clock2(b: &[u8]) -> u64 {
    (b[0] as u64 >> 3 & 7) << 30 | (b[0] as u64 & 3) << 28 | (b[1] as u64) << 20 | (b[2] as u64 >> 3) << 15
        | (b[2] as u64 & 3) << 13 | (b[3] as u64) << 5 | b[4] as u64 >> 3
}

fn put_clock2(b: &mut [u8], v: u64) {
    b[0] = b[0] & 0xC4 | (v >> 30 & 7) as u8 * 8 | (v >> 28 & 3) as u8;
    b[1] = (v >> 20) as u8;
    b[2] = b[2] & 4 | (v >> 15 & 31) as u8 * 8 | (v >> 13 & 3) as u8;
    b[3] = (v >> 5) as u8;
    b[4] = b[4] & 7 | (v & 31) as u8 * 8;
}

/// A packet in a pack: its stream, where its time stamps are (one or two of
/// five bytes), and its data.
pub struct Packet {
    pub id: u8,
    stamps: (usize, usize),
    pub data: (usize, usize),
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

/// Whether a pack starts here, and how long its header is.
fn pack_header(b: &[u8]) -> Option<usize> {
    if b.len() < 14 || b[..4] != [0, 0, 1, 0xBA] {
        return None;
    }
    match b[4] {
        x if x & 0xF0 == 0x20 => Some(12),                        // MPEG-1
        x if x & 0xC0 == 0x40 => Some(14 + (b[13] & 7) as usize), // MPEG-2
        _ => None,
    }
}

fn is_pack(b: &[u8]) -> bool {
    pack_header(b).is_some()
}

/// Whether a stream is sound, by its number.
pub fn is_sound(id: u8) -> bool {
    id & 0xE0 == 0xC0
}

impl Packet {
    pub fn pts(&self, b: &[u8]) -> Option<u64> {
        (self.stamps.1 > 0).then(|| stamp(&b[self.stamps.0..]))
    }
}

/// The video and sound packets of one pack (and on Super Video CDs the
/// private ones: subtitles).
pub fn packets(b: &[u8]) -> Vec<Packet> {
    let mut out = Vec::new();
    let Some(mut p) = pack_header(b) else { return out };
    while b.get(p..p + 3) == Some(&[0, 0, 1]) && p + 6 <= b.len() {
        let (id, end) = (b[p + 3], (p + 6 + be16(b, p + 4).unwrap_or(0) as usize).min(b.len()));
        if id == 0xB9 {
            break;
        }
        if b.get(p + 6).is_some_and(|x| x & 0xC0 == 0x80) && (id == 0xBD || is_sound(id) || id & 0xF0 == 0xE0) && p + 9 <= end {
            // MPEG-2: flags, then a length for all that comes before the data.
            let n = match b[p + 7] >> 6 { 2 => 1, 3 => 2, _ => 0 };
            let data = (p + 9 + b[p + 8] as usize).min(end);
            out.push(Packet { id, stamps: (p + 9, if p + 9 + 5 * n <= data { n } else { 0 }), data: (data, end) });
        } else if is_sound(id) || id & 0xF0 == 0xE0 {
            let mut q = p + 6;
            while q < end && q < p + 22 && b[q] == 0xFF {
                q += 1; // stuffing
            }
            if q + 2 <= end && b[q] & 0xC0 == 0x40 {
                q += 2; // buffer size
            }
            let n = match b.get(q).filter(|_| q < end).map(|x| x >> 4) { Some(2) => 1, Some(3) => 2, _ => 0 };
            if n > 0 && q + 5 * n <= end {
                out.push(Packet { id, stamps: (q, n), data: (q + 5 * n, end) });
            } else if q < end {
                out.push(Packet { id, stamps: (q, 0), data: (q + 1, end) });
            }
        }
        p = end;
    }
    out
}

/// The subtitle channels (0 to 7) a Super Video CD's packs have. The disc says
/// nowhere that it has any, so this looks at [read](first pack, count) in
/// places all over the film.
pub fn subtitle_channels(packs: u64, read: &dyn Fn(u64, u64) -> Vec<u8>) -> Vec<u8> {
    const PLACES: u64 = 16;
    const EACH: u64 = 600; // about 4 seconds
    let mut out = Vec::new();
    for i in 0..PLACES {
        let b = read((packs / PLACES * i).min(packs.saturating_sub(EACH)), EACH.min(packs));
        for p in b.chunks_exact(PACK) {
            for d in packets(p).iter().filter(|d| d.id == 0xBD && d.data.1 - d.data.0 > 5 && p[d.data.0] == 0x70) {
                let n = p[d.data.0 + 1] & 7;
                if !out.contains(&n) {
                    out.push(n);
                }
            }
        }
    }
    out.sort();
    out
}

/// Move a pack's clock and time stamps on by [by].
fn move_on(b: &mut [u8], by: u64) {
    if by == 0 || !is_pack(b) {
        return;
    }
    let mut at = Vec::new();
    if b[4] & 0xC0 == 0x40 {
        let v = clock2(&b[4..]).wrapping_add(by) & CLOCK;
        put_clock2(&mut b[4..9], v);
    } else {
        at.push(4);
    }
    for p in packets(b) {
        at.extend((0..p.stamps.1).map(|i| p.stamps.0 + 5 * i));
    }
    for i in at {
        let v = stamp(&b[i..]).wrapping_add(by) & CLOCK;
        put_stamp(&mut b[i..i + 5], v);
    }
}

// ---- the disc ----------------------------------------------------------------

/// A film track's packs in the .bin, and where they go.
#[derive(Clone, Debug)]
struct Span {
    file: usize,
    raw: u64,
    start: u64,
    sectors: u64,
    /// The first of its packs in what's handed out.
    at: u64,
    /// What to add to its clock (modulo 2^33).
    by: u64,
}

/// Something a menu can play by its number: a track (2 to 99), a track from
/// an entry point on (100 to 599), or a segment (1000 to 2979).
#[derive(Clone, Debug)]
struct Item {
    span: Span,
    /// Where it starts in the film (tracks and entry points).
    at: Option<f64>,
    /// One picture, not moving.
    still: bool,
}

#[derive(Clone, Debug)]
struct DiscFile {
    path: PathBuf,
    len: u64,
    mtime: Option<SystemTime>,
}

#[derive(Clone, Debug)]
pub struct Vcd {
    files: Vec<DiscFile>,
    spans: Vec<Span>,
    pub seconds: f64,
    /// Where each track, and each entry point in one, starts.
    pub chapters: Vec<f64>,
    pub pal: bool,
    /// The disc's version, as in INFO.VCD: (2, 0).
    pub version: (u8, u8),
    /// A Super Video CD (or its relative, HQ-VCD): MPEG-2.
    pub svcd: bool,
    /// Its video says it's 16:9.
    pub wide: bool,
    /// Playback Control, menus worked with numbers: its program as JSON.
    pub menu: Option<String>,
    items: BTreeMap<u16, Item>,
    /// Streams with sound in them (0xC0 and up).
    pub sound: Vec<u8>,
}

/// Reads sectors' contents; how many bytes come before them in a raw sector
/// depends on whether the copy has the sync and address (2352) or not (2336).
struct Reader<'a> {
    f: &'a File,
    raw: u64,
}

impl Reader<'_> {
    fn sectors(&self, at: u64, n: u64) -> io::Result<Vec<u8>> {
        let mut b = vec![0; (n * self.raw) as usize];
        crate::api::read_exact_at(self.f, &mut b, at * self.raw)?;
        let skip = (self.raw - 2328) as usize; // sync and address, subheader
        Ok(b.chunks_exact(self.raw as usize).flat_map(|s| &s[skip..skip + PACK]).copied().collect())
    }
}

/// The times in a stretch of packs: the earliest and the end of the latest.
#[derive(Default)]
struct Times {
    first: Option<u64>,
    last: Option<u64>,
}

fn times(packs: &[u8], frame: u64) -> Times {
    let mut t = Times::default();
    for b in packs.chunks_exact(PACK) {
        for p in packets(b) {
            let Some(v) = p.pts(b) else { continue };
            // A sound packet holds more than one frame; the picture decides.
            let end = v + if p.id >= 0xE0 { frame } else { 2351 };
            if p.id < 0xC0 {
                continue;
            }
            t.first = Some(t.first.map_or(v, |x| x.min(v)));
            t.last = Some(t.last.map_or(end, |x| x.max(end)));
        }
    }
    t
}

/// A picture's length on the clock, its height and whether it's 16:9 (MPEG-2
/// only), from the video's header.
fn picture(packs: &[u8]) -> Option<(u64, u16, bool)> {
    packs.chunks_exact(PACK).find_map(|b| packets(b).iter().filter(|p| p.id >= 0xE0).find_map(|p| {
        let d = &b[p.data.0..p.data.1];
        let h = d.windows(8).find(|w| w[..4] == [0, 0, 1, 0xB3])?;
        let frame = match h[7] & 15 { 1 => 3754, 2 => 3750, 3 => 3600, 5 => 3000, _ => 3003 };
        Some((frame, (h[5] as u16 & 15) << 8 | h[6] as u16, h[7] >> 4 == 3 && b[4] & 0xC0 == 0x40))
    }))
}

fn bcd(b: u8) -> u64 {
    (b >> 4) as u64 * 10 + (b & 15) as u64
}

/// A minute, second and frame in BCD, in sectors from the disc's first.
fn sector(b: &[u8]) -> u64 {
    ((bcd(b[0]) * 60 + bcd(b[1])) * 75 + bcd(b[2])).saturating_sub(150)
}

/// Where a file (or folder) of the disc's own file system is: its first
/// sector, counted from the track's start, and its length.
fn find(r: &Reader, base: u64, path: &[&str]) -> Option<(u64, u64)> {
    let le = |b: &[u8], o: usize| Some(u32::from_le_bytes(b.get(o..o + 4)?.try_into().ok()?) as u64);
    let top = r.sectors(base + 16, 1).ok()?;
    if &top[1..6] != b"CD001" {
        return None;
    }
    let mut at = (le(&top, 158)?, le(&top, 166)?);
    for name in path {
        let mut found = None;
        'dir: for i in 0..at.1.div_ceil(2048).min(32) {
            let b = r.sectors(base + at.0 + i, 1).ok()?;
            let mut o = 0;
            while o + 34 <= 2048 && b[o] >= 34 {
                let n = b.get(o + 33..o + 33 + b[o + 32] as usize)?;
                if n.split(|c| *c == b';').next()?.eq_ignore_ascii_case(name.as_bytes()) {
                    found = Some((le(&b, o + 2)?, le(&b, o + 10)?));
                    break 'dir;
                }
                o += b[o] as usize;
            }
        }
        at = found?;
    }
    Some(at)
}

// ---- menus -------------------------------------------------------------------

/// Steps a menu program can have.
const MAX_LISTS: usize = 4000;

/// A menu program: its steps by their place in it, as JSON. [ext]: selections
/// say where on the picture each choice is.
fn read_menu(psd: &[u8], lot: &[u8], unit: usize, svcd: bool) -> Option<(String, bool)> {
    let start = be16(lot, 2).filter(|o| *o != 0xFFFF).unwrap_or(0);
    let mut todo = vec![start];
    let mut lists = BTreeMap::new();
    let mut areas = false;
    while let Some(at) = todo.pop() {
        if lists.contains_key(&at) || lists.len() >= MAX_LISTS {
            continue;
        }
        let Some((json, next, area)) = read_list(psd.get(at as usize * unit..).unwrap_or(&[]), svcd) else { continue };
        areas |= area;
        lists.insert(at, json);
        todo.extend(next);
    }
    if !lists.contains_key(&start) {
        return None;
    }
    let all: Vec<String> = lists.iter().map(|(k, v)| format!("\"{k}\":{v}")).collect();
    Some((format!("\"start\":{start},\"lists\":{{{}}}", all.join(",")), areas))
}

/// One step, the steps it leads to, and whether it has areas.
fn read_list(b: &[u8], svcd: bool) -> Option<(String, Vec<u16>, bool)> {
    let mut next = Vec::new();
    // Where a button leads: null for nowhere, -2 for "as what's playing".
    let mut to = |o: usize| -> Option<String> {
        Some(match be16(b, o)? {
            0xFFFF => "null".into(),
            0xFFFD | 0xFFFE => "-2".into(),
            x => {
                next.push(x);
                x.to_string()
            }
        })
    };
    // Seconds to wait; -1: for ever.
    let wait = |b: u8| match b { 0..=60 => b as i32, 255 => -1, _ => (b as i32 - 60) * 10 + 60 };
    let (json, area) = match b.first()? {
        0x10 => {
            let items: Option<Vec<String>> = (0..b[1..].first().copied()? as usize).map(|i| be16(b, 14 + 2 * i).map(|x| x.to_string())).collect();
            (format!("{{\"kind\":\"play\",\"prev\":{},\"next\":{},\"back\":{},\"time\":{:.2},\"wait\":{},\"items\":[{}]}}",
                to(4)?, to(6)?, to(8)?, be16(b, 10)? as f64 / 15.0, wait(*b.get(12)?), items?.join(",")), false)
        }
        t @ (0x18 | 0x1A) => {
            let (flags, n) = (*b.get(1)?, *b.get(2)? as usize);
            let head = format!("{{\"kind\":\"select\",\"first\":{},\"prev\":{},\"next\":{},\"back\":{},\"default\":{},\"timeout\":{},\"wait\":{},\"loop\":{},\"item\":{}",
                b.get(3)?, to(6)?, to(8)?, to(10)?, to(12)?, to(14)?, wait(*b.get(16)?), b.get(17)? & 0x7F, be16(b, 18)?);
            let choices: Option<Vec<String>> = (0..n).map(|i| to(20 + 2 * i)).collect();
            let a = 20 + 2 * n;
            // Previous, next, return, default, then each choice.
            let area = b.get(a..a + 16 + 4 * n).filter(|_| *t == 0x1A || svcd && flags & 1 == 1).filter(|a| a.iter().any(|x| *x > 0));
            let shown = area.map_or(String::new(), |a| {
                let all: Vec<String> = a.chunks_exact(4).map(|r| format!("[{},{},{},{}]", r[0], r[1], r[2], r[3])).collect();
                format!(",\"areas\":[{}]", all.join(","))
            });
            (format!("{head},\"choices\":[{}]{shown}}}", choices?.join(",")), area.is_some())
        }
        0x1F => (format!("{{\"kind\":\"end\",\"item\":{}}}", be16(b, 2)?), false),
        _ => return None,
    };
    Some((json, next, area))
}

impl Vcd {
    /// Look at the disc of a cue sheet.
    pub fn open(cue: &Path) -> Result<Vcd, Error> {
        let (paths, tracks) = read_cue(cue).ok_or(Error::NotVideoCd)?;
        let first = tracks[0].clone();
        if first.raw == 0 {
            return Err(Error::NotVideoCd);
        }
        let mut handles = Vec::new();
        let mut files = Vec::new();
        for p in paths {
            let f = File::open(&p)?;
            let m = f.metadata()?;
            files.push(DiscFile { path: p, len: m.len(), mtime: m.modified().ok() });
            handles.push(f);
        }
        let r = Reader { f: &handles[0], raw: first.raw };
        if first.index1 + INFO + 2 > files[0].len / first.raw {
            return Err(Error::NotVideoCd);
        }
        let mut head = r.sectors(first.index1 + INFO, 2)?;
        let svcd = match &head[..8] {
            b"VIDEO_CD" => false,
            b"SUPERVCD" | b"HQ-VCD  " => true,
            // The first karaoke discs: no information, only the films.
            _ if find(&r, first.index1, &["MPEGAV"]).is_some() => {
                head.fill(0);
                false
            }
            _ => return Err(Error::NotVideoCd),
        };
        let (info, entries) = head.split_at(PACK);

        let mut v = Vcd { files, spans: Vec::new(), seconds: 0.0, chapters: Vec::new(), pal: false, svcd, wide: false,
            version: (info[8], info[9]), menu: None, items: BTreeMap::new(), sound: Vec::new() };
        // Where each file and track is on the disc, for the entry points.
        let mut disc_at = 0u64;
        let (mut out, mut clock, mut zero) = (0u64, 0u64, None);
        for (i, t) in tracks.iter().enumerate() {
            let next = tracks.get(i + 1);
            if i > 0 && tracks[i - 1].file != t.file {
                let p = &tracks[i - 1];
                disc_at += v.files[p.file].len / if p.raw == 0 { 2352 } else { p.raw };
            }
            disc_at += t.pregap;
            if i == 0 || t.raw == 0 {
                continue;
            }
            let size = v.files[t.file].len / t.raw;
            let end = next.filter(|n| n.file == t.file).map_or(size, |n| n.index0.unwrap_or(n.index1)).min(size);
            if t.index1 >= end {
                continue;
            }
            let r = Reader { f: &handles[t.file], raw: t.raw };
            // Its packs, without the empty sectors around them.
            let n = LOOK.min(end - t.index1);
            let a = r.sectors(t.index1, n)?;
            let Some(lead) = a.chunks_exact(PACK).position(is_pack) else { continue };
            let start = t.index1 + lead as u64;
            let n = LOOK.min(end - start);
            let z = r.sectors(end - n, n)?;
            let tail = z.chunks_exact(PACK).rev().position(is_pack).unwrap_or(0) as u64;
            let (sectors, a) = (end - tail - start, &a[lead * PACK..]);

            let (frame, height, wide) = picture(a).unwrap_or((3003, 240, false));
            let from = times(a, frame).first.unwrap_or(0);
            let to = times(&z, frame).last.filter(|e| *e > from).unwrap_or(from + sectors * 1200);
            let zero = *zero.get_or_insert_with(|| {
                v.pal = height == 288 || height == 576;
                v.wide = wide;
                clock = from;
                from
            });
            for p in a.chunks_exact(PACK).flat_map(packets).filter(|p| is_sound(p.id)) {
                if !v.sound.contains(&p.id) {
                    v.sound.push(p.id);
                }
            }
            let begins = (clock - zero) as f64 / 90_000.0;
            v.chapters.push(begins);
            let span = Span { file: t.file, raw: t.raw, start, sectors, at: 0, by: 0 };
            v.items.insert(t.n as u16, Item { span: span.clone(), at: Some(begins), still: false });
            // The entry points: the track's start, and further on in it.
            for e in 0..be16(entries, 10).unwrap_or(0).min(500) as usize {
                let no = 100 + e as u16;
                let e = &entries[12 + 4 * e..16 + 4 * e];
                let Some(at) = sector(&e[1..]).checked_sub(disc_at).filter(|a| bcd(e[0]) == t.n as u64 && *a < end - tail) else { continue };
                if at <= start + 150 {
                    v.items.insert(no, Item { span: span.clone(), at: Some(begins), still: false });
                    continue;
                }
                let b = r.sectors(at, 60.min(end - at))?;
                if let Some(x) = times(&b, frame).first.filter(|x| *x > from && *x < to) {
                    let begins = (clock - zero + x - from) as f64 / 90_000.0;
                    v.chapters.push(begins);
                    v.items.insert(no, Item { span: Span { start: at, sectors: end - tail - at, ..span }, at: Some(begins), still: false });
                }
            }
            v.spans.push(Span { file: t.file, raw: t.raw, start, sectors, at: out, by: clock.wrapping_sub(from) & CLOCK });
            out += sectors;
            clock += to - from;
            v.seconds = (clock - zero) as f64 / 90_000.0;
        }
        if v.spans.is_empty() {
            return Err(Error::NotVideoCd);
        }
        v.read_segments(info, &r, &first)?;
        v.menu = v.read_menus(info, &r, first.index1);
        v.sound.sort();
        v.chapters.sort_by(f64::total_cmp);
        v.chapters.dedup_by(|b, a| *b - *a < 1.0);
        Ok(v)
    }

    /// The stills and clips on the first track, 150 sectors for each segment.
    fn read_segments(&mut self, info: &[u8], r: &Reader, first: &CueTrack) -> io::Result<()> {
        let from = first.index1 + sector(&info[0x30..]);
        let n = (be16(info, 0x36).unwrap_or(0) as usize).min(1980);
        let kinds = &info[0x38..0x38 + n];
        let mut i = 0;
        while i < n {
            // A long one goes on over the segments after it.
            let more = kinds[i + 1..].iter().take_while(|k| **k & 0x20 != 0).count();
            let (start, sectors) = (from + 150 * i as u64, 150 * (1 + more as u64));
            if start < 150 || start + sectors > self.files[first.file].len / first.raw {
                break;
            }
            let last = r.sectors(start + sectors - 150, 150)?;
            let empty = last.chunks_exact(PACK).rev().position(is_pack).unwrap_or(150) as u64;
            if sectors > empty {
                let span = Span { file: first.file, raw: first.raw, start, sectors: sectors - empty, at: 0, by: 0 };
                self.items.insert(1000 + i as u16, Item { span, at: None, still: matches!(kinds[i] >> 2 & 7, 1 | 2 | 5 | 6) });
            }
            i += 1 + more;
        }
        Ok(())
    }

    fn read_menus(&self, info: &[u8], r: &Reader, base: u64) -> Option<String> {
        let size = u32::from_be_bytes(info[0x2C..0x30].try_into().ok()?) as u64;
        if size == 0 {
            return None;
        }
        let read = |at: u64, len: u64| -> Option<Vec<u8>> {
            let b = r.sectors(base + at, len.div_ceil(2048).clamp(1, 256)).ok()?;
            Some(b.chunks_exact(PACK).flat_map(|s| &s[..2048]).copied().collect())
        };
        let unit = info[0x33].max(1) as usize;
        let plain = read_menu(&read(INFO + 34, size)?, &read(INFO + 2, 65536)?, unit, self.svcd);
        // A second copy on some discs also says where the choices are, for a mouse.
        let ext = |name: [&str; 2]| {
            let (p, l) = (find(r, base, &["EXT", name[0]])?, find(r, base, &["EXT", name[1]])?);
            read_menu(&read(p.0, p.1)?, &read(l.0, l.1.min(65536))?, unit, self.svcd).filter(|m| m.1)
        };
        let (menu, _) = match plain {
            Some((_, true)) => plain,
            _ => ext(["PSD_X.VCD", "LOT_X.VCD"]).or(plain),
        }?;
        let items: Vec<String> = self.items.iter().map(|(n, i)| match i.at {
            Some(at) => format!("\"{n}\":{{\"at\":{at:.3}}}"),
            None => format!("\"{n}\":{{\"still\":{}}}", i.still),
        }).collect();
        Some(format!("{{{menu},\"items\":{{{}}},\"seconds\":{:.3}}}", items.join(","), self.seconds))
    }

    /// Bytes handed out in all.
    pub fn size(&self) -> u64 {
        self.spans.last().map_or(0, |s| (s.at + s.sectors) * PACK as u64)
    }

    /// The files are still the ones that were looked at.
    pub fn unchanged(&self) -> bool {
        self.files.iter().all(|f| fs::metadata(&f.path).is_ok_and(|m| m.len() == f.len && m.modified().ok() == f.mtime))
    }

    /// The chapters as a player reads them from a file (FFmpeg's format).
    pub fn chapter_file(&self) -> String {
        let mut s = String::from(";FFMETADATA1\n");
        for (i, c) in self.chapters.iter().enumerate() {
            let end = self.chapters.get(i + 1).copied().unwrap_or(self.seconds);
            s += &format!("[CHAPTER]\nTIMEBASE=1/1000\nSTART={:.0}\nEND={:.0}\n", c * 1000.0, end * 1000.0);
        }
        s
    }
}

/// The disc's films as one MPEG file, or one of its items, for one request.
pub struct Source {
    vcd: Arc<Vcd>,
    item: Option<[Span; 1]>,
    files: Vec<File>,
}

impl Source {
    pub fn new(vcd: Arc<Vcd>) -> io::Result<Source> {
        let files = vcd.files.iter().map(|f| File::open(&f.path)).collect::<io::Result<_>>()?;
        Ok(Source { vcd, item: None, files })
    }

    /// The item with this number (see [`Item`]).
    pub fn item(vcd: Arc<Vcd>, n: u16) -> Option<Source> {
        let span = vcd.items.get(&n)?.span.clone();
        Some(Source { item: Some([span]), ..Source::new(vcd).ok()? })
    }

    fn spans(&self) -> &[Span] {
        self.item.as_ref().map_or(&self.vcd.spans, |i| i)
    }
}

impl RangeSource for Source {
    fn size(&self) -> u64 {
        self.spans().last().map_or(0, |s| (s.at + s.sectors) * PACK as u64)
    }

    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        for (f, d) in self.files.iter().zip(&self.vcd.files) {
            let m = f.metadata()?;
            if m.len() != d.len || m.modified().ok() != d.mtime {
                return Err(io::Error::other("disc image changed while being served"));
            }
        }
        const P: u64 = PACK as u64;
        let mut done = 0;
        while done < buf.len() {
            let at = offset + done as u64;
            let pack = at / P;
            let i = self.spans().partition_point(|s| s.at + s.sectors <= pack);
            let s = self.spans().get(i).ok_or(io::ErrorKind::UnexpectedEof)?;
            let from = pack - s.at;
            let skip = (at % P) as usize;
            let n = ((skip + buf.len() - done) as u64).div_ceil(P).min(s.sectors - from).min(128);
            let mut b = Reader { f: &self.files[s.file], raw: s.raw }.sectors(s.start + from, n)?;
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

    /// A pack with one video packet (and a header, in the first of a track).
    fn pack(clock: u64, pts: u64, header: bool) -> Vec<u8> {
        let mut b = vec![0u8; PACK];
        b[..12].copy_from_slice(&[0, 0, 1, 0xBA, 0x21, 0, 1, 0, 1, 0x80, 0, 1]);
        put_stamp(&mut b[4..9], clock);
        b[12..18].copy_from_slice(&[0, 0, 1, 0xE0, 9, 2]); // to the pack's end
        b[18..25].copy_from_slice(&[0x60, 0x20, 0x21, 0, 1, 0, 1]);
        put_stamp(&mut b[20..25], pts);
        if header {
            b[25..33].copy_from_slice(&[0, 0, 1, 0xB3, 0x16, 0x01, 0x20, 0x83]); // 352x288, 25 a second
        }
        b
    }

    fn raw(payload: &[u8]) -> Vec<u8> {
        let mut s = vec![0u8; 2352];
        s[24..24 + payload.len()].copy_from_slice(payload);
        s
    }

    fn disc(name: &str, magic: &[u8]) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("beamdisc-vcd-{name}-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let mut bin = Vec::new();
        for i in 0..300u64 {
            let mut d = vec![0u8; 2048];
            if i == 150 {
                d[..8].copy_from_slice(magic);
                d[8] = 2;
            } else if i == 151 {
                d[..8].copy_from_slice(b"ENTRYVCD");
                d[11] = 3;
                // Track 2, track 3, and 200 sectors into track 3 (all + 2 s).
                for (k, (t, s)) in [(2u8, 450u64), (3, 1050 + 150), (3, 1250 + 150)].iter().enumerate() {
                    let b = |n: u64| (n / 10 * 16 + n % 10) as u8;
                    d[12 + 4 * k..16 + 4 * k].copy_from_slice(&[*t, b(s / 4500), b(s / 75 % 60), b(s % 75)]);
                }
            }
            bin.extend(raw(&d));
        }
        // Track 2: 10 empty sectors, 500 packs, 90 empty. Track 3: 400 packs.
        // One picture (3600) each, the clock 9000 behind.
        for i in 0..600u64 {
            bin.extend(if (10..510).contains(&i) { raw(&pack((i - 10) * 3600, 9000 + (i - 10) * 3600, i == 10)) } else { raw(&[]) });
        }
        for _ in 0..150 {
            bin.extend(raw(&[]));
        }
        for i in 0..400u64 {
            bin.extend(raw(&pack(i * 3600, 9000 + i * 3600, i == 0)));
        }
        fs::write(dir.join("X.BIN"), bin).unwrap();
        let cue = dir.join("x.cue");
        fs::write(&cue, "FILE \"C:\\rips\\X.BIN\" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n  TRACK 02 MODE2/2352\r\n    INDEX 01 00:04:00\r\n  TRACK 03 MODE2/2352\r\n    INDEX 00 00:12:00\r\n    INDEX 01 00:14:00\r\n").unwrap();
        cue
    }

    #[test]
    fn stamps_come_back() {
        let mut b = [0x21, 0, 1, 0, 1];
        for v in [0, 1, 9000, 0x1_2345_6789, CLOCK] {
            put_stamp(&mut b, v);
            assert_eq!((stamp(&b), b[0] & 0xF1, b[2] & 1, b[4] & 1), (v, 0x21, 1, 1));
        }
    }

    #[test]
    fn tracks_become_one_film() {
        let cue = disc("film", b"VIDEO_CD");
        let v = Vcd::open(&cue).unwrap();
        assert_eq!((v.spans.len(), v.pal, v.svcd, v.version, &v.menu), (2, true, false, (2, 0), &None));
        assert_eq!(v.size(), 900 * PACK as u64);
        assert_eq!(v.seconds, 36.0);
        assert_eq!(v.chapters, [0.0, 20.0, 28.0]);
        assert!(v.chapter_file().contains("START=20000\nEND=28000\n"));

        let s = Source::new(Arc::new(v)).unwrap();
        let mut all = vec![0; s.size() as usize];
        s.read_exact_at(0, &mut all).unwrap();
        // One picture after another, across the tracks.
        for (i, b) in all.chunks_exact(PACK).enumerate() {
            assert_eq!(packets(b)[0].pts(b), Some(9000 + i as u64 * 3600), "pack {i}");
            assert_eq!(stamp(&b[4..]), i as u64 * 3600);
        }
        // Any piece of it is the same as that piece of the whole.
        for (at, n) in [(0, 1), (2323, 2), (500 * PACK - 7, 5000), (499 * PACK + 3, 300_000), (all.len() - 1, 1)] {
            let mut b = vec![0; n];
            s.read_exact_at(at as u64, &mut b).unwrap();
            assert!(b == all[at..at + n], "{at}+{n}");
        }
        assert!(s.read_exact_at(all.len() as u64, &mut [0]).is_err());
        fs::remove_dir_all(cue.parent().unwrap()).unwrap();
    }

    #[test]
    fn subtitles_are_found() {
        // An MPEG-2 pack with a piece of channel 2's.
        let mut sub = vec![0u8; PACK];
        sub[..14].copy_from_slice(&[0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xC3, 0xF8]);
        sub[14..29].copy_from_slice(&[0, 0, 1, 0xBD, 0, 60, 0x80, 0x80, 5, 0x21, 0, 1, 0, 1, 0x70]);
        sub[29..33].copy_from_slice(&[2, 0x80, 0, 1]);
        let film = |with: bool| move |at: u64, n: u64| -> Vec<u8> {
            (at..at + n).flat_map(|i| if with && i % 5000 == 5 { sub.clone() } else { pack(i, i, false) }).collect()
        };
        assert_eq!(subtitle_channels(80_000, &film.clone()(true)), [2]);
        assert!(subtitle_channels(80_000, &film.clone()(false)).is_empty());
        assert_eq!(subtitle_channels(40, &film(true)), [2]);
        assert!(subtitle_channels(0, &|_, _| Vec::new()).is_empty());
    }

    #[test]
    fn other_discs_are_left_alone() {
        let cue = disc("game", b"PLAYSTAT");
        assert_eq!(Vcd::open(&cue).unwrap_err(), Error::NotVideoCd);
        fs::remove_dir_all(cue.parent().unwrap()).unwrap();
    }

    #[test]
    fn a_menu_program() {
        let mut p = vec![0u8; 80];
        // 0: play track 2, then the selection at 2.
        p[..16].copy_from_slice(&[0x10, 1, 0, 1, 255, 255, 0, 2, 255, 255, 0, 30, 70, 0, 0, 2]);
        // 16: still 1000, choices from 5: nowhere and the end; with areas.
        p[16..36].copy_from_slice(&[0x1A, 1, 2, 5, 0, 2, 255, 255, 255, 255, 0, 0, 255, 254, 255, 255, 255, 1, 3, 232]);
        p[36..40].copy_from_slice(&[255, 255, 0, 9]);
        p[60..64].copy_from_slice(&[10, 20, 30, 40]);
        p[72..80].copy_from_slice(&[0x1F, 0, 0, 0, 0, 0, 0, 0]);
        let (m, areas) = read_menu(&p, &[0, 0, 0, 0], 8, false).unwrap();
        assert!(areas);
        assert_eq!(m, concat!("\"start\":0,\"lists\":{",
            "\"0\":{\"kind\":\"play\",\"prev\":null,\"next\":2,\"back\":null,\"time\":2.00,\"wait\":160,\"items\":[2]},",
            "\"2\":{\"kind\":\"select\",\"first\":5,\"prev\":null,\"next\":null,\"back\":0,\"default\":-2,\"timeout\":null,\"wait\":-1,\"loop\":1,\"item\":1000,",
            "\"choices\":[null,9],\"areas\":[[0,0,0,0],[0,0,0,0],[0,0,0,0],[0,0,0,0],[0,0,0,0],[10,20,30,40]]},",
            "\"9\":{\"kind\":\"end\",\"item\":0}}"));
        // Cut short, or not a program at all.
        for n in 0..p.len() {
            read_menu(&p[..n], &[], 8, true);
        }
        assert!(read_menu(&[7; 64], &[0, 0, 0, 0], 8, false).is_none());
    }

    #[test]
    fn mpeg2_packs() {
        let mut b = vec![0u8; PACK];
        b[..14].copy_from_slice(&[0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0, 0, 3, 0xF8]);
        for v in [0, 1, 0x1_2345_6789, CLOCK] {
            put_clock2(&mut b[4..9], v);
            assert_eq!((clock2(&b[4..]), b[4] & 0xC4, b[6] & 4, b[8] & 7), (v, 0x44, 4, 4));
        }
        put_clock2(&mut b[4..9], 100);
        b[14..28].copy_from_slice(&[0, 0, 1, 0xE0, 8, 0xF8, 0x81, 0x80, 7, 0x21, 0, 1, 0, 1]);
        put_stamp(&mut b[23..28], 5000);
        move_on(&mut b, 50);
        let p = &packets(&b)[0];
        assert_eq!((clock2(&b[4..]), p.pts(&b), p.data.0), (150, Some(5050), 30));
    }

    #[test]
    fn odd_cue_sheets() {
        assert!(parse_cue("").is_none());
        assert!(parse_cue("TRACK 01 MODE2/2352\nINDEX 01 00:00:00").is_none()); // no file
        assert!(parse_cue("FILE a.bin BINARY\nTRACK 01 MODE2/2352").is_none()); // no index
        assert!(parse_cue("FILE \"a\" BINARY\nTRACK 01 AUDIO\nINDEX 01 00:61:00").is_none());
        assert!(parse_cue("FILE \"a\" BINARY\nTRACK x\nINDEX 01").is_none());
        let (f, t) = parse_cue("\u{feff}FILE my disc.bin BINARY\n track 01 mode2/2336\n index 01 00:00:00\n TRACK 02 AUDIO\n INDEX 01 01:00:01").unwrap();
        assert_eq!((f[0].as_str(), t[0].raw, t[1].raw, t[1].index1), ("my disc.bin", 2336, 0, 4501));
    }

    #[test]
    fn junk_packs_dont_panic() {
        let mut x = 12345u32;
        for i in 0..20_000 {
            let mut b = pack(5, 6, true);
            for _ in 0..1 + i % 30 {
                x = x.wrapping_mul(1664525).wrapping_add(1013904223);
                b[12 + (x >> 8) as usize % 60] = (x >> 24) as u8;
            }
            move_on(&mut b, 77);
            packets(&b);
            picture(&b);
        }
        packets(&[0, 0, 1, 0xBA]);
    }
}
