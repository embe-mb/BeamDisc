//! Converts a Blu-ray's or HD DVD's film to a smaller picture while it's being watched,
//! for connections too slow for the disc itself.
//!
//! A separate program does the work on the graphics card (build/ffmpeg): the
//! server hands it the film's data through a pipe and it writes pieces of
//! PIECE seconds. A player sees one long film (an HLS playlist that lists
//! every piece); a piece is made when it's asked for, and sent while it's
//! still being made. Skipping starts again at the new place.
//!
//! The converter never gets a path from the disc or from a request: it reads
//! only its input pipe, and writes numbered files in its own folder.
//!
//! What a disc says is untrusted: tables are read with every access checked
//! and every count bounded.

use std::collections::BTreeSet;
use std::fs;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::hddvd::HdDvd;
use crate::structure::{be16, be32, u8at, Track};

/// Seconds of film in one piece.
const PIECE: u32 = 3;
/// Disc tables count time in these.
const TICKS: u32 = 45_000;
/// How many pieces to convert ahead of the player, and to keep behind it.
const AHEAD: usize = 10;
const BEHIND: usize = 40;
/// Longest film, in pieces (over 24 hours).
const MAX_PIECES: usize = 30_000;
/// How long a player may wait for a piece to begin.
const START_TIMEOUT: Duration = Duration::from_secs(30);
/// The converter is stopped when nothing was asked for this long (a long
/// pause, or a player with enough in reserve), and started again when needed.
const REST: Duration = Duration::from_secs(60);
/// A viewer not heard from for this long is gone.
const GONE: Duration = Duration::from_secs(120);
/// Films converted at the same time. Each viewer gets one per running app.
const FILMS: usize = 2;
/// Give up after this many failures in a row.
const MAX_FAILURES: u32 = 8;

const MAX_MPLS: u64 = 4 << 20;
const MAX_CLPI: u64 = 16 << 20;

/// The choices, in Mbit/s, picture and sound together.
pub const RATES: [u32; 6] = [10, 8, 6, 4, 3, 2];

/// Width and height at most, sound in kbit/s, and whether it's surround.
fn shape(rate: u32) -> (u32, u32, u32, bool) {
    match rate {
        6.. => (1920, 1080, 448, true),
        4..=5 => (1280, 720, 448, true),
        _ => (1280, 720, 192, false),
    }
}

// ---- the film on the disc ----------------------------------------------------

/// A stretch of one clip.
#[derive(Clone, Debug, PartialEq)]
struct Clip {
    name: String,
    /// First and last time shown.
    start: u32,
    end: u32,
}

#[derive(Clone, Debug, PartialEq)]
struct Stream {
    pid: u16,
    coding: u8,
}

/// One piece: its clip, and where it starts in the clip and in the film.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Piece {
    clip: usize,
    at: u32,
    len: u32,
    film: u64,
}

/// Every piece starts afresh at a clip's start: clips have clocks of their own.
fn pieces(clips: &[Clip]) -> Option<Vec<Piece>> {
    let mut out = Vec::new();
    let mut film = 0u64;
    for (i, c) in clips.iter().enumerate() {
        let mut at = c.start;
        while at < c.end {
            let len = (c.end - at).min(PIECE * TICKS);
            if out.len() >= MAX_PIECES {
                return None;
            }
            out.push(Piece { clip: i, at, len, film });
            at += len;
            film += len as u64;
        }
    }
    (!out.is_empty()).then_some(out)
}

/// Where a clip's pictures that can be started from are: (time, packet).
fn entry_points(b: &[u8], pid: u16) -> Option<Vec<(u32, u32)>> {
    if b.get(..4)? != b"HDMV" {
        return None;
    }
    let map = (be32(b, 16)? as usize).checked_add(6)?;
    let n = u8at(b, map.checked_add(1)?)? as usize;
    for i in 0..n {
        let o = map + 2 + 12 * i;
        if be16(b, o)? != pid {
            continue;
        }
        let v = (be16(b, o + 2)? as u64) << 32 | be32(b, o + 4)? as u64;
        let (fine, coarse) = ((v & 0x3FFFF) as usize, (v >> 18 & 0xFFFF) as usize);
        let at = map.checked_add(be32(b, o + 8)? as usize)?;
        let table = at.checked_add(be32(b, at)? as usize)?;
        let mut out: Vec<(u32, u32)> = Vec::new();
        for k in 0..coarse {
            let e = at + 4 + 8 * k;
            let (v, spn) = (be32(b, e)?, be32(b, e + 4)?);
            let from = (v >> 14) as usize;
            let to = if k + 1 < coarse { (be32(b, e + 8)? >> 14) as usize } else { fine };
            for j in from..to.min(fine) {
                let f = be32(b, table.checked_add(4 * j)?)?;
                let time = ((v & 0x3FFE) << 18).wrapping_add((f >> 17 & 0x7FF) << 8);
                let packet = (spn & !0x1FFFF) + (f & 0x1FFFF);
                // In order, as they must be to be searched.
                if out.last().is_none_or(|l| l.0 <= time && l.1 <= packet) {
                    out.push((time, packet));
                }
            }
        }
        return (!out.is_empty()).then_some(out);
    }
    None
}

/// The packets from which `from` to `to` can be shown.
fn stretch(points: &[(u32, u32)], from: u32, to: u32) -> (u32, Option<u32>) {
    // Times in the table are cut off a little, so not one right at `from`.
    let i = points.partition_point(|p| p.0 <= from.saturating_sub(300));
    let end = points.partition_point(|p| p.0 <= to.saturating_add(TICKS * 3 / 2));
    (points[i.saturating_sub(1)].1, points.get(end).map(|p| p.1))
}

// ---- the data for the converter ------------------------------------------------

fn crc32(b: &[u8]) -> u32 {
    b.iter().fold(!0, |c, x| (0..8).fold(c ^ (*x as u32) << 24, |c, _| if c >> 31 == 1 { c << 1 ^ 0x04C1_1DB7 } else { c << 1 }))
}

/// Our own tables for the transport stream, naming only the wanted streams:
/// the rest of the disc's never reaches the converter.
fn tables(streams: &[Stream]) -> Vec<u8> {
    let packet = |pid: u16, mut s: Vec<u8>| {
        let c = crc32(&s);
        s.extend(c.to_be_bytes());
        let mut p = vec![0, 0, 0, 0, 0x47, 0x40 | (pid >> 8) as u8, pid as u8, 0x10, 0];
        p.extend(s);
        p.resize(192, 0xFF);
        p
    };
    let mut out = packet(0, vec![0, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0]);
    let mut body = vec![0, 1, 0xC1, 0, 0, 0xE0 | (streams[0].pid >> 8) as u8, streams[0].pid as u8, 0xF0, 6, 5, 4];
    body.extend(b"HDMV");
    for s in streams {
        body.extend([s.coding, 0xE0 | (s.pid >> 8) as u8, s.pid as u8, 0xF0, 0]);
    }
    let mut s = vec![2, 0xB0, (body.len() + 4) as u8];
    s.extend(body);
    out.extend(packet(0x100, s));
    out
}

/// The wanted streams' packets out of `b` (whole 192-byte packets).
fn wanted(b: &[u8], streams: &[Stream], out: &mut Vec<u8>) {
    for p in b.chunks_exact(192) {
        let pid = (p[5] as u16 & 0x1F) << 8 | p[6] as u16;
        if p[4] == 0x47 && streams.iter().any(|s| s.pid == pid) {
            out.extend_from_slice(p);
        }
    }
}

// ---- one film being converted ----------------------------------------------------

/// What was asked for.
#[derive(Clone, Debug)]
pub struct Ask {
    pub title: u32,
    pub rate: u32,
    /// Which of the title's sound tracks (None: the first), and subtitles
    /// (None: without), by their packet number in the clip.
    pub audio: Option<u16>,
    pub sub: Option<u16>,
}

struct Film {
    disc: PathBuf,
    iso: bool,
    /// An HD DVD, and the title's number: its film is one stream, which is
    /// one clip here.
    hd: Option<(Arc<HdDvd>, u32)>,
    clips: Vec<Clip>,
    pieces: Vec<Piece>,
    /// Video, sound, and the subtitles if wanted.
    streams: Vec<Stream>,
    /// Picture size and interlacing, as in the disc's tables.
    format: u8,
    surround: bool,
    rate: u32,
    uhd: bool,
    /// An HD DVD's film whose pictures are to be 24 a second, evenly.
    film24: bool,
    /// Where the chapters start, in seconds.
    chapters: Vec<f64>,
    /// What can be chosen from, and what was.
    audio: Vec<Track>,
    subs: Vec<Track>,
}

/// When a playlist's chapters start, in film time.
fn chapters(b: &[u8], items: &[(String, u32, u32)]) -> Vec<f64> {
    let mut starts = Vec::new();
    let mut t = 0u64;
    for (_, start, end) in items {
        starts.push(t);
        t += end.saturating_sub(*start) as u64;
    }
    let Some(at) = be32(b, 12).map(|v| v as usize) else { return Vec::new() };
    let n = at.checked_add(4).and_then(|o| be16(b, o)).unwrap_or(0).min(999) as usize;
    let mut out: Vec<f64> = (0..n).filter_map(|i| {
        let o = at + 6 + 14 * i;
        let item = be16(b, o + 2)? as usize;
        let time = be32(b, o + 4)?.checked_sub(items.get(item)?.1)? as u64 + starts[item];
        (u8at(b, o + 1)? == 1 && time < t).then_some(time as f64 / TICKS as f64)
    }).collect();
    out.sort_by(f64::total_cmp);
    out
}

impl Film {
    /// Its sound and subtitles go by the numbers of their streams.
    fn open_hd(disc: &Path, iso: bool, hd: Arc<HdDvd>, ask: &Ask) -> Result<Film, &'static str> {
        const BAD: &str = "this title can't be converted";
        let t = hd.title(ask.title).ok_or("no such title")?;
        let tracks = |v: &[crate::hddvd::Sound]| v.iter().map(|s| Track { lang: s.lang.clone(), codec: s.codec.into(), pid: s.id, ..Track::default() }).collect::<Vec<_>>();
        let (audio, subs) = (tracks(&t.audio), tracks(&t.subs));
        let stream = |pid| Stream { pid, coding: 0 };
        let mut streams = vec![stream(0)];
        if !audio.is_empty() {
            streams.push(stream(audio.iter().find(|a| ask.audio.is_none_or(|p| p == a.pid)).ok_or("no such sound track")?.pid));
        }
        if let Some(p) = ask.sub {
            streams.push(stream(subs.iter().find(|s| s.pid == p).ok_or("no such subtitles")?.pid));
        }
        // Its clock starts a second in (hddvd.rs).
        let ticks = t.seconds * TICKS as f64;
        if !(1.0..(u32::MAX - 2 * TICKS) as f64).contains(&ticks) {
            return Err(BAD);
        }
        let clips = vec![Clip { name: String::new(), start: TICKS, end: TICKS + ticks as u32 }];
        let pieces = pieces(&clips).ok_or(BAD)?;
        let chapters = t.chapters.iter().map(|c| c.0).collect();
        let film24 = crate::hddvd::Source::new(hd.clone(), ask.title).ok().flatten().and_then(|s| s.is_film().ok()).unwrap_or(false);
        Ok(Film { disc: disc.to_path_buf(), iso, clips, pieces, streams, format: 0, surround: true, rate: ask.rate, uhd: false, film24, chapters, audio, subs, hd: Some((hd, ask.title)) })
    }

    fn open(disc: &Path, iso: bool, ask: &Ask) -> Result<Film, &'static str> {
        const BAD: &str = "this title can't be converted";
        let fs = crate::discfs::open(disc, iso).map_err(|_| "the disc can't be read")?;
        let name = format!("{:05}.mpls", ask.title);
        let read = |p: &[&str]| fs.read(p, MAX_MPLS).ok().flatten()
            .and_then(|b| crate::structure::mpls(&b, ask.title).map(|(t, i)| { let c = chapters(&b, &i); (t, i, c) }));
        let (t, items, chapters) = read(&["BDMV", "PLAYLIST", &name])
            .or_else(|| read(&["BDMV", "BACKUP", "PLAYLIST", &name])).ok_or("no such title")?;
        let v = t.video;
        if v.pid == 0 || !matches!(v.coding, 0x02 | 0x1B | 0x24 | 0xEA) {
            return Err(BAD);
        }
        let mut streams = vec![Stream { pid: v.pid, coding: v.coding }];
        let mut surround = false;
        if !t.audio.is_empty() {
            let a = t.audio.iter().find(|a| a.pid != 0 && ask.audio.is_none_or(|p| p == a.pid)).ok_or("no such sound track")?;
            streams.push(Stream { pid: a.pid, coding: a.coding });
            surround = a.channels >= 6;
        }
        let usable = |s: &&Track| s.pid != 0 && s.codec == "pgs";
        if let Some(p) = ask.sub {
            let s = t.subs.iter().filter(usable).find(|s| s.pid == p).ok_or("no such subtitles")?;
            streams.push(Stream { pid: s.pid, coding: s.coding });
        }
        if !items.iter().all(|(name, _, _)| name.len() == 5 && name.bytes().all(|c| c.is_ascii_digit())) {
            return Err(BAD);
        }
        let subs = t.subs.iter().filter(usable).cloned().collect();
        let audio = t.audio.into_iter().filter(|a| a.pid != 0).collect();
        let clips: Vec<Clip> = items.into_iter().map(|(name, start, end)| Clip { name, start, end }).collect();
        let pieces = pieces(&clips).ok_or(BAD)?;
        Ok(Film { disc: disc.to_path_buf(), iso, clips, pieces, streams, format: v.format, surround, rate: ask.rate, uhd: v.coding == 0x24, film24: false, chapters, audio, subs, hd: None })
    }

    fn seconds(&self) -> f64 {
        self.pieces.last().map_or(0.0, |p| (p.film + p.len as u64) as f64 / TICKS as f64)
    }

    /// The piece after the last one of piece `n`'s clip.
    fn clip_end(&self, n: usize) -> usize {
        let c = self.pieces[n].clip;
        n + self.pieces[n..].iter().take_while(|p| p.clip == c).count()
    }

    fn playlist(&self) -> String {
        let mut s = format!("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:{PIECE}\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n");
        for (i, p) in self.pieces.iter().enumerate() {
            s += &format!("#EXTINF:{:.5},\n{i}.ts\n", p.len as f64 / TICKS as f64);
        }
        s + "#EXT-X-ENDLIST\n"
    }

    /// How to convert from piece `n` to the end of its clip.
    fn arguments(&self, n: usize) -> Vec<String> {
        let p = self.pieces[n];
        let left = (self.clips[p.clip].end - p.at) as f64 / TICKS as f64;
        let (width, height, sound, surround) = shape(self.rate);
        // Never larger than the disc's own picture. Standard definition keeps
        // its size: its pixels aren't square.
        let size = match self.format >> 4 {
            _ if self.hd.is_some() => format!("'min({width},iw)':'min({height},ih)'"),
            4 | 6 | 8 => format!("{width}:{height}"),
            5 => "1280:720".into(),
            _ => "iw:ih".into(),
        };
        let even = if self.film24 {
            ""
        } else if self.hd.is_some() {
            // Its tables don't say: only frames marked as interlaced.
            "bwdif_cuda=send_frame:auto:interlaced,"
        } else if matches!(self.format >> 4, 1 | 2 | 4) { "bwdif_cuda=send_frame," } else { "" };
        let format = if self.uhd { "p010le" } else { "yuv420p" };
        // Room for the packets around picture and sound.
        let bits = format!("{}k", self.rate * 940 - sound);
        let mut a: Vec<String> = Vec::new();
        let mut add = |s: &str| a.extend(s.split(' ').map(String::from));
        add("-hide_banner -loglevel error -nostdin -y -copyts -hwaccel cuda -hwaccel_output_format cuda -protocol_whitelist file,pipe -f");
        add(if self.hd.is_some() { "mpeg" } else { "mpegts" });
        add("-i pipe:0");
        add(&format!("-ss {:.6} -t {left:.6} -map 0:v:0", p.at as f64 / TICKS as f64));
        if self.streams.len() > 1 {
            add("-map 0:a:0?");
        }
        if self.streams.len() > 2 {
            // An HD DVD's subtitles are like a DVD's: as pictures of a kind
            // that a transport stream can carry.
            add(if self.hd.is_some() { "-map 0:s:0? -c:s dvbsub -s:s 1920x1080" } else { "-map 0:s:0? -c:s copy" });
        }
        add(&format!("-vf {even}scale_cuda={size}:interp_algo=lanczos:format={format}"));
        add(if self.uhd { "-c:v hevc_nvenc -profile:v main10" } else { "-c:v h264_nvenc -profile:v high" });
        add(&format!("-preset p4 -tune hq -rc cbr -b:v {bits} -maxrate {bits} -bufsize {bits} -spatial-aq 1 -rc-lookahead 20 -bf 3"));
        if self.film24 {
            add("-r 24000/1001 -fps_mode cfr");
        }
        add(&format!("-forced-idr 1 -force_key_frames expr:gte(t,n_forced*{PIECE})"));
        // Nothing is made up: stereo stays stereo.
        add(&format!("-c:a ac3 -b:a {sound}k"));
        if !(surround && self.hd.is_some()) {
            add(&format!("-ac {}", if surround && self.surround { 6 } else { 2 }));
        }
        add(&format!("-output_ts_offset {:.6} -muxdelay 0 -muxpreload 0 -flush_packets 1 -max_muxing_queue_size 2048", p.film as f64 / TICKS as f64 + START));
        // The m2ts kind of stream: players know Blu-ray subtitles only in it.
        add(&format!("-f segment -segment_time {PIECE} -segment_format mpegts -segment_format_options mpegts_m2ts_mode={} -segment_start_number {n} %d.ts", self.hd.is_none() as u8));
        a
    }
}

/// The film's own clock starts here, so the first picture's decoding time,
/// a little before it, isn't below zero.
const START: f64 = 1.0;

/// The converter at work, from one piece to the end of its clip.
struct Run {
    child: Child,
    first: usize,
    end: usize,
    /// Pieces before this one were deleted again.
    kept: usize,
    stop: Arc<AtomicBool>,
    errors: Arc<Mutex<String>>,
}

struct State {
    run: Option<Run>,
    /// Pieces that are whole, from earlier runs.
    whole: BTreeSet<usize>,
    failures: u32,
    asked: Instant,
    closed: bool,
}

pub struct Session {
    pub id: String,
    pub user: String,
    /// Which of their apps (empty: one too old to say).
    pub player: String,
    pub disc: String,
    pub rate: u32,
    film: Film,
    program: PathBuf,
    dir: PathBuf,
    state: Mutex<State>,
    seen: Mutex<Instant>,
    /// The piece the player asked for last.
    want: Arc<AtomicUsize>,
}

impl Session {
    /// The film as its viewer's app needs to know it.
    pub fn to_json(&self) -> String {
        use crate::json::string;
        let f = &self.film;
        let tracks = |v: &[Track]| v.iter().map(|t| format!("{{\"pid\":{},\"lang\":{},\"codec\":{},\"channels\":{}}}",
            t.pid, string(&t.lang), string(&t.codec), t.channels)).collect::<Vec<_>>().join(",");
        format!("{{\"id\":{},\"url\":{},\"rate\":{},\"seconds\":{:.3},\"video\":\"{}\",\"chapters\":[{}],\"audio\":[{}],\"subs\":[{}],\"playing_audio\":{},\"playing_sub\":{}}}",
            string(&self.id), string(&format!("/api/v1/convert/{}/film.m3u8", self.id)), self.rate, f.seconds(),
            if f.uhd { "hevc" } else { "h264" },
            f.chapters.iter().map(|c| format!("{c:.3}")).collect::<Vec<_>>().join(","), tracks(&f.audio), tracks(&f.subs),
            f.streams.get(1).map_or("null".into(), |s| s.pid.to_string()), f.streams.get(2).map_or("null".into(), |s| s.pid.to_string()))
    }

    pub fn playlist(&self) -> String {
        self.touch();
        self.film.playlist()
    }

    pub fn touch(&self) {
        *self.seen.lock().unwrap() = Instant::now();
    }

    fn gone(&self) -> bool {
        self.seen.lock().unwrap().elapsed() > GONE
    }

    fn file(&self, n: usize) -> PathBuf {
        self.dir.join(format!("{n}.ts"))
    }

    /// End the run. What it was in the middle of is thrown away.
    fn stop(&self, s: &mut State) {
        let Some(mut r) = s.run.take() else { return };
        let done = matches!(r.child.try_wait(), Ok(Some(e)) if e.success());
        r.stop.store(true, Ordering::SeqCst);
        let _ = r.child.kill();
        let _ = r.child.wait();
        let mut made: Vec<usize> = (r.kept..r.end).take_while(|&n| self.file(n).exists()).collect();
        if !done {
            if let Some(n) = made.pop() {
                let _ = fs::remove_file(self.file(n));
            }
        }
        s.whole.extend(made);
    }

    fn close(&self) {
        let mut s = self.state.lock().unwrap();
        s.closed = true;
        self.stop(&mut s);
        drop(s);
        let _ = fs::remove_dir_all(&self.dir);
    }

    /// Start converting at piece `n`.
    fn start(self: &Arc<Self>, s: &mut State, n: usize) -> io::Result<()> {
        self.stop(s);
        // From here on every piece is this run's.
        let end = self.film.clip_end(n);
        for k in s.whole.split_off(&n) {
            if k < end {
                let _ = fs::remove_file(self.file(k));
            } else {
                s.whole.insert(k);
            }
        }
        let mut c = Command::new(&self.program);
        c.args(self.film.arguments(n)).current_dir(&self.dir)
            .stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::piped());
        background(&mut c);
        let mut child = c.spawn()?;
        let (Some(mut input), Some(mut log)) = (child.stdin.take(), child.stderr.take()) else {
            return Err(io::ErrorKind::BrokenPipe.into());
        };
        let errors = Arc::new(Mutex::new(String::new()));
        let e = errors.clone();
        std::thread::spawn(move || {
            // Read to its end, so the converter never waits for us, but a
            // damaged disc can't fill the memory.
            let mut b = [0u8; 4096];
            while let Ok(n) = log.read(&mut b) {
                if n == 0 {
                    break;
                }
                let mut e = e.lock().unwrap();
                if e.len() < 4096 {
                    e.push_str(&String::from_utf8_lossy(&b[..n]));
                }
            }
        });
        let stop = Arc::new(AtomicBool::new(false));
        let (me, halt) = (self.clone(), stop.clone());
        std::thread::spawn(move || {
            let _ = me.feed(n, end, &mut input, &halt);
        });
        s.run = Some(Run { child, first: n, end, kept: n, stop, errors });
        Ok(())
    }

    /// Hand the converter the film from piece `n` on, no faster than it's
    /// watched.
    fn feed(&self, n: usize, end: usize, out: &mut dyn Write, stop: &AtomicBool) -> io::Result<()> {
        let bad = || io::Error::from(io::ErrorKind::InvalidData);
        let p = self.film.pieces[n];
        let clip = &self.film.clips[p.clip];
        if let Some((hd, title)) = &self.film.hd {
            let ids: Vec<u16> = self.film.streams[1..].iter().map(|s| s.pid).collect();
            let s = crate::hddvd::Source::new(hd.clone(), *title)?.ok_or_else(bad)?;
            out.write_all(&s.front(&ids))?;
            // Pictures are due up to a second early, and can be started from
            // every half a second or so.
            let mut pack = s.start_at((p.at - clip.start) as f64 / TICKS as f64 - 3.0)?;
            let (mut keep, mut newest, mut more) = (Vec::new(), n, true);
            while more && self.may_go_on(&mut newest, end, stop) {
                keep.clear();
                more = s.packs(pack, 512, &ids, &mut keep)?;
                out.write_all(&keep)?;
                pack += 512;
            }
            return Ok(());
        }
        let disc = crate::discfs::open(&self.film.disc, self.film.iso)?;
        let info = format!("{}.clpi", clip.name);
        let read = |path: &[&str]| disc.read(path, MAX_CLPI).ok().flatten().and_then(|b| entry_points(&b, self.film.streams[0].pid));
        let points = read(&["BDMV", "CLIPINF", &info])
            .or_else(|| read(&["BDMV", "BACKUP", "CLIPINF", &info])).ok_or_else(bad)?;
        let (from, to) = stretch(&points, p.at, clip.end);
        out.write_all(&tables(&self.film.streams))?;
        // 3 disc blocks hold 32 packets exactly.
        const GROUPS: u64 = 256;
        let mut group = from as u64 / 32;
        let last = to.map_or(u64::MAX, |t| t as u64 / 32 + 1);
        let name = format!("{}.m2ts", clip.name);
        let (mut raw, mut keep) = (Vec::new(), Vec::new());
        let mut newest = n;
        while group < last {
            if !self.may_go_on(&mut newest, end, stop) {
                return Ok(());
            }
            let which: Vec<u64> = (group * 3..(group + GROUPS).min(last) * 3).collect();
            raw.clear();
            let mut over = false;
            for b in disc.blocks(&["BDMV", "STREAM", &name], &which)? {
                match b {
                    Some(b) => raw.extend_from_slice(&b),
                    None => { over = true; break }
                }
            }
            keep.clear();
            wanted(&raw, &self.film.streams, &mut keep);
            out.write_all(&keep)?;
            if over {
                break;
            }
            group += GROUPS;
        }
        Ok(())
    }

    /// Wait until the player is close enough to the `newest` piece. False: stop.
    fn may_go_on(&self, newest: &mut usize, end: usize, stop: &AtomicBool) -> bool {
        loop {
            if stop.load(Ordering::SeqCst) {
                return false;
            }
            while *newest + 1 < end && self.file(*newest + 1).exists() {
                *newest += 1;
            }
            if *newest <= self.want.load(Ordering::SeqCst) + AHEAD {
                return true;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    /// Whether piece `n` is all there. Some(false): still being made. None:
    /// it isn't being made.
    fn whole(&self, s: &mut State, n: usize) -> Option<bool> {
        if s.whole.contains(&n) {
            return Some(true);
        }
        let r = s.run.as_mut()?;
        if n < r.kept || n >= r.end {
            return None;
        }
        if n + 1 < r.end && self.file(n + 1).exists() {
            return Some(true);
        }
        match r.child.try_wait() {
            Ok(None) => Some(false),
            Ok(Some(e)) if e.success() => Some(true),
            _ => None,
        }
    }

    pub fn pieces(&self) -> usize {
        self.film.pieces.len()
    }

    /// Piece `n`, as soon as its first data is there.
    pub fn piece(self: &Arc<Self>, n: usize) -> Result<Reader, String> {
        if n >= self.film.pieces.len() {
            return Err("no such piece".into());
        }
        self.touch();
        self.want.store(n, Ordering::SeqCst);
        let began = Instant::now();
        let mut started = false;
        loop {
            {
                let mut s = self.state.lock().unwrap();
                if s.closed {
                    return Err("the conversion has ended".into());
                }
                s.asked = Instant::now();
                let far = s.run.as_ref().is_some_and(|r| {
                    // Waiting for it to get there would take longer.
                    n > r.first + 4 && !self.file(n - 4).exists() && !s.whole.contains(&n)
                });
                match self.whole(&mut s, n).filter(|w| *w || !far) {
                    Some(whole) => match fs::File::open(self.file(n)) {
                        Ok(file) if whole || file.metadata().is_ok_and(|m| m.len() > 0) => {
                            s.failures = 0;
                            self.tidy(&mut s, n);
                            return Ok(Reader { file: Some(file), session: self.clone(), n });
                        }
                        // The clip ended before this piece's first picture.
                        Err(_) if whole && s.run.as_ref().is_some_and(|r| n > r.first) => {
                            return Ok(Reader { file: None, session: self.clone(), n });
                        }
                        Err(_) if whole => {
                            s.failures += 1;
                            return Err("nothing could be converted here".into());
                        }
                        _ => {}
                    },
                    None if started => {
                        // It ended early.
                        s.failures += 1;
                        let e = s.run.as_ref().map(|r| r.errors.lock().unwrap().trim().to_string()).unwrap_or_default();
                        self.stop(&mut s);
                        return Err(format!("the conversion failed: {e}"));
                    }
                    None => {
                        if s.failures >= MAX_FAILURES {
                            return Err("the conversion keeps failing".into());
                        }
                        self.start(&mut s, n).map_err(|e| format!("the converter didn't start: {e}"))?;
                        started = true;
                    }
                }
            }
            if self.want.load(Ordering::SeqCst) != n {
                return Err("the player went somewhere else".into());
            }
            if began.elapsed() > START_TIMEOUT {
                return Err("the conversion takes too long".into());
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// Drop pieces far behind the player, and ones left ahead by a skip back.
    fn tidy(&self, s: &mut State, n: usize) {
        if let Some(r) = s.run.as_mut() {
            while r.kept + BEHIND < n && r.kept < r.end {
                let _ = fs::remove_file(self.file(r.kept));
                r.kept += 1;
            }
        }
        let old: Vec<usize> = s.whole.iter().copied().filter(|&k| k + BEHIND < n || k > n + BEHIND).collect();
        for k in old {
            s.whole.remove(&k);
            let _ = fs::remove_file(self.file(k));
        }
    }

    /// Stop the converter when the player has asked for nothing for a while.
    /// When the viewer is gone (or their computer sleeps) the pieces go too,
    /// but they can still come back to it, unless someone else took over.
    fn rest(&self) {
        let gone = self.gone();
        let mut s = self.state.lock().unwrap();
        if s.run.is_some() && s.asked.elapsed() > REST {
            self.stop(&mut s);
        }
        if gone && s.run.is_none() {
            for k in std::mem::take(&mut s.whole) {
                let _ = fs::remove_file(self.file(k));
            }
        }
    }
}

/// Reads a piece while it's being made.
pub struct Reader {
    file: Option<fs::File>,
    session: Arc<Session>,
    n: usize,
}

impl Read for Reader {
    fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
        let Some(f) = self.file.as_mut() else { return Ok(0) };
        let waited = Instant::now();
        loop {
            // Asked before reading: once it's whole nothing more is added.
            let whole = {
                let mut s = self.session.state.lock().unwrap();
                s.asked = Instant::now();
                if s.closed { None } else { self.session.whole(&mut s, self.n) }
            };
            let n = f.read(b)?;
            if n > 0 {
                self.session.touch();
                return Ok(n);
            }
            match whole {
                Some(true) => return Ok(0),
                Some(false) if waited.elapsed() < START_TIMEOUT => {}
                _ => return Err(io::ErrorKind::UnexpectedEof.into()),
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

// ---- all of it -----------------------------------------------------------------------

/// What this computer's graphics card can do.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Abilities {
    pub hd: bool,
    pub uhd: bool,
}

pub struct Converter {
    program: Option<PathBuf>,
    dir: PathBuf,
    can: Mutex<Abilities>,
    /// At most FILMS.
    sessions: Mutex<Vec<Arc<Session>>>,
}

pub enum Refused {
    /// Enough films are being converted for others.
    Busy,
    /// Not on this computer, or not this kind of disc.
    Unable,
    Bad(&'static str),
}

/// A second of a test picture, to try the graphics card with.
const SAMPLE: &[u8] = include_bytes!("../assets/sample.m2ts");

impl Converter {
    /// `data`: the server's own folder. The converter program is only ever
    /// the one next to the server.
    pub fn new(data: &Path) -> Arc<Converter> {
        let dir = std::path::absolute(data.join("converted")).unwrap_or_else(|_| data.join("converted"));
        // Left over if the server was stopped in the middle.
        let _ = fs::remove_dir_all(&dir);
        let name = if cfg!(windows) { "beamdisc-ffmpeg.exe" } else { "beamdisc-ffmpeg" };
        let program = std::env::current_exe().ok().and_then(|e| Some(e.parent()?.join(name))).filter(|p| p.is_file());
        let c = Arc::new(Converter { program, dir, can: Mutex::default(), sessions: Mutex::default() });
        if c.program.is_some() {
            let c = c.clone();
            std::thread::spawn(move || {
                let can = Abilities { hd: c.try_out(false), uhd: c.try_out(true) };
                *c.can.lock().unwrap() = can;
                if can.hd {
                    println!("this computer's graphics card can convert Blu-rays for slow connections");
                }
                loop {
                    std::thread::sleep(Duration::from_secs(5));
                    let all = c.sessions.lock().unwrap().clone();
                    for s in all {
                        s.rest();
                    }
                }
            });
        }
        c
    }

    pub fn can(&self) -> Abilities {
        *self.can.lock().unwrap()
    }

    /// Convert the sample, all the way.
    fn try_out(&self, uhd: bool) -> bool {
        let Some(p) = &self.program else { return false };
        let film = Film {
            disc: PathBuf::new(), iso: false, hd: None,
            clips: vec![Clip { name: String::new(), start: 0, end: TICKS }],
            pieces: vec![Piece { clip: 0, at: 0, len: TICKS, film: 0 }],
            streams: vec![Stream { pid: 0, coding: 0 }], format: 0x51, surround: false, rate: 2, uhd, film24: false,
            chapters: vec![], audio: vec![], subs: vec![],
        };
        let mut a = film.arguments(0);
        // To nowhere instead of a file.
        let Some(i) = a.iter().position(|x| x == "-f" ).and_then(|i| a[i + 1..].iter().position(|x| x == "-f").map(|k| i + 1 + k)) else { return false };
        a.truncate(i);
        a.extend(["-f", "null", "-"].map(String::from));
        let mut c = Command::new(p);
        c.args(a).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null());
        background(&mut c);
        let Ok(mut child) = c.spawn() else { return false };
        if let Some(mut i) = child.stdin.take() {
            let _ = i.write_all(SAMPLE);
        }
        let began = Instant::now();
        loop {
            match child.try_wait() {
                Ok(Some(e)) => return e.success(),
                Ok(None) if began.elapsed() < Duration::from_secs(30) => std::thread::sleep(Duration::from_millis(50)),
                _ => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return false;
                }
            }
        }
    }

    /// Start converting a film for a viewer. The one this app had ends.
    pub fn open(&self, user: &str, player: &str, disc_id: &str, disc: &Path, iso: bool, hd: Option<Arc<HdDvd>>, ask: &Ask) -> Result<Arc<Session>, Refused> {
        let can = self.can();
        let Some(program) = self.program.clone().filter(|_| can.hd) else { return Err(Refused::Unable) };
        if !RATES.contains(&ask.rate) {
            return Err(Refused::Bad("no such quality"));
        }
        let film = match hd {
            Some(h) => Film::open_hd(disc, iso, h, ask),
            None => Film::open(disc, iso, ask),
        }.map_err(Refused::Bad)?;
        if film.uhd && !can.uhd {
            return Err(Refused::Unable);
        }
        let mut id = [0u8; 16];
        crate::crypto::random_bytes(&mut id);
        let id = crate::crypto::hex(&id);
        let dir = self.dir.join(&id);
        let mut all = self.sessions.lock().unwrap();
        for i in making_way(&all.iter().map(|s| (s.user == user && s.player == player, s.gone())).collect::<Vec<_>>())
            .ok_or(Refused::Busy)? {
            all.remove(i).close();
        }
        // What couldn't be deleted earlier, because a dying converter held it.
        for old in fs::read_dir(&self.dir).into_iter().flatten().flatten() {
            if !all.iter().any(|s| s.dir == old.path()) {
                let _ = fs::remove_dir_all(old.path());
            }
        }
        fs::create_dir_all(&dir).map_err(|_| Refused::Bad("there's no room for the conversion"))?;
        let s = Arc::new(Session {
            id, user: user.into(), player: player.into(), disc: disc_id.into(), rate: ask.rate, film, program, dir,
            state: Mutex::new(State { run: None, whole: BTreeSet::new(), failures: 0, asked: Instant::now(), closed: false }),
            seen: Mutex::new(Instant::now()), want: Arc::new(AtomicUsize::new(0)),
        });
        all.push(s.clone());
        Ok(s)
    }

    /// The viewer's own conversion with this id.
    pub fn get(&self, id: &str, user: &str) -> Option<Arc<Session>> {
        self.sessions.lock().unwrap().iter().find(|s| s.id == id && s.user == user).cloned()
    }

    /// The viewer is still there: playing, or paused with enough in reserve.
    pub fn playing(&self, user: &str, player: &str, disc: &str) {
        for s in self.sessions.lock().unwrap().iter() {
            if s.user == user && s.player == player && s.disc == disc {
                s.touch();
            }
        }
    }

    pub fn end(&self, id: &str) {
        let mut all = self.sessions.lock().unwrap();
        if let Some(i) = all.iter().position(|s| s.id == id) {
            let s = all.remove(i);
            drop(all);
            s.close();
        }
    }

    /// Before the server stops.
    pub fn end_all(&self) {
        for s in self.sessions.lock().unwrap().drain(..) {
            s.close();
        }
    }
}

/// Which conversions end so that a new one can start, last first: the app's
/// own, and a viewer's who is gone when there's no room otherwise. `now` has
/// for each whether it's the app's own and whether its viewer is gone. None:
/// there's no room.
fn making_way(now: &[(bool, bool)]) -> Option<Vec<usize>> {
    let mut end: Vec<usize> = (0..now.len()).filter(|&i| now[i].0).collect();
    for i in (0..now.len()).filter(|&i| !now[i].0 && now[i].1) {
        if now.len() - end.len() >= FILMS {
            end.push(i);
        }
    }
    end.sort_unstable_by(|a, b| b.cmp(a));
    (now.len() - end.len() < FILMS).then_some(end)
}

/// No window, and other programs go first.
fn background(_c: &mut Command) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        const BELOW_NORMAL_PRIORITY_CLASS: u32 = 0x4000;
        _c.creation_flags(CREATE_NO_WINDOW | BELOW_NORMAL_PRIORITY_CLASS);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clip(name: &str, start: u32, seconds: f64) -> Clip {
        Clip { name: name.into(), start, end: start + (seconds * TICKS as f64) as u32 }
    }

    #[test]
    fn film_in_pieces() {
        let p = pieces(&[clip("00001", 5000, 7.0), clip("00002", 900, 3.0), clip("00003", 0, 0.0), clip("00004", 10, 4.0)]).unwrap();
        let t = |s: u32| s * TICKS;
        assert_eq!(p.iter().map(|p| (p.clip, p.at, p.len, p.film)).collect::<Vec<_>>(), vec![
            (0, 5000, t(3), 0), (0, 5000 + t(3), t(3), t(3) as u64), (0, 5000 + t(6), t(1), t(6) as u64),
            (1, 900, t(3), t(7) as u64), (3, 10, t(3), t(10) as u64), (3, 10 + t(3), t(1), t(13) as u64)]);
        assert_eq!(pieces(&[]), None);
        // A disc that claims to last for ever.
        assert_eq!(pieces(&vec![Clip { name: "00001".into(), start: 0, end: u32::MAX }; 5]), None);
    }

    /// A clip information file with these entry points for one stream.
    fn clpi(pid: u16, points: &[(u32, u32)]) -> Vec<u8> {
        let mut b = b"HDMV0200".to_vec();
        b.resize(16, 0);
        b.extend(40u32.to_be_bytes());
        b.resize(40 + 6, 0);
        b.extend([0, 1]);
        b.extend(pid.to_be_bytes());
        let (nf, nc) = (points.len() as u64, points.len() as u64);
        b.extend(&(nc << 18 | nf).to_be_bytes()[2..]);
        b.extend(14u32.to_be_bytes());
        b.extend((4 + 8 * points.len() as u32).to_be_bytes());
        for (i, (t, s)) in points.iter().enumerate() {
            b.extend(((i as u32) << 14 | t >> 18 & 0x3FFE).to_be_bytes());
            b.extend(s.to_be_bytes());
        }
        for (t, s) in points {
            b.extend(((t >> 8 & 0x7FF) << 17 | s & 0x1FFFF).to_be_bytes());
        }
        b
    }

    #[test]
    fn entries() {
        let want = [(256 * 10, 0), (256 * 3000, 70_000), (256 * 6000, 200_000), (256 * 9000, 400_000)];
        let b = clpi(0x1011, &want);
        assert_eq!(entry_points(&b, 0x1011).unwrap(), want);
        assert_eq!(entry_points(&b, 0x1012), None);
        let p = &want[..];
        assert_eq!(stretch(p, 0, 256 * 100), (0, Some(70_000)));
        assert_eq!(stretch(p, 256 * 6000, 256 * 8000), (70_000, Some(400_000)));
        assert_eq!(stretch(p, 256 * 6100, u32::MAX), (200_000, None));
        // Damaged: cut short or changed anywhere, it never panics.
        for n in 0..b.len() {
            let _ = entry_points(&b[..n], 0x1011);
            for v in [0, 0x7F, 0xFF] {
                let mut c = b.clone();
                c[n] = v;
                if let Some(p) = entry_points(&c, 0x1011) {
                    let _ = stretch(&p, 12345, u32::MAX);
                }
            }
        }
    }

    #[test]
    fn chapter_times() {
        let mut b = vec![0u8; 12];
        b.extend(20u32.to_be_bytes());
        b.resize(24, 0);
        let marks = [(1u8, 0u16, 1000u32), (2, 0, 2000), (1, 1, 500 + 45_000), (1, 9, 0), (1, 1, 3)];
        b.extend((marks.len() as u16).to_be_bytes());
        for (kind, item, time) in marks {
            b.extend([0, kind]);
            b.extend(item.to_be_bytes());
            b.extend(time.to_be_bytes());
            b.extend([0; 6]);
        }
        let items = [("00001".to_string(), 1000, 1000 + 90_000), ("00002".to_string(), 500, 500 + 90_000)];
        assert_eq!(chapters(&b, &items), vec![0.0, 3.0]);
        for n in 0..b.len() {
            chapters(&b[..n], &items);
        }
    }

    #[test]
    fn only_the_wanted_streams() {
        let st = [Stream { pid: 0x1011, coding: 0x1B }, Stream { pid: 0x1100, coding: 0x83 }];
        let t = tables(&st);
        assert_eq!(t.len(), 384);
        // A checksum over a table and its own checksum is nought.
        assert_eq!(crc32(&t[9..9 + 16]), 0);
        let len = 3 + t[192 + 11] as usize;
        assert_eq!(crc32(&t[192 + 9..192 + 9 + len]), 0);
        let packet = |pid: u16, sync: u8| { let mut p = vec![7u8; 192]; p[4] = sync; p[5] = (pid >> 8) as u8 | 0x40; p[6] = pid as u8; p };
        let data = [packet(0x1011, 0x47), packet(0x1200, 0x47), packet(0x1100, 0x47), packet(0x1011, 0)].concat();
        let mut out = Vec::new();
        wanted(&data, &st, &mut out);
        assert_eq!(out, [packet(0x1011, 0x47), packet(0x1100, 0x47)].concat());
    }

    #[test]
    fn room_for_two() {
        let (own, other, gone) = ((true, false), (false, false), (false, true));
        assert_eq!(making_way(&[]), Some(vec![]));
        assert_eq!(making_way(&[other]), Some(vec![]));
        assert_eq!(making_way(&[other, other]), None);
        // An app's own film is replaced, also when there's no room for more.
        assert_eq!(making_way(&[other, own]), Some(vec![1]));
        assert_eq!(making_way(&[own]), Some(vec![0]));
        // Someone who is gone may come back, unless the room is needed.
        assert_eq!(making_way(&[gone]), Some(vec![]));
        assert_eq!(making_way(&[gone, other]), Some(vec![0]));
        assert_eq!(making_way(&[gone, own]), Some(vec![1]));
        assert_eq!(making_way(&[gone, gone]), Some(vec![0]));
    }

    #[test]
    fn choices() {
        let film = |rate, format, uhd| Film {
            disc: PathBuf::new(), iso: false, hd: None, clips: vec![clip("00001", 45_000, 10.0)], pieces: pieces(&[clip("00001", 45_000, 10.0)]).unwrap(),
            streams: vec![Stream { pid: 1, coding: 0x1B }, Stream { pid: 2, coding: 0x81 }], format, surround: true, rate, uhd, film24: false,
            chapters: vec![], audio: vec![], subs: vec![],
        };
        let a = |f: &Film, n| f.arguments(n).join(" ");
        let s = a(&film(10, 0x81, true), 1);
        assert!(s.contains("-ss 4.000000 -t 7.000000") && s.contains("scale_cuda=1920:1080") && s.contains("hevc_nvenc"), "{s}");
        assert!(s.contains("-b:v 8952k") && s.contains("-ac 6") && s.contains("-output_ts_offset 4.000000") && s.contains("-segment_start_number 1 "), "{s}");
        let s = a(&film(3, 0x44, false), 0);
        assert!(s.contains("bwdif_cuda=send_frame,scale_cuda=1280:720") && s.contains("h264_nvenc") && s.contains("-ac 2") && !s.contains("0:s:0"), "{s}");
        assert!(a(&film(10, 0x51, false), 0).contains("scale_cuda=1280:720"));
        assert!(a(&film(10, 0x13, false), 0).contains("scale_cuda=iw:ih"));
        assert!(s.contains("-f mpegts -i pipe:0") && s.contains("mpegts_m2ts_mode=1"), "{s}");
        assert_eq!(film(2, 0x61, false).playlist().matches(".ts").count(), 4);
        for r in RATES {
            assert!(shape(r).2 < r * 940);
        }
    }
}
