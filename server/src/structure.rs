//! What is on a disc: its titles (DVD) or playlists (Blu-ray), how long each
//! one is, its chapters and languages, which are menus and which are the
//! programme, and what each file is for. Read from the disc's own tables,
//! never from its video. (A DVD keeps its buttons in navigation packs among
//! the video; a few of those are looked at to tell games from programmes.)
//!
//! The result is a small JSON document (a few KB) cached per disc in the
//! server's data folder. Only these tables are read and stored: no audio,
//! video or menu data is ever copied.
//!
//!  - DVD-Video: VIDEO_TS.IFO (the title table, first-play and menus) and
//!    each VTS_nn_0.IFO (title lengths, chapters, audio and subtitle
//!    languages, menus).
//!  - Blu-ray: BDMV/index.bdmv (first play, top menu, titles, HDMV or BD-J)
//!    and BDMV/PLAYLIST/*.mpls (playlist lengths, chapters, languages).
//!
//! All of it is untrusted: every read goes through bounds-checked helpers
//! that return None past the end, counts are capped, and a malformed table
//! just leaves that part out.

use std::collections::HashMap;
use std::io;

use crate::discfs::{DiscFs, Entry};
use crate::json::string;

/// Bump when the parser's output changes, so cached entries are redone.
pub const VERSION: u32 = 6;

const MAX_IFO: u64 = 4 << 20;
const MAX_INDEX: u64 = 1 << 20;
const MAX_MPLS: u64 = 512 << 10;
const MAX_PLAYLISTS: usize = 2000;
/// Shorter than this a title is a "clip": warnings, logos, bumpers.
const CLIP_SECONDS: f64 = 60.0;
/// The main programme: at least this long, and at least half the longest.
const MAIN_SECONDS: f64 = 20.0 * 60.0;
/// A DVD title with buttons whose program chains are this short on average
/// is a game, a gallery or a menu. Films with buttons run as one long chain.
const INTERACTIVE_CHAIN: f64 = 120.0;
/// Likewise one cut into cells this short, with buttons in most of them: a
/// slide show the viewer pages through.
const SLIDE_SECONDS: f64 = 15.0;
/// Cells looked at per title when looking for buttons.
const BUTTON_SAMPLES: usize = 24;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Class {
    /// The film, or an episode (TV discs have several).
    Main,
    /// A featurette, trailer, documentary...
    Extra,
    /// Under a minute: warnings, logos, transitions.
    Clip,
    /// Blu-ray: a few clips repeated over and over, a menu's background
    /// loop (it can be hours long).
    Loop,
    /// DVD: a title worked with buttons rather than watched: a game, a
    /// picture gallery, or a menu the disc keeps in a title.
    Interactive,
}

impl Class {
    fn name(self) -> &'static str {
        match self {
            Class::Main => "main",
            Class::Extra => "extra",
            Class::Clip => "clip",
            Class::Loop => "loop",
            Class::Interactive => "interactive",
        }
    }
}

/// What says whether a DVD title is there to be watched or worked.
#[derive(Debug, Default)]
struct Shape {
    chains: usize,
    cells: usize,
    /// The title table says its buttons have commands. Not enough by itself:
    /// many films with no buttons at all carry it, and some galleries don't.
    button_flag: bool,
    /// First and last VOBU of each cell, as blocks from the start of the
    /// title set's video.
    vobus: Vec<(u32, u32)>,
}

impl Shape {
    fn slides(&self, seconds: f64) -> bool {
        self.cells >= 8 && seconds / self.cells as f64 <= SLIDE_SECONDS
    }

    /// Worth reading navigation packs for.
    fn maybe_interactive(&self, seconds: f64) -> bool {
        self.slides(seconds)
            || (self.button_flag && self.chains > 0 && seconds / self.chains as f64 <= INTERACTIVE_CHAIN)
    }

    /// `with_buttons` of the `looked_at` navigation packs had buttons.
    fn interactive(&self, seconds: f64, with_buttons: usize, looked_at: usize) -> bool {
        if with_buttons == 0 || self.chains == 0 {
            return false;
        }
        seconds / self.chains as f64 <= INTERACTIVE_CHAIN
            || (self.slides(seconds) && with_buttons * 10 >= looked_at * 8)
    }
}

pub fn classify(seconds: f64, longest: f64) -> Class {
    if seconds < CLIP_SECONDS {
        Class::Clip
    } else if seconds >= MAIN_SECONDS && seconds >= longest * 0.5 {
        Class::Main
    } else {
        Class::Extra
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Track {
    /// ISO 639 code as the disc gives it ("en", "eng"), or empty.
    pub lang: String,
    /// Audio: "ac3", "dts", "lpcm"... Subtitles: "dvdsub", "pgs", "text".
    pub codec: String,
    pub channels: u8,
    /// DVD code extension: "commentary", "visually impaired"...
    pub note: String,
    /// DVD: the MPEG-PS stream ids this track can be muxed under, best
    /// first, as players (mpv's "src-id") number them. Audio: one, from its
    /// format and physical stream (AC-3 0x80+n, DTS 0x88+n, LPCM 0xA0+n,
    /// MPEG 0x1C0+n). Subtitles: 0x20+n for the widescreen and letterbox
    /// copies of a 16:9 title, or the 4:3 one.
    /// Empty when the title's program chain couldn't be read.
    pub ids: Vec<u16>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Title {
    /// DVD: title number (1-based, as remotes and mpv count them minus one).
    /// Blu-ray: playlist number (00800.mpls = 800).
    pub n: u32,
    pub seconds: f64,
    pub chapters: u32,
    pub angles: u8,
    pub audio: Vec<Track>,
    pub subs: Vec<Track>,
    pub class: Class,
    /// DVD: title set number. Blu-ray: unused (0).
    pub vts: u8,
    /// Blu-ray: other playlist numbers with exactly the same content.
    pub same_as: Vec<u32>,
    /// DVD: the picture shape the title set declares (true = 16:9, false =
    /// 4:3). A player sets the screen from this; the video stream's own flag
    /// can disagree with it, and then the disc's declaration is the right one.
    pub wide: Option<bool>,
}

#[derive(Debug, Default, PartialEq)]
pub struct Structure {
    pub kind: &'static str, // "dvd" or "bluray"
    /// DVD: a first-play program runs when the disc starts. Blu-ray: "hdmv",
    /// "bdj" or empty for the First Play object.
    pub first_play: String,
    /// DVD: menus in VIDEO_TS (title menu). Blu-ray: top menu "hdmv"/"bdj".
    pub top_menu: String,
    /// DVD: menu program chains per title set (index 0 = title set 1).
    pub vts_menus: Vec<u32>,
    /// Blu-ray: index.bdmv titles in order: "hdmv" or "bdj".
    pub bd_titles: Vec<&'static str>,
    pub titles: Vec<Title>,
    /// Blu-ray: playlists shorter than CLIP_SECONDS, counted rather than listed.
    pub short_playlists: u32,
    /// What each file is for: (name, size, role).
    pub files: Vec<(String, u64, String)>,
}

/// Read a disc's structure. None if it has neither VIDEO_TS nor BDMV.
pub fn read(fs: &dyn DiscFs) -> io::Result<Option<Structure>> {
    if let Some(s) = read_bluray(fs)? {
        return Ok(Some(s));
    }
    read_dvd(fs)
}

// ---- bounds-checked readers -------------------------------------------------

fn be16(b: &[u8], o: usize) -> Option<u16> {
    Some(u16::from_be_bytes(b.get(o..o.checked_add(2)?)?.try_into().ok()?))
}
fn be32(b: &[u8], o: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(o..o.checked_add(4)?)?.try_into().ok()?))
}
fn u8at(b: &[u8], o: usize) -> Option<u8> {
    b.get(o).copied()
}
/// A language code: printable ASCII letters only, else empty.
fn lang(b: Option<&[u8]>) -> String {
    match b {
        Some(l) if l.iter().all(|c| c.is_ascii_alphabetic()) => String::from_utf8_lossy(l).to_ascii_lowercase(),
        _ => String::new(),
    }
}

// ---- DVD-Video ---------------------------------------------------------------

fn read_dvd(fs: &dyn DiscFs) -> io::Result<Option<Structure>> {
    let Some(entries) = fs.list(&["VIDEO_TS"])? else { return Ok(None) };
    let Some(vmg) = fs.read(&["VIDEO_TS", "VIDEO_TS.IFO"], MAX_IFO)? else { return Ok(None) };
    if vmg.get(..12) != Some(b"DVDVIDEO-VMG") {
        return Ok(None);
    }
    let mut s = Structure { kind: "dvd", ..Default::default() };
    s.first_play = if be32(&vmg, 0x84).unwrap_or(0) != 0 { "yes".into() } else { String::new() };
    let vmgm_sector = be32(&vmg, 0xC8).unwrap_or(0) as usize;
    s.top_menu = if vmgm_sector != 0 { menu_count(&vmg, vmgm_sector).to_string() } else { "0".into() };
    let n_vts = be16(&vmg, 0x3E).unwrap_or(0).min(99) as usize;

    // Title search pointers: title number -> title set and its title number there.
    let tt = be32(&vmg, 0xC4).unwrap_or(0) as usize * 2048;
    let n_titles = be16(&vmg, tt).unwrap_or(0).min(99) as usize;
    let mut raw = Vec::new();
    for i in 0..n_titles {
        let e = tt + 8 + i * 12;
        let (Some(angles), Some(ptts), Some(vts), Some(ttn)) =
            (u8at(&vmg, e + 1), be16(&vmg, e + 2), u8at(&vmg, e + 6), u8at(&vmg, e + 7)) else { break };
        // Playback type, bit 3: the title has button commands.
        let buttons = u8at(&vmg, e).unwrap_or(0) & 8 != 0;
        raw.push((i as u32 + 1, angles, ptts as u32, vts, ttn, buttons));
    }

    // Each title set's IFO, read once.
    let mut sets: HashMap<u8, Option<Vec<u8>>> = HashMap::new();
    s.vts_menus = vec![0; n_vts];
    for v in 1..=n_vts as u8 {
        let ifo = fs.read(&["VIDEO_TS", &format!("VTS_{v:02}_0.IFO")], MAX_IFO)?
            .filter(|b| b.get(..12) == Some(b"DVDVIDEO-VTS"));
        if let Some(b) = &ifo {
            let m = be32(b, 0xD0).unwrap_or(0) as usize;
            s.vts_menus[v as usize - 1] = if m != 0 { menu_count(b, m) } else { 0 };
        }
        sets.insert(v, ifo);
    }

    let mut titles = Vec::new();
    let mut interactive = Vec::new();
    for (n, angles, ptts, vts, ttn, button_flag) in raw {
        let mut t = Title { n, seconds: 0.0, chapters: ptts, angles, audio: Vec::new(), subs: Vec::new(),
                            class: Class::Clip, vts, same_as: Vec::new(), wide: None };
        if let Some(Some(ifo)) = sets.get(&vts) {
            t.wide = u8at(ifo, 0x200).map(|b| (b >> 2) & 3 == 3);
            let mut shape = Shape { button_flag, ..Default::default() };
            dvd_title(ifo, ttn, &mut t, &mut shape);
            if shape.maybe_interactive(t.seconds) {
                let (with, of) = count_buttons(fs, &entries, vts, &shape.vobus);
                if shape.interactive(t.seconds, with, of) {
                    interactive.push(n);
                }
            }
        }
        titles.push(t);
    }
    // A long game mustn't make the real programme look short beside it.
    let longest = titles.iter().filter(|t| !interactive.contains(&t.n)).map(|t| t.seconds).fold(0.0, f64::max);
    for t in &mut titles {
        t.class = if interactive.contains(&t.n) { Class::Interactive } else { classify(t.seconds, longest) };
    }

    // What each file is for.
    let mut files: Vec<&Entry> = entries.iter().filter(|e| !e.is_dir).collect();
    files.sort_by(|a, b| a.name.to_ascii_uppercase().cmp(&b.name.to_ascii_uppercase()));
    for e in files.into_iter().take(200) {
        s.files.push((e.name.clone(), e.size, dvd_file_role(&e.name, &titles)));
    }
    s.titles = titles;
    Ok(Some(s))
}

/// How many of a sample of a title's cells have buttons, and how many were
/// looked at. Buttons are in the navigation pack that opens each VOBU; a cell
/// often gets them only at its end, so both its first and last are read.
/// What can't be read counts as no buttons.
fn count_buttons(fs: &dyn DiscFs, entries: &[Entry], vts: u8, vobus: &[(u32, u32)]) -> (usize, usize) {
    let step = vobus.len().div_ceil(BUTTON_SAMPLES).max(1);
    let mut want: Vec<u64> = vobus.iter().step_by(step).flat_map(|&(a, b)| [a as u64, b as u64]).collect();
    want.sort_unstable();
    want.dedup();
    let (mut with, mut of) = (0, 0);
    // The video is split over VTS_nn_1.VOB to VTS_nn_9.VOB, counted as one.
    let mut base = 0u64;
    for part in 1..=9 {
        let name = format!("VTS_{vts:02}_{part}.VOB");
        let Some(e) = entries.iter().find(|e| !e.is_dir && e.name.eq_ignore_ascii_case(&name)) else { break };
        let end = base + e.size / 2048;
        let here: Vec<u64> = want.iter().filter(|&&n| n >= base && n < end).map(|n| n - base).collect();
        if !here.is_empty() {
            for b in fs.blocks(&["VIDEO_TS", &name], &here).unwrap_or_default().into_iter().flatten() {
                if let Some(buttons) = nav_buttons(&b) {
                    of += 1;
                    with += (buttons > 0) as usize;
                }
            }
        }
        base = end;
    }
    (with, of)
}

/// The number of buttons a navigation pack puts up, or None if the block
/// isn't one. Its PCI packet: private stream 2, substream 0, then the data.
fn nav_buttons(b: &[u8]) -> Option<u8> {
    if b.get(0x26..0x2A)? != [0, 0, 1, 0xBF] || u8at(b, 0x2C)? != 0 {
        return None;
    }
    const HLI: usize = 0x2D + 0x60; // highlight information
    let status = be16(b, HLI)? & 3;
    Some(if status == 0 { 0 } else { u8at(b, HLI + 17)? & 0x3F })
}

/// Length, chapters' program chains, and languages of title `ttn` in a
/// title set IFO.
fn dvd_title(ifo: &[u8], ttn: u8, t: &mut Title, shape: &mut Shape) {
    let ptt = be32(ifo, 0xC8).unwrap_or(0) as usize * 2048;
    let pgcit = be32(ifo, 0xCC).unwrap_or(0) as usize * 2048;
    if ptt == 0 || pgcit == 0 || ttn == 0 {
        return;
    }
    // Part-of-title table: per title, a run of (PGC number, program) pairs.
    let n = be16(ifo, ptt).unwrap_or(0) as usize;
    let last = be32(ifo, ptt + 4).unwrap_or(0) as usize;
    let i = ttn as usize - 1;
    if i >= n.min(99) {
        return;
    }
    let Some(start) = be32(ifo, ptt + 8 + i * 4) else { return };
    let end = if i + 1 < n { be32(ifo, ptt + 8 + (i + 1) * 4).unwrap_or(0) as usize } else { last + 1 };
    let (start, end) = (start as usize, end.min(start as usize + 4 * 999));
    let mut pgcs: Vec<u16> = Vec::new();
    let mut p = start;
    while p + 4 <= end {
        let Some(pgcn) = be16(ifo, ptt + p) else { break };
        if !pgcs.contains(&pgcn) {
            pgcs.push(pgcn);
        }
        p += 4;
    }
    let n_pgc = be16(ifo, pgcit).unwrap_or(0) as usize;
    let mut first_pgc = None;
    for &pgcn in pgcs.iter().take(99) {
        if pgcn == 0 || pgcn as usize > n_pgc {
            continue;
        }
        let Some(off) = be32(ifo, pgcit + 8 + (pgcn as usize - 1) * 8 + 4) else { continue };
        let pgc = pgcit + off as usize;
        t.seconds += pgc_seconds(ifo, pgc).unwrap_or(0.0);
        first_pgc.get_or_insert(pgc);
        shape.chains += 1;
        let cells = u8at(ifo, pgc + 3).unwrap_or(0) as usize;
        let table = be16(ifo, pgc + 0xE8).unwrap_or(0) as usize;
        for c in 0..if table == 0 { 0 } else { cells } {
            let at = pgc + table + c * 24;
            let (Some(first), Some(last)) = (be32(ifo, at + 8), be32(ifo, at + 16)) else { break };
            shape.cells += 1;
            shape.vobus.push((first, last));
        }
    }

    // Streams declared for the title set, kept if the title's PGC enables them.
    // A 16:9 title set (video attributes at 0x200) has its subtitles in up to
    // three copies laid out for different displays.
    let wide = u8at(ifo, 0x200).map_or(false, |b| (b >> 2) & 3 == 3);
    let audio_n = be16(ifo, 0x202).unwrap_or(0).min(8) as usize;
    for k in 0..audio_n {
        let a = 0x204 + k * 8;
        let mut physical = None;
        if let Some(pgc) = first_pgc {
            let ctl = be16(ifo, pgc + 0x0C + k * 2).unwrap_or(0);
            if ctl & 0x8000 == 0 {
                continue;
            }
            physical = Some((ctl >> 8) & 7);
        }
        let (Some(b0), Some(b1)) = (u8at(ifo, a), u8at(ifo, a + 1)) else { break };
        let codec = match b0 >> 5 { 0 => "ac3", 2 | 3 => "mpeg", 4 => "lpcm", 6 => "dts", _ => "audio" };
        let base = match b0 >> 5 { 0 => Some(0x80), 2 | 3 => Some(0x1C0), 4 => Some(0xA0), 6 => Some(0x88), _ => None };
        let ids = match (base, physical) { (Some(b), Some(n)) => vec![b + n], _ => Vec::new() };
        let has_lang = b0 & 0x0C == 0x04;
        t.audio.push(Track {
            lang: if has_lang { lang(ifo.get(a + 2..a + 4)) } else { String::new() },
            codec: codec.into(),
            channels: (b1 & 7) + 1,
            note: match u8at(ifo, a + 5).unwrap_or(0) {
                2 => "visually impaired", 3 | 4 => "commentary", _ => "",
            }.into(),
            ids,
        });
    }
    let subs_n = be16(ifo, 0x254).unwrap_or(0).min(32) as usize;
    for k in 0..subs_n {
        let a = 0x256 + k * 6;
        let mut ids: Vec<u16> = Vec::new();
        if let Some(pgc) = first_pgc {
            let ctl = be32(ifo, pgc + 0x1C + k * 4).unwrap_or(0);
            if ctl & 0x8000_0000 == 0 {
                continue;
            }
            // Bytes: 4:3, widescreen, letterbox, pan-scan stream numbers.
            let [b43, bwide, blb, bps] = ctl.to_be_bytes();
            // Pan-scan and the 4:3 slot of a 16:9 title are mostly unused and
            // left at 0, which would point at another language's stream.
            let _ = bps;
            let order: &[u8] = if wide { &[bwide, blb] } else { &[b43] };
            for &b in order {
                let id = 0x20 + (b & 0x1F) as u16;
                if !ids.contains(&id) {
                    ids.push(id);
                }
            }
        }
        let Some(b0) = u8at(ifo, a) else { break };
        t.subs.push(Track {
            lang: if b0 & 3 == 1 { lang(ifo.get(a + 2..a + 4)) } else { String::new() },
            codec: "dvdsub".into(),
            channels: 0,
            note: match u8at(ifo, a + 5).unwrap_or(0) {
                2 | 3 | 4 => "large", 5 | 6 | 7 => "children", 9 => "forced", 13 | 14 | 15 => "commentary", _ => "",
            }.into(),
            ids,
        });
    }
}

/// A PGC's playback time: BCD hh mm ss ff, the top two bits of ff giving
/// the frame rate (1: 25 fps, 3: 29.97).
fn pgc_seconds(ifo: &[u8], pgc: usize) -> Option<f64> {
    let b = ifo.get(pgc + 4..pgc + 8)?;
    let bcd = |x: u8| -> Option<f64> {
        let (h, l) = (x >> 4, x & 15);
        (h < 10 && l < 10).then_some((h * 10 + l) as f64)
    };
    let fps = match b[3] >> 6 { 1 => 25.0, 3 => 29.97, _ => 30.0 };
    Some(bcd(b[0])? * 3600.0 + bcd(b[1])? * 60.0 + bcd(b[2])? + bcd(b[3] & 0x3f)? / fps)
}

/// Menu program chains in a PGCI unit table (most in any one language).
fn menu_count(b: &[u8], sector: usize) -> u32 {
    let base = sector * 2048;
    let n_lu = be16(b, base).unwrap_or(0).min(100) as usize;
    let mut most = 0;
    for i in 0..n_lu {
        let Some(off) = be32(b, base + 8 + i * 8 + 4) else { break };
        most = most.max(be16(b, base + off as usize).unwrap_or(0) as u32);
    }
    most
}

fn dvd_file_role(name: &str, titles: &[Title]) -> String {
    let u = name.to_ascii_uppercase();
    let ext = u.rsplit('.').next().unwrap_or("");
    if u.starts_with("VIDEO_TS.") {
        return match ext {
            "IFO" => "disc table of contents: titles, first play, title menu",
            "BUP" => "backup copy of VIDEO_TS.IFO",
            "VOB" => "title menu video",
            _ => "other",
        }.into();
    }
    let b = u.as_bytes();
    if b.len() == 12 && u.starts_with("VTS_") && b[4].is_ascii_digit() && b[5].is_ascii_digit() && b[6] == b'_' {
        let set = (b[4] - b'0') * 10 + (b[5] - b'0');
        let part = b[7];
        let in_set: Vec<String> = titles.iter().filter(|t| t.vts == set).map(|t| t.n.to_string()).collect();
        let list = if in_set.is_empty() { String::new() } else { format!(" (title {})", in_set.join(", ")) };
        return match (part, ext) {
            (b'0', "IFO") => format!("title set {set} information{list}"),
            (b'0', "BUP") => format!("backup copy of VTS_{set:02}_0.IFO"),
            (b'0', "VOB") => format!("title set {set} menus"),
            (b'1'..=b'9', "VOB") => format!("title set {set} programme, part {}{list}", part - b'0'),
            _ => "other".into(),
        };
    }
    "other".into()
}

// ---- Blu-ray -----------------------------------------------------------------

fn read_bluray(fs: &dyn DiscFs) -> io::Result<Option<Structure>> {
    let Some(index) = fs.read(&["BDMV", "index.bdmv"], MAX_INDEX)? else { return Ok(None) };
    if index.get(..4) != Some(b"INDX") {
        return Ok(None);
    }
    let mut s = Structure { kind: "bluray", ..Default::default() };
    let obj = |o: usize| match u8at(&index, o).map(|b| b >> 6) {
        Some(1) => "hdmv",
        Some(2) => "bdj",
        _ => "",
    };
    if let Some(ix) = be32(&index, 8).map(|v| v as usize) {
        s.first_play = obj(ix + 4).into();
        s.top_menu = obj(ix + 16).into();
        let n = be16(&index, ix + 28).unwrap_or(0).min(999) as usize;
        for i in 0..n {
            let o = ix + 30 + i * 12;
            if o + 12 > index.len() {
                break;
            }
            s.bd_titles.push(obj(o));
        }
    }

    // Playlists.
    let mut names: Vec<(u32, String)> = fs.list(&["BDMV", "PLAYLIST"])?.unwrap_or_default().into_iter()
        .filter(|e| !e.is_dir)
        .filter_map(|e| {
            let u = e.name.to_ascii_uppercase();
            let num = u.strip_suffix(".MPLS")?;
            if num.len() != 5 || !num.bytes().all(|c| c.is_ascii_digit()) {
                return None;
            }
            Some((num.parse().ok()?, e.name.clone()))
        })
        .collect();
    names.sort();
    names.truncate(MAX_PLAYLISTS);
    let mut seen: HashMap<Vec<(String, u32, u32)>, usize> = HashMap::new();
    let mut titles: Vec<Title> = Vec::new();
    for (num, name) in names {
        let Some(b) = fs.read(&["BDMV", "PLAYLIST", &name], MAX_MPLS)? else { continue };
        let Some((t, items)) = mpls(&b, num) else { continue };
        if t.seconds < CLIP_SECONDS {
            s.short_playlists += 1;
            continue;
        }
        // Obfuscated discs carry hundreds of copies of one playlist.
        if let Some(&i) = seen.get(&items) {
            if titles[i].same_as.len() < 16 {
                titles[i].same_as.push(num);
            }
            continue;
        }
        seen.insert(items, titles.len());
        titles.push(t);
    }
    let longest = titles.iter().filter(|t| t.class != Class::Loop).map(|t| t.seconds).fold(0.0, f64::max);
    for t in titles.iter_mut().filter(|t| t.class != Class::Loop) {
        t.class = classify(t.seconds, longest);
    }
    s.titles = titles;

    // Files: summarised, a BDMV folder has hundreds.
    let count = |p: &[&str]| -> io::Result<(usize, u64)> {
        let l = fs.list(p)?.unwrap_or_default();
        Ok((l.iter().filter(|e| !e.is_dir).count(), l.iter().map(|e| e.size).sum()))
    };
    let (n, sz) = count(&["BDMV", "STREAM"])?;
    s.files.push(("BDMV/STREAM".into(), sz, format!("{n} video clips (.m2ts): programme and menu video")));
    let (n, sz) = count(&["BDMV", "PLAYLIST"])?;
    s.files.push(("BDMV/PLAYLIST".into(), sz, format!("{n} playlists (.mpls): which clips play in what order")));
    let (n, sz) = count(&["BDMV", "CLIPINF"])?;
    s.files.push(("BDMV/CLIPINF".into(), sz, format!("{n} clip information files: streams and seek points")));
    s.files.push(("BDMV/index.bdmv".into(), index.len() as u64, "disc table of contents: first play, top menu, titles".into()));
    if let Some((n, sz)) = fs.list(&["BDMV", "JAR"])?.map(|l| (l.len(), 0u64)) {
        s.files.push(("BDMV/JAR".into(), sz, format!("{n} BD-J (Java) menu programs")));
    }
    Ok(Some(s))
}

/// One playlist: its summary, and its clip sequence (to spot copies).
fn mpls(b: &[u8], num: u32) -> Option<(Title, Vec<(String, u32, u32)>)> {
    if b.get(..4) != Some(b"MPLS") {
        return None;
    }
    let pl = be32(b, 8)? as usize;
    let marks = be32(b, 12)? as usize;
    let n_items = be16(b, pl + 6)?.min(999) as usize;
    let mut p = pl + 10;
    let mut ticks: u64 = 0;
    let mut items = Vec::new();
    let mut t = Title { n: num, seconds: 0.0, chapters: 0, angles: 1, audio: Vec::new(), subs: Vec::new(),
                        class: Class::Clip, vts: 0, same_as: Vec::new(), wide: None };
    for i in 0..n_items {
        let len = be16(b, p)? as usize;
        let it = p + 2;
        let clip = String::from_utf8_lossy(b.get(it..it + 5)?).into_owned();
        let multi_angle = u8at(b, it + 10)? & 0x10 != 0;
        let (tin, tout) = (be32(b, it + 12)?, be32(b, it + 16)?);
        ticks += tout.saturating_sub(tin) as u64;
        items.push((clip, tin, tout));
        let mut q = it + 32;
        if multi_angle {
            let n_ang = u8at(b, q)?;
            t.angles = t.angles.max(n_ang);
            q += 2 + (n_ang.saturating_sub(1) as usize) * 10;
        }
        if i == 0 {
            stn(b, q, &mut t);
        }
        p = it + len;
    }
    t.seconds = ticks as f64 / 45000.0;
    if is_loop(&items) {
        t.class = Class::Loop;
    }
    // Chapters: entry marks.
    let n_marks = be16(b, marks + 4).unwrap_or(0).min(999) as usize;
    t.chapters = (0..n_marks).filter(|i| u8at(b, marks + 6 + i * 14 + 1) == Some(1)).count() as u32;
    Some((t, items))
}

/// A playlist that mostly repeats the same few clips: a menu loop.
fn is_loop(items: &[(String, u32, u32)]) -> bool {
    if items.len() < 8 {
        return false;
    }
    let mut distinct: Vec<&(String, u32, u32)> = Vec::new();
    for it in items {
        if !distinct.contains(&it) {
            distinct.push(it);
            if distinct.len() * 4 > items.len() {
                return false;
            }
        }
    }
    true
}

/// The stream table of a play item: primary video, audio and PG subtitles.
fn stn(b: &[u8], at: usize, t: &mut Title) -> Option<()> {
    let (nv, na, npg) = (u8at(b, at + 4)?, u8at(b, at + 5)?, u8at(b, at + 6)?);
    let mut p = at + 16;
    let next = |p: &mut usize| -> Option<(u8, usize)> {
        let entry_len = u8at(b, *p)? as usize;
        let attr = *p + 1 + entry_len;
        let attr_len = u8at(b, attr)? as usize;
        *p = attr + 1 + attr_len;
        Some((u8at(b, attr + 1)?, attr + 1))
    };
    for _ in 0..nv {
        next(&mut p)?;
    }
    for _ in 0..na {
        let (coding, a) = next(&mut p)?;
        let codec = match coding {
            0x80 => "lpcm", 0x81 | 0x84 | 0xA1 => "ac3", 0x82 | 0x85 | 0x86 | 0xA2 => "dts", 0x83 => "truehd",
            _ => "audio",
        };
        let ch = match u8at(b, a + 1).unwrap_or(0) >> 4 { 1 => 1, 3 => 2, 6 => 6, 12 => 8, _ => 0 };
        t.audio.push(Track { lang: lang(b.get(a + 2..a + 5)), codec: codec.into(), channels: ch, ..Default::default() });
    }
    for _ in 0..npg {
        let (coding, a) = next(&mut p)?;
        let (codec, l) = if coding == 0x92 { ("text", a + 2) } else { ("pgs", a + 1) };
        t.subs.push(Track { lang: lang(b.get(l..l + 3)), codec: codec.into(), ..Default::default() });
    }
    Some(())
}

// ---- JSON ----------------------------------------------------------------------

fn tracks_json(v: &[Track]) -> String {
    let items: Vec<String> = v.iter().map(|t| {
        let mut s = format!("{{\"lang\":{},\"codec\":{}", string(&t.lang), string(&t.codec));
        if t.channels > 0 {
            s += &format!(",\"channels\":{}", t.channels);
        }
        if !t.note.is_empty() {
            s += &format!(",\"note\":{}", string(&t.note));
        }
        if !t.ids.is_empty() {
            s += &format!(",\"ids\":[{}]", t.ids.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(","));
        }
        s + "}"
    }).collect();
    format!("[{}]", items.join(","))
}

impl Structure {
    pub fn to_json(&self) -> String {
        let titles: Vec<String> = self.titles.iter().map(|t| {
            let mut s = format!(
                "{{\"n\":{},\"seconds\":{:.1},\"chapters\":{},\"angles\":{},\"class\":\"{}\",\"audio\":{},\"subs\":{}",
                t.n, t.seconds, t.chapters, t.angles, t.class.name(), tracks_json(&t.audio), tracks_json(&t.subs));
            if t.vts > 0 {
                s += &format!(",\"vts\":{}", t.vts);
            }
            if let Some(wide) = t.wide {
                s += if wide { ",\"aspect\":\"16:9\"" } else { ",\"aspect\":\"4:3\"" };
            }
            if !t.same_as.is_empty() {
                s += &format!(",\"same_as\":[{}]", t.same_as.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","));
            }
            s + "}"
        }).collect();
        let files: Vec<String> = self.files.iter()
            .map(|(n, sz, r)| format!("{{\"name\":{},\"size\":{},\"role\":{}}}", string(n), sz, string(r)))
            .collect();
        let bd_titles: Vec<String> = self.bd_titles.iter().map(|k| string(k)).collect();
        format!(
            "{{\"version\":{VERSION},\"kind\":\"{}\",\"first_play\":{},\"top_menu\":{},\"vts_menus\":[{}],\"bd_titles\":[{}],\"titles\":[{}],\"short_playlists\":{},\"files\":[{}]}}",
            self.kind, string(&self.first_play), string(&self.top_menu),
            self.vts_menus.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","),
            bd_titles.join(","), titles.join(","), self.short_playlists, files.join(","))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classes() {
        assert_eq!(classify(15.0, 7000.0), Class::Clip);
        assert_eq!(classify(150.0, 7000.0), Class::Extra);
        assert_eq!(classify(7000.0, 7000.0), Class::Main);
        assert_eq!(classify(1500.0, 7000.0), Class::Extra); // a long making-of
        assert_eq!(classify(1320.0, 1330.0), Class::Main); // TV episodes
    }

    #[test]
    fn interactive_titles() {
        let shape = |chains, cells, button_flag| Shape { chains, cells, button_flag, vobus: vec![] };
        // A 24-minute game on a bonus disc: many short chains, some buttons.
        let game = shape(34, 125, true);
        assert!(game.maybe_interactive(1446.0) && game.interactive(1446.0, 12, 36));
        // A play-all of featurettes: the flag and the chains, no buttons.
        let reel = shape(11, 11, true);
        assert!(reel.maybe_interactive(1088.0) && !reel.interactive(1088.0, 0, 20));
        // A film that puts up a button now and then.
        let film = shape(1, 55, true);
        assert!(!film.maybe_interactive(5283.0) && !film.interactive(5283.0, 8, 38));
        // A concert with a prompt after each song.
        let concert = shape(33, 97, true);
        assert!(!concert.maybe_interactive(9455.0) && !concert.interactive(9455.0, 16, 17));
        // Production notes: one chain of slides, flagged or not.
        let notes = shape(1, 247, false);
        assert!(notes.maybe_interactive(557.0) && notes.interactive(557.0, 32, 34));
        assert!(!notes.interactive(557.0, 3, 34));
        // A menu kept in a title: one half-second still.
        assert!(shape(1, 1, true).interactive(0.5, 1, 1));
        assert!(!Shape::default().interactive(0.0, 1, 1));
    }

    #[test]
    fn navigation_pack_buttons() {
        let mut b = vec![0u8; 2048];
        assert_eq!(nav_buttons(&b), None); // not a navigation pack
        b[0x26..0x2A].copy_from_slice(&[0, 0, 1, 0xBF]);
        assert_eq!(nav_buttons(&b), Some(0));
        b[0x2D + 0x60 + 17] = 4; // buttons, but the highlight is off
        assert_eq!(nav_buttons(&b), Some(0));
        b[0x2D + 0x60 + 1] = 1;
        assert_eq!(nav_buttons(&b), Some(4));
        for n in 0..b.len() {
            let _ = nav_buttons(&b[..n]);
        }
    }

    #[test]
    fn loops() {
        let a = ("00030".to_string(), 0, 100);
        let b = ("00031".to_string(), 0, 100);
        let mut v = vec![a.clone()];
        v.extend(std::iter::repeat(b.clone()).take(252));
        assert!(is_loop(&v));
        let film: Vec<_> = (0..40).map(|i| (format!("{i:05}"), 0, 100)).collect();
        assert!(!is_loop(&film));
        assert!(!is_loop(&[a.clone(), b.clone(), a, b]));
    }

    #[test]
    fn pgc_time() {
        let mut b = vec![0u8; 16];
        b[4..8].copy_from_slice(&[0x01, 0x52, 0x30, 0xC0 | 0x15]);
        let s = pgc_seconds(&b, 0).unwrap();
        assert!((s - (3600.0 + 52.0 * 60.0 + 30.0 + 15.0 / 29.97)).abs() < 0.001);
        b[4] = 0xAA; // not BCD
        assert_eq!(pgc_seconds(&b, 0), None);
        assert_eq!(pgc_seconds(&b, 100), None);
    }

    #[test]
    fn truncated_tables_dont_panic() {
        // Every prefix of a plausible MPLS, and junk.
        let mut m = b"MPLS0200".to_vec();
        m.extend_from_slice(&[0, 0, 0, 20, 0, 0, 0, 60]);
        m.extend_from_slice(&[0; 4]);
        m.extend_from_slice(&[0, 0, 0, 30, 0, 0, 0, 1, 0, 0]);
        m.extend_from_slice(&[0, 40]);
        m.extend_from_slice(b"00001M2TS");
        m.extend_from_slice(&[0; 60]);
        for n in 0..m.len() {
            let _ = mpls(&m[..n], 1);
        }
        for seed in 0..200u32 {
            let junk: Vec<u8> = (0..300u32).map(|i| (i.wrapping_mul(2654435761).wrapping_add(seed * 97) >> 13) as u8).collect();
            let mut j = b"MPLS".to_vec();
            j.extend_from_slice(&junk);
            let _ = mpls(&j, 1);
            let mut t = Title { n: 0, seconds: 0.0, chapters: 0, angles: 1, audio: vec![], subs: vec![],
                                class: Class::Clip, vts: 0, same_as: vec![], wide: None };
            dvd_title(&junk, 1, &mut t, &mut Shape::default());
            let _ = nav_buttons(&junk);
            let _ = menu_count(&junk, 0);
        }
    }

    #[test]
    fn file_roles() {
        let t = vec![Title { n: 1, seconds: 6000.0, chapters: 20, angles: 1, audio: vec![], subs: vec![],
                             class: Class::Main, vts: 1, same_as: vec![], wide: None }];
        assert_eq!(dvd_file_role("VTS_01_0.VOB", &t), "title set 1 menus");
        assert_eq!(dvd_file_role("vts_01_2.vob", &t), "title set 1 programme, part 2 (title 1)");
        assert_eq!(dvd_file_role("VIDEO_TS.VOB", &t), "title menu video");
        assert_eq!(dvd_file_role("notes.txt", &t), "other");
    }

    #[test]
    fn json_escapes_names() {
        let s = Structure { kind: "dvd", files: vec![("a\"b".into(), 1, "x".into())], ..Default::default() };
        assert!(s.to_json().contains("a\\\"b"));
    }
}
