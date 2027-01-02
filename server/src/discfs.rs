//! Read individual files from a disc, whether it is an .iso image or a disc
//! folder, for the structure parser (structure.rs).
//!
//! Everything read here is untrusted. The image readers follow on-disc
//! pointers only after checking them against the image size, and every walk
//! is bounded: directory size, file size, extent count, path depth. A
//! malformed image yields "not found" or an error, never a panic or an
//! unbounded read. Folder access never follows symbolic links.

use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};

const SECTOR: usize = 2048;
/// Directories larger than this are cut off (a Blu-ray PLAYLIST folder with
/// thousands of entries is still far below it).
const MAX_DIR_BYTES: u64 = 1 << 20;
/// Most entries returned for one directory.
const MAX_DIR_ENTRIES: usize = 8192;
/// Most extents followed for one file or directory.
const MAX_EXTENTS: usize = 8192;
/// Most blocks a file's list of extents goes on for.
const MAX_CONTINUATIONS: usize = 128;

/// A file in a disc directory.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub name: String,
    pub is_dir: bool,
    pub size: u64,
}

pub trait DiscFs {
    /// The entries of a directory, by path components matched without
    /// regard to case. None if it doesn't exist.
    fn list(&self, path: &[&str]) -> io::Result<Option<Vec<Entry>>>;
    /// A file's contents, if it exists and is at most `max` bytes.
    fn read(&self, path: &[&str], max: u64) -> io::Result<Option<Vec<u8>>>;
    /// Single 2048-byte blocks of a file, by their number in it, in the
    /// order asked for. None for a block past its end.
    fn blocks(&self, path: &[&str], which: &[u64]) -> io::Result<Vec<Option<[u8; SECTOR]>>>;
    /// Where a file's bytes are, to read them without this: the file they're
    /// in (None: the image itself), and its stretches there as (first byte,
    /// how many). None if it doesn't exist or isn't all there.
    fn place(&self, _path: &[&str]) -> io::Result<Option<(Option<PathBuf>, Vec<(u64, u64)>)>> {
        Ok(None)
    }
}

/// Open a disc for reading: an .iso image or a disc folder.
pub fn open(path: &Path, is_iso: bool) -> io::Result<Box<dyn DiscFs>> {
    if !is_iso {
        let flat = crate::vdisc::is_flat_dvd(path);
        return Ok(Box::new(FolderFs { root: path.to_path_buf(), flat }));
    }
    let f = File::open(path)?;
    let size = f.metadata()?.len();
    let mut img = ImageFs { r: Reader { f, size }, fs: ImageKind::Iso9660((0, 0)) };
    // Most discs have both file systems. UDF comes first, as in a player,
    // unless only the other one shows the disc's folders: some programs that
    // make images write one of the two wrong.
    let udf = Udf::open(&img.r)?;
    let iso = iso9660_root(&img.r)?;
    let found = udf.is_some() || iso.is_some();
    let both = udf.is_some() && iso.is_some();
    let mut spare = None;
    for kind in [udf.map(ImageKind::Udf), iso.map(ImageKind::Iso9660)].into_iter().flatten() {
        img.fs = kind;
        if !both || img.has_disc_folder() {
            return Ok(Box::new(img));
        }
        spare.get_or_insert(std::mem::replace(&mut img.fs, ImageKind::Iso9660((0, 0))));
    }
    if let (true, Some(kind)) = (found, spare) {
        img.fs = kind;
        return Ok(Box::new(img));
    }
    Err(io::Error::new(io::ErrorKind::InvalidData, "no UDF or ISO 9660 file system"))
}

// ---- folders -----------------------------------------------------------------

struct FolderFs {
    root: PathBuf,
    /// A flat DVD folder: VIDEO_TS/x is the folder's own file x, and only DVD
    /// file names are visible.
    flat: bool,
}

impl FolderFs {
    /// Resolve components case-insensitively. Links are never followed:
    /// DirEntry::file_type doesn't follow them, and they're neither files
    /// nor directories to it.
    fn resolve(&self, path: &[&str], want_dir: bool) -> io::Result<Option<PathBuf>> {
        use crate::vdisc::is_dvd_video_file;
        let path: &[&str] = match (self.flat, path) {
            (false, _) => path,
            (true, [d]) if want_dir && d.eq_ignore_ascii_case("VIDEO_TS") => &[],
            (true, [d, f]) if !want_dir && d.eq_ignore_ascii_case("VIDEO_TS") && is_dvd_video_file(f) => &path[1..],
            _ => return Ok(None),
        };
        let mut cur = self.root.clone();
        for (i, part) in path.iter().enumerate() {
            let last = i + 1 == path.len();
            let mut found = None;
            for e in fs::read_dir(&cur)?.flatten().take(MAX_DIR_ENTRIES) {
                let Ok(t) = e.file_type() else { continue };
                let is_dir = t.is_dir();
                if !(is_dir || t.is_file()) || (!last || want_dir) != is_dir {
                    continue;
                }
                if e.file_name().to_str().is_some_and(|n| n.eq_ignore_ascii_case(part)) {
                    found = Some(e.path());
                    break;
                }
            }
            match found {
                Some(p) => cur = p,
                None => return Ok(None),
            }
        }
        Ok(Some(cur))
    }
}

impl DiscFs for FolderFs {
    fn list(&self, path: &[&str]) -> io::Result<Option<Vec<Entry>>> {
        let Some(dir) = self.resolve(path, true)? else { return Ok(None) };
        let mut out = Vec::new();
        for e in fs::read_dir(dir)?.flatten().take(MAX_DIR_ENTRIES) {
            let Ok(t) = e.file_type() else { continue };
            if !(t.is_dir() || t.is_file()) {
                continue;
            }
            let Some(name) = e.file_name().to_str().map(str::to_string) else { continue };
            if self.flat && !(t.is_file() && crate::vdisc::is_dvd_video_file(&name)) {
                continue;
            }
            let size = if t.is_file() { e.metadata().map(|m| m.len()).unwrap_or(0) } else { 0 };
            out.push(Entry { name, is_dir: t.is_dir(), size });
        }
        Ok(Some(out))
    }

    fn read(&self, path: &[&str], max: u64) -> io::Result<Option<Vec<u8>>> {
        let Some(p) = self.resolve(path, false)? else { return Ok(None) };
        let f = File::open(p)?;
        let len = f.metadata()?.len();
        if len > max {
            return Ok(None);
        }
        let mut buf = Vec::with_capacity(len as usize);
        use std::io::Read;
        f.take(max).read_to_end(&mut buf)?;
        Ok(Some(buf))
    }

    fn blocks(&self, path: &[&str], which: &[u64]) -> io::Result<Vec<Option<[u8; SECTOR]>>> {
        let Some(p) = self.resolve(path, false)? else { return Ok(vec![None; which.len()]) };
        let f = File::open(p)?;
        let r = Reader { size: f.metadata()?.len(), f };
        which.iter().map(|&n| r.sector(n)).collect()
    }

    fn place(&self, path: &[&str]) -> io::Result<Option<(Option<PathBuf>, Vec<(u64, u64)>)>> {
        let Some(p) = self.resolve(path, false)? else { return Ok(None) };
        let len = fs::metadata(&p)?.len();
        Ok(Some((Some(p), vec![(0, len)])))
    }
}

// ---- images ------------------------------------------------------------------

struct Reader {
    f: File,
    size: u64,
}

impl Reader {
    fn sector(&self, lba: u64) -> io::Result<Option<[u8; SECTOR]>> {
        match lba.checked_mul(SECTOR as u64) {
            Some(off) if off.checked_add(SECTOR as u64).is_some_and(|e| e <= self.size) => {
                let mut b = [0u8; SECTOR];
                crate::isoprobe::read_exact_at(&self.f, &mut b, off)?;
                Ok(Some(b))
            }
            _ => Ok(None),
        }
    }

    /// `len` bytes from consecutive sectors starting at `lba`, or fewer if
    /// the image ends first.
    fn bytes(&self, lba: u64, len: u64, out: &mut Vec<u8>) -> io::Result<bool> {
        let Some(off) = lba.checked_mul(SECTOR as u64) else { return Ok(false) };
        let Some(end) = off.checked_add(len) else { return Ok(false) };
        if end > self.size {
            return Ok(false);
        }
        let start = out.len();
        out.resize(start + len as usize, 0);
        crate::isoprobe::read_exact_at(&self.f, &mut out[start..], off)?;
        Ok(true)
    }
}

enum ImageKind {
    Udf(Udf),
    /// Root directory extent (lba, length).
    Iso9660((u64, u32)),
}

struct ImageFs {
    r: Reader,
    fs: ImageKind,
}

impl ImageFs {
    /// Whether a video disc's folder is there with something in it.
    fn has_disc_folder(&self) -> bool {
        ["VIDEO_TS", "BDMV", "AUDIO_TS", "HVDVD_TS"].iter()
            .any(|d| matches!(self.list(&[d]), Ok(Some(l)) if !l.is_empty()))
    }

    fn walk(&self, path: &[&str]) -> io::Result<Option<Node>> {
        let mut cur = match &self.fs {
            ImageKind::Udf(u) => Node::Udf(u.root),
            ImageKind::Iso9660((lba, len)) => Node::Iso { lba: *lba, len: *len as u64, is_dir: true },
        };
        for part in path {
            let entries = self.dir(&cur)?;
            let Some((_, n)) = entries.into_iter().find(|(e, _)| e.name.eq_ignore_ascii_case(part)) else {
                return Ok(None);
            };
            cur = n;
        }
        Ok(Some(cur))
    }

    fn dir(&self, n: &Node) -> io::Result<Vec<(Entry, Node)>> {
        match (&self.fs, n) {
            (ImageKind::Udf(u), Node::Udf(icb)) => u.list(&self.r, *icb),
            (ImageKind::Iso9660(_), Node::Iso { lba, len, is_dir: true }) => iso9660_dir(&self.r, *lba, *len),
            _ => Ok(Vec::new()),
        }
    }
}

#[derive(Clone, Copy, Debug)]
enum Node {
    Udf(LongAd),
    Iso { lba: u64, len: u64, is_dir: bool },
}

impl DiscFs for ImageFs {
    fn list(&self, path: &[&str]) -> io::Result<Option<Vec<Entry>>> {
        let Some(n) = self.walk(path)? else { return Ok(None) };
        if let Node::Iso { is_dir: false, .. } = n {
            return Ok(None);
        }
        if let (ImageKind::Udf(u), Node::Udf(icb)) = (&self.fs, n) {
            if !u.is_dir(&self.r, icb)? {
                return Ok(None);
            }
        }
        Ok(Some(self.dir(&n)?.into_iter().map(|(e, _)| e).collect()))
    }

    fn read(&self, path: &[&str], max: u64) -> io::Result<Option<Vec<u8>>> {
        let Some(n) = self.walk(path)? else { return Ok(None) };
        match (&self.fs, n) {
            (ImageKind::Udf(u), Node::Udf(icb)) => u.read(&self.r, icb, max, false),
            (_, Node::Iso { lba, len, is_dir: false }) => {
                if len > max {
                    return Ok(None);
                }
                let mut out = Vec::new();
                Ok(self.r.bytes(lba, len, &mut out)?.then_some(out))
            }
            _ => Ok(None),
        }
    }

    fn blocks(&self, path: &[&str], which: &[u64]) -> io::Result<Vec<Option<[u8; SECTOR]>>> {
        match (&self.fs, self.walk(path)?) {
            (ImageKind::Udf(u), Some(Node::Udf(icb))) => {
                let exts = u.extents(&self.r, icb)?.unwrap_or_default();
                which.iter().map(|&n| {
                    let mut left = n;
                    for &(part, lbn, bytes) in &exts {
                        let have = bytes / SECTOR as u64;
                        if left < have {
                            return u.block(&self.r, part, lbn.wrapping_add(left as u32));
                        }
                        left -= have;
                    }
                    Ok(None)
                }).collect()
            }
            (_, Some(Node::Iso { lba, len, is_dir: false })) => which.iter()
                .map(|&n| if n < len / SECTOR as u64 { self.r.sector(lba.saturating_add(n)) } else { Ok(None) })
                .collect(),
            _ => Ok(vec![None; which.len()]),
        }
    }

    fn place(&self, path: &[&str]) -> io::Result<Option<(Option<PathBuf>, Vec<(u64, u64)>)>> {
        const S: u64 = SECTOR as u64;
        let runs = match (&self.fs, self.walk(path)?) {
            (ImageKind::Udf(u), Some(Node::Udf(icb))) => {
                let Some((false, mut left, ..)) = u.entry(&self.r, icb)? else { return Ok(None) };
                let Some(exts) = u.extents(&self.r, icb)? else { return Ok(None) };
                let mut runs = Vec::new();
                for (part, lbn, bytes) in exts {
                    let bytes = bytes.min(left);
                    if bytes == 0 {
                        break;
                    }
                    let last = lbn.checked_add(((bytes - 1) / S) as u32);
                    let (Some(a), Some(b)) = (u.sector_of(part, lbn), last.and_then(|l| u.sector_of(part, l))) else { return Ok(None) };
                    if b - a.min(b) != (bytes - 1) / S {
                        return Ok(None); // not in one piece after all
                    }
                    runs.push((a.saturating_mul(S), bytes));
                    left -= bytes;
                }
                if left > 0 {
                    return Ok(None);
                }
                runs
            }
            (_, Some(Node::Iso { lba, len, is_dir: false })) => vec![(lba.saturating_mul(S), len)],
            _ => return Ok(None),
        };
        let inside = |r: &(u64, u64)| r.0.checked_add(r.1).is_some_and(|e| e <= self.r.size);
        Ok(runs.iter().all(inside).then_some((None, runs)))
    }
}

// ---- UDF ---------------------------------------------------------------------
//
// ECMA-167 / OSTA UDF 1.02 to 2.60, read-only: enough for a DVD or a
// Blu-ray image. UDF 2.50+ keeps its directories and file entries in a
// "metadata partition", which is a file inside the physical partition.

fn le16(b: &[u8], o: usize) -> u16 {
    u16::from_le_bytes([b[o], b[o + 1]])
}
fn le32(b: &[u8], o: usize) -> u32 {
    u32::from_le_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]])
}
fn le64(b: &[u8], o: usize) -> u64 {
    u64::from_le_bytes(b[o..o + 8].try_into().unwrap())
}

/// The anchor that leads to a UDF volume: at block 256, or one of the other
/// places the standard allows. An image cut at the start or the end, or one
/// from a program that wrote only the last, still has one of them.
fn anchor(r: &Reader) -> io::Result<Option<[u8; SECTOR]>> {
    let blocks = r.size / SECTOR as u64;
    for at in [Some(256), blocks.checked_sub(1), blocks.checked_sub(257), Some(512)].into_iter().flatten() {
        if let Some(b) = r.sector(at)?.filter(|b| tag_ok(b, 2)) {
            return Ok(Some(b));
        }
    }
    Ok(None)
}

/// A descriptor tag with a valid checksum and the expected identifier.
fn tag_ok(b: &[u8], id: u16) -> bool {
    if b.len() < 16 {
        return false;
    }
    let sum = b[..16].iter().enumerate().filter(|(i, _)| *i != 4).fold(0u8, |s, (_, x)| s.wrapping_add(*x));
    sum == b[4] && le16(b, 0) == id
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct LongAd {
    len: u32,
    lbn: u32,
    part: u16,
}

impl LongAd {
    fn at(b: &[u8], o: usize) -> LongAd {
        LongAd { len: le32(b, o) & 0x3fff_ffff, lbn: le32(b, o + 4), part: le16(b, o + 8) }
    }
}

enum PartMap {
    Physical,
    /// Extents of the metadata file in the physical partition: (lbn, blocks).
    Metadata(Vec<(u32, u32)>),
}

struct Udf {
    part_start: u64,
    part_len: u64,
    maps: Vec<PartMap>,
    root: LongAd,
}

impl Udf {
    fn open(r: &Reader) -> io::Result<Option<Udf>> {
        let Some(avdp) = anchor(r)? else { return Ok(None) };
        // The main volume descriptors, then their reserve copy.
        for at in [16, 24] {
            if let Some(u) = Udf::from_descriptors(r, le32(&avdp, at + 4) as u64, le32(&avdp, at) as u64)? {
                return Ok(Some(u));
            }
        }
        Ok(None)
    }

    fn from_descriptors(r: &Reader, vds_loc: u64, vds_len: u64) -> io::Result<Option<Udf>> {
        let mut part: Option<(u64, u64)> = None;
        let mut lvd: Option<[u8; SECTOR]> = None;
        for i in 0..(vds_len / SECTOR as u64).min(64) {
            let Some(d) = r.sector(vds_loc + i)? else { break };
            if tag_ok(&d, 8) {
                break;
            }
            if tag_ok(&d, 5) && part.is_none() {
                part = Some((le32(&d, 188) as u64, le32(&d, 192) as u64));
            }
            if tag_ok(&d, 6) && lvd.is_none() {
                lvd = Some(d);
            }
        }
        let (Some((part_start, part_len)), Some(lvd)) = (part, lvd) else { return Ok(None) };
        if le32(&lvd, 212) != SECTOR as u32 {
            return Ok(None); // only 2048-byte blocks, as on every DVD and BD
        }
        let mut udf = Udf { part_start, part_len, maps: Vec::new(), root: LongAd { len: 0, lbn: 0, part: 0 } };
        // Partition maps.
        let n_maps = le32(&lvd, 268).min(8) as usize;
        let table_len = (le32(&lvd, 264) as usize).min(SECTOR - 440);
        let mut p = 440;
        for _ in 0..n_maps {
            if p + 2 > 440 + table_len {
                break;
            }
            let (ty, len) = (lvd[p], lvd[p + 1] as usize);
            if len < 6 || p + len > 440 + table_len {
                break;
            }
            if ty == 2 && len >= 64 && &lvd[p + 5..p + 28] == b"*UDF Metadata Partition" {
                let meta_icb = le32(&lvd, p + 40);
                udf.maps.push(PartMap::Metadata(Vec::new()));
                let idx = udf.maps.len() - 1;
                // The metadata file's entry lives in the physical partition.
                let fe = LongAd { len: SECTOR as u32, lbn: meta_icb, part: u16::MAX };
                let exts = udf.extents(r, fe)?.unwrap_or_default();
                udf.maps[idx] = PartMap::Metadata(
                    exts.into_iter().map(|(_, lbn, bytes)| (lbn, bytes.div_ceil(SECTOR as u64) as u32)).collect(),
                );
            } else {
                // Type 1 (physical), or a type 2 we treat like it (sparable,
                // virtual: not used on pressed or ripped video discs).
                udf.maps.push(PartMap::Physical);
            }
            p += len;
        }
        if udf.maps.is_empty() {
            udf.maps.push(PartMap::Physical);
        }
        // File set descriptor, then the root directory.
        let fsd_ad = LongAd::at(&lvd, 248);
        let Some(fsd) = udf.block(r, fsd_ad.part, fsd_ad.lbn)? else { return Ok(None) };
        if !tag_ok(&fsd, 256) {
            return Ok(None);
        }
        udf.root = LongAd::at(&fsd, 400);
        Ok(Some(udf))
    }

    /// Image sector of logical block `lbn` in partition reference `part`
    /// (u16::MAX: the physical partition directly).
    fn sector_of(&self, part: u16, lbn: u32) -> Option<u64> {
        let phys = match self.maps.get(part as usize) {
            _ if part == u16::MAX => lbn as u64,
            Some(PartMap::Physical) => lbn as u64,
            Some(PartMap::Metadata(exts)) => {
                let mut k = lbn as u64;
                let mut hit = None;
                for &(start, blocks) in exts {
                    if k < blocks as u64 {
                        hit = Some(start as u64 + k);
                        break;
                    }
                    k -= blocks as u64;
                }
                hit?
            }
            None => return None,
        };
        if phys >= self.part_len {
            return None;
        }
        Some(self.part_start + phys)
    }

    fn block(&self, r: &Reader, part: u16, lbn: u32) -> io::Result<Option<[u8; SECTOR]>> {
        match self.sector_of(part, lbn) {
            Some(s) => r.sector(s),
            None => Ok(None),
        }
    }

    /// A file entry: (is_dir, info length, allocation type, AD area or
    /// embedded data) for an ICB.
    fn entry(&self, r: &Reader, icb: LongAd) -> io::Result<Option<(bool, u64, u16, Vec<u8>)>> {
        let Some(b) = self.block(r, icb.part, icb.lbn)? else { return Ok(None) };
        let (base, ea, ad) = if tag_ok(&b, 261) {
            (176usize, le32(&b, 168) as usize, le32(&b, 172) as usize)
        } else if tag_ok(&b, 266) {
            (216, le32(&b, 208) as usize, le32(&b, 212) as usize)
        } else {
            return Ok(None);
        };
        let Some(start) = base.checked_add(ea) else { return Ok(None) };
        let Some(end) = start.checked_add(ad) else { return Ok(None) };
        if end > SECTOR {
            return Ok(None);
        }
        let file_type = b[16 + 11];
        let alloc = le16(&b, 16 + 18) & 7;
        Ok(Some((file_type == 4, le64(&b, 56), alloc, b[start..end].to_vec())))
    }

    fn is_dir(&self, r: &Reader, icb: LongAd) -> io::Result<bool> {
        Ok(self.entry(r, icb)?.is_some_and(|e| e.0))
    }

    /// The recorded extents of a file: (partition ref, lbn, bytes). None for
    /// embedded data.
    fn extents(&self, r: &Reader, icb: LongAd) -> io::Result<Option<Vec<(u16, u32, u64)>>> {
        let Some((_, _, alloc, mut ads)) = self.entry(r, icb)? else { return Ok(Some(Vec::new())) };
        let size = match alloc {
            0 => 8,
            1 => 16,
            3 => return Ok(None),
            _ => return Ok(Some(Vec::new())),
        };
        let mut out = Vec::new();
        // A file in many pieces continues its list in further blocks.
        for _ in 0..MAX_CONTINUATIONS {
            let mut more = None;
            for c in ads.chunks_exact(size) {
                let raw = le32(c, 0);
                let part = if size == 16 { le16(c, 8) } else { icb.part };
                let (len, lbn) = (raw & 0x3fff_ffff, le32(c, 4));
                if len == 0 || out.len() >= MAX_EXTENTS {
                    break;
                }
                match raw >> 30 {
                    0 => out.push((part, lbn, len as u64)),
                    3 => {
                        more = Some((part, lbn));
                        break;
                    }
                    _ => {} // not recorded
                }
            }
            let Some((part, lbn)) = more else { break };
            // An allocation extent descriptor: tag, previous one, length, list.
            let Some(b) = self.block(r, part, lbn)? else { break };
            if !tag_ok(&b, 258) {
                break;
            }
            let end = (24 + le32(&b, 20) as usize).min(SECTOR);
            ads = b[24..end].to_vec();
        }
        Ok(Some(out))
    }

    /// File contents, at most `max` bytes (None if the file is bigger).
    /// `truncate` reads the first `max` bytes of a bigger file instead.
    fn read(&self, r: &Reader, icb: LongAd, max: u64, truncate: bool) -> io::Result<Option<Vec<u8>>> {
        let Some((_, len, _, ads)) = self.entry(r, icb)? else { return Ok(None) };
        if len > max && !truncate {
            return Ok(None);
        }
        let want = len.min(max);
        let Some(exts) = self.extents(r, icb)? else {
            // Embedded in the entry.
            return Ok(Some(ads[..(want as usize).min(ads.len())].to_vec()));
        };
        let mut out = Vec::with_capacity(want as usize);
        for (part, lbn, bytes) in exts {
            let left = want - out.len() as u64;
            if left == 0 {
                break;
            }
            let take = bytes.min(left);
            // Contiguous in the physical partition only if every block maps
            // in sequence; read block by block to stay correct for the
            // metadata partition too.
            let blocks = take.div_ceil(SECTOR as u64);
            for i in 0..blocks {
                let Some(b) = self.block(r, part, lbn.wrapping_add(i as u32))? else { return Ok(None) };
                let n = (take - i * SECTOR as u64).min(SECTOR as u64) as usize;
                out.extend_from_slice(&b[..n]);
            }
        }
        if (out.len() as u64) < want {
            return Ok(None); // sparse or short: not something a disc has
        }
        Ok(Some(out))
    }

    fn list(&self, r: &Reader, dir: LongAd) -> io::Result<Vec<(Entry, Node)>> {
        let Some(data) = self.read(r, dir, MAX_DIR_BYTES, true)? else { return Ok(Vec::new()) };
        let mut out = Vec::new();
        let mut p = 0usize;
        while p + 38 <= data.len() && out.len() < MAX_DIR_ENTRIES {
            if le16(&data, p) != 257 {
                break; // not a file identifier descriptor
            }
            let chars = data[p + 18];
            let l_fi = data[p + 19] as usize;
            let icb = LongAd::at(&data, p + 20);
            let l_iu = le16(&data, p + 36) as usize;
            let name_at = p + 38 + l_iu;
            let rec = (38 + l_iu + l_fi + 3) & !3;
            if name_at + l_fi > data.len() {
                break;
            }
            let deleted = chars & 4 != 0;
            let parent = chars & 8 != 0;
            if !deleted && !parent && l_fi > 0 {
                if let Some(name) = dstring_name(&data[name_at..name_at + l_fi]) {
                    let is_dir = chars & 2 != 0;
                    let size = if is_dir { 0 } else { self.entry(r, icb)?.map(|e| e.1).unwrap_or(0) };
                    out.push((Entry { name, is_dir, size }, Node::Udf(icb)));
                }
            }
            p += rec;
        }
        Ok(out)
    }
}

/// A UDF file identifier (OSTA compressed unicode): 8-bit or 16-bit.
fn dstring_name(b: &[u8]) -> Option<String> {
    let s: String = match b[0] {
        8 => b[1..].iter().map(|&c| c as char).collect(),
        16 => char::decode_utf16(b[1..].chunks_exact(2).map(|c| u16::from_be_bytes([c[0], c[1]])))
            .map(|c| c.unwrap_or('\u{fffd}'))
            .collect(),
        _ => return None,
    };
    (!s.is_empty() && !s.contains(['/', '\\', '\0'])).then_some(s)
}

// ---- ISO 9660 (DVD images without UDF) ---------------------------------------

fn iso9660_root(r: &Reader) -> io::Result<Option<(u64, u32)>> {
    let Some(pvd) = r.sector(16)? else { return Ok(None) };
    if pvd[0] != 1 || &pvd[1..6] != b"CD001" {
        return Ok(None);
    }
    Ok(Some((le32(&pvd, 156 + 2) as u64, le32(&pvd, 156 + 10))))
}

fn iso9660_dir(r: &Reader, lba: u64, len: u64) -> io::Result<Vec<(Entry, Node)>> {
    let mut out = Vec::new();
    for s in 0..len.min(MAX_DIR_BYTES).div_ceil(SECTOR as u64) {
        let Some(b) = r.sector(lba + s)? else { break };
        let mut p = 0usize;
        while p < SECTOR && out.len() < MAX_DIR_ENTRIES {
            let rec_len = b[p] as usize;
            if rec_len == 0 {
                break;
            }
            if rec_len < 34 || p + rec_len > SECTOR {
                break;
            }
            let rec = &b[p..p + rec_len];
            let name_len = rec[32] as usize;
            if 33 + name_len <= rec_len {
                let raw = &rec[33..33 + name_len];
                if raw != [0] && raw != [1] {
                    let name = String::from_utf8_lossy(raw);
                    let name = name.split(';').next().unwrap_or("").trim_end_matches('.').to_string();
                    let is_dir = rec[25] & 2 != 0;
                    let (elba, elen) = (le32(rec, 2) as u64, le32(rec, 10) as u64);
                    if !name.is_empty() {
                        out.push((Entry { name, is_dir, size: if is_dir { 0 } else { elen } },
                                  Node::Iso { lba: elba, len: elen, is_dir }));
                    }
                }
            }
            p += rec_len;
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert_eq!(dstring_name(b"\x08VIDEO_TS").as_deref(), Some("VIDEO_TS"));
        assert_eq!(dstring_name(b"\x10\x00A\x00B").as_deref(), Some("AB"));
        assert_eq!(dstring_name(b"\x08a/b"), None);
        assert_eq!(dstring_name(b"\x07x"), None);
    }

    /// A flat DVD folder (VIDEO_TS files directly in it) reads as a disc with
    /// a VIDEO_TS of just its DVD files, both directly and as a virtual
    /// image; other files and folders next to them never show.
    #[test]
    fn flat_dvd_folders() {
        let dir = std::env::temp_dir().join(format!("beamdisc-flat-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("Extras")).unwrap();
        std::fs::write(dir.join("Extras").join("VTS_09_1.VOB"), b"x").unwrap();
        for (n, len) in [("video_ts.ifo", 2048), ("VIDEO_TS.BUP", 2048), ("VTS_01_0.IFO", 4096),
                         ("VTS_01_1.VOB", 8192), ("VTS_01_0.chunks", 10), ("notes.txt", 5),
                         ("VTS_1_1.VOB", 3)] {
            std::fs::write(dir.join(n), vec![7u8; len]).unwrap();
        }
        assert!(crate::vdisc::is_flat_dvd(&dir));
        let want = ["VIDEO_TS.BUP", "VIDEO_TS.IFO", "VTS_01_0.IFO", "VTS_01_1.VOB"];
        let names = |fs: &dyn DiscFs| {
            let mut v: Vec<String> = fs.list(&["VIDEO_TS"]).unwrap().unwrap().into_iter()
                .map(|e| e.name.to_ascii_uppercase()).collect();
            v.sort();
            v
        };

        let folder = open(&dir, false).unwrap();
        assert_eq!(names(&*folder), want);
        assert_eq!(folder.read(&["VIDEO_TS", "VIDEO_TS.IFO"], 1 << 20).unwrap().unwrap().len(), 2048);
        assert!(folder.read(&["VIDEO_TS", "notes.txt"], 1 << 20).unwrap().is_none());
        assert!(folder.read(&["Extras", "VTS_09_1.VOB"], 1 << 20).unwrap().is_none());
        assert!(folder.read(&["VIDEO_TS", "..", "notes.txt"], 1 << 20).unwrap().is_none());
        assert!(folder.list(&[]).unwrap().is_none());

        let img = crate::vdisc::VirtualImage::from_folder(&dir).unwrap();
        assert_eq!(img.kind, crate::vdisc::DiscKind::DvdVideo);
        let mut bytes = vec![0u8; img.size() as usize];
        assert_eq!(img.read_at(0, &mut bytes).unwrap(), bytes.len());
        let iso = std::env::temp_dir().join(format!("beamdisc-flat-{}.iso", std::process::id()));
        std::fs::write(&iso, &bytes).unwrap();
        let image = open(&iso, true).unwrap();
        assert_eq!(names(&*image), want);
        assert_eq!(image.read(&["VIDEO_TS", "VTS_01_1.VOB"], 1 << 20).unwrap().unwrap(), vec![7u8; 8192]);
        assert!(image.list(&["Extras"]).unwrap().is_none());

        // A real VIDEO_TS folder next to the files wins: not flat.
        std::fs::create_dir(dir.join("VIDEO_TS")).unwrap();
        assert!(!crate::vdisc::is_flat_dvd(&dir));
        std::fs::remove_dir_all(&dir).unwrap();
        std::fs::remove_file(&iso).unwrap();
    }

    /// An image made by the server itself (from a folder), then damaged the
    /// ways real ones are: every other copy of the same information is used.
    #[test]
    fn damaged_images_still_open() {
        let dir = std::env::temp_dir().join(format!("beamdisc-dmg-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("VIDEO_TS")).unwrap();
        for n in ["VIDEO_TS.IFO", "VTS_01_0.IFO", "VTS_01_1.VOB"] {
            std::fs::write(dir.join("VIDEO_TS").join(n), vec![7u8; 6144]).unwrap();
        }
        let img = crate::vdisc::VirtualImage::from_folder(&dir).unwrap();
        let mut good = vec![0u8; img.size() as usize];
        img.read_at(0, &mut good).unwrap();
        let iso = dir.join("x.iso");
        let opens = |bytes: &[u8]| {
            std::fs::write(&iso, bytes).unwrap();
            let fs = open(&iso, true)?;
            Ok::<_, io::Error>(fs.read(&["VIDEO_TS", "VTS_01_1.VOB"], 1 << 20)?.map(|b| b.len()))
        };
        assert_eq!(opens(&good).unwrap(), Some(6144));
        // The anchor moved to the end of the image.
        let mut b = good.clone();
        let a = b[256 * SECTOR..257 * SECTOR].to_vec();
        b[256 * SECTOR..257 * SECTOR].fill(0);
        b.extend(&a);
        assert_eq!(opens(&b).unwrap(), Some(6144));
        // The main volume descriptors gone: the reserve ones.
        let mut b = good.clone();
        let (len, loc) = (le32(&a, 16) as usize, le32(&a, 20) as usize);
        b[loc * SECTOR..][..len].fill(0);
        assert_eq!(opens(&b).unwrap(), Some(6144));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn garbage_images_are_refused() {
        let dir = std::env::temp_dir().join(format!("beamdisc-discfs-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (i, fill) in [0u8, 0xff, 0x41].into_iter().enumerate() {
            let p = dir.join(format!("g{i}.iso"));
            std::fs::write(&p, vec![fill; 300 * SECTOR]).unwrap();
            assert!(open(&p, true).is_err());
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
