//! A technical report on a disc's film: its formats, bit rates, frame rate
//! and so on, read from the headers of the video and sound themselves.
//!
//! Stretches of the film are looked at (its start, where every header is,
//! and places spread over the rest). Nothing is decoded. Rates that a stream
//! states are given as stated; the others are measured over those stretches.
//!
//! The data is untrusted: every read is checked, loops are bounded by the
//! data's length, and the amount read is fixed.

use std::collections::BTreeMap;

use crate::structure::{be16, be32, u8at, Title};

/// One part of the report ("General", "Video", "Audio #1") and its lines.
pub type Section = (String, Vec<(String, String)>);

/// Reads 2048-byte blocks of the film: first block, how many.
pub type Read<'a> = &'a dyn Fn(u64, u64) -> Vec<u8>;

/// Pictures a second in H.264 or VC-1, by their time stamps (0: can't tell).
/// Off by a few percent: the stamps are few, and not in the order of display.
fn picture_rate(pieces: &[&Piece], vc1: bool) -> f64 {
    let (mut pictures, mut ticks) = (0, 0);
    for p in pieces {
        let (Some(a), Some(b)) = (p.stamps.first(), p.stamps.last()) else { continue };
        let (Some(data), true) = (p.data.get(a.1..b.1), a.0 < b.0 && b.0 - a.0 < 90000 * 60) else { continue };
        pictures += units(data).iter().filter(|u| match u[..] {
            [t, ..] if vc1 => t == 0x0D,
            [t, first, ..] => matches!(t & 31, 1 | 5) && first & 0x80 != 0,
            _ => false,
        }).count();
        ticks += b.0 - a.0;
    }
    if ticks == 0 { 0.0 } else { pictures as f64 * 90000.0 / ticks as f64 }
}

/// What the film is made of, for [`make`].
pub struct Film<'a> {
    pub title: &'a Title,
    /// Its video and sound, in 2048-byte blocks.
    pub blocks: u64,
    /// A Blu-ray's transport stream, not a DVD's program stream.
    pub bluray: bool,
    /// A Video CD: blocks are its packs of 2324 bytes.
    pub vcd: bool,
    /// An HD DVD: a program stream like a DVD's, with a Blu-ray's formats.
    pub hddvd: bool,
    pub uhd: bool,
    pub read: Read<'a>,
}

// ---- taking the streams apart ----------------------------------------------------

/// One stream over one stretch of the film.
#[derive(Default)]
struct Piece {
    data: Vec<u8>,
    /// The start of a packet's own data (PCM keeps its description there).
    head: Vec<u8>,
    /// Time stamps, 90 kHz, with how much data came before each.
    stamps: Vec<(u64, usize)>,
}

type Pieces = BTreeMap<u16, Piece>;

/// A packet's header: where its data starts, and its time stamp.
fn packet(b: &[u8]) -> Option<(usize, Option<u64>)> {
    if b.get(..3)? != [0, 0, 1] {
        return None;
    }
    let at = 9 + u8at(b, 8)? as usize;
    let stamp = (u8at(b, 7)? & 0x80 != 0).then(|| b.get(9..14)).flatten().map(|p| {
        (p[0] as u64 >> 1 & 7) << 30 | (p[1] as u64) << 22 | (p[2] as u64 >> 1) << 15 | (p[3] as u64) << 7 | p[4] as u64 >> 1
    });
    Some((at, stamp))
}

/// A Video CD's packs.
fn split_vcd(b: &[u8]) -> Pieces {
    let mut out = Pieces::new();
    for b in b.chunks_exact(crate::vcd::PACK) {
        for p in crate::vcd::packets(b) {
            // Sound is numbered as in a disc's tables and by players.
            let key = if crate::vcd::is_sound(p.id) { 0x100 } else { 0 } | p.id as u16;
            let s = out.entry(key).or_default();
            if let Some(t) = p.pts(b) {
                s.stamps.push((t, s.data.len()));
            }
            s.data.extend_from_slice(&b[p.data.0..p.data.1]);
        }
    }
    out
}

/// A DVD's packs: one packet in each 2048 bytes.
fn split_dvd(b: &[u8]) -> Pieces {
    let mut out = Pieces::new();
    for b in b.chunks_exact(2048) {
        let _ = (|| {
            if b[..4] != [0, 0, 1, 0xBA] {
                return None;
            }
            let mut p = 14 + (b[13] & 7) as usize;
            // The system header, where there is one, comes first.
            if b.get(p..p + 4)? == [0, 0, 1, 0xBB] {
                p += 6 + be16(b, p + 4)? as usize;
            }
            let id = u8at(b, p + 3)?;
            // HD DVD: VC-1 has a number of its own, H.264 is on 0xE2.
            let film = id == 0xFD && crate::hddvd::extension(b.get(p..)?) == Some(0x55) || id == 0xE2;
            if !(id == 0xBD || id & 0xF8 == 0xC0 || id == 0xE0 || film) || u8at(b, p + 6)? & 0x30 != 0 {
                return None;
            }
            let end = (p + 6 + be16(b, p + 4)? as usize).min(b.len());
            let whole = b.get(p..end)?;
            let (at, stamp) = packet(whole)?;
            let mut data = whole.get(at..)?;
            let mut key = id as u16;
            let mut head: &[u8] = &[];
            if id == 0xBD {
                key = u8at(data, 0)? as u16;
                head = data.get(..data.len().min(8))?;
                data = data.get(match key { 0x80..=0x8F | 0xC0..=0xCF => 4, 0xA0..=0xA7 => 7, 0xB0..=0xBF => 5, _ => 1 }..)?;
            } else if film {
                key = 0xE0;
            } else if id != 0xE0 {
                key = 0x1C0 + (id & 7) as u16;
            }
            add(&mut out, key, data, head, stamp);
            Some(())
        })();
    }
    out
}

/// A Blu-ray's transport packets: 192 bytes each, 188 of them the packet.
fn split_bluray(b: &[u8]) -> Pieces {
    let mut out = Pieces::new();
    for b in b.chunks_exact(192) {
        let b = &b[4..];
        if b[0] != 0x47 || b[3] & 0xC0 != 0 {
            continue;
        }
        let pid = (b[1] as u16 & 0x1F) << 8 | b[2] as u16;
        let mut at = 4;
        if b[3] & 0x20 != 0 {
            at += 1 + b[4] as usize;
        }
        let Some(mut data) = b.get(at..).filter(|_| b[3] & 0x10 != 0 && pid >= 0x1000 && pid < 0x1FFF) else { continue };
        let (mut head, mut stamp): (&[u8], _) = (&[], None);
        if b[1] & 0x40 != 0 {
            let Some((at, s)) = packet(data) else { continue };
            (data, stamp) = (data.get(at..).unwrap_or(&[]), s);
            head = &data[..data.len().min(8)];
        } else if !out.contains_key(&pid) {
            continue; // the end of something that began earlier
        }
        add(&mut out, pid, data, head, stamp);
    }
    out
}

fn add(out: &mut Pieces, key: u16, data: &[u8], head: &[u8], stamp: Option<u64>) {
    let p = out.entry(key).or_default();
    if let Some(s) = stamp {
        p.stamps.push((s, p.data.len()));
    }
    if p.head.is_empty() {
        p.head = head.to_vec();
    }
    p.data.extend_from_slice(data);
}

// ---- bits ------------------------------------------------------------------------

struct Bits<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> Bits<'a> {
    fn new(b: &'a [u8]) -> Self {
        Bits { b, at: 0 }
    }
    fn get(&mut self, n: usize) -> Option<u32> {
        let mut v = 0u32;
        for _ in 0..n {
            let byte = *self.b.get(self.at / 8)?;
            v = v << 1 | (byte >> (7 - self.at % 8) & 1) as u32;
            self.at += 1;
        }
        Some(v)
    }
    fn flag(&mut self) -> Option<bool> {
        Some(self.get(1)? == 1)
    }
    fn skip(&mut self, n: usize) -> Option<()> {
        self.at = self.at.checked_add(n)?;
        (self.at <= self.b.len() * 8).then_some(())
    }
    /// A number written with as many leading zeros as it has further digits.
    fn ue(&mut self) -> Option<u32> {
        let mut zeros = 0;
        while !self.flag()? {
            zeros += 1;
            if zeros > 31 {
                return None;
            }
        }
        Some(((1u64 << zeros) - 1 + self.get(zeros)? as u64) as u32)
    }
}

/// Where each start code (0, 0, 1) in `b` leaves off.
fn starts(b: &[u8]) -> Vec<usize> {
    let mut v = Vec::new();
    let mut i = 0;
    while i + 3 < b.len() {
        if b[i + 2] > 1 {
            i += 3;
        } else if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 {
            v.push(i + 3);
            i += 3;
        } else {
            i += 1;
        }
    }
    v
}

/// The units between start codes. The last may be cut short.
fn units(b: &[u8]) -> Vec<&[u8]> {
    let s = starts(b);
    s.iter().enumerate().map(|(i, &a)| &b[a..s.get(i + 1).map_or(b.len(), |n| n - 3)]).collect()
}

/// Without the bytes put in to keep start codes from appearing by chance.
fn plain(b: &[u8], max: usize) -> Vec<u8> {
    let mut v = Vec::with_capacity(b.len().min(max));
    let mut zeros = 0;
    for &x in b.iter().take(max) {
        if zeros >= 2 && x == 3 {
            zeros = 0;
            continue;
        }
        zeros = if x == 0 { zeros + 1 } else { 0 };
        v.push(x);
    }
    v
}

// ---- video -----------------------------------------------------------------------

#[derive(Clone, Debug, Default, PartialEq)]
struct Video {
    format: &'static str,
    info: &'static str,
    profile: String,
    settings: Vec<(&'static str, String)>,
    width: u32,
    height: u32,
    aspect: &'static str,
    fps: f64,
    depth: u32,
    chroma: &'static str,
    /// "Progressive", "Interlaced" or empty.
    scan: &'static str,
    order: &'static str,
    /// Stated in the stream, bits a second.
    max_rate: u64,
    hdr: Vec<(&'static str, String)>,
    colour: Vec<(&'static str, &'static str)>,
}

const CHROMA: [&str; 4] = ["4:0:0", "4:2:0", "4:2:2", "4:4:4"];

fn primaries(n: u32) -> Option<&'static str> {
    Some(match n { 1 => "BT.709", 4 => "BT.470 System M", 5 => "BT.601 PAL", 6 => "BT.601 NTSC", 9 => "BT.2020", _ => return None })
}
fn transfer(n: u32) -> Option<&'static str> {
    Some(match n { 1 => "BT.709", 4 => "BT.470 System M", 5 => "BT.470 System B/G", 6 => "BT.601", 14 | 15 => "BT.2020", 16 => "PQ", 18 => "HLG", _ => return None })
}
fn matrix(n: u32) -> Option<&'static str> {
    Some(match n { 1 => "BT.709", 4 => "FCC 73.682", 5 | 6 => "BT.601", 9 => "BT.2020 non-constant", 10 => "BT.2020 constant", _ => return None })
}
fn colours(p: u32, t: u32, m: u32) -> Vec<(&'static str, &'static str)> {
    [("Color primaries", primaries(p)), ("Transfer characteristics", transfer(t)), ("Matrix coefficients", matrix(m))]
        .into_iter().filter_map(|(k, v)| Some((k, v?))).collect()
}

/// MPEG-1 and MPEG-2, from every stretch looked at.
fn mpeg_video(pieces: &[&Piece]) -> Option<Video> {
    let mut v = Video { format: "MPEG Video", depth: 8, chroma: "4:2:0", scan: "Progressive", ..Default::default() };
    let mut two = false;
    let (mut found, mut custom, mut closed) = (false, false, None);
    let (mut pics, mut repeats, mut progressive, mut top, mut woven, mut fields, mut bs) = (0u32, 0u32, 0u32, 0u32, 0u32, 0u32, false);
    let (mut spans, mut gaps) = (Vec::new(), Vec::new()); // pictures from I to I, and between references
    for p in pieces {
        let (mut since_i, mut since_ref) = (None::<u32>, None::<u32>);
        for u in units(&p.data).into_iter().filter(|u| !u.is_empty()) {
            let mut b = Bits::new(&u[1..]);
            let _ = (|| match u[0] {
                0xB3 => {
                    (v.width, v.height) = (b.get(12)?, b.get(12)?);
                    v.aspect = match b.get(4)? { 2 => "4:3", 3 => "16:9", 4 => "2.21:1", _ => "" };
                    v.fps = [0.0, 24000.0 / 1001.0, 24.0, 25.0, 30000.0 / 1001.0, 30.0, 50.0, 60000.0 / 1001.0, 60.0]
                        .get(b.get(4)? as usize).copied().unwrap_or(0.0);
                    let rate = b.get(18)?;
                    v.max_rate = if rate == 0x3FFFF { 0 } else { rate as u64 * 400 };
                    b.skip(12)?;
                    let own = b.flag()?;
                    if own {
                        b.skip(512)?;
                    }
                    custom |= own || b.flag()?;
                    found = true;
                    Some(())
                }
                0xB5 => {
                    match b.get(4)? {
                        1 => {
                            two = true;
                            let p = b.get(8)?;
                            let profile = match p >> 4 & 7 { 1 => "High", 2 => "Spatial", 3 => "SNR", 4 => "Main", 5 => "Simple", _ => "" };
                            let level = match p & 15 { 4 => "High", 6 => "High 1440", 8 => "Main", 10 => "Low", _ => "" };
                            if !profile.is_empty() {
                                v.profile = format!("{profile}@{level}");
                            }
                            b.skip(1)?;
                            v.chroma = CHROMA[b.get(2)? as usize];
                        }
                        2 => {
                            b.skip(3)?;
                            if b.flag()? {
                                v.colour = colours(b.get(8)?, b.get(8)?, b.get(8)?);
                            }
                        }
                        8 => {
                            b.skip(16 + 2)?;
                            let structure = b.get(2)?;
                            let first = b.get(1)?;
                            b.skip(5)?;
                            repeats += b.get(1)?;
                            b.skip(1)?;
                            let whole = b.flag()?;
                            progressive += whole as u32;
                            if !whole {
                                top += first;
                                woven += 1;
                            }
                            fields += (structure != 3) as u32;
                        }
                        _ => {}
                    }
                    Some(())
                }
                0xB8 => {
                    b.skip(25)?;
                    let c = b.flag()?;
                    closed = Some(closed.unwrap_or(true) && c);
                    Some(())
                }
                0 => {
                    b.skip(10)?;
                    let kind = b.get(3)?;
                    pics += 1;
                    since_i = since_i.map(|n| n + 1);
                    since_ref = since_ref.map(|n| n + 1);
                    bs |= kind == 3;
                    if kind != 3 {
                        gaps.extend(since_ref);
                        since_ref = Some(0);
                    }
                    if kind == 1 {
                        spans.extend(since_i);
                        since_i = Some(0);
                    }
                    Some(())
                }
                _ => Some(()),
            })();
        }
    }
    if !found || v.width == 0 {
        return None;
    }
    v.info = if two { "Version 2" } else { "Version 1" };
    v.settings.push(("Format settings, BVOP", if bs { "Yes" } else { "No" }.into()));
    v.settings.push(("Format settings, Matrix", if custom { "Custom" } else { "Default" }.into()));
    if fields == 0 && !spans.is_empty() && !gaps.is_empty() {
        // The usual pattern, if there is one: scene changes break it.
        let usual = |v: &[u32]| {
            let count = |x: u32| v.iter().filter(|y| **y == x).count();
            let best = v.iter().copied().max_by_key(|x| count(*x))?;
            (count(best) * 10 >= v.len() * 6).then_some(best)
        };
        v.settings.push(("Format settings, GOP", match (usual(&gaps), usual(&spans)) { (Some(m), Some(n)) => format!("M={m}, N={n}"), _ => "Variable".into() }));
    }
    if let Some(c) = closed {
        v.settings.push(("GOP, Open/Closed", if c { "Closed" } else { "Open" }.into()));
    }
    if two && pics > 0 {
        // Film on an NTSC disc: every other picture is held a field longer.
        if repeats * 10 > pics * 4 && (v.fps - 29.97).abs() < 0.01 {
            v.fps = 24000.0 / 1001.0;
            v.order = "2:3 Pulldown";
        } else if progressive * 10 < pics * 9 {
            v.scan = "Interlaced";
            v.order = if top * 2 > woven { "Top Field First" } else { "Bottom Field First" };
        }
    }
    Some(v)
}

fn avc(pieces: &[&Piece]) -> Option<Video> {
    let mut v = None;
    let mut cabac = None;
    for u in pieces.iter().flat_map(|p| units(&p.data)) {
        match u.first().map(|x| x & 31) {
            Some(7) if v.is_none() => v = avc_settings(&plain(&u[1..], 512)),
            Some(8) if cabac.is_none() => cabac = (|| {
                let u = plain(&u[1..], 32);
                let mut b = Bits::new(&u);
                b.ue()?;
                b.ue()?;
                b.flag()
            })(),
            _ => {}
        }
        if v.is_some() && cabac.is_some() {
            break;
        }
    }
    let mut v = v?;
    if let Some(c) = cabac {
        v.settings.insert(0, ("Format settings, CABAC", if c { "Yes" } else { "No" }.into()));
    }
    Some(v)
}

fn avc_settings(u: &[u8]) -> Option<Video> {
    let mut b = Bits::new(u);
    let profile = b.get(8)?;
    let flags = b.get(8)?;
    let level = b.get(8)?;
    b.ue()?;
    let (mut chroma, mut depth) = (1, 8);
    if matches!(profile, 100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128) {
        chroma = b.ue()?;
        if chroma == 3 {
            b.skip(1)?;
        }
        depth = 8 + b.ue()?;
        b.ue()?;
        b.skip(1)?;
        if b.flag()? {
            for i in 0..if chroma == 3 { 12 } else { 8 } {
                if b.flag()? {
                    let (mut last, mut next) = (8i64, 8i64);
                    for _ in 0..if i < 6 { 16 } else { 64 } {
                        if next != 0 {
                            let k = b.ue()? as i64;
                            next = (last + if k & 1 == 1 { (k + 1) / 2 } else { -k / 2 } + 256).rem_euclid(256);
                        }
                        last = if next == 0 { last } else { next };
                    }
                }
            }
        }
    }
    b.ue()?;
    match b.ue()? {
        0 => { b.ue()?; }
        1 => {
            b.skip(1)?;
            b.ue()?;
            b.ue()?;
            for _ in 0..b.ue()?.min(255) {
                b.ue()?;
            }
        }
        _ => {}
    }
    let refs = b.ue()?;
    b.skip(1)?;
    let w = (b.ue()?.min(1000) + 1) * 16;
    let map = b.ue()?.min(1000) + 1;
    let frames = b.flag()?;
    let mut h = map * 16 * if frames { 1 } else { 2 };
    let mbaff = !frames && b.flag()?;
    b.skip(1)?;
    let mut w = w;
    if b.flag()? {
        let (l, r, t, bo) = (b.ue()?, b.ue()?, b.ue()?, b.ue()?);
        let (cx, cy) = (if chroma == 1 || chroma == 2 { 2 } else { 1 }, if chroma == 1 { 2 } else { 1 } * if frames { 1 } else { 2 });
        w = w.checked_sub(l.checked_add(r)?.checked_mul(cx)?)?;
        h = h.checked_sub(t.checked_add(bo)?.checked_mul(cy)?)?;
    }
    let mut v = Video {
        format: "AVC", info: "Advanced Video Codec", width: w, height: h, depth, chroma: CHROMA.get(chroma as usize)?,
        scan: if frames { "Progressive" } else { "Interlaced" },
        profile: format!("{}@L{}", match profile { 66 => "Baseline", 77 => "Main", 88 => "Extended", 100 => "High", 110 => "High 10", 118 => "Multiview High", 128 => "Stereo High", 122 => "High 4:2:2", _ => "High 4:4:4" },
            if level == 11 && flags & 0x10 != 0 { "1b".into() } else if level % 10 == 0 { format!("{}", level / 10) } else { format!("{}.{}", level / 10, level % 10) }),
        ..Default::default()
    };
    v.settings.push(("Format settings, Reference frames", format!("{refs} frames")));
    if mbaff {
        v.order = "MBAFF";
    }
    // The rest is extra: what's there is used, what isn't is left out.
    let _ = (|| {
        if !b.flag()? {
            return None;
        }
        if b.flag()? && b.get(8)? == 255 {
            b.skip(32)?;
        }
        if b.flag()? {
            b.skip(1)?;
        }
        if b.flag()? {
            b.skip(4)?;
            if b.flag()? {
                v.colour = colours(b.get(8)?, b.get(8)?, b.get(8)?);
            }
        }
        if b.flag()? {
            b.ue()?;
            b.ue()?;
        }
        if b.flag()? {
            let (n, d) = (b.get(16)? << 16 | b.get(16)?, b.get(16)? << 16 | b.get(16)?);
            if n > 0 {
                v.fps = d as f64 / n as f64 / 2.0;
            }
        }
        Some(())
    })();
    Some(v)
}

fn hevc(pieces: &[&Piece]) -> Option<Video> {
    let mut v: Option<Video> = None;
    let mut hdr: Vec<(&'static str, String)> = Vec::new();
    let mut plus = false;
    for u in pieces.iter().flat_map(|p| units(&p.data)) {
        match u.first().map(|x| x >> 1 & 63) {
            Some(33) if v.is_none() => v = u.get(2..).and_then(|u| hevc_settings(&plain(u, 512))),
            Some(39) if u.len() > 2 => {
                let m = plain(&u[2..], 1024);
                let mut at = 0;
                let num = |at: &mut usize| {
                    let mut n = 0usize;
                    loop {
                        let x = *m.get(*at)?;
                        *at += 1;
                        n += x as usize;
                        if x != 255 {
                            return Some(n);
                        }
                    }
                };
                while let (Some(kind), Some(size)) = (num(&mut at), num(&mut at)) {
                    let Some(d) = m.get(at..at + size) else { break };
                    at += size;
                    match kind {
                        137 if size >= 24 && !hdr.iter().any(|h| h.0.starts_with("Mastering")) => {
                            let xy: Vec<u32> = (0..8).filter_map(|i| be16(d, i * 2)).map(u32::from).collect();
                            let near = |want: [u32; 6]| xy[..6].iter().zip(want).all(|(a, b)| a.abs_diff(b) <= 50);
                            // Green, blue, red: x and y in steps of 0.00002.
                            let name = if near([13250, 34500, 7500, 3000, 34000, 16000]) { "Display P3".into() }
                                else if near([8500, 39850, 6550, 2300, 35400, 14600]) { "BT.2020".into() }
                                else { format!("R: x={:.4} y={:.4}, G: x={:.4} y={:.4}, B: x={:.4} y={:.4}", xy[4] as f64 / 5e4, xy[5] as f64 / 5e4,
                                               xy[0] as f64 / 5e4, xy[1] as f64 / 5e4, xy[2] as f64 / 5e4, xy[3] as f64 / 5e4) };
                            let (max, min) = (be32(d, 16).unwrap_or(0) as f64 / 1e4, be32(d, 20).unwrap_or(0) as f64 / 1e4);
                            hdr.push(("Mastering display color primaries", name));
                            hdr.push(("Mastering display luminance", format!("min: {min:.4} cd/m2, max: {max:.0} cd/m2")));
                        }
                        144 if size >= 4 && !hdr.iter().any(|h| h.0.starts_with("Maximum Content")) => {
                            let (a, b) = (be16(d, 0).unwrap_or(0), be16(d, 2).unwrap_or(0));
                            if a > 0 {
                                hdr.push(("Maximum Content Light Level", format!("{a} cd/m2")));
                                hdr.push(("Maximum Frame-Average Light Level", format!("{b} cd/m2")));
                            }
                        }
                        4 if d.starts_with(&[0xB5, 0, 0x3C, 0, 1, 4]) => plus = true,
                        _ => {}
                    }
                    if m.len().saturating_sub(at) < 3 {
                        break;
                    }
                }
            }
            _ => {}
        }
    }
    let mut v = v?;
    if plus {
        hdr.insert(0, ("HDR10+", "yes".into()));
    }
    v.hdr = hdr;
    Some(v)
}

fn hevc_settings(u: &[u8]) -> Option<Video> {
    let mut b = Bits::new(u);
    b.skip(4)?;
    let layers = b.get(3)? as usize;
    b.skip(1 + 2)?;
    let tier = b.get(1)?;
    let profile = b.get(5)?;
    b.skip(32 + 48)?;
    let level = b.get(8)?;
    let present: Vec<(bool, bool)> = (0..layers).map(|_| Some((b.flag()?, b.flag()?))).collect::<Option<_>>()?;
    if layers > 0 {
        b.skip((8 - layers) * 2)?;
    }
    for (p, l) in present {
        b.skip(if p { 88 } else { 0 } + if l { 8 } else { 0 })?;
    }
    b.ue()?;
    let chroma = b.ue()?;
    if chroma == 3 {
        b.skip(1)?;
    }
    let (mut w, mut h) = (b.ue()?, b.ue()?);
    if b.flag()? {
        let (l, r, t, bo) = (b.ue()?, b.ue()?, b.ue()?, b.ue()?);
        w = w.checked_sub(l.checked_add(r)?.checked_mul(if chroma == 1 || chroma == 2 { 2 } else { 1 })?)?;
        h = h.checked_sub(t.checked_add(bo)?.checked_mul(if chroma == 1 { 2 } else { 1 })?)?;
    }
    let depth = 8 + b.ue()?;
    let l = level / 3;
    Some(Video {
        format: "HEVC", info: "High Efficiency Video Coding", width: w, height: h, depth, chroma: CHROMA.get(chroma as usize)?, scan: "Progressive",
        profile: format!("{}@L{}@{}", match profile { 1 => "Main", 2 => "Main 10", 3 => "Main Still", _ => "Format Range" },
            if l % 10 == 0 { format!("{}", l / 10) } else { format!("{}.{}", l / 10, l % 10) }, if tier == 1 { "High" } else { "Main" }),
        ..Default::default()
    })
}

fn vc1(pieces: &[&Piece]) -> Option<Video> {
    let u = pieces.iter().flat_map(|p| units(&p.data)).find(|u| u.first() == Some(&0x0F))?;
    let u = plain(&u[1..], 64);
    let mut b = Bits::new(&u);
    let profile = b.get(2)?;
    let level = b.get(3)?;
    b.skip(2 + 3 + 5 + 1)?;
    let (w, h) = (b.get(12)? * 2 + 2, b.get(12)? * 2 + 2);
    b.skip(1)?;
    let interlaced = b.flag()?;
    // Film is marked as interlaced on many discs, for the repeated fields that
    // carry it, while its pictures are whole: each says which it is.
    let pictures = || pieces.iter().flat_map(|p| units(&p.data)).filter(|u| u.first() == Some(&0x0D) && u.len() > 1);
    let interlaced = interlaced && pictures().filter(|u| u[1] & 0x80 != 0).count() * 10 > pictures().count();
    (profile == 3).then(|| Video {
        format: "VC-1", profile: format!("Advanced@L{level}"), width: w, height: h, depth: 8, chroma: "4:2:0",
        scan: if interlaced { "Interlaced" } else { "Progressive" }, ..Default::default()
    })
}

// ---- sound -----------------------------------------------------------------------

/// A sound track, as its own headers describe it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Audio {
    format: &'static str,
    info: &'static str,
    /// The name it's sold under: "Dolby TrueHD with Dolby Atmos".
    pub name: &'static str,
    /// Bits a second, when each frame is the same size; else 0.
    rate: u64,
    max_rate: u64,
    pub channels: u8,
    /// With a subwoofer among them.
    pub subwoofer: bool,
    speakers: String,
    pub hz: u32,
    /// Samples in a frame.
    frame: u32,
    pub bits: u8,
    pub lossless: bool,
    /// The plain track inside, for players that can't use the whole.
    core: String,
    service: &'static str,
}

fn ac3(b: &[u8]) -> Option<Audio> {
    let at = (0..b.len().saturating_sub(12)).find(|&i| {
        b[i] == 0x0B && b[i + 1] == 0x77 && {
            // Another frame where this one ends: not a chance match.
            let n = ac3_size(&b[i..]);
            n > 0 && b.get(i + n..i + n + 2).map_or(false, |x| x == [0x0B, 0x77])
        }
    })?;
    let f = &b[at..];
    let mut r = Bits::new(&f[2..]);
    let hz = [48000, 44100, 32000];
    if f[5] >> 3 <= 10 {
        r.skip(16)?;
        let hz = *hz.get(r.get(2)? as usize)?;
        r.skip(6 + 5)?;
        let service = r.get(3)?;
        let mode = r.get(3)?;
        if mode & 1 != 0 && mode != 1 {
            r.skip(2)?;
        }
        if mode & 4 != 0 {
            r.skip(2)?;
        }
        if mode == 2 {
            r.skip(2)?;
        }
        let lfe = r.flag()?;
        Some(Audio {
            format: "AC-3", info: "Audio Coding 3", name: "Dolby Digital", hz, frame: 1536,
            rate: AC3_RATES[(f[4] as usize & 63) / 2] * 1000,
            service: ["Complete Main", "Music and Effects", "Visually Impaired", "Hearing Impaired", "Dialogue", "Commentary", "Emergency", "Voice Over"][service as usize],
            ..dolby(mode, lfe)
        })
    } else {
        r.skip(2 + 3)?;
        let size = (r.get(11)? as u64 + 1) * 2;
        let code = r.get(2)? as usize;
        let hz = *hz.get(code)?;
        let blocks = [1, 2, 3, 6][r.get(2)? as usize];
        let mode = r.get(3)?;
        let lfe = r.flag()?;
        Some(Audio {
            format: "E-AC-3", info: "Enhanced AC-3", name: "Dolby Digital Plus", hz, frame: 256 * blocks,
            rate: size * 8 * hz as u64 / (256 * blocks) as u64, ..dolby(mode, lfe)
        })
    }
}

const AC3_RATES: [u64; 32] = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

fn ac3_size(b: &[u8]) -> usize {
    let (Some(&code), Some(&id)) = (b.get(4), b.get(5)) else { return 0 };
    if id >> 3 > 10 {
        return if id >> 3 <= 16 { ((b[2] as usize & 7) << 8 | b[3] as usize) * 2 + 2 } else { 0 };
    }
    let k = AC3_RATES[(code as usize & 63) / 2] as usize;
    match code >> 6 {
        0 => k * 4,
        1 => (k * 320 / 147 + (code as usize & 1)) * 2,
        2 => k * 6,
        _ => 0,
    }
}

fn dolby(mode: u32, lfe: bool) -> Audio {
    let mut s = vec![["M1", "C", "L", "L", "L", "L", "L", "L"][mode as usize]];
    s.extend(match mode { 0 => &["M2"][..], 1 => &[], 2 => &["R"], 3 => &["R", "C"], 4 => &["R"], 5 => &["R", "C"], 6 => &["R"], _ => &["R", "C"] });
    if lfe {
        s.push("LFE");
    }
    s.extend(match mode { 4 | 5 => &["Cs"][..], 6 | 7 => &["Ls", "Rs"], _ => &[] });
    Audio { channels: s.len() as u8, subwoofer: lfe, speakers: s.join(" "), ..Default::default() }
}

/// Dolby TrueHD, which on a disc has a Dolby Digital track woven into it.
fn truehd(b: &[u8]) -> Option<Audio> {
    let at = b.windows(4).position(|w| w == [0xF8, 0x72, 0x6F, 0xBA])?;
    let mut r = Bits::new(&b[at + 4..]);
    let code = r.get(4)?;
    let hz = if code & 8 != 0 { 44100u32 } else { 48000 }.checked_shl(code & 7).filter(|&h| code & 7 <= 2 && h > 0)?;
    r.skip(4 + 2 + 2)?;
    let six = r.get(5)?;
    r.skip(2)?;
    let eight = r.get(13)?;
    r.skip(48 + 1)?;
    let max_rate = (r.get(15)? as u64 * hz as u64 + 8) >> 4;
    let streams = r.get(4)?;
    r.skip(4)?;
    let atmos = streams == 4 && r.get(8)? & 0x80 != 0;
    const NAMES: [&[&str]; 13] = [&["L", "R"], &["C"], &["LFE"], &["Ls", "Rs"], &["Tfl", "Tfr"], &["Lc", "Rc"], &["Lb", "Rb"], &["Cb"],
        &["Tc"], &["Lsd", "Rsd"], &["Lw", "Rw"], &["Tfc"], &["LFE2"]];
    let map = if eight != 0 { eight } else { six };
    let s: Vec<&str> = NAMES.iter().enumerate().filter(|(i, _)| map >> i & 1 == 1).flat_map(|(_, n)| n.iter().copied()).collect();
    let core = ac3(b).map(|c| format!("{}, {}, {} channels", c.format, bit_rate(c.rate), c.channels)).unwrap_or_default();
    Some(Audio {
        format: if atmos { "MLP FBA 16-ch" } else { "MLP FBA" }, info: "Meridian Lossless Packing FBA",
        name: if atmos { "Dolby TrueHD with Dolby Atmos" } else { "Dolby TrueHD" },
        max_rate, channels: s.len() as u8, subwoofer: map & 4 != 0, speakers: s.join(" "), hz, frame: 40 << (code & 7), lossless: true, core,
        ..Default::default()
    })
}

const DTS_HZ: [u32; 16] = [0, 8000, 16000, 32000, 0, 0, 11025, 22050, 44100, 0, 0, 12000, 24000, 48000, 0, 0];
const DTS_HD_HZ: [u32; 16] = [8000, 16000, 32000, 64000, 128000, 22050, 44100, 88200, 176400, 352800, 12000, 24000, 48000, 96000, 192000, 384000];
const DTS_RATES: [u64; 29] = [32, 56, 64, 96, 112, 128, 192, 224, 256, 320, 384, 448, 512, 576, 640, 768, 896, 1024, 1152, 1280, 1344,
    1408, 1411, 1472, 1536, 1920, 2048, 3072, 3840];

fn dts(b: &[u8]) -> Option<Audio> {
    let find = |w: [u8; 4]| b.windows(4).position(|x| x == w);
    let core = find([0x7F, 0xFE, 0x80, 0x01]).and_then(|at| {
        let mut r = Bits::new(&b[at + 4..]);
        r.skip(1 + 5)?;
        let crc = r.flag()?;
        let frame = (r.get(7)? + 1) * 32;
        let size = r.get(14)? as u64 + 1;
        let mode = r.get(6)? as usize;
        let hz = DTS_HZ[r.get(4)? as usize];
        let code = r.get(5)? as usize;
        r.skip(5)?;
        let kind = r.get(3)?;
        let extra = r.flag()?;
        r.skip(1)?;
        let lfe = matches!(r.get(2)?, 1 | 2);
        r.skip(1 + if crc { 16 } else { 0 } + 1 + 4 + 2)?;
        let bits = [16, 16, 20, 20, 0, 24, 24, 0][r.get(3)? as usize];
        if hz == 0 || size < 96 {
            return None;
        }
        let mut s = match mode { 0 => vec!["C"], 1..=4 => vec!["L", "R"], 5 => vec!["C", "L", "R"], 6 => vec!["L", "R", "Cs"],
            7 => vec!["C", "L", "R", "Cs"], 8 => vec!["L", "R", "Ls", "Rs"], 9 => vec!["C", "L", "R", "Ls", "Rs"], _ => return None };
        let es = extra && kind == 0;
        if es {
            s.push("Cs");
        }
        if lfe {
            s.push("LFE");
        }
        // The rate it states, unless its frames say otherwise.
        let real = size * 8 * hz as u64 / frame as u64;
        let said = DTS_RATES.get(code).map_or(0, |r| r * 1000);
        Some(Audio {
            format: "DTS", info: "Digital Theater Systems", name: if es { "DTS-ES Discrete" } else if extra && kind == 2 { "DTS 96/24" } else { "DTS" },
            rate: if said > 0 && real.abs_diff(said) * 100 < said { said } else { real },
            channels: s.len() as u8, subwoofer: lfe, speakers: s.join(" "), hz: if extra && kind == 2 { 96000 } else { hz }, frame, bits, ..Default::default()
        })
    });
    let hd = find([0x64, 0x58, 0x20, 0x25]).and_then(|at| dts_hd(&b[at..]).map(|h| (at, h)));
    let Some((at, (channels, hz, bits, speakers, lfe))) = hd else { return core };
    let has = |w: [u8; 4]| b[at..].windows(4).any(|x| x == w);
    let (format, name, lossless) = if has([0x41, 0xA2, 0x95, 0x47]) {
        if has([0x02, 0x00, 0x08, 0x50]) || has([0xF1, 0x40, 0x00, 0xD0]) { ("DTS XLL X", "DTS-HD Master Audio with DTS:X", true) }
        else { ("DTS XLL", "DTS-HD Master Audio", true) }
    } else if has([0x65, 0x5E, 0x31, 0x5E]) || has([0x47, 0x00, 0x4A, 0x03]) || has([0x1D, 0x95, 0xF2, 0x62]) {
        ("DTS XBR", "DTS-HD High Resolution Audio", false)
    } else if has([0x0A, 0x80, 0x19, 0x21]) {
        ("DTS LBR", "DTS Express", false)
    } else {
        return core;
    };
    Some(Audio {
        format, info: "Digital Theater Systems", name, channels, subwoofer: lfe, speakers, hz, bits, lossless,
        frame: core.as_ref().map_or(0, |c| (c.frame as u64 * hz as u64 / c.hz.max(1) as u64) as u32),
        core: core.map(|c| format!("DTS, {}, {} channels", bit_rate(c.rate), c.channels)).unwrap_or_default(),
        ..Default::default()
    })
}

/// The header of DTS-HD's own part: channels, sample rate, bits, speakers.
fn dts_hd(b: &[u8]) -> Option<(u8, u32, u8, String, bool)> {
    let mut r = Bits::new(b);
    r.skip(32 + 8)?;
    let index = r.get(2)?;
    let wide = r.get(1)? as usize;
    r.skip(8 + 4 * wide)?;
    let size_bits = 16 + 4 * wide;
    r.skip(size_bits)?;
    if !r.flag()? {
        return None;
    }
    r.skip(5)?;
    if r.flag()? {
        r.skip(36)?;
    }
    let (shows, assets) = (r.get(3)? + 1, r.get(3)? + 1);
    let masks: Vec<u32> = (0..shows).map(|_| r.get(index as usize + 1)).collect::<Option<_>>()?;
    for m in masks {
        r.skip(m.count_ones() as usize * 8)?;
    }
    if r.flag()? {
        r.skip(2)?;
        let n = (r.get(2)? as usize + 1) * 4;
        let sets = r.get(2)? as usize + 1;
        r.skip(n * sets)?;
    }
    r.skip(size_bits * assets as usize)?;
    // The first asset.
    r.skip(9 + 3)?;
    if r.flag()? {
        r.skip(4)?;
    }
    if r.flag()? {
        r.skip(24)?;
    }
    if r.flag()? {
        let n = r.get(10)? as usize + 1;
        r.skip(n * 8)?;
    }
    let bits = r.get(5)? as u8 + 1;
    let hz = DTS_HD_HZ[r.get(4)? as usize];
    let channels = r.get(8)? as u8;
    let channels = channels.checked_add(1).filter(|&c| c <= 32)?;
    let mut names = Vec::new();
    let mut lfe = channels == 6 || channels == 8;
    let _ = (|| {
        if !r.flag()? {
            return None;
        }
        if channels > 2 {
            r.skip(1)?;
        }
        if channels > 6 {
            r.skip(1)?;
        }
        if r.flag()? {
            let n = (r.get(2)? as usize + 1) * 4;
            let m = r.get(n)?;
            const S: [&[&str]; 16] = [&["C"], &["L", "R"], &["Ls", "Rs"], &["LFE"], &["Cs"], &["Lh", "Rh"], &["Lb", "Rb"], &["Ch"], &["Oh"],
                &["Lc", "Rc"], &["Lw", "Rw"], &["Lss", "Rss"], &["LFE2"], &["Lhs", "Rhs"], &["Chr"], &["Lhr", "Rhr"]];
            names = S.iter().enumerate().filter(|(i, _)| m >> i & 1 == 1).flat_map(|(_, n)| n.iter().copied()).collect();
            lfe = m & 8 != 0;
        }
        Some(())
    })();
    if names.len() != channels as usize {
        names.clear();
    }
    Some((channels, hz, bits, names.join(" "), lfe))
}

fn pcm(hz: u32, bits: u8, s: &[&str]) -> Audio {
    // A Blu-ray stores an odd number of channels with an empty one beside them.
    Audio { format: "PCM", name: "PCM", rate: hz as u64 * bits as u64 * s.len() as u64, channels: s.len() as u8, subwoofer: s.contains(&"LFE"),
            speakers: s.join(" "), hz, bits, lossless: true, ..Default::default() }
}

fn pcm_dvd(h: &[u8]) -> Option<Audio> {
    let x = u8at(h, 5)?;
    let bits = [16, 20, 24].get((x >> 6) as usize).copied()?;
    let hz = [48000, 96000, 44100, 32000][(x >> 4 & 3) as usize];
    Some(pcm(hz, bits, &["L", "R", "C", "LFE", "Ls", "Rs", "Lb", "Rb"][..(x & 7) as usize + 1]))
}

fn pcm_bluray(h: &[u8]) -> Option<Audio> {
    let (x, y) = (u8at(h, 2)?, u8at(h, 3)?);
    let hz = match x & 15 { 1 => 48000, 4 => 96000, 5 => 192000, _ => return None };
    let bits = match y >> 6 { 1 => 16, 2 => 20, 3 => 24, _ => return None };
    let s: &[&str] = match x >> 4 { 1 => &["C"], 3 => &["L", "R"], 4 => &["L", "R", "C"], 5 => &["L", "R", "Cs"], 6 => &["L", "R", "C", "Cs"],
        7 => &["L", "R", "Ls", "Rs"], 8 => &["L", "R", "C", "Ls", "Rs"], 9 => &["L", "R", "C", "Ls", "Rs", "LFE"],
        10 => &["L", "R", "C", "Ls", "Rs", "Lb", "Rb"], 11 => &["L", "R", "C", "Ls", "Rs", "Lb", "Rb", "LFE"], _ => return None };
    Some(pcm(hz, bits, s))
}

fn mpeg_audio(b: &[u8]) -> Option<Audio> {
    let h = b.windows(4).find(|h| h[0] == 0xFF && h[1] & 0xFE == 0xFC && !matches!(h[2] >> 4, 0 | 15) && h[2] >> 2 & 3 != 3)?;
    let mono = h[3] >> 6 == 3;
    Some(Audio {
        format: "MPEG Audio", info: "Version 1, Layer 2", name: "MPEG Audio", hz: [44100, 48000, 32000][(h[2] >> 2 & 3) as usize], frame: 1152,
        rate: [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384][(h[2] >> 4) as usize] * 1000,
        channels: if mono { 1 } else { 2 }, speakers: if mono { "C" } else { "L R" }.into(), ..Default::default()
    })
}

// ---- writing it down -------------------------------------------------------------

/// 4856000 -> "4 856 kb/s"; from 10 Mb/s, "35.9 Mb/s".
fn bit_rate(bps: u64) -> String {
    let k = (bps + 500) / 1000;
    if k >= 10_000 { format!("{:.1} Mb/s", bps as f64 / 1e6) } else { format!("{} kb/s", spaced(k)) }
}

fn spaced(n: u64) -> String {
    if n >= 1000 { format!("{} {:03}", spaced(n / 1000), n % 1000) } else { n.to_string() }
}

fn size(bytes: f64) -> String {
    let (n, unit) = if bytes >= 1024f64.powi(3) { (bytes / 1024f64.powi(3), "GiB") } else { (bytes / 1024f64.powi(2), "MiB") };
    format!("{n:.*} {unit}", if n >= 100.0 { 0 } else if n >= 10.0 { 1 } else { 2 })
}

fn duration(s: f64) -> String {
    let t = s as u64;
    if t >= 3600 { format!("{} h {} min {} s", t / 3600, t / 60 % 60, t % 60) } else if t >= 60 { format!("{} min {} s", t / 60, t % 60) } else { format!("{t} s") }
}

fn frame_rate(f: f64) -> String {
    for n in [24u32, 30, 60] {
        if (f - n as f64 * 1000.0 / 1001.0).abs() < 0.005 {
            return format!("{f:.3} ({}/1001) FPS", n * 1000);
        }
    }
    format!("{f:.3} FPS")
}

/// How fast a stream runs, from its time stamps: bits a second.
fn measured(pieces: &[&Piece]) -> u64 {
    let (mut bytes, mut time) = (0u64, 0u64);
    for p in pieces {
        if let (Some(a), Some(b)) = (p.stamps.first(), p.stamps.last()) {
            // Under a minute: anything longer is a jump in the clock.
            if b.0 > a.0 && b.0 - a.0 < 60 * 90_000 {
                bytes += (b.1 - a.1) as u64;
                time += b.0 - a.0;
            }
        }
    }
    if time < 45_000 { 0 } else { bytes * 8 * 90_000 / time }
}

/// Facts worth more than a line in the report: for badges, and to put
/// right what the disc's tables say.
#[derive(Default)]
pub struct Found {
    pub sections: Vec<Section>,
    /// By the title's audio tracks, in order.
    pub audio: Vec<Option<Audio>>,
    /// "480i", "1080p", "2160p"...
    pub lines: String,
    /// "HDR10", "HDR10+", "Dolby Vision" or empty.
    pub hdr: &'static str,
    /// "MPEG-2", "AVC"...
    pub video: &'static str,
}

/// Places looked at after the start, and blocks read at each: about two
/// seconds of film.
const PLACES: u64 = 7;

pub fn make(f: &Film) -> Found {
    let (first, each) = match (f.bluray || f.hddvd, f.uhd) { (false, _) => (512, 384), (_, false) => (3072, 1536), _ => (6144, 2304) };
    let mut stretches = vec![(0, first)];
    stretches.extend((0..PLACES).map(|k| (f.blocks.saturating_mul(2 * k + 1) / (2 * PLACES), each)));
    let mut all: Vec<Pieces> = Vec::new();
    let (mut raw, mut used) = (0u64, 0u64);
    for (at, n) in stretches {
        // A Blu-ray's packets run in threes of blocks.
        let at = if f.bluray { at / 3 * 3 } else { at };
        let b = (f.read)(at, n.min(f.blocks.saturating_sub(at)));
        raw += b.len() as u64;
        let p = if f.bluray { split_bluray(&b) } else if f.vcd { split_vcd(&b) } else { split_dvd(&b) };
        used += p.values().map(|p| p.data.len() as u64).sum::<u64>();
        all.push(p);
    }
    let of = |key: u16| -> Vec<&Piece> { all.iter().filter_map(|p| p.get(&key)).collect() };
    let t = f.title;
    let total = f.blocks as f64 * if f.vcd { crate::vcd::PACK as f64 } else { 2048.0 };
    let overall = if t.seconds > 0.0 { total * 8.0 / t.seconds } else { 0.0 };
    let mut out = Found::default();

    // The sound first: what's left over is video.
    let mut rates = Vec::new();
    for a in &t.audio {
        let key = if f.bluray { a.pid } else { a.ids.first().copied().unwrap_or(0) };
        let pieces = of(key);
        let head = pieces.iter().map(|p| &p.head[..]).find(|h| !h.is_empty()).unwrap_or(&[]);
        let any = |g: &dyn Fn(&[u8]) -> Option<Audio>| pieces.iter().rev().find_map(|p| g(&p.data));
        let found = match a.codec.as_str() {
            "ac3" | "eac3" => any(&ac3),
            "truehd" => any(&truehd),
            "dts" => any(&dts),
            "lpcm" if f.bluray => pcm_bluray(head),
            "lpcm" => pcm_dvd(head),
            "mpeg" => any(&mpeg_audio),
            _ => None,
        };
        rates.push(match &found { Some(x) if x.rate > 0 => x.rate, Some(_) => measured(&pieces), None => 0 });
        out.audio.push(found);
    }

    let key = if f.bluray { t.video.pid } else { 0xE0 };
    let v = match (f.bluray || f.hddvd, t.video.coding) {
        (false, _) | (_, 1 | 2) => mpeg_video(&of(key)),
        (_, 0x1B | 0x20) => avc(&of(key)),
        (_, 0x24) => hevc(&of(key)),
        (_, 0xEA) => vc1(&of(key)),
        _ => None,
    };

    let mut general = vec![
        ("Format".to_string(), if f.bluray { "BDAV (Blu-ray Video)" } else if f.hddvd { "HD DVD-Video (MPEG-PS)" } else if f.vcd && v.as_ref().is_some_and(|v| v.info == "Version 2") { "Super Video CD (MPEG-2 PS)" } else if f.vcd { "Video CD (MPEG-1 PS)" } else { "DVD Video (MPEG-PS)" }.to_string()),
        ("Size of the film".into(), size(total)),
        ("Duration".into(), duration(t.seconds)),
        ("Overall bit rate mode".into(), if f.vcd && v.as_ref().is_none_or(|v| v.info != "Version 2") { "Constant" } else { "Variable" }.into()),
        ("Overall bit rate".into(), bit_rate(overall as u64)),
    ];
    if let Some(mut v) = v {
        if f.bluray {
            // The playlist says how fast it runs, whatever the video leaves out.
            let said = match t.video.format & 15 { 1 => 24000.0 / 1001.0, 2 => 24.0, 3 => 25.0, 4 => 30000.0 / 1001.0, 6 => 50.0, 7 => 60000.0 / 1001.0, _ => 0.0 };
            if said > 0.0 {
                v.fps = said;
            }
            v.aspect = if v.width * 3 == v.height * 4 { "4:3" } else { "16:9" };
            if v.format == "HEVC" && v.colour.is_empty() && t.video.range >> 4 > 0 {
                v.colour = colours(9, 16, 9);
            }
        } else if f.hddvd {
            v.aspect = if v.width * 3 == v.height * 4 { "4:3" } else { "16:9" };
            // Film's 24 pictures a second are shown as 30, some of them longer.
            if (20.0..27.0).contains(&picture_rate(&of(key), t.video.coding == 0xEA)) && v.fps != 25.0 && t.video.coding != 2 {
                v.fps = 24000.0 / 1001.0;
            }
        } else if let Some(w) = t.wide {
            v.aspect = if w { "16:9" } else { "4:3" };
        }
        // Everything that isn't packaging or sound. (Subtitles are too
        // small to matter.)
        let share = if raw > 0 { used as f64 / raw as f64 } else { 0.0 };
        let video_rate = (overall * share - rates.iter().sum::<u64>() as f64).max(0.0);
        out.lines = format!("{}{}", v.height, if v.scan == "Interlaced" || !f.bluray && !f.hddvd && v.height > 288 { "i" } else { "p" });
        out.video = match (v.format, v.info) { ("MPEG Video", "Version 2") => "MPEG-2", ("MPEG Video", _) => "MPEG-1", (x, _) => x };
        let plus = v.hdr.first().is_some_and(|h| h.0 == "HDR10+") || t.video.flags & 0x40 != 0;
        if t.video.range >> 4 > 0 || t.video.layer {
            out.hdr = if t.video.layer || t.video.range >> 4 == 2 { "Dolby Vision" } else if plus { "HDR10+" } else { "HDR10" };
        }
        let mut l: Vec<(String, String)> = Vec::new();
        let mut p = |k: &str, v: String| if !v.is_empty() { l.push((k.into(), v)) };
        p("Format", v.format.into());
        p(if v.format == "MPEG Video" { "Format version" } else { "Format/Info" }, v.info.into());
        p("Format profile", v.profile.clone());
        for (k, x) in &v.settings {
            p(k, x.clone());
        }
        match out.hdr {
            "Dolby Vision" => p("HDR format", "Dolby Vision, with an enhancement layer; HDR10 compatible".into()),
            "HDR10+" => p("HDR format", "SMPTE ST 2094 App 4, HDR10+; HDR10 compatible".into()),
            "HDR10" => p("HDR format", "SMPTE ST 2086, HDR10 compatible".into()),
            _ => {}
        }
        p("Duration", duration(t.seconds));
        // Always close to the most it may use: a fixed rate.
        let steady = v.max_rate > 0 && (video_rate - v.max_rate as f64).abs() < v.max_rate as f64 * 0.01;
        p("Bit rate mode", if steady { "Constant" } else { "Variable" }.into());
        if video_rate > 0.0 {
            p("Bit rate", bit_rate(video_rate as u64));
        }
        if v.max_rate > 0 && !steady {
            p("Maximum bit rate", bit_rate(v.max_rate));
        }
        p("Width", format!("{} pixels", spaced(v.width as u64)));
        p("Height", format!("{} pixels", spaced(v.height as u64)));
        p("Display aspect ratio", v.aspect.into());
        if v.fps > 0.0 {
            p("Frame rate", frame_rate(v.fps));
        }
        if !f.bluray {
            p("Standard", t.standard.into());
        }
        p("Color space", "YUV".into());
        p("Chroma subsampling", v.chroma.into());
        p("Bit depth", format!("{} bits", v.depth));
        p("Scan type", v.scan.into());
        p("Scan order", v.order.into());
        p("Compression mode", "Lossy".into());
        let pixels = v.width as f64 * v.height as f64 * v.fps;
        if video_rate > 0.0 && pixels > 0.0 {
            p("Bits/(Pixel*Frame)", format!("{:.3}", video_rate / pixels));
            p("Stream size", format!("{} ({:.0}%)", size(video_rate * t.seconds / 8.0), video_rate / overall * 100.0));
        }
        for (k, x) in &v.colour {
            p(k, x.to_string());
        }
        for (k, x) in v.hdr.iter().filter(|h| h.0 != "HDR10+") {
            p(k, x.clone());
        }
        if v.fps > 0.0 {
            general.push(("Frame rate".into(), frame_rate(v.fps)));
        }
        out.sections.push(("Video".into(), l));
    }
    if t.chapters > 0 {
        general.push(("Chapters".into(), t.chapters.to_string()));
    }
    out.sections.insert(0, ("General".into(), general));

    let many = t.audio.len() > 1;
    for (i, a) in t.audio.iter().enumerate() {
        let mut l: Vec<(String, String)> = Vec::new();
        let mut p = |k: &str, v: String| if !v.is_empty() { l.push((k.into(), v)) };
        if let Some(x) = &out.audio[i] {
            p("Format", x.format.into());
            p("Format/Info", x.info.into());
            p("Commercial name", if x.name == x.format { "" } else { x.name }.into());
            p("Duration", duration(t.seconds));
            p("Bit rate mode", if x.rate > 0 { "Constant" } else { "Variable" }.into());
            if rates[i] > 0 {
                p("Bit rate", bit_rate(rates[i]));
            }
            if x.max_rate > 0 {
                p("Maximum bit rate", bit_rate(x.max_rate));
            }
            p("Channel(s)", format!("{} channel{}", x.channels, if x.channels == 1 { "" } else { "s" }));
            p("Channel layout", x.speakers.clone());
            p("Sampling rate", format!("{:.1} kHz", x.hz as f64 / 1000.0));
            if x.frame > 0 {
                p("Frame rate", format!("{:.3} FPS ({} SPF)", x.hz as f64 / x.frame as f64, x.frame));
            }
            if x.bits > 0 {
                p("Bit depth", format!("{} bits", x.bits));
            }
            p("Compression mode", if x.format == "PCM" { "Uncompressed" } else if x.lossless { "Lossless" } else { "Lossy" }.into());
            if rates[i] > 0 && overall > 0.0 {
                p("Stream size", format!("{} ({:.0}%)", size(rates[i] as f64 * t.seconds / 8.0), rates[i] as f64 / overall * 100.0));
            }
            p("Core track", x.core.clone());
            p("Service kind", x.service.into());
        } else {
            p("Format", a.codec.to_uppercase());
        }
        p("Language", a.lang.clone());
        p("Purpose", a.note.clone());
        out.sections.push((if many { format!("Audio #{}", i + 1) } else { "Audio".into() }, l));
    }
    let many = t.subs.len() > 1;
    for (i, s) in t.subs.iter().enumerate() {
        let mut l = vec![("Format".to_string(), match s.codec.as_str() { "dvdsub" => "VobSub (picture)", "pgs" => "PGS (picture)", _ => "Text" }.to_string())];
        if !s.lang.is_empty() {
            l.push(("Language".into(), s.lang.clone()));
        }
        if !s.note.is_empty() {
            l.push(("Purpose".into(), s.note.clone()));
        }
        out.sections.push((if many { format!("Text #{}", i + 1) } else { "Text".into() }, l));
    }
    out
}

/// The disc the files would need: over 4.7 GB takes a DVD's second layer.
pub fn disc_type(bluray: bool, uhd: bool, bytes: u64) -> &'static str {
    match (bluray, uhd) {
        (false, _) => if bytes > 4_707_319_808 { "DVD-9" } else { "DVD-5" },
        (_, false) => if bytes > 25_025_314_816 { "BD-50" } else { "BD-25" },
        _ => if bytes > 66_100_000_000 + 1_000_000_000 { "UHD-100" } else if bytes > 50_050_629_632 { "UHD-66" } else { "UHD-50" },
    }
}

/// Speakers as "5.1".
pub fn layout(a: &Audio) -> String {
    format!("{}.{}", a.channels - a.subwoofer as u8, a.subwoofer as u8)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &str) -> Vec<u8> {
        (0..s.len() / 2).map(|i| u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).unwrap()).collect()
    }
    fn piece(s: &str) -> Piece {
        Piece { data: hex(s), ..Default::default() }
    }

    #[test]
    fn avc_header() {
        let v = avc(&[&piece("0000000167640029acd940780227e5c04400000fa40002ee003c60c6580000000168ebe3cb22c000000109")]).unwrap();
        assert_eq!((v.width, v.height, v.depth, v.scan, v.chroma), (1920, 1080, 8, "Progressive", "4:2:0"));
        assert_eq!(v.profile, "High@L4.1");
        assert_eq!(v.settings[0], ("Format settings, CABAC", "Yes".to_string()));
        assert_eq!(frame_rate(v.fps), "23.976 (24000/1001) FPS");
    }

    #[test]
    fn hevc_header_and_brightness() {
        // Settings, then messages: the mastering screen and light levels.
        let v = hevc(&[&piece(concat!("00000001420101222000000300900000030000030096a001e02002207c4b65974a4211917543016a1220120800001f480002ee03002ef2880001312d00000301312d0080",
            "000000014e01891833c286c41d4c0bb884d03e803d1340420098968000000032", "80", "000000014e01900403e8019080", "0000000146"))]).unwrap();
        assert_eq!((v.width, v.height, v.depth), (3840, 2160, 10));
        assert_eq!(v.profile, "Main 10@L5@High");
        assert_eq!(v.hdr[0], ("Mastering display color primaries", "Display P3".to_string()));
        assert_eq!(v.hdr[1].1, "min: 0.0050 cd/m2, max: 1000 cd/m2");
        assert_eq!(v.hdr[2].1, "1000 cd/m2");
        assert_eq!(v.hdr[3].1, "400 cd/m2");
    }

    #[test]
    fn dolby_headers() {
        let mut f = hex("0b77b3001e4043e1");
        f.resize(1792, 0);
        f.extend([0x0B, 0x77, 0, 0]);
        // Too short to be sure of the next frame: not taken for sound.
        assert!(ac3(&f[..1000]).is_none());
        f.resize(1900, 0);
        let a = ac3(&f).unwrap();
        assert_eq!((a.format, a.rate, a.channels, a.hz), ("AC-3", 448_000, 2, 48000));
        let mut f = hex("0b77037f3f87c00020f82000");
        f.resize(1792, 0);
        f.extend([0x0B, 0x77]);
        f.resize(1900, 0);
        let a = ac3(&f).unwrap();
        assert_eq!((a.format, a.rate, a.speakers.as_str()), ("E-AC-3", 448_000, "L R C LFE Ls Rs"));
        let a = truehd(&hex("804cffd8f8726fba0097c00fb752000000008c7f11040000000000000000cd15203bf1ea")).unwrap();
        assert_eq!((a.name, a.channels, a.hz, layout(&a).as_str()), ("Dolby TrueHD", 6, 48000, "5.1"));
    }

    #[test]
    fn dts_header() {
        let a = dts(&hex("7ffe8001fc3c7db2770005380009ef7bdeffffff")).unwrap();
        assert_eq!((a.format, a.name, a.channels, a.hz, a.speakers.as_str()), ("DTS", "DTS", 6, 48000, "C L R Ls Rs LFE"));
        assert!(a.rate.abs_diff(1_509_000) < 5000);
    }

    #[test]
    fn junk_is_survived() {
        let marks: [&[u8]; 14] = [&[0, 0, 1, 0xB3], &[0, 0, 1, 0xB5], &[0, 0, 1, 0], &[0, 0, 1, 0x67, 100], &[0, 0, 1, 0x42, 1], &[0, 0, 1, 0x4E, 1], &[0, 0, 1, 0x0F],
            &[0x0B, 0x77], &[0xF8, 0x72, 0x6F, 0xBA], &[0x7F, 0xFE, 0x80, 1], &[0x64, 0x58, 0x20, 0x25], &[0x41, 0xA2, 0x95, 0x47], &[0xFF, 0xFD], &[0, 0, 1, 0xBA]];
        let mut x = 7u32;
        let mut next = || { x ^= x << 13; x ^= x >> 17; x ^= x << 5; x };
        for round in 0..3000 {
            let mut b: Vec<u8> = (0..2048 * 3).map(|_| if round % 3 == 0 { (next() & next()) as u8 } else { next() as u8 }).collect();
            for _ in 0..60 {
                let m = marks[next() as usize % marks.len()];
                let at = next() as usize % (b.len() - 8);
                b[at..at + m.len()].copy_from_slice(m);
            }
            for p in b.chunks_exact_mut(192) {
                p[4] = 0x47;
            }
            split_bluray(&b);
            for p in b.chunks_exact_mut(2048) {
                p[..4].copy_from_slice(&[0, 0, 1, 0xBA]);
            }
            split_dvd(&b);
            let p = Piece { data: b, ..Default::default() };
            let (p2, d) = ([&p], &p.data);
            let _ = (mpeg_video(&p2), avc(&p2), hevc(&p2), vc1(&p2), ac3(d), truehd(d), dts(d), mpeg_audio(d), pcm_dvd(d), pcm_bluray(d));
        }
    }

    #[test]
    fn words_and_sizes() {
        assert_eq!(bit_rate(4_856_200), "4 856 kb/s");
        assert_eq!(bit_rate(35_900_000), "35.9 Mb/s");
        assert_eq!(disc_type(false, false, 4_600_000_000), "DVD-5");
        assert_eq!(disc_type(false, false, 4_750_000_000), "DVD-9");
        assert_eq!(disc_type(true, false, 46_000_000_000), "BD-50");
        assert_eq!(disc_type(true, true, 63_000_000_000), "UHD-66");
        assert_eq!(disc_type(true, true, 90_000_000_000), "UHD-100");
    }
}
