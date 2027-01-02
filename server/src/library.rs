//! Library scanning: find discs (.iso files and disc folders) under the
//! configured library folders, quickly.
//!
//! What makes it fast:
//!  - Incremental: every directory's modification time is kept in the index.
//!    A directory's mtime changes when entries are added, removed or renamed
//!    in it, so if it hasn't changed, its cached listing is reused and the
//!    directory is not read again. Unchanged trees cost one stat per
//!    directory.
//!  - A disc folder (one with VIDEO_TS, AUDIO_TS or BDMV in it, or a "flat"
//!    DVD folder with VIDEO_TS.IFO directly in it) is one disc: the scan
//!    never descends into it.
//!  - Directories are walked by a pool of threads.
//!  - Working out what an .iso contains (DVD or Blu-ray) needs a few reads
//!    from the file, so it happens after the listing is published, in the
//!    background, and only for new or changed files.
//!
//! The scan never follows symlinks or junctions and only reads names and
//! metadata; it doesn't open anything but the .iso files it probes.

use std::collections::{HashMap, HashSet};
use std::fs::{self, Metadata};
use std::io::{self, BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::sets::{self, LibraryKind, SetInfo};
use crate::vdisc::DiscKind;

const MAX_DEPTH: usize = 32;
const MAX_DIRS: usize = 2_000_000;
const INDEX_MAGIC: &str = "DSIDX 6";
/// Before HD DVDs were known: discs nothing was made of, and folders, are
/// looked at once more.
const INDEX_MAGIC_V5: &str = "DSIDX 5";
// Version 4 only listed .iso files: each folder is read once more, for the
// .cue files of Video CDs.
const INDEX_MAGIC_V4: &str = "DSIDX 4";
/// Before Blu-rays were checked for encryption and images without an ISO 9660
/// file system were recognised: those are looked at again.
const INDEX_MAGIC_V3: &str = "DSIDX 3";
// Version 2 didn't know flat DVD folders, so its directory listings may miss
// discs: they're dropped (each directory is read once more), and its .iso
// records are kept.
const INDEX_MAGIC_V2: &str = "DSIDX 2";

#[derive(Clone, Debug)]
pub struct LibraryRoot {
    pub name: String,
    pub path: PathBuf,
    /// Movies or TV shows: how its folders are laid out (sets.rs).
    pub kind: LibraryKind,
}

/// Check a folder the user chose as a library. BeamDisc only looks inside
/// folders it has been pointed at, so a whole drive, the system's own
/// folders, a home folder, or a folder inside another library are refused.
pub fn check_library_folder(path: &Path, others: &[LibraryRoot]) -> Result<(), String> {
    let meta = fs::symlink_metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if !is_plain_dir(&meta) {
        return Err(format!("{} is not a folder (links are not accepted)", path.display()));
    }
    let canon = fs::canonicalize(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if canon.parent().is_none() {
        return Err(format!("{} is a whole drive; choose the folder that holds your discs", path.display()));
    }
    // A library can't be, or contain, a system folder or the home folder
    // (that would scan the system or a whole profile)...
    for (sys, inside_ok) in system_folders() {
        let Ok(sys) = fs::canonicalize(&sys) else { continue };
        if sys.starts_with(&canon) {
            return Err(format!("{} is or contains {}; choose the folder that holds your discs",
                               path.display(), shown(&sys)));
        }
        // ...nor sit inside a system folder. Folders inside the home folder
        // (Videos, a Discs folder, ...) are fine.
        if !inside_ok && canon.starts_with(&sys) {
            return Err(format!("{} is inside the system folder {}", path.display(), shown(&sys)));
        }
    }
    for o in others {
        let Ok(oc) = fs::canonicalize(&o.path) else { continue };
        if canon.starts_with(&oc) || oc.starts_with(&canon) {
            return Err(format!("{} overlaps the library \"{}\" ({})", path.display(), o.name, o.path.display()));
        }
    }
    Ok(())
}

/// A canonical path as the user would write it (without Windows' \\?\ prefix).
fn shown(p: &Path) -> String {
    let s = p.display().to_string();
    s.strip_prefix(r"\\?\").map(str::to_string).unwrap_or(s)
}

/// (folder, whether a library may be inside it)
fn system_folders() -> Vec<(PathBuf, bool)> {
    let mut v = Vec::new();
    for (var, inside_ok) in [("SystemRoot", false), ("ProgramFiles", false), ("ProgramFiles(x86)", false),
                             ("ProgramData", false), ("APPDATA", false), ("LOCALAPPDATA", false),
                             ("USERPROFILE", true), ("HOME", true)] {
        if let Some(p) = std::env::var_os(var).filter(|p| !p.is_empty()) {
            v.push((PathBuf::from(p), inside_ok));
        }
    }
    if cfg!(unix) {
        for p in ["/bin", "/boot", "/dev", "/etc", "/lib", "/proc", "/run", "/sbin", "/sys", "/usr", "/var"] {
            v.push((PathBuf::from(p), false));
        }
    }
    v
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Iso,
    Folder,
}

#[derive(Clone, Debug)]
pub struct Disc {
    pub id: String,
    pub library: usize,
    /// Path relative to the library root, '/' separated ("" = the root).
    pub rel_path: String,
    pub title: String,
    pub source: Source,
    /// None until known (an .iso not probed yet, or not recognised).
    pub kind: Option<DiscKind>,
    /// Image size for .iso files; folders are sized when first opened.
    pub size: Option<u64>,
    /// Its audio and video are still encrypted: a DVD-Video's by CSS (see
    /// css.rs), a Blu-ray's by AACS (see aacs.rs).
    /// False until checked.
    pub encrypted: bool,
    /// Unix seconds when the disc first appeared in the library.
    pub added: i64,
    /// Its place among the discs of a multi-disc film or a series (sets.rs).
    pub set: Option<SetInfo>,
}

impl Disc {
    pub fn abs_path(&self, roots: &[LibraryRoot]) -> PathBuf {
        let mut p = roots[self.library].path.clone();
        for part in self.rel_path.split('/').filter(|s| !s.is_empty()) {
            p.push(part);
        }
        p
    }
}

#[derive(Default)]
pub struct Catalog {
    pub discs: Vec<Disc>,
    /// The library folders the discs were found in (Disc::library indexes
    /// this), kept with the discs so paths always match them.
    pub roots: Arc<Vec<LibraryRoot>>,
    by_id: HashMap<String, usize>,
}

impl Catalog {
    #[cfg(test)]
    pub fn for_test(discs: Vec<Disc>, roots: Vec<LibraryRoot>) -> Catalog {
        Catalog { discs, roots: Arc::new(roots), ..Default::default() }
    }

    fn new(mut discs: Vec<Disc>, roots: Arc<Vec<LibraryRoot>>) -> Catalog {
        let mut placed: Vec<(String, Option<SetInfo>, String)> = discs.iter().map(|d| {
            let kind = roots.get(d.library).map(|r| r.kind).unwrap_or_default();
            (d.id.clone(), sets::place(d.library, &d.rel_path, kind, d.source == Source::Iso), d.rel_path.clone())
        }).collect();
        sets::link(&mut placed);
        for (d, (_, s, _)) in discs.iter_mut().zip(placed) {
            d.set = s;
        }
        discs.sort_by(|a, b| {
            a.title.to_lowercase().cmp(&b.title.to_lowercase()).then(a.id.cmp(&b.id))
        });
        let by_id = discs.iter().enumerate().map(|(i, d)| (d.id.clone(), i)).collect();
        Catalog { discs, roots, by_id }
    }

    /// Where a disc from this catalog is on disk.
    pub fn path(&self, d: &Disc) -> PathBuf {
        d.abs_path(&self.roots)
    }

    pub fn get(&self, id: &str) -> Option<&Disc> {
        self.by_id.get(id).map(|&i| &self.discs[i])
    }
}

#[derive(Clone, Debug, Default)]
pub struct ScanStats {
    pub full: bool,
    pub duration: Duration,
    pub dirs_read: usize,
    pub dirs_cached: usize,
    pub discs: usize,
    pub isos_to_probe: usize,
    pub skipped: usize,
}

// ---- Index -----------------------------------------------------------------

/// Result of the CSS encryption check (DVD-Video only).
#[derive(Clone, Copy, Debug, PartialEq, Default)]
enum Css {
    #[default]
    Unchecked,
    Clear,
    Encrypted,
    /// Checked, but couldn't tell (or not a DVD-Video).
    Unknown,
}

impl Css {
    fn from_check(r: Option<bool>) -> Css {
        match r {
            Some(true) => Css::Encrypted,
            Some(false) => Css::Clear,
            None => Css::Unknown,
        }
    }
    fn code(self) -> &'static str {
        match self {
            Css::Unchecked => "?",
            Css::Clear => "C",
            Css::Encrypted => "E",
            Css::Unknown => "-",
        }
    }
    fn from_code(s: &str) -> Option<Css> {
        Some(match s {
            "?" => Css::Unchecked,
            "C" => Css::Clear,
            "E" => Css::Encrypted,
            "-" => Css::Unknown,
            _ => return None,
        })
    }
}

#[derive(Clone, Debug, PartialEq)]
struct DirRecord {
    mtime: i64,
    subdirs: Vec<String>,
    isos: Vec<String>,
    /// Some if this directory is a disc folder.
    disc: Option<DiscKind>,
    /// For a DVD-Video folder: its encryption check. Re-run whenever the
    /// folder is read again.
    css: Css,
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct IsoRecord {
    size: u64,
    mtime: i64,
    probed: bool,
    kind: Option<DiscKind>,
    css: Css,
}

/// What the scanner remembers between scans. Keys are (library root path,
/// relative path), so reordering or renaming libraries in the config keeps
/// the cache valid.
#[derive(Default, Clone)]
pub struct Index {
    dirs: HashMap<(String, String), DirRecord>,
    isos: HashMap<(String, String), IsoRecord>,
    added: HashMap<String, i64>,
}

fn kind_code(k: Option<DiscKind>) -> &'static str {
    match k {
        Some(DiscKind::DvdVideo) => "V",
        Some(DiscKind::DvdAudio) => "A",
        Some(DiscKind::Bluray) => "B",
        Some(DiscKind::VideoCd) => "C",
        Some(DiscKind::HdDvd) => "H",
        None => "-",
    }
}

fn kind_from_code(s: &str) -> Option<Option<DiscKind>> {
    Some(match s {
        "V" => Some(DiscKind::DvdVideo),
        "A" => Some(DiscKind::DvdAudio),
        "B" => Some(DiscKind::Bluray),
        "C" => Some(DiscKind::VideoCd),
        "H" => Some(DiscKind::HdDvd),
        "-" => None,
        _ => return None,
    })
}

// Fields are tab separated, list items \x1f separated; both, plus newlines
// and backslashes, are escaped in names.
fn esc(s: &str) -> String {
    let mut o = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '\\' => o.push_str("\\\\"),
            '\t' => o.push_str("\\t"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\x1f' => o.push_str("\\u"),
            c => o.push(c),
        }
    }
    o
}

fn unesc(s: &str) -> Option<String> {
    let mut o = String::with_capacity(s.len());
    let mut it = s.chars();
    while let Some(c) = it.next() {
        if c != '\\' {
            o.push(c);
            continue;
        }
        o.push(match it.next()? {
            '\\' => '\\',
            't' => '\t',
            'n' => '\n',
            'r' => '\r',
            'u' => '\x1f',
            _ => return None,
        });
    }
    Some(o)
}

fn join_list(v: &[String]) -> String {
    v.iter().map(|s| esc(s)).collect::<Vec<_>>().join("\x1f")
}

fn split_list(s: &str) -> Option<Vec<String>> {
    if s.is_empty() {
        return Some(Vec::new());
    }
    s.split('\x1f').map(unesc).collect()
}

impl Index {
    /// Load the index, or an empty one if it's missing or damaged (then the
    /// next scan is a full one, which is always safe).
    pub fn load(path: &Path) -> Index {
        Self::try_load(path).unwrap_or_default()
    }

    fn try_load(path: &Path) -> Option<Index> {
        let f = fs::File::open(path).ok()?;
        let mut lines = BufReader::new(f).lines();
        let magic = lines.next()?.ok()?;
        let old = magic == INDEX_MAGIC_V2;
        let recheck = old || magic == INDEX_MAGIC_V3;
        let reread = recheck || magic == INDEX_MAGIC_V4 || magic == INDEX_MAGIC_V5;
        if magic != INDEX_MAGIC && !reread {
            return None;
        }
        let mut idx = Index::default();
        for line in lines {
            let line = line.ok()?;
            let f: Vec<&str> = line.split('\t').collect();
            match f.as_slice() {
                ["D", ..] if old => {}
                ["D", root, rel, mtime, disc, css, subdirs, isos] => {
                    idx.dirs.insert((unesc(root)?, unesc(rel)?), DirRecord {
                        mtime: if reread { 0 } else { mtime.parse().ok()? },
                        subdirs: split_list(subdirs)?,
                        isos: split_list(isos)?,
                        disc: kind_from_code(disc)?,
                        css: Css::from_code(css)?,
                    });
                }
                ["I", root, rel, size, mtime, probed, kind, css] => {
                    let kind = kind_from_code(kind)?;
                    let again = kind.is_none() && reread || recheck && kind == Some(DiscKind::Bluray);
                    idx.isos.insert((unesc(root)?, unesc(rel)?), IsoRecord {
                        size: size.parse().ok()?,
                        mtime: mtime.parse().ok()?,
                        probed: *probed == "1" && !again,
                        kind,
                        css: Css::from_code(css)?,
                    });
                }
                ["A", id, t] => {
                    idx.added.insert(id.to_string(), t.parse().ok()?);
                }
                _ => return None,
            }
        }
        Some(idx)
    }

    /// Write atomically: a crash mid-write leaves the old index in place.
    pub fn save(&self, path: &Path) -> io::Result<()> {
        let tmp = path.with_extension("tmp");
        {
            let mut w = io::BufWriter::new(fs::File::create(&tmp)?);
            writeln!(w, "{INDEX_MAGIC}")?;
            for ((root, rel), d) in &self.dirs {
                writeln!(w, "D\t{}\t{}\t{}\t{}\t{}\t{}\t{}", esc(root), esc(rel), d.mtime,
                         kind_code(d.disc), d.css.code(), join_list(&d.subdirs), join_list(&d.isos))?;
            }
            for ((root, rel), i) in &self.isos {
                writeln!(w, "I\t{}\t{}\t{}\t{}\t{}\t{}\t{}", esc(root), esc(rel), i.size, i.mtime,
                         if i.probed { "1" } else { "0" }, kind_code(i.kind), i.css.code())?;
            }
            for (id, t) in &self.added {
                writeln!(w, "A\t{id}\t{t}")?;
            }
            w.flush()?;
            w.get_ref().sync_all()?;
        }
        fs::rename(&tmp, path)
    }
}

// ---- Scanning --------------------------------------------------------------

fn mtime_ns(m: &Metadata) -> i64 {
    m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_nanos().min(i64::MAX as u128) as i64).unwrap_or(0)
}

fn recently(mtime_ns: i64) -> bool {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos() as i64).unwrap_or(0);
    now.saturating_sub(mtime_ns) < 5_000_000_000
}

fn now_secs() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

#[cfg(windows)]
fn is_reparse(m: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    m.file_attributes() & 0x400 != 0
}
#[cfg(not(windows))]
fn is_reparse(_: &Metadata) -> bool {
    false
}

fn is_plain_dir(m: &Metadata) -> bool {
    m.is_dir() && !m.file_type().is_symlink() && !is_reparse(m)
}

pub fn is_plain_file(m: &Metadata) -> bool {
    m.is_file() && !m.file_type().is_symlink() && !is_reparse(m)
}

/// Directories never worth entering: hidden ones, and system/NAS clutter.
fn skip_dir(name: &str) -> bool {
    name.starts_with('.')
        || ["$RECYCLE.BIN", "System Volume Information", "@eaDir", "#recycle", "#snapshot",
            "lost+found", "$Extend"]
            .iter()
            .any(|s| s.eq_ignore_ascii_case(name))
}

/// The size and modification time of a disc image. A cue sheet stands for the
/// .bin files it names. None for one that isn't there or isn't a plain file,
/// or a sheet that makes no sense.
fn image_stamp(path: &Path) -> Option<(u64, i64)> {
    let plain = |p: &Path| fs::symlink_metadata(p).ok().filter(is_plain_file);
    let own = plain(path)?;
    if !crate::vcd::is_cue_name(&path.to_string_lossy()) {
        return Some((own.len(), mtime_ns(&own)));
    }
    crate::vcd::files(path)?.iter().try_fold((0, mtime_ns(&own)), |(size, t), p| {
        let m = plain(p)?;
        Some((size + m.len(), t.max(mtime_ns(&m))))
    })
}

/// Read a directory: its subdirectories and .iso files, or that it is a disc
/// folder. Uses the entry types from the directory listing itself, so there
/// is no stat per entry.
fn list_dir(abs: &Path, skipped: &mut usize) -> io::Result<DirRecord> {
    let mut subdirs = Vec::new();
    let mut isos = Vec::new();
    let mut has = (false, None::<PathBuf>, false); // VIDEO_TS, AUDIO_TS path, BDMV
    let mut flat_ifo = false; // VIDEO_TS.IFO right here: a flat DVD folder
    let mut hd = false; // HVDVD_TS: an HD DVD
    for entry in fs::read_dir(abs)? {
        let Ok(entry) = entry else { continue };
        let Ok(ft) = entry.file_type() else { continue };
        if ft.is_symlink() {
            continue;
        }
        let Some(name) = entry.file_name().to_str().map(str::to_string) else {
            *skipped += 1; // not valid Unicode: can't be represented in the API
            continue;
        };
        if ft.is_dir() {
            if name.eq_ignore_ascii_case("VIDEO_TS") {
                has.0 = true;
            } else if name.eq_ignore_ascii_case("AUDIO_TS") {
                has.1 = Some(entry.path());
            } else if name.eq_ignore_ascii_case("BDMV") {
                has.2 = true;
            } else if name.eq_ignore_ascii_case("HVDVD_TS") {
                hd = true;
            } else if !skip_dir(&name) {
                subdirs.push(name);
            }
        } else if ft.is_file() && sets::is_image_name(&name) {
            isos.push(name);
        } else if ft.is_file() && name.eq_ignore_ascii_case("VIDEO_TS.IFO") {
            flat_ifo = true;
        }
    }
    // Same precedence as the virtual image builder.
    let disc = if has.2 {
        Some(DiscKind::Bluray)
    } else if hd {
        Some(DiscKind::HdDvd)
    } else if has.1.as_deref().map(has_audio_ts_ifo).unwrap_or(false) {
        Some(DiscKind::DvdAudio)
    } else if has.0 || flat_ifo {
        Some(DiscKind::DvdVideo)
    } else {
        None
    };
    if disc.is_some() {
        // A disc folder is one disc: nothing inside it is a separate entry,
        // but for a "Disc 2" put next to the first disc's VIDEO_TS.
        subdirs.retain(|n| sets::is_disc_name(n));
        isos.clear();
    }
    subdirs.sort();
    isos.sort();
    Ok(DirRecord { mtime: 0, subdirs, isos, disc, css: Css::Unchecked })
}

fn has_audio_ts_ifo(p: &Path) -> bool {
    fs::read_dir(p).map(|rd| {
        rd.flatten().any(|e| e.file_name().to_str().map(|n| n.eq_ignore_ascii_case("AUDIO_TS.IFO")) == Some(true))
    }).unwrap_or(false)
}

/// A disc left for the second scan phase: an .iso to identify (and check
/// for encryption), or a DVD-Video folder to check for encryption.
pub struct ToProbe {
    pub lib: usize,
    pub rel: String,
    pub source: Source,
}

struct Job {
    lib: usize,
    rel: String,
    abs: PathBuf,
    depth: usize,
}

struct Found {
    lib: usize,
    rel: String,
    source: Source,
    kind: Option<DiscKind>,
    size: Option<u64>,
    iso: Option<IsoRecord>,
    css: Css,
}

#[derive(Default)]
struct Out {
    dirs: HashMap<(String, String), DirRecord>,
    isos: HashMap<(String, String), IsoRecord>,
    found: Vec<Found>,
    stats: ScanStats,
}

struct Queue {
    jobs: Vec<Job>,
    active: usize,
    queued_total: usize,
}

/// Walk the libraries. With full = false, directories whose mtime matches the
/// index are not re-read. Returns the new catalog contents and index, plus
/// the .iso files still to probe.
pub fn scan(roots: &[LibraryRoot], prev: &Index, full: bool, threads: usize)
            -> (Vec<Disc>, Index, Vec<ToProbe>, ScanStats) {
    let start = Instant::now();
    let root_keys: Vec<String> = roots.iter().map(|r| r.path.to_string_lossy().into_owned()).collect();
    let queue = Mutex::new(Queue {
        jobs: roots.iter().enumerate()
            .map(|(i, r)| Job { lib: i, rel: String::new(), abs: r.path.clone(), depth: 0 })
            .collect(),
        active: 0,
        queued_total: roots.len(),
    });
    let cv = Condvar::new();
    let out = Mutex::new(Out::default());

    std::thread::scope(|s| {
        for _ in 0..threads.max(1) {
            s.spawn(|| worker(&queue, &cv, &out, prev, &root_keys, full));
        }
    });

    let mut out = out.into_inner().unwrap();
    let mut idx = Index { dirs: out.dirs, isos: out.isos, added: HashMap::new() };
    let mut to_probe = Vec::new();
    let mut discs = Vec::with_capacity(out.found.len());
    let mut seen_ids = HashSet::new();
    let now = now_secs();
    for f in out.found.drain(..) {
        let id = disc_id(&root_keys[f.lib], &f.rel, &mut seen_ids);
        let added = prev.added.get(&id).copied().unwrap_or(now);
        idx.added.insert(id.clone(), added);
        let probe = match (f.source, f.iso) {
            (Source::Iso, Some(iso)) => !iso.probed,
            // Disc folders are recognised while scanning; only the encryption
            // check is left for later.
            (Source::Folder, _) => matches!(f.kind, Some(DiscKind::DvdVideo | DiscKind::Bluray | DiscKind::HdDvd)) && f.css == Css::Unchecked,
            _ => false,
        };
        if probe {
            to_probe.push(ToProbe { lib: f.lib, rel: f.rel.clone(), source: f.source });
        }
        discs.push(Disc {
            id,
            library: f.lib,
            title: make_title(&f.rel, &roots[f.lib].path, f.source),
            rel_path: f.rel,
            source: f.source,
            kind: f.kind,
            size: f.size,
            encrypted: f.css == Css::Encrypted,
            added,
            set: None,
        });
    }
    out.stats.full = full;
    out.stats.discs = discs.len();
    out.stats.isos_to_probe = to_probe.len();
    out.stats.duration = start.elapsed();
    let stats = out.stats.clone();
    (discs, idx, to_probe, stats)
}

fn worker(queue: &Mutex<Queue>, cv: &Condvar, out: &Mutex<Out>, prev: &Index,
          root_keys: &[String], full: bool) {
    loop {
        let job = {
            let mut q = queue.lock().unwrap();
            loop {
                if let Some(j) = q.jobs.pop() {
                    q.active += 1;
                    break Some(j);
                }
                if q.active == 0 {
                    break None;
                }
                q = cv.wait(q).unwrap();
            }
        };
        let Some(job) = job else {
            cv.notify_all();
            return;
        };
        let children = process(&job, out, prev, root_keys, full);
        let mut q = queue.lock().unwrap();
        for c in children {
            if q.queued_total < MAX_DIRS {
                q.queued_total += 1;
                q.jobs.push(c);
            }
        }
        q.active -= 1;
        drop(q);
        cv.notify_all();
    }
}

fn process(job: &Job, out: &Mutex<Out>, prev: &Index, root_keys: &[String], full: bool) -> Vec<Job> {
    let Ok(meta) = fs::symlink_metadata(&job.abs) else { return Vec::new() };
    if !is_plain_dir(&meta) {
        return Vec::new();
    }
    let key = (root_keys[job.lib].clone(), job.rel.clone());
    let mtime = mtime_ns(&meta);
    let mut skipped = 0;
    let (rec, cached) = match prev.dirs.get(&key) {
        Some(r) if !full && r.mtime == mtime && mtime != 0 => (r.clone(), true),
        _ => match list_dir(&job.abs, &mut skipped) {
            Ok(mut r) => {
                // A folder changed in the last few seconds may change again
                // within the same timestamp tick (FAT/exFAT and some network
                // shares have coarse times), so it isn't trusted from cache:
                // recording 0 makes the next scan read it again.
                r.mtime = if recently(mtime) { 0 } else { mtime };
                (r, false)
            }
            Err(_) => return Vec::new(),
        },
    };

    let mut found = Vec::new();
    let mut isos = Vec::new();
    // Every film is in a folder of its own: a disc image, or a disc's
    // folders, lying loose in the library folder itself don't count.
    let loose = job.rel.is_empty();
    if let Some(kind) = rec.disc.filter(|_| !loose) {
        found.push(Found { lib: job.lib, rel: job.rel.clone(), source: Source::Folder,
                           kind: Some(kind), size: None, iso: None, css: rec.css });
    }
    for name in rec.isos.iter().filter(|_| !loose) {
        let rel = join_rel(&job.rel, name);
        let Some((size, mt)) = image_stamp(&job.abs.join(name)) else { continue };
        let ikey = (key.0.clone(), rel.clone());
        let rec = match prev.isos.get(&ikey) {
            Some(r) if !full && r.size == size && r.mtime == mt => *r,
            _ => IsoRecord { size, mtime: if recently(mt) { 0 } else { mt }, probed: false, kind: None,
                             css: Css::Unchecked },
        };
        found.push(Found { lib: job.lib, rel: rel.clone(), source: Source::Iso,
                           kind: rec.kind, size: Some(size), iso: Some(rec), css: rec.css });
        isos.push((ikey, rec));
    }
    let children: Vec<Job> = if job.depth < MAX_DEPTH {
        rec.subdirs.iter().map(|n| Job {
            lib: job.lib,
            rel: join_rel(&job.rel, n),
            abs: job.abs.join(n),
            depth: job.depth + 1,
        }).collect()
    } else {
        Vec::new()
    };

    let mut o = out.lock().unwrap();
    if cached {
        o.stats.dirs_cached += 1;
    } else {
        o.stats.dirs_read += 1;
    }
    o.stats.skipped += skipped;
    o.found.extend(found);
    o.isos.extend(isos);
    o.dirs.insert(key, rec);
    children
}

fn join_rel(parent: &str, name: &str) -> String {
    if parent.is_empty() { name.to_string() } else { format!("{parent}/{name}") }
}

/// Disc ids are hex; anything else never names a file.
pub fn is_disc_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.bytes().all(|b| b.is_ascii_hexdigit())
}

/// Stable, opaque id: a hash of the library root and the relative path.
/// Clients can keep it across rescans and restarts.
fn disc_id(root: &str, rel: &str, seen: &mut HashSet<String>) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in root.bytes().chain([0u8]).chain(rel.bytes()) {
        h = (h ^ b as u64).wrapping_mul(0x100000001b3);
    }
    loop {
        let id = format!("{h:016x}");
        if seen.insert(id.clone()) {
            return id;
        }
        h = h.wrapping_add(1); // astronomically rare collision
    }
}

/// A readable title: the film's or show's folder, the first one inside the
/// library (see sets.rs for the layout). Proper metadata comes later.
fn make_title(rel: &str, root: &Path, _source: Source) -> String {
    let base = rel.split('/').find(|s| !s.is_empty()).map(str::to_string)
        .unwrap_or_else(|| root.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
    let base = if sets::is_image_name(&base) { base[..base.len() - 4].to_string() } else { base };
    let t = if !base.contains(' ') { base.replace(['.', '_'], " ") } else { base };
    let t = t.split_whitespace().collect::<Vec<_>>().join(" ");
    if t.is_empty() { "Untitled disc".to_string() } else { t }
}

// ---- Library: catalog + background work ------------------------------------

pub struct Library {
    roots: std::sync::RwLock<Arc<Vec<LibraryRoot>>>,
    /// Bumped whenever the library folders change: a scan that started
    /// before then runs again rather than publishing the old folders.
    generation: std::sync::atomic::AtomicU64,
    libraries_path: PathBuf,
    index_path: PathBuf,
    /// Cached disc structures (structure.rs), one small file per disc.
    structure_dir: PathBuf,
    /// The 4K Ultra HD discs, by id: known once their structure is read.
    uhd: Mutex<HashSet<String>>,
    threads: usize,
    state: Mutex<State>,
    catalog: std::sync::RwLock<Arc<Catalog>>,
    /// The artwork found beside the discs (localart.rs), from the last scan.
    local_art: std::sync::RwLock<Arc<crate::localart::LocalArt>>,
    /// Bumped each time a new catalog is published, so clients can tell
    /// when the list of discs has changed.
    version: std::sync::atomic::AtomicU64,
    /// Discs still waiting in the background pass that reads structures.
    structures_left: std::sync::atomic::AtomicUsize,
    scan_lock: Mutex<()>,
    /// Where scans report what they find (events.rs), once the server has one.
    events: std::sync::OnceLock<Arc<crate::events::EventLog>>,
    /// Problems already reported, so a scan every 15 minutes doesn't repeat
    /// them; a problem that goes away is forgotten and reported again if it
    /// comes back.
    reported: Mutex<std::collections::HashSet<String>>,
}

#[derive(Default)]
struct State {
    index: Index,
    scanning: bool,
    probing: usize,
    last: Option<ScanStats>,
}

pub struct Status {
    pub scanning: bool,
    pub probing: usize,
    pub structures_left: usize,
    pub version: u64,
    pub last: Option<ScanStats>,
}

impl Library {
    /// The library folders are saved in the data folder; [initial] is used
    /// only when nothing is saved there yet.
    pub fn new(initial: Vec<LibraryRoot>, data_dir: &Path, threads: usize) -> Arc<Library> {
        let index_path = data_dir.join("library.idx");
        let index = Index::load(&index_path);
        let libraries_path = data_dir.join("libraries.txt");
        let roots = match load_roots(&libraries_path) {
            Some(r) => r,
            None => {
                let _ = save_roots(&libraries_path, &initial);
                initial
            }
        };
        let lib = Arc::new(Library {
            roots: std::sync::RwLock::new(Arc::new(roots)),
            generation: std::sync::atomic::AtomicU64::new(0),
            libraries_path,
            index_path,
            structure_dir: data_dir.join("structure"),
            uhd: Mutex::new(HashSet::new()),
            threads,
            state: Mutex::new(State { index, ..Default::default() }),
            catalog: std::sync::RwLock::new(Arc::new(Catalog::default())),
            local_art: Default::default(),
            version: std::sync::atomic::AtomicU64::new(1),
            structures_left: std::sync::atomic::AtomicUsize::new(0),
            scan_lock: Mutex::new(()),
            events: std::sync::OnceLock::new(),
            reported: Mutex::new(std::collections::HashSet::new()),
        });
        lib.publish_from_index();
        lib
    }

    pub fn catalog(&self) -> Arc<Catalog> {
        self.catalog.read().unwrap().clone()
    }

    pub fn local_art(&self) -> Arc<crate::localart::LocalArt> {
        self.local_art.read().unwrap().clone()
    }

    /// Report scans and problems to [log] from now on.
    pub fn set_events(&self, log: Arc<crate::events::EventLog>) {
        let _ = self.events.set(log);
    }

    fn note(&self, level: crate::events::Level, category: &str, message: &str, disc: Option<&str>) {
        if let Some(log) = self.events.get() {
            log.log(level, category, message, None, disc);
        }
    }

    /// Report a problem once, until [still] says it's gone.
    fn problem(&self, key: String, still: bool, message: &str, disc: Option<&str>) {
        let mut r = self.reported.lock().unwrap();
        if !still {
            r.remove(&key);
        } else if r.insert(key) {
            drop(r);
            if self.events.get().is_some_and(|log| !log.seen_recently(message)) {
                self.note(crate::events::Level::Warning, if disc.is_some() { "disc" } else { "scan" }, message, disc);
            }
        }
    }

    /// Make [c] the catalog every request sees from now on.
    fn publish(&self, c: Catalog) {
        *self.catalog.write().unwrap() = Arc::new(c);
        self.version.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    }

    /// The library folders now.
    pub fn roots(&self) -> Arc<Vec<LibraryRoot>> {
        self.roots.read().unwrap().clone()
    }

    /// Replace the library folders (checked by the caller), save them, show
    /// what the index already knows of them at once, then scan.
    pub fn set_roots(self: &Arc<Self>, roots: Vec<LibraryRoot>) -> std::io::Result<()> {
        save_roots(&self.libraries_path, &roots)?;
        *self.roots.write().unwrap() = Arc::new(roots);
        self.generation.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        self.publish_from_index();
        // If a scan is running, it sees the new generation and runs again.
        self.start_scan(false);
        Ok(())
    }

    /// Remove library [i] and forget everything worked out about its discs:
    /// their scan records, encryption checks and cached structures. Nothing
    /// in the folder itself is touched. Returns the ids of the discs it had,
    /// so the caller can drop their film information and watched marks too.
    pub fn remove_root(self: &Arc<Self>, i: usize) -> std::io::Result<Vec<String>> {
        let mut roots = (*self.roots()).clone();
        if i >= roots.len() {
            return Err(std::io::ErrorKind::NotFound.into());
        }
        let gone = roots.remove(i);
        let key = gone.path.to_string_lossy().into_owned();
        // Matched by folder, not by number: the catalog may still be from
        // before an earlier change to the list.
        let cat = self.catalog();
        let ids: Vec<String> = cat.discs.iter()
            .filter(|d| cat.roots.get(d.library).is_some_and(|r| r.path == gone.path))
            .map(|d| d.id.clone())
            .collect();
        save_roots(&self.libraries_path, &roots)?;
        *self.roots.write().unwrap() = Arc::new(roots);
        self.generation.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        {
            let mut s = self.state.lock().unwrap();
            s.index.dirs.retain(|(root, _), _| *root != key);
            s.index.isos.retain(|(root, _), _| *root != key);
            for id in &ids {
                s.index.added.remove(id);
            }
            let _ = s.index.save(&self.index_path);
        }
        for id in &ids {
            if is_disc_id(id) {
                let _ = fs::remove_file(self.structure_dir.join(format!("{id}.json")));
            }
        }
        self.publish_from_index();
        self.start_scan(false);
        Ok(ids)
    }

    pub fn status(&self) -> Status {
        let s = self.state.lock().unwrap();
        Status {
            scanning: s.scanning,
            probing: s.probing,
            structures_left: self.structures_left.load(std::sync::atomic::Ordering::SeqCst),
            version: self.version.load(std::sync::atomic::Ordering::SeqCst),
            last: s.last.clone(),
        }
    }

    // Serve the last known library right away, before any scan has run: the
    // cached index has everything needed, without touching the disk.
    fn publish_from_index(&self) {
        let roots = self.roots();
        let s = self.state.lock().unwrap();
        let (discs, _, _, _) = scan_from_index_only(&roots, &s.index);
        drop(s);
        self.publish(Catalog::new(discs, roots));
    }

    /// Start a scan in the background. Returns false if one is running.
    pub fn start_scan(self: &Arc<Self>, full: bool) -> bool {
        {
            let mut s = self.state.lock().unwrap();
            if s.scanning {
                return false;
            }
            s.scanning = true;
        }
        let me = self.clone();
        std::thread::spawn(move || me.run_scan(full));
        true
    }

    /// Run a scan on this thread (used by start_scan and the benchmark).
    pub fn run_scan(self: &Arc<Self>, full: bool) -> ScanStats {
        use std::sync::atomic::Ordering;
        let _only_one = self.scan_lock.lock().unwrap();
        self.state.lock().unwrap().scanning = true;
        let before: std::collections::HashSet<String> = self.catalog().discs.iter().map(|d| d.id.clone()).collect();
        let stats = loop {
            let generation = self.generation.load(Ordering::SeqCst);
            let roots = self.roots();
            for r in roots.iter() {
                self.problem(
                    format!("root:{}", r.path.display()),
                    !r.path.is_dir(),
                    &format!("The folder of library \"{}\" can't be found: {}", r.name, r.path.display()),
                    None,
                );
            }
            let prev = self.state.lock().unwrap().index.clone();
            let (discs, index, to_probe, stats) = scan(&roots, &prev, full, self.threads);
            let current = self.generation.load(Ordering::SeqCst) == generation;
            if current {
                self.publish(Catalog::new(discs, roots.clone()));
            }
            {
                let mut s = self.state.lock().unwrap();
                s.index = index;
                s.probing = to_probe.len();
                let _ = s.index.save(&self.index_path);
            }
            // The listing is already published; identifying new .iso files
            // runs after it, still holding scan_lock so a second scan can't
            // overwrite the probe results with stale records.
            if !to_probe.is_empty() {
                self.probe_isos(to_probe, &roots);
            }
            if current && self.generation.load(Ordering::SeqCst) == generation {
                let art = crate::localart::find(&self.catalog());
                let changed = art != **self.local_art.read().unwrap();
                if changed {
                    *self.local_art.write().unwrap() = Arc::new(art);
                    self.version.fetch_add(1, Ordering::SeqCst);
                }
                break stats;
            }
            // The library folders changed meanwhile: scan what they are now.
        };
        {
            let mut s = self.state.lock().unwrap();
            s.scanning = false;
            s.last = Some(stats.clone());
        }
        // Report what changed (a scan that found nothing new stays quiet).
        {
            let cat = self.catalog();
            let after: std::collections::HashSet<&str> = cat.discs.iter().map(|d| d.id.as_str()).collect();
            let added = after.iter().filter(|id| !before.contains(**id)).count();
            let gone = before.iter().filter(|id| !after.contains(id.as_str())).count();
            if added > 0 || gone > 0 || full {
                let mut what = vec![format!("{} discs", cat.discs.len())];
                if added > 0 {
                    what.push(format!("{added} new"));
                }
                if gone > 0 {
                    what.push(format!("{gone} gone"));
                }
                self.note(
                    crate::events::Level::Success,
                    "scan",
                    &format!("{} finished in {:.1} s: {}", if full { "Full rescan" } else { "Scan" },
                        stats.duration.as_secs_f64(), what.join(", ")),
                    None,
                );
            }
            for d in &cat.discs {
                self.problem(
                    format!("css:{}", d.id),
                    d.encrypted,
                    &format!("\"{}\" is copy-protected ({}) and can't be played until it's ripped without the protection", d.title,
                        if matches!(d.kind, Some(DiscKind::Bluray | DiscKind::HdDvd)) { "AACS" } else { "CSS" }),
                    Some(&d.id),
                );
            }
        }
        // Then read the structure of any disc that's new or changed, so it's
        // ready before anyone plays it.
        self.refresh_structures();
        stats
    }

    /// A disc's structure as JSON (see structure.rs): from the cache if the
    /// disc hasn't changed since, else read now and cached. None if the
    /// disc can't be read or isn't a DVD-Video or Blu-ray.
    pub fn structure(&self, cat: &Catalog, d: &Disc) -> Option<String> {
        let json = self.read_structure(cat, d)?;
        let uhd = json.contains("\"uhd\":true");
        let mut known = self.uhd.lock().unwrap();
        let changed = if uhd { known.insert(d.id.clone()) } else { known.remove(&d.id) };
        drop(known);
        if changed {
            // The shelf shows it: have the clients ask again.
            self.version.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
        Some(json)
    }

    /// Whether the disc is a 4K Ultra HD Blu-ray (false until it's been read).
    pub fn is_uhd(&self, id: &str) -> bool {
        self.uhd.lock().unwrap().contains(id)
    }

    fn read_structure(&self, cat: &Catalog, d: &Disc) -> Option<String> {
        if !matches!(d.kind, Some(DiscKind::DvdVideo | DiscKind::Bluray | DiscKind::VideoCd | DiscKind::HdDvd)) {
            return None;
        }
        let path = cat.path(d);
        let fp = structure_fingerprint(&path, d.source)?;
        let file = self.structure_dir.join(format!("{}.json", d.id));
        let header = format!("DBSTRUCT {} {fp}
", crate::structure::VERSION);
        if let Ok(s) = fs::read_to_string(&file) {
            if let Some(json) = s.strip_prefix(&header) {
                return Some(json.to_string());
            }
            // Only what's read from Blu-rays has changed since.
            let before = format!("DBSTRUCT {} {fp}\n", crate::structure::VERSION_BUT_BLURAY);
            if let Some(json) = s.strip_prefix(&before).filter(|_| d.kind != Some(DiscKind::Bluray)) {
                return Some(json.to_string());
            }
        }
        let json = if d.kind == Some(DiscKind::VideoCd) {
            crate::structure::read_vcd(&path).ok()?.to_json()
        } else if d.kind == Some(DiscKind::HdDvd) {
            crate::structure::read_hddvd(&path, d.source == Source::Iso).ok()?.to_json()
        } else {
            let disc = crate::discfs::open(&path, d.source == Source::Iso).ok()?;
            crate::structure::read(disc.as_ref()).ok()??.to_json()
        };
        let _ = fs::create_dir_all(&self.structure_dir);
        // Written whole, then renamed: a reader never sees half a file.
        let tmp = file.with_extension(format!("tmp{}", std::process::id()));
        if fs::write(&tmp, format!("{header}{json}")).is_ok() && fs::rename(&tmp, &file).is_err() {
            let _ = fs::remove_file(&tmp);
        }
        Some(json)
    }

    /// Read missing or stale structures in the background pass after a
    /// scan, and drop cache files of discs that are gone.
    fn refresh_structures(&self) {
        use std::sync::atomic::Ordering;
        let cat = self.catalog();
        self.structures_left.store(cat.discs.len(), Ordering::SeqCst);
        let work = Mutex::new(cat.discs.iter());
        std::thread::scope(|s| {
            for _ in 0..self.threads.clamp(1, 2) {
                s.spawn(|| loop {
                    let Some(d) = work.lock().unwrap().next() else { break };
                    let readable = self.structure(&cat, d).is_some()
                        || !matches!(d.kind, Some(DiscKind::DvdVideo | DiscKind::Bluray | DiscKind::VideoCd | DiscKind::HdDvd));
                    self.problem(
                        format!("structure:{}", d.id),
                        !readable,
                        &format!("Can't read the menus and titles of \"{}\" ({}). Its index file ({}) is missing or damaged, so the backup is probably incomplete",
                            d.title, d.rel_path,
                            match d.kind { Some(DiscKind::Bluray) => "BDMV/index.bdmv", Some(DiscKind::VideoCd) => "INFO.VCD", Some(DiscKind::HdDvd) => "ADV_OBJ/VPLST000.XPL", _ => "VIDEO_TS.IFO" }),
                        Some(&d.id),
                    );
                    self.structures_left.fetch_sub(1, Ordering::SeqCst);
                });
            }
        });
        self.structures_left.store(0, Ordering::SeqCst);
        if let Ok(rd) = fs::read_dir(&self.structure_dir) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                let id = name.split('.').next().unwrap_or("");
                if cat.get(id).is_none() {
                    let _ = fs::remove_file(e.path());
                }
            }
        }
    }

    // Phase two: identify new or changed .iso files and check DVD-Video discs
    // for encryption, a few at a time, then update the catalog.
    fn probe_isos(self: &Arc<Self>, todo: Vec<ToProbe>, roots: &Arc<Vec<LibraryRoot>>) {
        let root_keys: Vec<String> = roots.iter().map(|r| r.path.to_string_lossy().into_owned()).collect();
        let work = Mutex::new(todo.into_iter());
        let results = Mutex::new(Vec::new());
        std::thread::scope(|s| {
            for _ in 0..self.threads.clamp(1, 4) {
                s.spawn(|| loop {
                    let Some(t) = work.lock().unwrap().next() else { break };
                    let mut path = roots[t.lib].path.clone();
                    for p in t.rel.split('/').filter(|p| !p.is_empty()) {
                        path.push(p);
                    }
                    let probe = match t.source {
                        Source::Iso => match crate::isoprobe::probe(&path) {
                            Ok(p) => {
                                if p.kind.is_none() {
                                    let why = if !crate::vcd::is_cue_name(&t.rel) {
                                        "isn't a DVD, HD DVD or Blu-ray image"
                                    } else {
                                        "isn't a Video CD"
                                    };
                                    self.note(crate::events::Level::Warning, "disc",
                                        &format!("\"{}\" {why}, so it's left off the shelf", t.rel), None);
                                }
                                p
                            }
                            Err(e) => {
                                self.note(crate::events::Level::Error, "disc",
                                    &format!("Can't read the disc image \"{}\": {e}", t.rel), None);
                                Default::default()
                            }
                        },
                        Source::Folder => crate::isoprobe::Probe {
                            kind: None, // already known from the scan
                            encrypted: crate::css::check_folder(&path).ok().flatten().or_else(|| {
                                // Not a DVD: an HD DVD or Blu-ray folder.
                                if let Ok(d) = crate::hddvd::HdDvd::open(&path, false) {
                                    return d.encrypted().ok();
                                }
                                crate::aacs::check(crate::discfs::open(&path, false).ok()?.as_ref())
                            }),
                        },
                    };
                    results.lock().unwrap().push((t, probe));
                    self.state.lock().unwrap().probing -= 1;
                });
            }
        });
        let results = results.into_inner().unwrap();
        let mut s = self.state.lock().unwrap();
        for (t, p) in &results {
            let key = (root_keys[t.lib].clone(), t.rel.clone());
            match t.source {
                Source::Iso => {
                    if let Some(r) = s.index.isos.get_mut(&key) {
                        r.probed = true;
                        r.kind = p.kind;
                        r.css = Css::from_check(p.encrypted);
                    }
                }
                Source::Folder => {
                    if let Some(r) = s.index.dirs.get_mut(&key) {
                        r.css = Css::from_check(p.encrypted);
                    }
                }
            }
        }
        let _ = s.index.save(&self.index_path);
        drop(s);
        // Swap in a catalog with the results filled in (unless the library
        // folders changed meanwhile: the next scan picks the results up from
        // the index).
        let cat = self.catalog();
        if !Arc::ptr_eq(&cat.roots, roots) {
            return;
        }
        let mut discs = cat.discs.clone();
        let by_key: HashMap<(usize, &str), &(ToProbe, crate::isoprobe::Probe)> =
            results.iter().map(|r| ((r.0.lib, r.0.rel.as_str()), r)).collect();
        for d in &mut discs {
            if let Some((t, p)) = by_key.get(&(d.library, d.rel_path.as_str())) {
                if t.source == Source::Iso {
                    d.kind = p.kind;
                }
                d.encrypted = p.encrypted == Some(true);
            }
        }
        self.publish(Catalog::new(discs, cat.roots.clone()));
    }
}

/// A library's name: 1 to 40 characters, no control characters.
pub fn check_library_name(name: &str) -> Result<String, String> {
    let n = name.trim();
    if n.is_empty() || n.chars().count() > 40 || n.chars().any(char::is_control) {
        return Err("a library name is 1 to 40 characters".into());
    }
    Ok(n.to_string())
}

/// The saved library folders: "name<TAB>path" lines. None if there is no
/// file yet.
fn load_roots(path: &Path) -> Option<Vec<LibraryRoot>> {
    let text = fs::read_to_string(path).ok()?;
    let dec = |s: &str| s.replace("%09", "\t").replace("%0A", "\n").replace("%0D", "\r").replace("%25", "%");
    // name, folder, then kind (lists from before kinds hold movie libraries).
    Some(text.lines().filter_map(|l| {
        let mut f = l.split('\t');
        let (n, p) = (f.next()?, f.next()?);
        let kind = f.next().and_then(LibraryKind::parse).unwrap_or_default();
        Some(LibraryRoot { name: dec(n), path: PathBuf::from(dec(p)), kind })
    }).collect())
}

fn save_roots(path: &Path, roots: &[LibraryRoot]) -> std::io::Result<()> {
    let enc = |s: &str| s.replace('%', "%25").replace('\t', "%09").replace('\n', "%0A").replace('\r', "%0D");
    let text: Vec<String> = roots.iter()
        .map(|r| format!("{}\t{}\t{}", enc(&r.name), enc(&r.path.to_string_lossy()), r.kind.name())).collect();
    if let Some(d) = path.parent() {
        fs::create_dir_all(d)?;
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    fs::write(&tmp, text.join("\n"))?;
    fs::rename(&tmp, path)
}

/// Changes whenever the disc's tables could have: an image's size and
/// modification time, or for a folder the VIDEO_TS / BDMV entries' names,
/// sizes and times (one level down, which covers BDMV/PLAYLIST being
/// rewritten). Links are ignored, as everywhere else.
fn structure_fingerprint(path: &Path, source: Source) -> Option<String> {
    let stamp = |m: &Metadata| {
        let t = m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).unwrap_or_default();
        (m.len(), t.as_nanos())
    };
    if crate::vcd::is_cue_name(&path.to_string_lossy()) && source == Source::Iso {
        let (len, t) = image_stamp(path)?;
        return Some(format!("{len:x}-{t:x}"));
    }
    if source == Source::Iso {
        let (len, t) = stamp(&fs::metadata(path).ok()?);
        return Some(format!("{len:x}-{t:x}"));
    }
    let mut h: u64 = 0xcbf29ce484222325;
    let mut mix = |bytes: &[u8]| {
        for b in bytes {
            h = (h ^ *b as u64).wrapping_mul(0x100000001b3);
        }
    };
    let mut any = false;
    for top in fs::read_dir(path).ok()?.flatten() {
        let name = top.file_name().to_string_lossy().to_ascii_uppercase();
        if !matches!(name.as_str(), "VIDEO_TS" | "BDMV" | "HVDVD_TS" | "ADV_OBJ") || !top.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        any = true;
        let mut entries: Vec<(String, u64, u128)> = fs::read_dir(top.path()).ok()?.flatten().take(4096)
            .filter(|e| e.file_type().is_ok_and(|t| t.is_dir() || t.is_file()))
            .filter_map(|e| { let (l, t) = stamp(&e.metadata().ok()?); Some((e.file_name().to_string_lossy().into_owned(), l, t)) })
            .collect();
        entries.sort();
        mix(name.as_bytes());
        for (n, l, t) in entries {
            mix(n.as_bytes());
            mix(&l.to_le_bytes());
            mix(&t.to_le_bytes());
        }
    }
    if !any && crate::vdisc::is_flat_dvd(path) {
        any = true;
        let mut entries: Vec<(String, u64, u128)> = fs::read_dir(path).ok()?.flatten().take(4096)
            .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
            .filter_map(|e| {
                let n = e.file_name().to_str()?.to_ascii_uppercase();
                if !crate::vdisc::is_dvd_video_file(&n) { return None; }
                let (l, t) = stamp(&e.metadata().ok()?);
                Some((n, l, t))
            })
            .collect();
        entries.sort();
        mix(b"VIDEO_TS");
        for (n, l, t) in entries {
            mix(n.as_bytes());
            mix(&l.to_le_bytes());
            mix(&t.to_le_bytes());
        }
    }
    any.then(|| format!("{h:016x}"))
}

/// Rebuild the disc list from the index alone (no filesystem access).
fn scan_from_index_only(roots: &[LibraryRoot], idx: &Index)
                        -> (Vec<Disc>, Index, Vec<ToProbe>, ScanStats) {
    let mut discs = Vec::new();
    let mut seen = HashSet::new();
    for (lib, root) in roots.iter().enumerate() {
        let rk = root.path.to_string_lossy().into_owned();
        // Walk the cached tree from the root, as a scan would.
        let mut stack = vec![String::new()];
        while let Some(rel) = stack.pop() {
            let Some(d) = idx.dirs.get(&(rk.clone(), rel.clone())) else { continue };
            for s in &d.subdirs {
                stack.push(join_rel(&rel, s));
            }
            if rel.is_empty() {
                continue; // loose in the library folder: not a disc (see process)
            }
            if let Some(kind) = d.disc {
                let id = disc_id(&rk, &rel, &mut seen);
                discs.push(Disc { added: idx.added.get(&id).copied().unwrap_or(0), id, library: lib,
                                  title: make_title(&rel, &root.path, Source::Folder), rel_path: rel.clone(),
                                  source: Source::Folder, kind: Some(kind), size: None,
                                  encrypted: d.css == Css::Encrypted, set: None });
            }
            for iso in &d.isos {
                let r = join_rel(&rel, iso);
                let Some(i) = idx.isos.get(&(rk.clone(), r.clone())) else { continue };
                let id = disc_id(&rk, &r, &mut seen);
                discs.push(Disc { added: idx.added.get(&id).copied().unwrap_or(0), id, library: lib,
                                  title: make_title(&r, &root.path, Source::Iso), rel_path: r,
                                  source: Source::Iso, kind: i.kind, size: Some(i.size),
                                  encrypted: i.css == Css::Encrypted, set: None });
            }
        }
    }
    (discs, Index::default(), Vec::new(), ScanStats::default())
}

#[cfg(test)]
mod tests {

    #[test]
    fn library_list_round_trip() {
        let d = std::env::temp_dir().join(format!("beamdisc-roots-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let f = d.join("libraries.txt");
        assert!(load_roots(&f).is_none());
        let roots = vec![
            LibraryRoot { name: "Films\tand %".into(), path: PathBuf::from(r"D:\Discs\Films"), kind: LibraryKind::Movies },
            LibraryRoot { name: "Anime".into(), path: PathBuf::from("/srv/discs/anime"), kind: LibraryKind::Tv },
        ];
        save_roots(&f, &roots).unwrap();
        let back = load_roots(&f).unwrap();
        assert_eq!(back.len(), 2);
        assert_eq!(back[0].name, "Films\tand %");
        assert_eq!(back[0].path, PathBuf::from(r"D:\Discs\Films"));
        assert_eq!(back[1].path, PathBuf::from("/srv/discs/anime"));
        assert_eq!((back[0].kind, back[1].kind), (LibraryKind::Movies, LibraryKind::Tv));
        // A list saved before libraries had kinds: movie libraries.
        fs::write(&f, "Old\tD:\\Old").unwrap();
        assert_eq!(load_roots(&f).unwrap()[0].kind, LibraryKind::Movies);
        save_roots(&f, &[]).unwrap();
        assert_eq!(load_roots(&f).unwrap().len(), 0);
        assert!(check_library_name("  Kids  ").unwrap() == "Kids");
        assert!(check_library_name("").is_err() && check_library_name("a\nb").is_err());
        let _ = fs::remove_dir_all(&d);
    }

    use super::*;

    #[test]
    fn titles() {
        let r = Path::new("/lib");
        assert_eq!(make_title("The.Long.Summer.1965", r, Source::Folder), "The Long Summer 1965");
        assert_eq!(make_title("Some Film (2001)/SOME_FILM.iso", r, Source::Iso), "Some Film (2001)");
        assert_eq!(make_title("Some Show/Season 1/Disc_1.iso", r, Source::Iso), "Some Show");
        assert_eq!(make_title("Some Film (1999)/Disc 2", r, Source::Folder), "Some Film (1999)");
        assert_eq!(make_title("", Path::new("/x/My_Disc"), Source::Folder), "My Disc");
    }

    #[test]
    fn later_discs_beside_the_first() {
        let dir = std::env::temp_dir().join(format!("beamdisc-beside-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        for d in ["VIDEO_TS", "Disc 2", "Disc 3", "Extras", "JACKET_P"] {
            fs::create_dir_all(dir.join(d)).unwrap();
        }
        let r = list_dir(&dir, &mut 0).unwrap();
        assert_eq!(r.disc, Some(DiscKind::DvdVideo));
        assert_eq!(r.subdirs, ["Disc 2", "Disc 3"]);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn flat_dvd_folder_is_one_disc() {
        let dir = std::env::temp_dir().join(format!("beamdisc-libflat-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("Extras")).unwrap();
        fs::write(dir.join("VIDEO_TS.IFO"), b"x").unwrap();
        fs::write(dir.join("bonus.iso"), b"x").unwrap();
        let mut skipped = 0;
        let r = list_dir(&dir, &mut skipped).unwrap();
        assert_eq!(r.disc, Some(DiscKind::DvdVideo));
        assert!(r.subdirs.is_empty() && r.isos.is_empty());
        fs::remove_file(dir.join("VIDEO_TS.IFO")).unwrap();
        let r = list_dir(&dir, &mut skipped).unwrap();
        assert_eq!(r.disc, None);
        assert_eq!(r.subdirs, ["Extras"]);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn films_need_a_folder_of_their_own() {
        let d = std::env::temp_dir().join(format!("beamdisc-loose-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("Film (1985)")).unwrap();
        fs::create_dir_all(d.join("Other Film 1990").join("VIDEO_TS")).unwrap();
        fs::write(d.join("Loose.iso"), b"x").unwrap();
        fs::write(d.join("Film (1985)").join("FILM.iso"), b"x").unwrap();
        fs::write(d.join("Other Film 1990").join("VIDEO_TS").join("VIDEO_TS.IFO"), b"x").unwrap();
        let roots = vec![LibraryRoot { name: "L".into(), path: d.clone(), kind: LibraryKind::Movies }];
        let (discs, idx, _, _) = scan(&roots, &Index::default(), true, 2);
        let mut got: Vec<(String, String)> = discs.iter().map(|x| (x.rel_path.clone(), x.title.clone())).collect();
        got.sort();
        assert_eq!(got, [("Film (1985)/FILM.iso".to_string(), "Film (1985)".to_string()),
                         ("Other Film 1990".to_string(), "Other Film 1990".to_string())]);
        // The same from the saved index.
        let (again, _, _, _) = scan_from_index_only(&roots, &idx);
        assert_eq!(again.len(), 2);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn escaping_round_trips() {
        for s in ["plain", "tab\there", "nl\nx", "back\\slash", "unit\x1fsep", ""] {
            assert_eq!(unesc(&esc(s)).as_deref(), Some(s));
        }
        assert_eq!(split_list(&join_list(&["a\tb".into(), "c".into()])).unwrap(), vec!["a\tb", "c"]);
    }

    #[test]
    fn removing_a_library_forgets_its_discs() {
        let d = std::env::temp_dir().join(format!("beamdisc-remove-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        for lib in ["A", "B"] {
            fs::create_dir_all(d.join(lib).join("Film")).unwrap();
            fs::write(d.join(lib).join("Film").join("VIDEO_TS.IFO"), b"x").unwrap();
        }
        let data = d.join("data");
        fs::create_dir_all(&data).unwrap();
        let roots = vec![
            LibraryRoot { name: "A".into(), path: d.join("A"), kind: LibraryKind::Movies },
            LibraryRoot { name: "B".into(), path: d.join("B"), kind: LibraryKind::Movies },
        ];
        let lib = Library::new(roots, &data, 2);
        lib.run_scan(false);
        let cat = lib.catalog();
        assert_eq!(cat.discs.len(), 2);
        let a = cat.discs.iter().find(|x| cat.roots[x.library].name == "A").unwrap().id.clone();
        let b = cat.discs.iter().find(|x| cat.roots[x.library].name == "B").unwrap().id.clone();
        fs::create_dir_all(data.join("structure")).unwrap();
        for id in [&a, &b] {
            fs::write(data.join("structure").join(format!("{id}.json")), "{}").unwrap();
        }
        assert_eq!(lib.remove_root(0).unwrap(), vec![a.clone()]);
        lib.run_scan(false); // waits for the scan remove_root started
        assert!(!data.join("structure").join(format!("{a}.json")).exists());
        let key = d.join("A").to_string_lossy().into_owned();
        {
            let s = lib.state.lock().unwrap();
            assert!(s.index.dirs.keys().all(|(r, _)| *r != key));
            assert!(!s.index.added.contains_key(&a) && s.index.added.contains_key(&b));
        }
        let cat = lib.catalog();
        assert_eq!(cat.discs.len(), 1);
        assert_eq!(cat.discs[0].id, b);
        assert!(lib.remove_root(5).is_err());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn ids_are_stable_and_distinct() {
        let mut seen = HashSet::new();
        let a = disc_id("/lib", "A", &mut seen);
        let b = disc_id("/lib", "B", &mut seen);
        assert_ne!(a, b);
        assert_eq!(a, disc_id("/lib", "A", &mut HashSet::new()));
    }
}
