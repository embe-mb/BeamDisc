//! Identify what kind of disc an .iso holds, from a handful of sectors.
//!
//! The file is untrusted: every offset and length read from it is checked
//! against fixed bounds before use, and the probe reads at most a few dozen
//! sectors. It never needs to be right in every case. The player works the
//! kind out itself; this is only for the library listing.
//!
//!  - Blu-ray discs use UDF 2.50 or newer; DVDs use UDF 1.02. The UDF
//!    revision is in the Logical Volume Descriptor's domain identifier.
//!    Those, and any image the checks below don't settle, are looked at
//!    through their folders (BDMV, VIDEO_TS) instead.
//!  - DVDs also carry an ISO 9660 file system, whose root directory says
//!    whether there is a VIDEO_TS and an AUDIO_TS (with AUDIO_TS.IFO).
//!  - For DVD-Video, a sample of the title VOB sectors says whether the
//!    image is still CSS-encrypted (see css.rs).

use std::fs::File;
use std::io;
use std::path::Path;

use crate::vdisc::DiscKind;

const SECTOR: usize = 2048;
const MAX_DIR_BYTES: u32 = 64 * 1024;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Probe {
    pub kind: Option<DiscKind>,
    /// Some(true) for a CSS-encrypted DVD-Video, None if not checked or
    /// not known.
    pub encrypted: Option<bool>,
}

pub fn probe(path: &Path) -> io::Result<Probe> {
    if crate::vcd::is_cue_name(&path.to_string_lossy()) {
        return Ok(Probe { kind: crate::vcd::Vcd::open(path).ok().map(|_| DiscKind::VideoCd), encrypted: None });
    }
    let f = File::open(path)?;
    let size = f.metadata()?.len();
    let r = Reader { f, size };

    if udf_revision(&r)?.unwrap_or(0) < 0x0250 {
        if let Some((kind, video_ts)) = iso9660_dvd_kind(&r)? {
            let encrypted = if kind == DiscKind::DvdVideo { css_check(&r, &video_ts)? } else { None };
            return Ok(Probe { kind: Some(kind), encrypted });
        }
    }
    // A Blu-ray, or a disc made in an unusual way (a DVD with only UDF, a
    // Blu-ray folder burnt with an older UDF): its folders say what it is.
    drop(r);
    Ok(probe_folders(path))
}

/// What a disc image is by the folders in it, and whether it is encrypted.
fn probe_folders(path: &Path) -> Probe {
    let Ok(fs) = crate::discfs::open(path, true) else { return Probe::default() };
    let list = |d: &str| fs.list(&[d]).ok().flatten().unwrap_or_default();
    if !list("BDMV").is_empty() {
        return Probe { kind: Some(DiscKind::Bluray), encrypted: crate::aacs::check(fs.as_ref()) };
    }
    if !list("HVDVD_TS").is_empty() {
        return match crate::hddvd::HdDvd::open(path, true) {
            Ok(d) => Probe { kind: Some(DiscKind::HdDvd), encrypted: d.encrypted().ok() },
            Err(_) => Probe::default(),
        };
    }
    if list("AUDIO_TS").iter().any(|e| e.name.eq_ignore_ascii_case("AUDIO_TS.IFO")) {
        return Probe { kind: Some(DiscKind::DvdAudio), encrypted: None };
    }
    let video_ts = list("VIDEO_TS");
    if video_ts.is_empty() {
        return Probe::default();
    }
    let mut vobs: Vec<_> = video_ts.iter().filter(|e| !e.is_dir && crate::css::is_title_vob(&e.name)).collect();
    vobs.sort_by(|a, b| a.name.cmp(&b.name));
    let (mut av, mut scr) = (0, 0);
    let each = crate::css::SAMPLES.div_ceil(vobs.len().max(1));
    for e in vobs.iter().take(crate::css::SAMPLES) {
        let points = crate::css::sample_points(&[(0, e.size / SECTOR as u64)], each);
        for b in fs.blocks(&["VIDEO_TS", &e.name], &points).unwrap_or_default().iter().flatten() {
            if let Some(x) = crate::css::sector_scrambled(b) {
                av += 1;
                scr += x as usize;
            }
        }
    }
    Probe { kind: Some(DiscKind::DvdVideo), encrypted: crate::css::verdict(av, scr) }
}

/// Sample the title VOBs listed in VIDEO_TS for CSS scrambling.
fn css_check(r: &Reader, video_ts: &[(String, bool, u64, u32)]) -> io::Result<Option<bool>> {
    let mut extents: Vec<(u64, u64)> = video_ts.iter()
        .filter(|(n, d, _, _)| !*d && crate::css::is_title_vob(n))
        .map(|(_, _, lba, len)| (*lba, (*len as u64) / SECTOR as u64))
        .filter(|e| e.1 > 0)
        .take(99 * 9)
        .collect();
    extents.sort();
    let (mut av, mut scr) = (0, 0);
    for s in crate::css::sample_points(&extents, crate::css::SAMPLES) {
        // sector() refuses anything past the end of the image.
        if let Some(b) = r.sector(s)? {
            if let Some(x) = crate::css::sector_scrambled(&b) {
                av += 1;
                scr += x as usize;
            }
        }
    }
    Ok(crate::css::verdict(av, scr))
}

struct Reader {
    f: File,
    size: u64,
}

impl Reader {
    fn sector(&self, lba: u64) -> io::Result<Option<[u8; SECTOR]>> {
        let off = lba.checked_mul(SECTOR as u64);
        match off {
            Some(off) if off + SECTOR as u64 <= self.size => {
                let mut b = [0u8; SECTOR];
                read_exact_at(&self.f, &mut b, off)?;
                Ok(Some(b))
            }
            _ => Ok(None),
        }
    }
}

fn u16le(b: &[u8], o: usize) -> u16 {
    u16::from_le_bytes([b[o], b[o + 1]])
}
fn u32le(b: &[u8], o: usize) -> u32 {
    u32::from_le_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]])
}

fn tag_ok(b: &[u8], id: u16) -> bool {
    let sum = b[..16].iter().enumerate().filter(|(i, _)| *i != 4)
        .fold(0u8, |s, (_, x)| s.wrapping_add(*x));
    sum == b[4] && u16le(b, 0) == id
}

/// UDF revision from the LVD, if the image has a valid UDF volume.
fn udf_revision(r: &Reader) -> io::Result<Option<u16>> {
    let Some(avdp) = r.sector(256)? else { return Ok(None) };
    if !tag_ok(&avdp, 2) {
        return Ok(None);
    }
    let vds_len = u32le(&avdp, 16) as u64;
    let vds_loc = u32le(&avdp, 20) as u64;
    let sectors = (vds_len / SECTOR as u64).min(32); // bounded walk
    for i in 0..sectors {
        let Some(d) = r.sector(vds_loc + i)? else { break };
        if tag_ok(&d, 8) {
            break; // terminating descriptor
        }
        if tag_ok(&d, 6) {
            // Domain identifier regid at 216; revision is the suffix's first u16.
            if &d[217..236] == b"*OSTA UDF Compliant" {
                return Ok(Some(u16le(&d, 216 + 24)));
            }
        }
    }
    Ok(None)
}

type DirEntries = Vec<(String, bool, u64, u32)>;

/// From the ISO 9660 root directory: DVD-Audio if AUDIO_TS holds
/// AUDIO_TS.IFO, DVD-Video if there's a VIDEO_TS. Also returns the VIDEO_TS
/// entries (empty if there's none).
fn iso9660_dvd_kind(r: &Reader) -> io::Result<Option<(DiscKind, DirEntries)>> {
    let Some(pvd) = r.sector(16)? else { return Ok(None) };
    if pvd[0] != 1 || &pvd[1..6] != b"CD001" {
        return Ok(None);
    }
    // Root directory record at 156 (ECMA-119 8.4.18).
    let root = &pvd[156..190];
    let (lba, len) = (u32le(root, 2) as u64, u32le(root, 10));
    let entries = read_dir(r, lba, len)?;
    let find = |name: &str| entries.iter().find(|(n, d, _, _)| *d && n == name).map(|(_, _, l, s)| (*l, *s));
    if let Some((alba, alen)) = find("AUDIO_TS") {
        let audio = read_dir(r, alba, alen)?;
        if audio.iter().any(|(n, d, _, _)| !d && n.starts_with("AUDIO_TS.IFO")) {
            return Ok(Some((DiscKind::DvdAudio, Vec::new())));
        }
    }
    match find("VIDEO_TS") {
        Some((vlba, vlen)) => Ok(Some((DiscKind::DvdVideo, read_dir(r, vlba, vlen)?))),
        None => Ok(None),
    }
}

/// Entries of an ISO 9660 directory: (name, is_dir, extent lba, data length).
fn read_dir(r: &Reader, lba: u64, len: u32) -> io::Result<DirEntries> {
    let mut out = Vec::new();
    let sectors = (len.min(MAX_DIR_BYTES) as u64).div_ceil(SECTOR as u64);
    for s in 0..sectors {
        let Some(b) = r.sector(lba + s)? else { break };
        let mut p = 0usize;
        // Records never cross a sector; a zero length byte pads to the next.
        while p < SECTOR {
            let rec_len = b[p] as usize;
            if rec_len == 0 {
                break;
            }
            if rec_len < 34 || p + rec_len > SECTOR {
                break; // malformed: stop rather than guess
            }
            let rec = &b[p..p + rec_len];
            let name_len = rec[32] as usize;
            if 33 + name_len <= rec_len {
                let raw = &rec[33..33 + name_len];
                if raw != [0] && raw != [1] {
                    let name = String::from_utf8_lossy(raw).to_ascii_uppercase();
                    out.push((name, rec[25] & 2 != 0, u32le(rec, 2) as u64, u32le(rec, 10)));
                }
            }
            p += rec_len;
        }
    }
    Ok(out)
}

#[cfg(unix)]
pub(crate) fn read_exact_at(f: &File, buf: &mut [u8], off: u64) -> io::Result<()> {
    use std::os::unix::fs::FileExt;
    f.read_exact_at(buf, off)
}

#[cfg(windows)]
pub(crate) fn read_exact_at(f: &File, buf: &mut [u8], mut off: u64) -> io::Result<()> {
    use std::os::windows::fs::FileExt;
    let mut done = 0;
    while done < buf.len() {
        let n = f.seek_read(&mut buf[done..], off)?;
        if n == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        done += n;
        off += n as u64;
    }
    Ok(())
}
