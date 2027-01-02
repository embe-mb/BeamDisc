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
//!    and BDMV/PLAYLIST/*.mpls (playlist lengths, chapters, languages), and
//!    its own name for itself (bdmeta.rs).
//!
//! All of it is untrusted: every read goes through bounds-checked helpers
//! that return None past the end, counts are capped, and a malformed table
//! just leaves that part out.

use std::collections::{HashMap, HashSet};
use std::io;

use crate::discfs::{DiscFs, Entry};
use crate::disctext;
use crate::json::string;

/// Bump when the parser's output changes, so cached entries are redone.
pub const VERSION: u32 = 15;
/// Discs other than Blu-rays read by this version are the same as they'd be now.
pub const VERSION_BUT_BLURAY: u32 = 14;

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
/// Title sets whose sound is looked at, the longest first.
const HEARD_SETS: usize = 12;
/// Where the highlight information starts in a navigation pack.
pub(crate) const HIGHLIGHT: usize = 0x2D + 0x60;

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
    /// What it's for, from the DVD's code extension: "commentary",
    /// "alternate commentary", "visually impaired"; subtitles: "captions",
    /// "forced", "large", "children"... Empty for an ordinary track.
    pub note: String,
    /// Audio: speakers as "5.1", "2.0", "1.0" (empty: not known). From the
    /// sound itself where it could be read, else from the disc's tables.
    pub layout: String,
    /// Audio: two channels that carry surround sound (Dolby Surround).
    pub surround: bool,
    /// Audio: made for karaoke.
    pub karaoke: bool,
    /// DVD: the MPEG-PS stream ids this track can be muxed under, best
    /// first, as players (mpv's "src-id") number them. Audio: one, from its
    /// format and physical stream (AC-3 0x80+n, DTS 0x88+n, LPCM 0xA0+n,
    /// MPEG 0x1C0+n). Subtitles: 0x20+n for the widescreen and letterbox
    /// copies of a 16:9 title, or the 4:3 one.
    /// Empty when the title's program chain couldn't be read.
    pub ids: Vec<u16>,
    /// Blu-ray: the transport stream packets that carry it, and the kind of
    /// stream as the disc's tables number them.
    pub pid: u16,
    pub coding: u8,
    /// Audio: its format's full name, read from the sound itself ("DTS-HD
    /// Master Audio"). Only for the film.
    pub name: &'static str,
}

/// A Blu-ray title's video, as its playlist describes it.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct BdVideo {
    pub pid: u16,
    /// 0x02 MPEG-2, 0x1B AVC, 0x24 HEVC, 0xEA VC-1.
    pub coding: u8,
    /// Picture size, then frame rate (four bits each).
    pub format: u8,
    /// HEVC: the kind of HDR, then the colours (four bits each).
    pub range: u8,
    pub flags: u8,
    /// A second stream adds Dolby Vision to the first.
    pub layer: bool,
    /// A small second picture can be shown over it (picture-in-picture).
    pub pip: bool,
    /// Its clips also hold the other eye's picture (Blu-ray 3D).
    pub stereo: bool,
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
    /// DVD: "NTSC" or "PAL", as the title set declares (empty: not known).
    pub standard: &'static str,
    /// DVD: closed captions are declared inside the video (NTSC only).
    pub captions: bool,
    /// DVD: a widescreen film inside a 4:3 picture, with black bars above and
    /// below it, as the title set declares.
    pub letterbox: bool,
    /// DVD: the chapters' names, first chapter first, where the disc's own
    /// text gives real ones (an empty string: this one has none).
    pub chapter_names: Vec<String>,
    pub video: BdVideo,
}

#[derive(Default)]
pub struct Structure {
    pub kind: &'static str, // "dvd", "bluray", "vcd" or "hddvd"
    /// DVD: a first-play program runs when the disc starts. Blu-ray: "hdmv",
    /// "bdj" or empty for the First Play object.
    pub first_play: String,
    /// DVD: menus in VIDEO_TS (title menu). Blu-ray: top menu "hdmv"/"bdj".
    /// Video CD: "pbc", menus worked with numbers (Playback Control).
    pub top_menu: String,
    /// DVD: menu program chains per title set (index 0 = title set 1).
    pub vts_menus: Vec<u32>,
    /// Blu-ray: a 4K Ultra HD disc (its tables are version 3).
    pub uhd: bool,
    /// Blu-ray: index.bdmv titles in order: "hdmv" or "bdj".
    pub bd_titles: Vec<&'static str>,
    pub titles: Vec<Title>,
    /// Blu-ray: playlists shorter than CLIP_SECONDS, counted rather than listed.
    pub short_playlists: u32,
    /// The disc has a menu to come back to. False for a film put on a disc by
    /// itself (some of those still carry empty menu tables).
    pub menu: bool,
    /// DVD: titles the disc runs before its menu, in order: warnings, logos,
    /// trailers.
    pub opening: Vec<u32>,
    /// DVD: whether anything that plays before the menu can be skipped
    /// (None: the disc's commands didn't tell).
    pub skippable: Option<bool>,
    /// DVD: the regions it plays in, 1 to 8. Empty: all of them.
    pub regions: Vec<u8>,
    /// The film: the title the disc's own menu starts, or the best guess.
    pub main_title: Option<u32>,
    /// The disc its files would need: "DVD-9", "BD-50"...
    pub disc: &'static str,
    /// Blu-ray: the disc's name for itself, and which disc of a set it is.
    pub about: crate::bdmeta::About,
    /// The film's streams in detail (report.rs).
    pub report: crate::report::Found,
    /// What each file is for: (name, size, role).
    pub files: Vec<(String, u64, String)>,
    /// Blu-ray: the sizes of its clips by name, which disc databases know a
    /// disc by. (A DVD's are in `files`.)
    pub clips: Vec<u64>,
}

/// Read a disc's structure. None if it has neither VIDEO_TS nor BDMV.
pub fn read(fs: &dyn DiscFs) -> io::Result<Option<Structure>> {
    if let Some(s) = read_bluray(fs)? {
        return Ok(Some(s));
    }
    read_dvd(fs)
}

/// A Video CD, from its cue sheet: its tracks count as one film, played one
/// after another, with a chapter for each (vcd.rs).
pub fn read_vcd(cue: &std::path::Path) -> io::Result<Structure> {
    use crate::http::RangeSource;
    let v = std::sync::Arc::new(crate::vcd::Vcd::open(cue).map_err(|e| io::Error::other(format!("{e:?}")))?);
    let src = crate::vcd::Source::new(v.clone())?;
    let track = |id: &u8| Track { codec: "mpeg".into(), channels: 2, ids: vec![0x100 | *id as u16], ..Default::default() };
    let mut t = Title {
        n: 1, seconds: v.seconds, chapters: v.chapters.len() as u32, angles: 1,
        audio: v.sound.iter().map(track).collect(), subs: Vec::new(), class: Class::Main, vts: 0, same_as: Vec::new(),
        // Whatever the video's header says: a Video CD's picture fills a 4:3 screen.
        // (Some Super Video CDs are 16:9.)
        wide: Some(v.wide),
        standard: if v.pal { "PAL" } else { "NTSC" },
        captions: false, letterbox: false, chapter_names: Vec::new(), video: Default::default(),
    };
    let pack = crate::vcd::PACK as u64;
    let read = |at: u64, n: u64| {
        let mut b = vec![0; (n * pack) as usize];
        if src.read_exact_at(at * pack, &mut b).is_err() {
            b.clear();
        }
        b
    };
    if v.svcd {
        let track = |n| Track { codec: "ogt".into(), ids: vec![0x70 + n as u16], ..Default::default() };
        t.subs = crate::vcd::subtitle_channels(v.size() / pack, &read).into_iter().map(track).collect();
    }
    let report = crate::report::make(&crate::report::Film { title: &t, blocks: v.size() / pack, bluray: false, vcd: true, hddvd: false, uhd: false, read: &read });
    for (a, x) in t.audio.iter_mut().zip(&report.audio) {
        if let Some(x) = x {
            (a.name, a.channels, a.layout) = (x.name, x.channels, crate::report::layout(x));
        }
    }
    let disc = match v.version { _ if v.svcd => "SVCD", (2.., _) => "VCD 2.0", (_, 1) => "VCD 1.1", _ => "VCD" };
    // (Many only have a list of their films to play in order.)
    let top_menu = if v.menu.as_ref().is_some_and(|m| m.contains("\"select\"")) { "pbc" } else { "" }.to_string();
    Ok(Structure { kind: "vcd", top_menu, main_title: Some(1), titles: vec![t], report, disc, ..Default::default() })
}

/// An HD DVD, from its playlist (hddvd.rs). (A second picture, `pip`, isn't
/// told: players can't show it yet.)
pub fn read_hddvd(path: &std::path::Path, is_iso: bool) -> io::Result<Structure> {
    use crate::http::RangeSource;
    let d = std::sync::Arc::new(crate::hddvd::HdDvd::open(path, is_iso)?);
    let longest = d.titles.iter().fold(0.0, |m: f64, t| m.max(t.seconds));
    let track = |a: &crate::hddvd::Sound, note: &str| Track { lang: a.lang.clone(), codec: a.codec.into(), ids: vec![a.id], note: note.into(), ..Default::default() };
    let mut titles: Vec<Title> = d.titles.iter().map(|t| Title {
        n: t.n, seconds: t.seconds, chapters: t.chapters.len() as u32, angles: 1,
        audio: t.audio.iter().map(|a| track(a, sound_note(a.purpose))).collect(),
        subs: t.subs.iter().map(|a| track(a, subtitle_note(a.purpose))).collect(),
        class: classify(t.seconds, longest), vts: 0,
        same_as: d.same.iter().filter(|s| s.1 == t.n).map(|s| s.0).collect(),
        wide: None, standard: "", captions: false, letterbox: false,
        chapter_names: if t.chapters.iter().any(|c| !c.1.is_empty()) { t.chapters.iter().map(|c| c.1.clone()).collect() } else { Vec::new() },
        video: BdVideo { coding: match t.video.as_str() { "AVC" => 0x1B, "VC-1" => 0xEA, _ => 0x02 }, ..Default::default() },
    }).collect();
    let main = titles.iter().enumerate().max_by(|a, b| a.1.seconds.total_cmp(&b.1.seconds).then(b.0.cmp(&a.0))).map(|(i, _)| i);
    let mut report = Default::default();
    if let Some(t) = main.map(|i| &mut titles[i]) {
        if let Some(src) = crate::hddvd::Source::new(d.clone(), t.n)? {
            let read = |at: u64, n: u64| {
                let mut b = vec![0; (n * 2048) as usize];
                if src.read_exact_at(at * 2048, &mut b).is_err() {
                    b.clear();
                }
                b
            };
            let r = crate::report::make(&crate::report::Film { title: t, blocks: src.size() / 2048, bluray: false, vcd: false, hddvd: true, uhd: false, read: &read });
            for (a, x) in t.audio.iter_mut().zip(&r.audio) {
                if let Some(x) = x {
                    (a.name, a.channels, a.layout) = (x.name, x.channels, crate::report::layout(x));
                }
            }
            report = r;
        }
    }
    let size = if is_iso { std::fs::metadata(path)?.len() } else { 0 };
    let disc = match size { 0 => "", x if x > 15_100_000_000 => "HD DVD-30", _ => "HD DVD-15" };
    Ok(Structure { kind: "hddvd", main_title: main.map(|i| titles[i].n), titles, report, disc, ..Default::default() })
}

// ---- bounds-checked readers -------------------------------------------------

pub(crate) fn be16(b: &[u8], o: usize) -> Option<u16> {
    Some(u16::from_be_bytes(b.get(o..o.checked_add(2)?)?.try_into().ok()?))
}
pub(crate) fn be32(b: &[u8], o: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(o..o.checked_add(4)?)?.try_into().ok()?))
}
pub(crate) fn u8at(b: &[u8], o: usize) -> Option<u8> {
    b.get(o).copied()
}
/// What a sound track is for, from the code beside its language.
fn sound_note(n: u8) -> &'static str {
    match n { 2 => "visually impaired", 3 => "commentary", 4 => "alternate commentary", _ => "" }
}
/// The same for subtitles.
fn subtitle_note(n: u8) -> &'static str {
    match n {
        2 => "large", 3 => "children", 5 => "captions", 6 => "large captions", 7 => "children's captions",
        9 => "forced", 13 => "commentary", 14 => "large commentary", 15 => "children's commentary", _ => "",
    }
}
/// A language code: printable ASCII letters only, else empty.
fn lang(b: Option<&[u8]>) -> String {
    match b {
        Some(l) if l.iter().all(|c| c.is_ascii_alphabetic()) => String::from_utf8_lossy(l).to_ascii_lowercase(),
        _ => String::new(),
    }
}

// ---- DVD-Video ---------------------------------------------------------------

/// A DVD table file, from its backup copy (.BUP, the same bytes elsewhere on
/// the disc) when it is missing, cut short or damaged: scratched discs and
/// some copy protections leave the first one unreadable.
fn read_ifo(fs: &dyn DiscFs, stem: &str, magic: &[u8; 12]) -> io::Result<Option<Vec<u8>>> {
    let whole = |b: &Vec<u8>| be32(b, 0x1C).is_some_and(|last| (last as usize + 1).saturating_mul(2048) <= b.len());
    let mut cut_short = None;
    for ext in ["IFO", "BUP"] {
        // A file that can't be read is no better than one that isn't there,
        // as long as there's another to try.
        let read = fs.read(&["VIDEO_TS", &format!("{stem}.{ext}")], MAX_IFO);
        let b = match read {
            Ok(b) => b.filter(|b| b.get(..12) == Some(magic)),
            Err(_) if ext == "IFO" => None,
            Err(e) => return if cut_short.is_some() { Ok(cut_short) } else { Err(e) },
        };
        match b {
            Some(b) if whole(&b) => return Ok(Some(b)),
            Some(b) if cut_short.is_none() => cut_short = Some(b),
            _ => {}
        }
    }
    Ok(cut_short)
}

/// The titles that play others one after another ("Play all"): each covers
/// at least two other titles of five minutes or more, which make up most of
/// it. Told by the video they play, not by their lengths.
fn play_alls(titles: &[(u32, f64, Vec<u64>)]) -> Vec<u32> {
    titles.iter().filter(|(n, seconds, cells)| {
        let all: HashSet<u64> = cells.iter().copied().collect();
        let mut parts: Vec<&(u32, f64, Vec<u64>)> = titles.iter()
            .filter(|(m, s, c)| m != n && *s >= 300.0 && *s < seconds * 0.9 && !c.is_empty() && c.iter().all(|x| all.contains(x)))
            .collect();
        // Titles sharing video with one already counted are the same part.
        parts.sort_by(|a, b| b.1.total_cmp(&a.1));
        let mut used: HashSet<u64> = HashSet::new();
        let (mut count, mut sum) = (0, 0.0);
        for (_, s, c) in parts {
            if c.iter().all(|x| !used.contains(x)) {
                used.extend(c);
                (count, sum) = (count + 1, sum + s);
            }
        }
        count >= 2 && sum >= seconds * 0.8
    }).map(|t| t.0).collect()
}

/// The best guess at the film: the longest main title, or on a disc of
/// short pieces the longest of those. A title with no sound and no chapters
/// beside others that have them is there to mislead copying programs.
fn guess_film(titles: &[Title]) -> Option<u32> {
    let pool = |c: Class| titles.iter().filter(move |t| t.class == c);
    let mut v: Vec<&Title> = pool(Class::Main).collect();
    if v.is_empty() {
        v = pool(Class::Extra).chain(pool(Class::Clip)).filter(|t| t.seconds > 0.0).collect();
    }
    let real = |t: &Title| !t.audio.is_empty() || t.chapters > 1;
    let any_real = v.iter().any(|t| real(t));
    v.into_iter().filter(|t| real(t) || !any_real)
        // The first of equals: the others are usually copies of it.
        .reduce(|a, b| if b.seconds > a.seconds + 1.0 { b } else { a })
        .map(|t| t.n)
}

fn read_dvd(fs: &dyn DiscFs) -> io::Result<Option<Structure>> {
    let Some(entries) = fs.list(&["VIDEO_TS"])? else { return Ok(None) };
    let Some(vmg) = read_ifo(fs, "VIDEO_TS", b"DVDVIDEO-VMG")? else { return Ok(None) };
    let mut s = Structure { kind: "dvd", ..Default::default() };
    s.first_play = if be32(&vmg, 0x84).unwrap_or(0) != 0 { "yes".into() } else { String::new() };
    let vmgm_sector = be32(&vmg, 0xC8).unwrap_or(0) as usize;
    s.top_menu = if vmgm_sector != 0 { menu_count(&vmg, vmgm_sector).to_string() } else { "0".into() };
    // Bits set for the regions it refuses to play in.
    let refused = u8at(&vmg, 0x23).unwrap_or(0);
    if refused != 0 && refused != 0xFF {
        s.regions = (1..=8).filter(|r| refused & (1 << (r - 1)) == 0).collect();
    }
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

    // The disc's text about itself, on the few that have any.
    let text = be32(&vmg, 0xD4).unwrap_or(0) as usize * 2048;
    let mut names = match vmg.get(text..) {
        Some(b) if text > 0 => disctext::chapter_names(b),
        _ => HashMap::new(),
    };

    // Each title set's IFO, read once.
    let mut sets: HashMap<u8, Option<Vec<u8>>> = HashMap::new();
    s.vts_menus = vec![0; n_vts];
    for v in 1..=n_vts as u8 {
        // One unreadable title set doesn't take the rest of the disc with it.
        let ifo = read_ifo(fs, &format!("VTS_{v:02}_0"), b"DVDVIDEO-VTS").unwrap_or(None);
        if let Some(b) = &ifo {
            let m = be32(b, 0xD0).unwrap_or(0) as usize;
            s.vts_menus[v as usize - 1] = if m != 0 { menu_count(b, m) } else { 0 };
        }
        sets.insert(v, ifo);
    }

    let mut titles = Vec::new();
    let mut interactive = Vec::new();
    let mut by_place = HashMap::new();
    let mut played = Vec::new();
    let mut cells_of = HashMap::new();
    // Each title set's longest title, to read its sound from.
    let mut to_hear: HashMap<u8, (f64, Vec<(u32, u32)>)> = HashMap::new();
    for (n, angles, ptts, vts, ttn, button_flag) in raw {
        by_place.entry((vts, ttn)).or_insert(n);
        let mut t = Title { n, seconds: 0.0, chapters: ptts, angles, audio: Vec::new(), subs: Vec::new(),
                            class: Class::Clip, vts, same_as: Vec::new(), wide: None, standard: "", captions: false, letterbox: false, chapter_names: Vec::new(), video: BdVideo::default() };
        // More names than chapters: they belong to something else.
        t.chapter_names = names.remove(&n).filter(|v| v.len() <= ptts as usize).unwrap_or_default();
        if let Some(Some(ifo)) = sets.get(&vts) {
            t.wide = u8at(ifo, 0x200).map(|b| (b >> 2) & 3 == 3);
            t.standard = match u8at(ifo, 0x200).map(|b| (b >> 4) & 3) { Some(0) => "NTSC", Some(1) => "PAL", _ => "" };
            t.letterbox = t.wide == Some(false) && u8at(ifo, 0x201).unwrap_or(0) & 0x04 != 0;
            t.captions = t.standard == "NTSC" && u8at(ifo, 0x201).unwrap_or(0) & 0xC0 != 0;
            let mut shape = Shape { button_flag, ..Default::default() };
            dvd_title(ifo, ttn, &mut t, &mut shape);
            if shape.maybe_interactive(t.seconds) {
                let (with, of) = count_buttons(fs, &entries, vts, &shape.vobus);
                if shape.interactive(t.seconds, with, of) {
                    interactive.push(n);
                }
            }
            if !t.audio.is_empty() && t.seconds > to_hear.get(&vts).map_or(0.0, |h| h.0) {
                to_hear.insert(vts, (t.seconds, shape.vobus.clone()));
            }
            cells_of.insert(n, shape.vobus.clone());
            played.push((n, t.seconds, shape.vobus.iter().map(|v| (vts as u64) << 32 | v.0 as u64).collect()));
        }
        titles.push(t);
    }
    // What the sound itself says, which the tables sometimes get wrong.
    let mut to_hear: Vec<_> = to_hear.into_iter().collect();
    to_hear.sort_by(|a, b| b.1.0.total_cmp(&a.1.0));
    for (vts, (_, cells)) in to_hear.into_iter().take(HEARD_SETS) {
        let heard = crate::streams::listen(fs, &entries, vts, &cells);
        for a in titles.iter_mut().filter(|t| t.vts == vts).flat_map(|t| &mut t.audio) {
            if let Some(h) = a.ids.first().and_then(|id| heard.get(id)) {
                (a.layout, a.channels, a.surround) = (h.layout(), h.channels(), h.surround);
            }
        }
    }
    // A long game mustn't make the real programme look short beside it, nor
    // "Play all" the episodes it plays.
    let play_all = play_alls(&played);
    let longest = titles.iter().filter(|t| !interactive.contains(&t.n) && !play_all.contains(&t.n))
        .map(|t| t.seconds).fold(0.0, f64::max);
    for t in &mut titles {
        t.class = if interactive.contains(&t.n) { Class::Interactive } else { classify(t.seconds, longest) };
    }

    // What the disc does by itself (navigate.rs).
    let guess = guess_film(&titles);
    let mut films: Vec<u32> = titles.iter().filter(|t| t.class == Class::Main).map(|t| t.n).collect();
    if films.is_empty() {
        films.extend(guess); // a disc of short pieces
    }
    let walk = crate::navigate::walk(fs, &entries, &crate::navigate::Tables {
        vmg: &vmg, sets: &sets, titles: by_place, interactive, films,
    });
    s.menu = walk.menu;
    s.skippable = walk.skippable;
    // The menu's own choice, unless it is one episode of several: then the
    // title that plays them all.
    s.main_title = match walk.film {
        Some(f) if !play_all.iter().any(|p| titles.iter().any(|t| t.n == *p && t.class == Class::Main)) => Some(f),
        _ => guess,
    };
    // A long reel of trailers before the menu isn't the film.
    for t in titles.iter_mut().filter(|t| walk.menu && walk.opening.contains(&t.n) && t.class == Class::Main) {
        t.class = Class::Extra;
    }
    // The film of a disc of short pieces that has no menu to pick them from.
    if !walk.menu {
        for t in titles.iter_mut().filter(|t| Some(t.n) == s.main_title && t.class == Class::Extra) {
            t.class = Class::Main;
        }
    }
    s.opening = walk.opening;

    // What each file is for.
    let mut files: Vec<&Entry> = entries.iter().filter(|e| !e.is_dir).collect();
    files.sort_by(|a, b| a.name.to_ascii_uppercase().cmp(&b.name.to_ascii_uppercase()));
    for e in files.into_iter().take(200) {
        s.files.push((e.name.clone(), e.size, dvd_file_role(&e.name, &titles)));
    }
    s.disc = crate::report::disc_type(false, false, entries.iter().filter(|e| !e.is_dir).map(|e| e.size).sum());
    if let Some(t) = titles.iter_mut().find(|t| Some(t.n) == s.main_title) {
        let cells = cells_of.remove(&t.n).unwrap_or_default();
        s.report = report_dvd(fs, &entries, t, &cells);
    }
    s.titles = titles;
    Ok(Some(s))
}

/// The film's technical report, and what it knows better than the tables.
fn report_dvd(fs: &dyn DiscFs, entries: &[Entry], t: &mut Title, cells: &[(u32, u32)]) -> crate::report::Found {
    // The film's blocks, one after another, are spread over its cells.
    let blocks = cells.iter().map(|&(a, b)| (b as u64 + 1).saturating_sub(a as u64)).sum();
    // The video is split over VTS_nn_1.VOB to VTS_nn_9.VOB, counted as one.
    let mut parts = Vec::new();
    let mut base = 0u64;
    for part in 1..=9 {
        let name = format!("VTS_{:02}_{part}.VOB", t.vts);
        let Some(e) = entries.iter().find(|e| !e.is_dir && e.name.eq_ignore_ascii_case(&name)) else { break };
        parts.push((name, base, base + e.size / 2048));
        base += e.size / 2048;
    }
    let read = |from: u64, n: u64| -> Vec<u8> {
        let mut want = Vec::new();
        let mut before = 0u64;
        for &(a, b) in cells {
            let len = (b as u64 + 1).saturating_sub(a as u64);
            let (lo, hi) = (from.max(before), (from + n).min(before + len));
            want.extend((lo..hi.max(lo)).map(|x| a as u64 + x - before));
            before += len;
        }
        let mut out = Vec::new();
        for (name, start, end) in &parts {
            let here: Vec<u64> = want.iter().filter(|&x| x >= start && x < end).map(|x| x - start).collect();
            if !here.is_empty() {
                for b in fs.blocks(&["VIDEO_TS", name], &here).unwrap_or_default().into_iter().flatten() {
                    out.extend_from_slice(&b);
                }
            }
        }
        out
    };
    let r = crate::report::make(&crate::report::Film { title: t, blocks, bluray: false, vcd: false, hddvd: false, uhd: false, read: &read });
    for (a, x) in t.audio.iter_mut().zip(&r.audio) {
        a.name = x.as_ref().map_or("", |x| x.name);
    }
    r
}

/// The same for a Blu-ray, whose playlist strings clips together.
fn report_bluray(fs: &dyn DiscFs, t: &mut Title, items: &[(String, u32, u32)], uhd: bool) -> io::Result<crate::report::Found> {
    let streams = fs.list(&["BDMV", "STREAM"])?.unwrap_or_default();
    let mut clips: Vec<(&str, u64)> = Vec::new();
    for (clip, _, _) in items {
        let name = format!("{clip}.m2ts");
        if let Some(e) = streams.iter().find(|e| e.name.eq_ignore_ascii_case(&name)) {
            if !clips.iter().any(|c| c.0 == e.name) {
                clips.push((&e.name, e.size / 2048));
            }
        }
    }
    let read = |from: u64, n: u64| -> Vec<u8> {
        // From the clip it falls in, and not on into the next: their packets
        // don't line up.
        let mut before = 0;
        for &(name, len) in &clips {
            if from < before + len {
                let at = (from - before) / 3 * 3;
                let want: Vec<u64> = (at..(at + n).min(len)).collect();
                return fs.blocks(&["BDMV", "STREAM", name], &want).unwrap_or_default().into_iter().flatten().flatten().collect();
            }
            before += len;
        }
        Vec::new()
    };
    let blocks = clips.iter().map(|c| c.1).sum();
    let r = crate::report::make(&crate::report::Film { title: t, blocks, bluray: true, vcd: false, hddvd: false, uhd, read: &read });
    for (a, x) in t.audio.iter_mut().zip(&r.audio) {
        if let Some(x) = x {
            (a.name, a.channels, a.layout) = (x.name, x.channels, crate::report::layout(x));
        }
    }
    Ok(r)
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
pub(crate) fn nav_buttons(b: &[u8]) -> Option<u8> {
    if b.get(0x26..0x2A)? != [0, 0, 1, 0xBF] || u8at(b, 0x2C)? != 0 {
        return None;
    }
    let status = be16(b, HIGHLIGHT)? & 3;
    Some(if status == 0 { 0 } else { u8at(b, HIGHLIGHT + 17)? & 0x3F })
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
    let mut title_pgcs = Vec::new();
    for &pgcn in pgcs.iter().take(99) {
        if pgcn == 0 || pgcn as usize > n_pgc {
            continue;
        }
        let Some(off) = be32(ifo, pgcit + 8 + (pgcn as usize - 1) * 8 + 4) else { continue };
        let pgc = pgcit + off as usize;
        t.seconds += pgc_seconds(ifo, pgc).unwrap_or(0.0);
        title_pgcs.push(pgc);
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
        // The first of the title's chains that has it: a title can be made of
        // several, and not all of them need to.
        let mut physical = None;
        if !title_pgcs.is_empty() {
            let on = |pgc: &usize| be16(ifo, pgc + 0x0C + k * 2).filter(|c| c & 0x8000 != 0);
            let Some(ctl) = title_pgcs.iter().find_map(on) else { continue };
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
            note: sound_note(u8at(ifo, a + 5).unwrap_or(0)).into(),
            layout: match (b1 & 7) + 1 { 6 => "5.1".into(), 7 => "6.1".into(), 8 => "7.1".into(), n => format!("{n}.0") },
            // Application mode 2, surround: whether it suits a Dolby decoder.
            surround: b0 & 3 == 2 && u8at(ifo, a + 7).unwrap_or(0) & 8 != 0,
            karaoke: b0 & 3 == 1,
            ids,
            ..Default::default()
        });
    }
    let subs_n = be16(ifo, 0x254).unwrap_or(0).min(32) as usize;
    for k in 0..subs_n {
        let a = 0x256 + k * 6;
        let mut ids: Vec<u16> = Vec::new();
        if !title_pgcs.is_empty() {
            let on = |pgc: &usize| be32(ifo, pgc + 0x1C + k * 4).filter(|c| c & 0x8000_0000 != 0);
            let Some(ctl) = title_pgcs.iter().find_map(on) else { continue };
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
            note: subtitle_note(u8at(ifo, a + 5).unwrap_or(0)).into(),
            ids,
            ..Default::default()
        });
    }
}

/// A PGC's playback time: BCD hh mm ss ff, the top two bits of ff giving
/// the frame rate (1: 25 fps, 3: 29.97).
pub(crate) fn pgc_seconds(ifo: &[u8], pgc: usize) -> Option<f64> {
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
    // Like a DVD's .BUP files, a Blu-ray keeps copies of its tables in BACKUP.
    let mut index = None;
    for path in [&["BDMV", "index.bdmv"][..], &["BDMV", "BACKUP", "index.bdmv"]] {
        index = fs.read(path, MAX_INDEX).unwrap_or(None).filter(|b| b.get(..4) == Some(b"INDX"));
        if index.is_some() {
            break;
        }
    }
    let Some(index) = index else { return Ok(None) };
    let uhd = index.get(4..8) == Some(b"0300");
    let mut s = Structure { kind: "bluray", uhd, ..Default::default() };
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
    let mut parts: Vec<Vec<(String, u32, u32)>> = Vec::new();
    let mut chapter_names = crate::bdmeta::chapter_names(fs)?;
    // Clips by number: how big each is, and which have a 3D version.
    let stem = |e: &Entry, ext: &str| {
        let u = e.name.to_ascii_uppercase();
        u.strip_suffix(ext).map(str::to_string)
    };
    let sizes: HashMap<String, u64> = fs.list(&["BDMV", "STREAM"])?.unwrap_or_default().iter()
        .filter_map(|e| Some((stem(e, ".M2TS")?, e.size))).collect();
    let stereo: HashSet<String> = fs.list(&["BDMV", "STREAM", "SSIF"])?.unwrap_or_default().iter()
        .filter_map(|e| stem(e, ".SSIF")).collect();
    for (num, name) in names {
        let read = |path: &[&str]| fs.read(path, MAX_MPLS).unwrap_or(None).and_then(|b| mpls(&b, num));
        let Some((mut t, items)) = read(&["BDMV", "PLAYLIST", &name])
            .or_else(|| read(&["BDMV", "BACKUP", "PLAYLIST", &name])) else { continue };
        t.video.stereo = items.iter().any(|i| stereo.contains(&i.0));
        t.chapter_names = chapter_names.remove(&num).filter(|v| v.len() <= t.chapters as usize).unwrap_or_default();
        if t.seconds < CLIP_SECONDS {
            s.short_playlists += 1;
            continue;
        }
        // Obfuscated discs carry hundreds of copies of one playlist.
        if let Some(&i) = seen.get(&items) {
            let known = &mut titles[i];
            let mut other = num;
            // The same film can be listed again with fewer tracks, for a
            // sing-along say: the one with the most sound is the film.
            if t.audio.len() > known.audio.len() {
                other = known.n;
                let same_as = std::mem::take(&mut known.same_as);
                *known = Title { same_as, ..t };
            }
            if known.same_as.len() < 16 {
                known.same_as.push(other);
            }
            continue;
        }
        parts.push(items.clone());
        seen.insert(items, titles.len());
        titles.push(t);
    }
    // A list that plays all the episodes mustn't make each look short.
    let play_all = play_alls(&pieces(&titles, &parts));
    let longest = titles.iter().filter(|t| t.class != Class::Loop && !play_all.contains(&t.n)).map(|t| t.seconds).fold(0.0, f64::max);
    for t in titles.iter_mut().filter(|t| t.class != Class::Loop) {
        t.class = classify(t.seconds, longest);
    }
    s.menu = !s.top_menu.is_empty();
    s.about = crate::bdmeta::about(fs)?;
    s.main_title = bluray_film(&titles, &parts, &sizes);
    if let Some(i) = titles.iter().position(|t| Some(t.n) == s.main_title) {
        s.report = report_bluray(fs, &mut titles[i], &parts[i], uhd)?;
    }
    s.titles = titles;

    // Files: summarised, a BDMV folder has hundreds.
    let count = |p: &[&str]| -> io::Result<(usize, u64)> {
        let l = fs.list(p)?.unwrap_or_default();
        Ok((l.iter().filter(|e| !e.is_dir).count(), l.iter().map(|e| e.size).sum()))
    };
    let mut clips: Vec<(&String, u64)> = sizes.iter().map(|(n, s)| (n, *s)).collect();
    clips.sort();
    s.clips = clips.into_iter().map(|c| c.1).collect();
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
    s.disc = crate::report::disc_type(true, uhd, s.files.iter().map(|f| f.1).sum());
    Ok(Some(s))
}

/// Playlists as [play_alls] takes them, each piece of a clip by a number.
fn pieces(titles: &[Title], parts: &[Vec<(String, u32, u32)>]) -> Vec<(u32, f64, Vec<u64>)> {
    let mut known: HashMap<&(String, u32, u32), u64> = HashMap::new();
    titles.iter().zip(parts).filter(|(t, _)| t.class != Class::Loop).map(|(t, items)| {
        let v = items.iter().map(|i| {
            let next = known.len() as u64;
            *known.entry(i).or_insert(next)
        }).collect();
        (t.n, t.seconds, v)
    }).collect()
}

/// The film among a Blu-ray's playlists. Some discs hide it among others as
/// long: made of the same few clips over and over, or with no picture. The
/// film is big; those are small.
fn bluray_film(titles: &[Title], parts: &[Vec<(String, u32, u32)>], sizes: &HashMap<String, u64>) -> Option<u32> {
    let bytes: Vec<u64> = parts.iter().map(|items| {
        let clips: HashSet<&String> = items.iter().map(|i| &i.0).collect();
        clips.into_iter().filter_map(|c| sizes.get(c)).sum()
    }).collect();
    let mains = || titles.iter().zip(&bytes).filter(|(t, _)| t.class == Class::Main && t.video.coding != 0);
    let biggest = mains().map(|(_, b)| *b).max().unwrap_or(0);
    let real: Vec<Title> = mains().filter(|(_, b)| **b >= biggest / 4).map(|(t, _)| t.clone()).collect();
    guess_film(&real).or_else(|| guess_film(titles))
}

/// One playlist: its summary, and its clip sequence (to spot copies).
pub(crate) fn mpls(b: &[u8], num: u32) -> Option<(Title, Vec<(String, u32, u32)>)> {
    if b.get(..4) != Some(b"MPLS") {
        return None;
    }
    let pl = be32(b, 8)? as usize;
    let marks = be32(b, 12)? as usize;
    let n_items = be16(b, pl + 6)?.min(999) as usize;
    let mut p = pl + 10;
    let mut ticks: u64 = 0;
    let mut items = Vec::new();
    let mut told = 0; // how long the piece is whose streams are listed
    let mut t = Title { n: num, seconds: 0.0, chapters: 0, angles: 1, audio: Vec::new(), subs: Vec::new(),
                        class: Class::Clip, vts: 0, same_as: Vec::new(), wide: None, standard: "", captions: false, letterbox: false, chapter_names: Vec::new(), video: BdVideo::default() };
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
        // Each piece lists its own streams, and the first is often a logo with
        // no sound: the longest piece speaks for the whole.
        let long = tout.saturating_sub(tin);
        if i == 0 || long > told {
            let mut x = Title { audio: Vec::new(), subs: Vec::new(), standard: "", video: BdVideo::default(), ..t.clone() };
            stn(b, q, &mut x);
            if i == 0 || x.video.coding != 0 {
                x.video.pip |= t.video.pip;
                (told, t) = (long, x);
            }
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

/// A playlist that mostly repeats the same few clips: a menu loop, or one
/// made to look like a film to mislead copying programs.
fn is_loop(items: &[(String, u32, u32)]) -> bool {
    let long = |i: &(String, u32, u32)| i.2.saturating_sub(i.1) as u64;
    let once: HashSet<&(String, u32, u32)> = items.iter().collect();
    if items.len() >= 8 && once.into_iter().map(long).sum::<u64>() * 3 < items.iter().map(long).sum() {
        return true;
    }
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

/// An Ultra HD disc's picture: its size and its kind of HDR. [layer]: it has
/// a second video stream that adds Dolby Vision to the first.
fn hevc_picture(format: u8, range: u8, flags: u8, layer: bool) -> &'static str {
    let dv = layer || range >> 4 == 2;
    match (format >> 4 == 8, range >> 4) {
        (true, _) if dv => "4K, Dolby Vision",
        (false, _) if dv => "HD, Dolby Vision",
        (true, 1) if flags & 0x40 != 0 => "4K, HDR10+",
        (false, 1) if flags & 0x40 != 0 => "HD, HDR10+",
        (true, 1) => "4K, HDR10",
        (false, 1) => "HD, HDR10",
        (true, _) => "4K",
        (false, _) => "HD",
    }
}

/// The stream table of a play item: primary video, audio and PG subtitles.
fn stn(b: &[u8], at: usize, t: &mut Title) -> Option<()> {
    let (nv, na, npg) = (u8at(b, at + 4)?, u8at(b, at + 5)?, u8at(b, at + 6)?);
    t.video.pip = u8at(b, at + 9).unwrap_or(0) > 0;
    let mut p = at + 16;
    let next = |p: &mut usize| -> Option<(u8, usize, u16)> {
        let entry_len = u8at(b, *p)? as usize;
        let attr = *p + 1 + entry_len;
        let attr_len = u8at(b, attr)? as usize;
        // Kind 1: in the clip itself, by its packet number.
        let pid = if u8at(b, *p + 1)? == 1 { be16(b, *p + 2)? } else { 0 };
        *p = attr + 1 + attr_len;
        Some((u8at(b, attr + 1)?, attr + 1, pid))
    };
    for i in 0..nv {
        let (coding, a, pid) = next(&mut p)?;
        if i == 0 {
            t.video = BdVideo { pid, coding, format: u8at(b, a + 1)?, ..t.video };
        }
        if i == 0 && coding == 0x24 {
            t.video.range = u8at(b, a + 2)?;
            t.video.flags = u8at(b, a + 3).unwrap_or(0);
            t.video.layer = u8at(b, at + 11).unwrap_or(0) > 0;
            t.standard = hevc_picture(u8at(b, a + 1)?, u8at(b, a + 2)?, u8at(b, a + 3).unwrap_or(0), u8at(b, at + 11).unwrap_or(0) > 0);
        }
    }
    for _ in 0..na {
        let (coding, a, pid) = next(&mut p)?;
        let codec = match coding {
            0x80 => "lpcm", 0x81 => "ac3", 0x84 | 0xA1 => "eac3", 0x82 | 0x85 | 0x86 | 0xA2 => "dts", 0x83 => "truehd",
            _ => "audio",
        };
        // (6 only says "surround": 5.1 is by far the most common, and the
        // film's own sound is asked. 12 is stereo and surround in one stream.)
        let ch = match u8at(b, a + 1).unwrap_or(0) >> 4 { 1 => 1, 3 => 2, 6 | 12 => 6, _ => 0 };
        let layout = match ch { 1 => "1.0", 2 => "2.0", 6 => "5.1", _ => "" };
        t.audio.push(Track { lang: lang(b.get(a + 2..a + 5)), codec: codec.into(), channels: ch, layout: layout.into(), pid, coding, ..Default::default() });
    }
    for _ in 0..npg {
        let (coding, a, pid) = next(&mut p)?;
        let (codec, l) = if coding == 0x92 { ("text", a + 2) } else { ("pgs", a + 1) };
        t.subs.push(Track { lang: lang(b.get(l..l + 3)), codec: codec.into(), pid, coding, ..Default::default() });
    }
    Some(())
}

// ---- JSON ----------------------------------------------------------------------

fn tracks_json(v: &[Track]) -> String {
    let items: Vec<String> = v.iter().enumerate().map(|(n, t)| {
        let mut s = format!("{{\"lang\":{},\"codec\":{}", string(&t.lang), string(&t.codec));
        if t.channels > 0 {
            s += &format!(",\"channels\":{}", t.channels);
        }
        if !t.layout.is_empty() {
            s += &format!(",\"layout\":{}", string(&t.layout));
        }
        if !t.name.is_empty() {
            s += &format!(",\"name\":{}", string(t.name));
        }
        if t.surround {
            s += ",\"surround\":true";
        }
        if t.karaoke {
            s += ",\"karaoke\":true";
        }
        if !t.note.is_empty() {
            s += &format!(",\"note\":{}", string(&t.note));
        }
        if !t.ids.is_empty() {
            s += &format!(",\"ids\":[{}]", t.ids.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(","));
        }
        // Blu-ray: as players number it. Text subtitles aren't in the clip,
        // so they go by their place in the list.
        if t.coding == 0x92 {
            s += &format!(",\"pid\":{}", 0x18000 + n);
        } else if t.pid > 0 {
            s += &format!(",\"pid\":{}", t.pid);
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
            if !t.standard.is_empty() {
                s += &format!(",\"standard\":\"{}\"", t.standard);
            }
            if t.letterbox {
                s += ",\"letterbox\":true";
            }
            if t.captions {
                s += ",\"captions\":true";
            }
            if t.video.pip {
                s += ",\"pip\":true";
            }
            if t.video.stereo {
                s += ",\"stereo\":true";
            }
            if !t.chapter_names.is_empty() {
                s += &format!(",\"chapter_names\":[{}]", t.chapter_names.iter().map(|n| string(n)).collect::<Vec<_>>().join(","));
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
            "{{\"version\":{VERSION},\"kind\":\"{}\",\"uhd\":{},\"first_play\":{},\"top_menu\":{},\"vts_menus\":[{}],\"bd_titles\":[{}],\"menu\":{},\"opening\":[{}],\"skippable\":{},\"regions\":[{}],\"main_title\":{},\"titles\":[{}],\"short_playlists\":{},\"files\":[{}],\"clips\":[{}],\"disc\":{},\"name\":{},\"set\":{},\"lines\":{},\"hdr\":{},\"video\":{},\"report\":[{}]}}",
            self.kind, self.uhd, string(&self.first_play), string(&self.top_menu),
            self.vts_menus.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","),
            bd_titles.join(","), self.menu,
            self.opening.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","),
            self.skippable.map_or("null".into(), |b| b.to_string()),
            self.regions.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","),
            self.main_title.map_or("null".into(), |n| n.to_string()), titles.join(","), self.short_playlists, files.join(","),
            self.clips.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","),
            string(self.disc), string(&self.about.name), self.about.set.map_or("null".into(), |(n, of)| format!("[{n},{of}]")), string(&self.report.lines), string(self.report.hdr), string(self.report.video),
            self.report.sections.iter().map(|(name, lines)| format!("[{},[{}]]", string(name),
                lines.iter().map(|(k, v)| format!("[{},{}]", string(k), string(v))).collect::<Vec<_>>().join(","))).collect::<Vec<_>>().join(","))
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

    /// A playlist of [items]: clip, seconds, and its tracks (AC-3 with that
    /// channel code; none: no sound), with a second picture or not.
    fn playlist(items: &[(&str, u32, &[u8], bool)]) -> Vec<u8> {
        let mut m = b"MPLS0200".to_vec();
        m.extend_from_slice(&[0, 0, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0]);
        m.extend_from_slice(&[0; 6]);
        m.extend_from_slice(&(items.len() as u16).to_be_bytes());
        m.extend_from_slice(&[0, 0]);
        for (clip, seconds, audio, pip) in items {
            let mut i = format!("{clip}M2TS").into_bytes();
            i.extend_from_slice(&[0, 1, 0]);
            i.extend_from_slice(&45000u32.to_be_bytes());
            i.extend_from_slice(&(45000 + seconds * 45000).to_be_bytes());
            i.extend_from_slice(&[0; 12]);
            i.extend_from_slice(&[0, 0, 0, 0, 1, audio.len() as u8, 0, 0, 0, *pip as u8, 0, 0, 0, 0, 0, 0]);
            i.extend_from_slice(&[9, 1, 0x10, 0x11, 0, 0, 0, 0, 0, 0, 5, 0x1B, 0x61, 0, 0, 0]);
            for a in *audio {
                i.extend_from_slice(&[9, 1, 0x11, 0, 0, 0, 0, 0, 0, 0, 5, 0x81, a << 4 | 1, b'e', b'n', b'g']);
            }
            m.extend_from_slice(&(i.len() as u16).to_be_bytes());
            m.extend_from_slice(&i);
        }
        m
    }

    #[test]
    fn a_playlists_longest_piece_speaks_for_it() {
        let (t, items) = mpls(&playlist(&[("00001", 20, &[], false), ("00002", 6000, &[12, 3], true), ("00003", 30, &[3], false)]), 5).unwrap();
        assert_eq!((t.audio.len(), items.len(), t.seconds, t.video.pip), (2, 3, 6050.0, true));
        // Stereo and surround in one stream isn't 7.1.
        assert_eq!((t.audio[0].layout.as_str(), t.audio[1].layout.as_str()), ("5.1", "2.0"));
    }

    #[test]
    fn the_film_among_decoys() {
        let read = |n: u32, v: &[(&str, u32, &[u8], bool)]| mpls(&playlist(v), n).unwrap();
        // As long as the film, but small; and one clip over and over.
        let all = [read(1, &[("00001", 7300, &[6], false)]), read(2, &[("00002", 7200, &[6], false)]),
                   read(3, &vec![("00003", 100, &[6][..], false); 80])];
        assert_eq!(all[2].0.class, Class::Loop);
        let (mut titles, parts): (Vec<_>, Vec<_>) = all.into_iter().unzip();
        titles.iter_mut().take(2).for_each(|t| t.class = Class::Main);
        let sizes = HashMap::from([("00001".into(), 1 << 30), ("00002".into(), 30 << 30), ("00003".into(), 1 << 30)]);
        assert_eq!(bluray_film(&titles, &parts, &sizes), Some(2));
        assert_eq!(bluray_film(&titles, &parts, &HashMap::new()), Some(1)); // sizes not known
    }

    #[test]
    fn a_blurays_play_all() {
        let ep = |n: u32| mpls(&playlist(&[(&format!("{n:05}"), 1400, &[3], false)]), n).unwrap();
        let mut all: Vec<_> = (1..=4).map(ep).collect();
        all.push(mpls(&playlist(&[("00001", 1400, &[3], false), ("00002", 1400, &[3], false), ("00003", 1400, &[3], false), ("00004", 1400, &[3], false)]), 9).unwrap());
        let (titles, parts): (Vec<_>, Vec<_>) = all.into_iter().unzip();
        assert_eq!(play_alls(&pieces(&titles, &parts)), [9]);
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
                                class: Class::Clip, vts: 0, same_as: vec![], wide: None, standard: "", captions: false, letterbox: false, chapter_names: Vec::new(), video: BdVideo::default() };
            dvd_title(&junk, 1, &mut t, &mut Shape::default());
            let _ = nav_buttons(&junk);
            let _ = menu_count(&junk, 0);
        }
    }

    #[test]
    fn file_roles() {
        let t = vec![Title { n: 1, seconds: 6000.0, chapters: 20, angles: 1, audio: vec![], subs: vec![],
                             class: Class::Main, vts: 1, same_as: vec![], wide: None, standard: "", captions: false, letterbox: false, chapter_names: Vec::new(), video: BdVideo::default() }];
        assert_eq!(dvd_file_role("VTS_01_0.VOB", &t), "title set 1 menus");
        assert_eq!(dvd_file_role("vts_01_2.vob", &t), "title set 1 programme, part 2 (title 1)");
        assert_eq!(dvd_file_role("VIDEO_TS.VOB", &t), "title menu video");
        assert_eq!(dvd_file_role("notes.txt", &t), "other");
    }

    use crate::navigate::fake::{call_title_menu, chain, disc, jump_title, jump_title_menu, menu_pack, Disc};

    /// First play runs a warning and a trailer reel, then the menu, whose
    /// button plays the second of two cuts of the film.
    fn odd_disc() -> Disc {
        disc(
            chain(0, false, 0, &[jump_title(1)], &[]),
            &[(0x82, chain(0, true, 0, &[], &[])), (0, chain(0, true, 1, &[], &[]))],
            [menu_pack(&[jump_title(4), jump_title(3)]), vec![0; 2048]].concat(),
            &[
                chain(1, true, 0, &[], &[[0x30, 6, 0, 2, 0, 0xC0, 0, 0]]), // on to menu chain 2
                chain(70, true, 0, &[], &[call_title_menu()]),
                chain(95, true, 0, &[], &[call_title_menu()]),
                chain(90, true, 0, &[], &[call_title_menu()]),
            ],
        )
    }

    #[test]
    fn the_disc_says_which_title_is_the_film() {
        let s = read_dvd(&odd_disc()).unwrap().unwrap();
        // Menu chain 2 has no buttons and ends the opening; the disc's menu
        // is found all the same.
        assert!(s.menu);
        assert_eq!(s.opening, [1]);

        // The same disc going straight from the warning to its menu: the
        // menu's button wins over the longer cut.
        let mut d = odd_disc();
        d.files[0].1[0x400 + 0xEC + 8..][..8].copy_from_slice(&jump_title_menu());
        let s = read_dvd(&d).unwrap().unwrap();
        assert_eq!((s.menu, s.main_title), (true, Some(4)));
    }

    #[test]
    fn chapter_names_come_from_the_disc_text() {
        let mut d = odd_disc();
        let clean = read_dvd(&d).unwrap().unwrap();
        assert!(clean.titles.iter().all(|t| t.chapter_names.is_empty()));
        let vmg = &mut d.files[0].1;
        vmg.resize(vmg.len().next_multiple_of(2048), 0);
        let at = (vmg.len() / 2048) as u32;
        vmg[0xD4..0xD8].copy_from_slice(&at.to_be_bytes());
        // Title 1 has one chapter: a second name there can't be right.
        vmg.extend(crate::disctext::tests::table(&[(b"en", 1, &[
            &[(2, b"Reel"), (4, b"One"), (4, b"Two")],
            &[(2, b"Film"), (4, b"The \"Start\"")],
        ])]));
        let s = read_dvd(&d).unwrap().unwrap();
        assert!(s.titles[0].chapter_names.is_empty());
        assert_eq!(s.titles[1].chapter_names, ["The \"Start\""]);
        assert!(s.to_json().contains(r#""chapter_names":["The \"Start\""]"#));
        assert_eq!((s.menu, s.main_title), (clean.menu, clean.main_title));
    }

    #[test]
    fn a_film_with_empty_menu_tables_has_no_menu() {
        let d = disc(chain(0, false, 0, &[jump_title(1)], &[]), &[(0x82, chain(0, true, 0, &[], &[]))], vec![0; 2048],
                     &[chain(9, true, 0, &[], &[])]);
        let s = read_dvd(&d).unwrap().unwrap();
        assert_eq!((s.menu, s.main_title, s.titles[0].class), (false, Some(1), Class::Main));
    }

    #[test]
    fn backup_tables_stand_in_for_damaged_ones() {
        let good = read_dvd(&odd_disc()).unwrap().unwrap();
        for damage in 0..3 {
            let mut d = odd_disc();
            for i in [0, 2] {
                let (name, data) = d.files[i].clone();
                d.files.push((name.replace("IFO", "BUP"), data));
                match damage {
                    0 => d.files[i].1.fill(0),
                    1 => d.files[i].1.truncate(2048),
                    _ => d.files[i].0 = "gone".into(),
                }
            }
            let s = read_dvd(&d).unwrap().unwrap();
            assert_eq!((s.titles, s.main_title), (good.titles.clone(), good.main_title));
        }
    }

    #[test]
    fn junk_tables_dont_panic_or_hang() {
        let base = odd_disc();
        for seed in 0..400u32 {
            let mut d = odd_disc();
            let mut x = seed.wrapping_mul(2654435761) | 1;
            for f in 0..3 {
                for _ in 0..12 {
                    x = x.wrapping_mul(1664525).wrapping_add(1013904223);
                    let len = base.files[f].1.len();
                    let at = (x >> 8) as usize % len;
                    if at >= 12 {
                        d.files[f].1[at] = (x >> 3) as u8;
                    }
                }
            }
            let _ = read_dvd(&d);
        }
    }

    #[test]
    fn play_all_titles() {
        let ep = |n: u32, from: u64| (n, 1300.0, (from..from + 4).collect::<Vec<u64>>());
        let all = (1, 3900.0, (0..12).collect::<Vec<u64>>());
        assert_eq!(play_alls(&[all.clone(), ep(2, 0), ep(3, 4), ep(4, 8)]), [1]);
        // One film with a copy of itself, or with one scene as a title.
        assert!(play_alls(&[all.clone(), (2, 3900.0, (0..12).collect()), ep(3, 0)]).is_empty());
    }

    #[test]
    fn ultra_hd_pictures() {
        assert_eq!(hevc_picture(0x81, 0x12, 0, false), "4K, HDR10");
        assert_eq!(hevc_picture(0x81, 0x12, 0x40, false), "4K, HDR10+");
        assert_eq!(hevc_picture(0x81, 0x12, 0, true), "4K, Dolby Vision");
        assert_eq!(hevc_picture(0x81, 0x01, 0, false), "4K");
        assert_eq!(hevc_picture(0x61, 0x12, 0, false), "HD, HDR10");
    }

    #[test]
    fn json_escapes_names() {
        let s = Structure { kind: "dvd", files: vec![("a\"b".into(), 1, "x".into())], ..Default::default() };
        assert!(s.to_json().contains("a\\\"b"));
    }
}
