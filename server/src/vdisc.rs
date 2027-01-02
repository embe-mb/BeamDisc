//! Virtual disc images: present a disc folder (VIDEO_TS, AUDIO_TS or BDMV)
//! as a UDF image, so clients can treat folders and .iso files the same way.
//!
//! The filesystem metadata (volume descriptors, file entries, directories)
//! is built once in memory. File contents are read from the original files
//! on demand, so nothing is copied.
//!
//! Safety rules:
//!  - Only the disc's own directories are included (VIDEO_TS/AUDIO_TS for
//!    DVD, BDMV/CERTIFICATE for Blu-ray). Nothing else next to them.
//!  - Symlinks, junctions and anything that isn't a plain file or directory
//!    are skipped, so the image can't reach outside the disc folder.
//!  - Names must be plain ASCII from a small character set; directories are
//!    limited in depth and the image in file count and size.
//!  - A file whose size or modification time changed since the scan is not
//!    served (the image would no longer match its metadata).

use std::collections::HashSet;
use std::fs::{self, File, Metadata};
use std::io;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use crate::udf::*;

const B: u64 = BLOCK as u64;
/// First sector of the partition. The anchor (AVDP) sits at sector 256.
const PART_START: u64 = 257;
/// Same limit as the client (mpv disc_io): 128 GiB.
pub const MAX_IMAGE_SIZE: u64 = 1 << 37;
const MAX_ENTRIES: usize = 20_000;
const MAX_DEPTH: usize = 8;
/// Longest extent a short_ad can describe, rounded down to a block.
const MAX_EXTENT: u64 = (1 << 30) - B;
/// File entries are one block: 176 bytes of header, then 8 bytes per extent.
const MAX_EXTENTS: usize = (BLOCK - 176) / 8;
/// UDF unique ids 1..15 are reserved; the root is 0.
const FIRST_UNIQUE_ID: u64 = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DiscKind {
    DvdVideo,
    DvdAudio,
    Bluray,
    /// A Video CD, only ever from a BIN/CUE copy (vcd.rs).
    VideoCd,
    /// An HD DVD (hddvd.rs).
    HdDvd,
}

#[derive(Debug)]
pub enum Error {
    Io(io::Error),
    NotADisc,
    TooLarge,
    TooManyEntries,
    BadName(String),
    NameCollision(String),
    FileTooFragmented(String),
}

impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        Error::Io(e)
    }
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Io(e) => write!(f, "I/O error: {e}"),
            Error::NotADisc => write!(f, "no VIDEO_TS, AUDIO_TS or BDMV folder found"),
            Error::TooLarge => write!(f, "disc is larger than 128 GiB"),
            Error::TooManyEntries => write!(f, "disc folder has too many files"),
            Error::BadName(n) => write!(f, "unsupported file name: {n:?}"),
            Error::NameCollision(n) => write!(f, "two files differ only in case: {n:?}"),
            Error::FileTooFragmented(n) => write!(f, "file too large for one entry: {n:?}"),
        }
    }
}

impl std::error::Error for Error {}

enum Node {
    Dir { name: String, children: Vec<Node>, mtime: SystemTime },
    File { name: String, path: PathBuf, size: u64, mtime: SystemTime },
}

impl Node {
    fn name(&self) -> &str {
        match self {
            Node::Dir { name, .. } | Node::File { name, .. } => name,
        }
    }
}

/// One file's data in the image.
struct Extent {
    start: u64, // byte offset in the image
    len: u64,
    path: PathBuf,
    mtime: SystemTime,
}

pub struct VirtualImage {
    pub kind: DiscKind,
    pub label: String,
    size: u64,
    meta: Vec<u8>,      // sectors [0, meta.len() / 2048)
    tail: Vec<u8>,      // the last sector (second anchor)
    extents: Vec<Extent>, // sorted by start, non-overlapping
}

impl VirtualImage {
    pub fn size(&self) -> u64 {
        self.size
    }

    /// Build the image for a disc folder: either the folder that contains
    /// VIDEO_TS/AUDIO_TS/BDMV, one of those folders itself, or a "flat" DVD
    /// folder (see is_flat_dvd), whose files become the image's VIDEO_TS.
    pub fn from_folder(path: &Path) -> Result<VirtualImage, Error> {
        let mut root = path.to_path_buf();
        if let Some(n) = root.file_name().and_then(|n| n.to_str()) {
            let upper = n.to_ascii_uppercase();
            if upper == "VIDEO_TS" || upper == "AUDIO_TS" || upper == "BDMV" {
                root = root.parent().ok_or(Error::NotADisc)?.to_path_buf();
            }
        }
        let meta = fs::symlink_metadata(&root)?;
        if !is_plain_dir(&meta) {
            return Err(Error::NotADisc);
        }

        let top = find_top_dirs(&root)?;
        let kind = if top.iter().any(|(n, _)| n == "BDMV") {
            DiscKind::Bluray
        } else if top.iter().any(|(n, _)| n == "AUDIO_TS") && has_audio_ts_ifo(&top) {
            DiscKind::DvdAudio
        } else if top.iter().any(|(n, _)| n == "VIDEO_TS") {
            DiscKind::DvdVideo
        } else if is_flat_dvd(&root) {
            DiscKind::DvdVideo
        } else {
            return Err(Error::NotADisc);
        };
        let flat = kind == DiscKind::DvdVideo && !top.iter().any(|(n, _)| n == "VIDEO_TS");
        let wanted: &[&str] = match kind {
            DiscKind::Bluray => &["BDMV", "CERTIFICATE"],
            _ => &["VIDEO_TS", "AUDIO_TS"],
        };

        let mut count = 0usize;
        let mut children = Vec::new();
        for (canon, p) in &top {
            if wanted.contains(&canon.as_str()) {
                children.push(scan_dir(p, canon.clone(), kind, 1, &mut count)?);
            }
        }
        if flat {
            children.push(scan_flat_video_ts(&root, &mut count)?);
        }
        sort_children(&mut children);
        let tree = Node::Dir { name: String::new(), children, mtime: meta.modified()? };

        let label = make_label(&root);
        build(kind, label, tree, count)
    }

    /// Read up to buf.len() bytes at offset. Returns the number of bytes
    /// read: fewer only at the end of the image.
    pub fn read_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<usize> {
        if offset >= self.size {
            return Ok(0);
        }
        let want = (buf.len() as u64).min(self.size - offset) as usize;
        let mut done = 0usize;
        while done < want {
            let pos = offset + done as u64;
            let rest = &mut buf[done..want];
            let n = self.read_piece(pos, rest)?;
            if n == 0 {
                return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "image read stalled"));
            }
            done += n;
        }
        Ok(done)
    }

    // Fill as much of out as one region (metadata, a file, padding, tail)
    // provides, starting at pos < size.
    fn read_piece(&self, pos: u64, out: &mut [u8]) -> io::Result<usize> {
        let meta_len = self.meta.len() as u64;
        if pos < meta_len {
            let n = out.len().min((meta_len - pos) as usize);
            out[..n].copy_from_slice(&self.meta[pos as usize..pos as usize + n]);
            return Ok(n);
        }
        let tail_start = self.size - B;
        if pos >= tail_start {
            let o = (pos - tail_start) as usize;
            let n = out.len().min(BLOCK - o);
            out[..n].copy_from_slice(&self.tail[o..o + n]);
            return Ok(n);
        }
        // The last extent starting at or before pos.
        let i = self.extents.partition_point(|e| e.start <= pos);
        if i > 0 {
            let e = &self.extents[i - 1];
            if pos < e.start + e.len {
                let n = out.len().min((e.start + e.len - pos) as usize);
                read_file_at(e, pos - e.start, &mut out[..n])?;
                return Ok(n);
            }
        }
        // Padding between files: zeros up to the next extent or the tail.
        let next = self.extents.get(i).map(|e| e.start).unwrap_or(tail_start);
        let n = out.len().min((next.min(tail_start) - pos) as usize);
        out[..n].fill(0);
        Ok(n)
    }
}

fn read_file_at(e: &Extent, off: u64, out: &mut [u8]) -> io::Result<()> {
    let f = File::open(&e.path)?;
    let m = f.metadata()?;
    // Never serve a file that no longer matches the image's metadata.
    if !m.is_file() || m.len() != e.len || m.modified()? != e.mtime {
        return Err(io::Error::new(io::ErrorKind::Other, "disc file changed since it was scanned"));
    }
    let mut done = 0;
    while done < out.len() {
        let n = pread(&f, &mut out[done..], off + done as u64)?;
        if n == 0 {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "disc file shrank"));
        }
        done += n;
    }
    Ok(())
}

#[cfg(unix)]
fn pread(f: &File, buf: &mut [u8], off: u64) -> io::Result<usize> {
    use std::os::unix::fs::FileExt;
    f.read_at(buf, off)
}

#[cfg(windows)]
fn pread(f: &File, buf: &mut [u8], off: u64) -> io::Result<usize> {
    use std::os::windows::fs::FileExt;
    f.seek_read(buf, off)
}

fn is_plain_dir(m: &Metadata) -> bool {
    m.is_dir() && !m.file_type().is_symlink() && !is_reparse_point(m)
}

fn is_plain_file(m: &Metadata) -> bool {
    m.is_file() && !m.file_type().is_symlink() && !is_reparse_point(m)
}

#[cfg(windows)]
fn is_reparse_point(m: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(not(windows))]
fn is_reparse_point(_: &Metadata) -> bool {
    false
}

// The top-level disc directories in root, with canonical (upper case) names.
fn find_top_dirs(root: &Path) -> Result<Vec<(String, PathBuf)>, Error> {
    let mut out = Vec::new();
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        let Some(name) = entry.file_name().to_str().map(str::to_ascii_uppercase) else {
            continue;
        };
        if !["VIDEO_TS", "AUDIO_TS", "BDMV", "CERTIFICATE"].contains(&name.as_str()) {
            continue;
        }
        if is_plain_dir(&fs::symlink_metadata(entry.path())?) {
            if out.iter().any(|(n, _)| *n == name) {
                return Err(Error::NameCollision(name));
            }
            out.push((name, entry.path()));
        }
    }
    Ok(out)
}

/// A file name a DVD-Video's VIDEO_TS holds: VIDEO_TS.IFO/.BUP/.VOB, or
/// VTS_nn_m.IFO/.BUP/.VOB. Case is ignored.
pub fn is_dvd_video_file(name: &str) -> bool {
    let b = name.as_bytes();
    if b.len() != 12 {
        return false;
    }
    let ext = [b".IFO", b".BUP", b".VOB"].iter().any(|e| b[8..].eq_ignore_ascii_case(*e));
    ext && (b[..8].eq_ignore_ascii_case(b"VIDEO_TS")
        || (b[..4].eq_ignore_ascii_case(b"VTS_")
            && b[4].is_ascii_digit()
            && b[5].is_ascii_digit()
            && b[6] == b'_'
            && b[7].is_ascii_digit()))
}

/// A "flat" DVD folder: the VIDEO_TS files sit directly in it, with no
/// VIDEO_TS or BDMV folder (some rippers save DVDs this way). It needs a
/// VIDEO_TS.IFO file; only DVD file names are ever used from it, so notes,
/// artwork or a ripper's own files next to them are left out.
pub fn is_flat_dvd(root: &Path) -> bool {
    let Ok(rd) = fs::read_dir(root) else { return false };
    let mut ifo = false;
    for e in rd.flatten() {
        let Ok(t) = e.file_type() else { continue };
        let Some(n) = e.file_name().to_str().map(str::to_ascii_uppercase) else { continue };
        if t.is_dir() && (n == "VIDEO_TS" || n == "BDMV") {
            return false;
        }
        if t.is_file() && n == "VIDEO_TS.IFO" {
            ifo = true;
        }
    }
    ifo
}

// A flat DVD folder's files, as the image's VIDEO_TS. Only DVD file names;
// no subfolders; links and anything not a plain file are skipped.
fn scan_flat_video_ts(root: &Path, count: &mut usize) -> Result<Node, Error> {
    let mtime = fs::symlink_metadata(root)?.modified()?;
    let mut children = Vec::new();
    let mut seen = HashSet::new();
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        *count += 1;
        if *count > MAX_ENTRIES {
            return Err(Error::TooManyEntries);
        }
        let Some(raw) = entry.file_name().to_str().map(str::to_string) else { continue };
        if !is_dvd_video_file(&raw) {
            continue;
        }
        let m = fs::symlink_metadata(entry.path())?;
        if !is_plain_file(&m) {
            continue;
        }
        let canon = raw.to_ascii_uppercase();
        if !seen.insert(canon.clone()) {
            return Err(Error::NameCollision(canon));
        }
        children.push(Node::File { name: canon, path: entry.path(), size: m.len(), mtime: m.modified()? });
    }
    sort_children(&mut children);
    Ok(Node::Dir { name: "VIDEO_TS".to_string(), children, mtime })
}

fn has_audio_ts_ifo(top: &[(String, PathBuf)]) -> bool {
    top.iter().filter(|(n, _)| n == "AUDIO_TS").any(|(_, p)| {
        fs::read_dir(p)
            .map(|rd| {
                rd.flatten().any(|e| {
                    e.file_name().to_str().map(|n| n.eq_ignore_ascii_case("AUDIO_TS.IFO")) == Some(true)
                })
            })
            .unwrap_or(false)
    })
}

fn scan_dir(path: &Path, name: String, kind: DiscKind, depth: usize,
            count: &mut usize) -> Result<Node, Error> {
    if depth > MAX_DEPTH {
        return Err(Error::TooManyEntries);
    }
    let mtime = fs::symlink_metadata(path)?.modified()?;
    let mut children = Vec::new();
    let mut seen = HashSet::new();
    for entry in fs::read_dir(path)? {
        let entry = entry?;
        *count += 1;
        if *count > MAX_ENTRIES {
            return Err(Error::TooManyEntries);
        }
        let raw = entry.file_name();
        let raw = raw.to_str().ok_or_else(|| Error::BadName(raw.to_string_lossy().into()))?;
        let m = fs::symlink_metadata(entry.path())?;
        let is_dir = is_plain_dir(&m);
        if !is_dir && !is_plain_file(&m) {
            continue; // symlink, junction, device, ...: never followed
        }
        let canon = canonical_name(kind, raw, is_dir)?;
        if !seen.insert(canon.to_ascii_uppercase()) {
            return Err(Error::NameCollision(canon));
        }
        if is_dir {
            children.push(scan_dir(&entry.path(), canon, kind, depth + 1, count)?);
        } else {
            children.push(Node::File { name: canon, path: entry.path(), size: m.len(), mtime: m.modified()? });
        }
    }
    sort_children(&mut children);
    Ok(Node::Dir { name, children, mtime })
}

// Byte-wise order. For DVDs this keeps each title's VOB files (VTS_nn_1.VOB,
// VTS_nn_2.VOB, ...) next to each other, which libdvdread requires.
fn sort_children(children: &mut [Node]) {
    children.sort_by(|a, b| a.name().as_bytes().cmp(b.name().as_bytes()));
}

fn valid_name_chars(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 200
        && name != "."
        && name != ".."
        && name.bytes().all(|c| c.is_ascii_alphanumeric() || b"._-+ ()".contains(&c))
}

/// The name a file has on a real disc. DVD names are upper case. Blu-ray
/// readers (libudfread) match names exactly, so the spec's spelling is
/// restored for names a copy may have changed in case.
fn canonical_name(kind: DiscKind, raw: &str, is_dir: bool) -> Result<String, Error> {
    if !valid_name_chars(raw) {
        return Err(Error::BadName(raw.to_string()));
    }
    if kind != DiscKind::Bluray {
        return Ok(raw.to_ascii_uppercase());
    }
    const BD_DIRS: &[&str] = &[
        "BDMV", "PLAYLIST", "CLIPINF", "STREAM", "SSIF", "AUXDATA", "BDJO", "JAR",
        "META", "DL", "TN", "BACKUP", "CERTIFICATE",
    ];
    if is_dir {
        let up = raw.to_ascii_uppercase();
        return Ok(if BD_DIRS.contains(&up.as_str()) { up } else { raw.to_string() });
    }
    const BD_FILES: &[&str] = &[
        "index.bdmv", "MovieObject.bdmv", "sound.bdmv", "id.bdmv",
        "app.discroot.crt", "bu.discroot.crt",
    ];
    if let Some(f) = BD_FILES.iter().find(|f| f.eq_ignore_ascii_case(raw)) {
        return Ok(f.to_string());
    }
    // Numbered files: 00000.m2ts, 00001.mpls, 00000.clpi, 00000.bdjo, ...
    if let Some((base, ext)) = raw.rsplit_once('.') {
        const BD_EXTS: &[&str] = &["m2ts", "mpls", "clpi", "bdjo", "jar", "ssif"];
        let ext_l = ext.to_ascii_lowercase();
        if base.len() == 5 && base.bytes().all(|c| c.is_ascii_digit()) && BD_EXTS.contains(&ext_l.as_str()) {
            return Ok(format!("{base}.{ext_l}"));
        }
    }
    Ok(raw.to_string())
}

fn make_label(root: &Path) -> String {
    let raw = root.file_name().and_then(|n| n.to_str()).unwrap_or("DISC");
    let mut s: String = raw
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_uppercase() } else { '_' })
        .take(30)
        .collect();
    if s.is_empty() {
        s.push_str("DISC");
    }
    s
}

// ---- Layout ---------------------------------------------------------------

struct Placed {
    fe_lbn: u32,
    unique_id: u64,
    // Directory: where its FIDs go and how many bytes they take.
    dir_lbn: u32,
    dir_len: u64,
    // File: where its data goes.
    data_lbn: u32,
}

fn fid_len(name_len: usize) -> u64 {
    let raw = 38 + name_len as u64; // L_IU = 0
    (raw + 3) & !3
}

fn blocks(bytes: u64) -> u64 {
    bytes.div_ceil(B)
}

fn build(kind: DiscKind, label: String, tree: Node, count: usize) -> Result<VirtualImage, Error> {
    // Pass 1: number the nodes depth-first and give every node a file entry,
    // and every directory its FID blocks, right after the FSD (lbn 0) and
    // its terminator (lbn 1).
    let mut order: Vec<&Node> = Vec::with_capacity(count + 1);
    collect(&tree, &mut order);
    let mut placed: Vec<Placed> = Vec::with_capacity(order.len());
    let mut next_lbn: u64 = 2;
    let mut next_uid = FIRST_UNIQUE_ID;
    for (i, node) in order.iter().enumerate() {
        let uid = if i == 0 { 0 } else { let u = next_uid; next_uid += 1; u };
        let fe_lbn = next_lbn;
        next_lbn += 1;
        let (dir_lbn, dir_len) = match node {
            Node::Dir { children, .. } => {
                let len = fid_len(0) + children.iter().map(|c| fid_len(1 + c.name().len())).sum::<u64>();
                let lbn = next_lbn;
                next_lbn += blocks(len);
                (lbn, len)
            }
            Node::File { .. } => (0, 0),
        };
        placed.push(Placed { fe_lbn: fe_lbn as u32, unique_id: uid, dir_lbn: dir_lbn as u32, dir_len, data_lbn: 0 });
    }
    let data_start = next_lbn;

    // Pass 2: file data, in the same order, each starting on a block.
    for (i, node) in order.iter().enumerate() {
        if let Node::File { size, .. } = node {
            placed[i].data_lbn = next_lbn as u32;
            next_lbn += blocks(*size);
            if (PART_START + next_lbn + 1) * B > MAX_IMAGE_SIZE {
                return Err(Error::TooLarge);
            }
        }
    }
    let part_len = next_lbn;
    let total_sectors = PART_START + part_len + 1; // + final anchor
    let size = total_sectors * B;
    if size > MAX_IMAGE_SIZE {
        return Err(Error::TooLarge);
    }

    // Pass 3: write the metadata.
    let meta_sectors = PART_START + data_start;
    let mut meta = vec![0u8; (meta_sectors * B) as usize];
    let newest = order.iter().map(|n| match n {
        Node::Dir { mtime, .. } | Node::File { mtime, .. } => *mtime,
    }).max().unwrap_or(SystemTime::UNIX_EPOCH);

    write_vrs(&mut meta);
    for (vds_start, _) in [(32u64, ()), (48, ())] {
        write_vds(&mut meta, vds_start, &label, part_len as u32, newest);
    }
    write_lvid(&mut meta, newest, part_len as u32, next_uid, &order);
    let avdp = avdp_block(256);
    meta[256 * BLOCK..257 * BLOCK].copy_from_slice(&avdp);

    let part = |lbn: u64| ((PART_START + lbn) * B) as usize;
    let fsd = fsd_block(&label, placed[0].fe_lbn, newest);
    meta[part(0)..part(0) + BLOCK].copy_from_slice(&fsd);
    let mut td = vec![0u8; 512];
    finish_tag(&mut td, TAG_TD, 1);
    meta[part(1)..part(1) + 512].copy_from_slice(&td);

    // Parent of each node, for the ".." FIDs.
    let mut parent = vec![0usize; order.len()];
    {
        let mut idx = 0usize;
        assign_parents(&tree, 0, &mut idx, &mut parent);
    }
    let mut extents = Vec::new();
    for (i, node) in order.iter().enumerate() {
        let p = &placed[i];
        match node {
            Node::Dir { children, mtime, .. } => {
                let subdirs = children.iter().filter(|c| matches!(c, Node::Dir { .. })).count();
                let fe = file_entry(p.fe_lbn, true, p.dir_len, &[(p.dir_len, p.dir_lbn)],
                                    (1 + subdirs) as u16, p.unique_id, *mtime);
                meta[part(p.fe_lbn as u64)..part(p.fe_lbn as u64) + BLOCK].copy_from_slice(&fe);
                // FIDs: parent first, then each child.
                let mut fids = Vec::with_capacity(p.dir_len as usize);
                let pp = &placed[parent[i]];
                let mut cursor = 0u64;
                push_fid(&mut fids, p.dir_lbn, &mut cursor, None, pp.fe_lbn, pp.unique_id, true);
                let child_idx = child_indices(&order, i);
                for (c, ci) in children.iter().zip(child_idx) {
                    let cp = &placed[ci];
                    let is_dir = matches!(c, Node::Dir { .. });
                    push_fid(&mut fids, p.dir_lbn, &mut cursor, Some(c.name()), cp.fe_lbn, cp.unique_id, is_dir);
                }
                assert_eq!(fids.len() as u64, p.dir_len);
                let at = part(p.dir_lbn as u64);
                meta[at..at + fids.len()].copy_from_slice(&fids);
            }
            Node::File { name, path, size, mtime } => {
                let mut ads = Vec::new();
                let mut off = 0u64;
                while off < *size {
                    let len = (*size - off).min(MAX_EXTENT);
                    ads.push((len, p.data_lbn + (off / B) as u32));
                    off += len;
                }
                if ads.len() > MAX_EXTENTS {
                    return Err(Error::FileTooFragmented(name.clone()));
                }
                let fe = file_entry(p.fe_lbn, false, *size, &ads, 1, p.unique_id, *mtime);
                meta[part(p.fe_lbn as u64)..part(p.fe_lbn as u64) + BLOCK].copy_from_slice(&fe);
                if *size > 0 {
                    extents.push(Extent {
                        start: (PART_START + p.data_lbn as u64) * B,
                        len: *size,
                        path: path.clone(),
                        mtime: *mtime,
                    });
                }
            }
        }
    }
    extents.sort_by_key(|e| e.start);

    let tail = avdp_block((total_sectors - 1) as u32);
    Ok(VirtualImage { kind, label, size, meta, tail, extents })
}

fn collect<'a>(n: &'a Node, out: &mut Vec<&'a Node>) {
    out.push(n);
    if let Node::Dir { children, .. } = n {
        for c in children {
            collect(c, out);
        }
    }
}

fn assign_parents(n: &Node, parent_idx: usize, idx: &mut usize, parent: &mut [usize]) {
    let me = *idx;
    parent[me] = parent_idx;
    *idx += 1;
    if let Node::Dir { children, .. } = n {
        for c in children {
            assign_parents(c, me, idx, parent);
        }
    }
}

// Indices (in depth-first order) of the direct children of order[i].
fn child_indices(order: &[&Node], i: usize) -> Vec<usize> {
    let mut out = Vec::new();
    if let Node::Dir { children, .. } = order[i] {
        let mut j = i + 1;
        for c in children {
            out.push(j);
            j += subtree_len(c);
        }
    }
    out
}

fn subtree_len(n: &Node) -> usize {
    match n {
        Node::Dir { children, .. } => 1 + children.iter().map(subtree_len).sum::<usize>(),
        Node::File { .. } => 1,
    }
}

fn push_fid(out: &mut Vec<u8>, dir_lbn: u32, cursor: &mut u64, name: Option<&str>,
            icb_lbn: u32, uid: u64, is_dir: bool) {
    let ident = name.map(file_identifier).unwrap_or_default();
    let len = fid_len(ident.len()) as usize;
    let mut d = vec![0u8; len];
    put_u16(&mut d, 16, 1); // file version number
    d[18] = match (name, is_dir) {
        (None, _) => 0x0A,     // parent + directory
        (Some(_), true) => 0x02,
        (Some(_), false) => 0x00,
    };
    d[19] = ident.len() as u8;
    put_long_ad(&mut d, 20, BLOCK as u32, icb_lbn, uid as u32);
    put_u16(&mut d, 36, 0); // L_IU
    d[38..38 + ident.len()].copy_from_slice(&ident);
    // The tag location is the block holding the start of the FID.
    finish_tag(&mut d, TAG_FID, dir_lbn + (*cursor / B) as u32);
    *cursor += len as u64;
    out.extend_from_slice(&d);
}

fn file_entry(lbn: u32, is_dir: bool, info_len: u64, ads: &[(u64, u32)], links: u16,
              uid: u64, mtime: SystemTime) -> Vec<u8> {
    let l_ad = ads.len() * 8;
    let len = 176 + l_ad;
    let mut d = vec![0u8; len];
    // ICB tag: strategy 4, one entry, short_ad allocation.
    put_u16(&mut d, 16 + 4, 4);
    put_u16(&mut d, 16 + 8, 1);
    d[16 + 11] = if is_dir { 4 } else { 5 };
    put_u16(&mut d, 16 + 18, 0);
    put_u32(&mut d, 36, u32::MAX); // uid
    put_u32(&mut d, 40, u32::MAX); // gid
    put_u32(&mut d, 44, 0x14A5);   // r-x for owner, group, others
    put_u16(&mut d, 48, links);
    put_u64(&mut d, 56, info_len);
    let recorded: u64 = ads.iter().map(|(l, _)| blocks(*l)).sum();
    put_u64(&mut d, 64, recorded);
    put_timestamp(&mut d, 72, mtime);
    put_timestamp(&mut d, 84, mtime);
    put_timestamp(&mut d, 96, mtime);
    put_u32(&mut d, 108, 1); // checkpoint
    put_impl_regid(&mut d, 128);
    put_u64(&mut d, 160, uid);
    put_u32(&mut d, 168, 0); // L_EA
    put_u32(&mut d, 172, l_ad as u32);
    for (k, (l, pos)) in ads.iter().enumerate() {
        put_short_ad(&mut d, 176 + k * 8, *l as u32, *pos);
    }
    finish_tag(&mut d, TAG_FE, lbn);
    let mut block = vec![0u8; BLOCK];
    block[..len].copy_from_slice(&d);
    block
}

fn write_vrs(meta: &mut [u8]) {
    for (i, id) in [b"BEA01", b"NSR02", b"TEA01"].iter().enumerate() {
        let at = (16 + i) * BLOCK;
        meta[at] = 0;
        meta[at + 1..at + 6].copy_from_slice(*id);
        meta[at + 6] = 1;
    }
}

fn avdp_block(location: u32) -> Vec<u8> {
    let mut d = vec![0u8; 512];
    put_extent_ad(&mut d, 16, 16 * BLOCK as u32, 32); // main VDS
    put_extent_ad(&mut d, 24, 16 * BLOCK as u32, 48); // reserve VDS
    finish_tag(&mut d, TAG_AVDP, location);
    let mut block = vec![0u8; BLOCK];
    block[..512].copy_from_slice(&d);
    block
}

fn write_vds(meta: &mut [u8], start: u64, label: &str, part_len: u32, t: SystemTime) {
    let mut put = |sector: u64, desc: Vec<u8>| {
        let at = (sector * B) as usize;
        meta[at..at + desc.len()].copy_from_slice(&desc);
    };

    // Primary Volume Descriptor.
    let mut d = vec![0u8; 512];
    put_u32(&mut d, 16, 1); // VDS number
    put_dstring(&mut d, 24, 32, label);
    put_u16(&mut d, 56, 1);
    put_u16(&mut d, 58, 1);
    put_u16(&mut d, 60, 2);
    put_u16(&mut d, 62, 2);
    put_u32(&mut d, 64, 1);
    put_u32(&mut d, 68, 1);
    put_dstring(&mut d, 72, 128, &format!("{:016X}{label}", label_hash(label)).chars().take(126).collect::<String>());
    put_charspec(&mut d, 200);
    put_charspec(&mut d, 264);
    put_timestamp(&mut d, 376, t);
    put_impl_regid(&mut d, 388);
    finish_tag(&mut d, TAG_PVD, start as u32);
    put(start, d);

    // Partition Descriptor: one read-only partition.
    let mut d = vec![0u8; 512];
    put_u32(&mut d, 16, 2);
    put_u16(&mut d, 20, 1); // allocated
    put_u16(&mut d, 22, 0); // partition number
    put_regid(&mut d, 24, b"+NSR02", &[]);
    put_u32(&mut d, 184, 1); // read only
    put_u32(&mut d, 188, PART_START as u32);
    put_u32(&mut d, 192, part_len);
    put_impl_regid(&mut d, 196);
    finish_tag(&mut d, TAG_PD, (start + 1) as u32);
    put(start + 1, d);

    // Logical Volume Descriptor.
    let mut d = vec![0u8; 446];
    put_u32(&mut d, 16, 3);
    put_charspec(&mut d, 20);
    put_dstring(&mut d, 84, 128, label);
    put_u32(&mut d, 212, BLOCK as u32);
    put_domain_regid(&mut d, 216);
    put_long_ad(&mut d, 248, BLOCK as u32, 0, 0); // FSD at lbn 0
    put_u32(&mut d, 264, 6); // map table length
    put_u32(&mut d, 268, 1); // one partition map
    put_impl_regid(&mut d, 272);
    put_extent_ad(&mut d, 432, 2 * BLOCK as u32, 64); // integrity sequence
    d[440] = 1; // type 1 partition map
    d[441] = 6;
    put_u16(&mut d, 442, 1); // volume sequence number
    put_u16(&mut d, 444, 0); // partition number
    finish_tag(&mut d, TAG_LVD, (start + 2) as u32);
    put(start + 2, d);

    // Unallocated Space Descriptor: none.
    let mut d = vec![0u8; 24];
    put_u32(&mut d, 16, 4);
    finish_tag(&mut d, TAG_USD, (start + 3) as u32);
    put(start + 3, d);

    let mut d = vec![0u8; 512];
    finish_tag(&mut d, TAG_TD, (start + 4) as u32);
    put(start + 4, d);
}

fn write_lvid(meta: &mut [u8], t: SystemTime, part_len: u32, next_uid: u64, order: &[&Node]) {
    let files = order.iter().filter(|n| matches!(n, Node::File { .. })).count() as u32;
    let dirs = order.len() as u32 - files;
    let mut d = vec![0u8; 134];
    put_timestamp(&mut d, 16, t);
    put_u32(&mut d, 28, 1); // close
    put_u64(&mut d, 40, next_uid);
    put_u32(&mut d, 72, 1); // partitions
    put_u32(&mut d, 76, 46); // implementation use length
    put_u32(&mut d, 80, 0); // free space
    put_u32(&mut d, 84, part_len); // size
    put_impl_regid(&mut d, 88);
    put_u32(&mut d, 120, files);
    put_u32(&mut d, 124, dirs);
    put_u16(&mut d, 128, UDF_REVISION); // min read
    put_u16(&mut d, 130, UDF_REVISION); // min write
    put_u16(&mut d, 132, UDF_REVISION); // max write
    finish_tag(&mut d, TAG_LVID, 64);
    meta[64 * BLOCK..64 * BLOCK + d.len()].copy_from_slice(&d);
    let mut td = vec![0u8; 512];
    finish_tag(&mut td, TAG_TD, 65);
    meta[65 * BLOCK..65 * BLOCK + 512].copy_from_slice(&td);
}

fn fsd_block(label: &str, root_fe_lbn: u32, t: SystemTime) -> Vec<u8> {
    let mut d = vec![0u8; 512];
    put_timestamp(&mut d, 16, t);
    put_u16(&mut d, 28, 3);
    put_u16(&mut d, 30, 3);
    put_u32(&mut d, 32, 1);
    put_u32(&mut d, 36, 1);
    put_charspec(&mut d, 48);
    put_dstring(&mut d, 112, 128, label);
    put_charspec(&mut d, 240);
    put_dstring(&mut d, 304, 32, label);
    put_long_ad(&mut d, 400, BLOCK as u32, root_fe_lbn, 0);
    put_domain_regid(&mut d, 416);
    finish_tag(&mut d, TAG_FSD, 0);
    let mut block = vec![0u8; BLOCK];
    block[..512].copy_from_slice(&d);
    block
}

fn label_hash(s: &str) -> u64 {
    // FNV-1a, only to make the volume set identifier unique-ish.
    s.bytes().fold(0xcbf29ce484222325u64, |h, b| (h ^ b as u64).wrapping_mul(0x100000001b3))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bluray_names_are_canonical() {
        let k = DiscKind::Bluray;
        assert_eq!(canonical_name(k, "INDEX.BDMV", false).unwrap(), "index.bdmv");
        assert_eq!(canonical_name(k, "movieobject.bdmv", false).unwrap(), "MovieObject.bdmv");
        assert_eq!(canonical_name(k, "00800.M2TS", false).unwrap(), "00800.m2ts");
        assert_eq!(canonical_name(k, "playlist", true).unwrap(), "PLAYLIST");
        assert_eq!(canonical_name(k, "SomeXletFile.class", false).unwrap(), "SomeXletFile.class");
    }

    #[test]
    fn dvd_video_file_names() {
        for ok in ["VIDEO_TS.IFO", "video_ts.bup", "VIDEO_TS.VOB", "VTS_01_0.IFO", "vts_99_9.vob"] {
            assert!(is_dvd_video_file(ok), "{ok}");
        }
        for bad in ["VTS_01_0.chunks", "VTS_1_1.VOB", "VTS_AB_1.VOB", "VIDEO_TS.TXT", "AUDIO_TS.IFO",
                    "VTS_01-1.VOB", "../VIDEO_TS.IFO", "VIDEO_TS.IFO.lnk", ""] {
            assert!(!is_dvd_video_file(bad), "{bad}");
        }
    }

    #[test]
    fn dvd_names_are_upper_case() {
        assert_eq!(canonical_name(DiscKind::DvdVideo, "vts_01_1.vob", false).unwrap(), "VTS_01_1.VOB");
    }

    #[test]
    fn bad_names_are_rejected() {
        for n in ["..", ".", "a/b", "a\\b", "evil\u{202e}gpj.exe", "x\ny", ""] {
            assert!(canonical_name(DiscKind::Bluray, n, false).is_err(), "{n:?}");
        }
    }

    #[test]
    fn fid_is_padded_to_four() {
        assert_eq!(fid_len(0), 40);
        assert_eq!(fid_len(1 + 12), 52);
    }
}
