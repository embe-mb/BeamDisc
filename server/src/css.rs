//! Is a DVD-Video still CSS-encrypted?
//!
//! BeamDisc plays decrypted backups. An image ripped without removing CSS
//! still has readable menus and file system, but its audio and video packets
//! are scrambled, and players fail on them in confusing ways ("Error decoding
//! audio", no picture). The library flags such discs so the client can say
//! so instead.
//!
//! Every MPEG-2 PES packet header carries two PES_scrambling_control bits.
//! A few dozen sectors sampled across the title VOBs (VTS_xx_1..9.VOB) are
//! enough: on a CSS disc a large share of the audio/video packets have them
//! set, on a decrypted one none do. The data is untrusted: only fixed
//! offsets inside one 2048-byte sector are read.

pub const SECTOR: usize = 2048;
/// Sectors sampled per disc: a few hundred milliseconds on a hard drive.
pub const SAMPLES: usize = 48;

/// Some(true) if the sector is a scrambled audio/video pack, Some(false) if
/// it's a clear one, None if it isn't an audio/video pack at all (navigation,
/// padding, or not MPEG-2 program stream data).
pub fn sector_scrambled(b: &[u8; SECTOR]) -> Option<bool> {
    // MPEG-2 pack header: start code, then '01' marker bits.
    if b[..4] != [0, 0, 1, 0xba] || b[4] & 0xc0 != 0x40 {
        return None;
    }
    let off = 14 + (b[13] & 7) as usize; // plus 0..7 stuffing bytes: at most 21
    if b[off..off + 3] != [0, 0, 1] {
        return None;
    }
    match b[off + 3] {
        0xbd | 0xc0..=0xef => Some(b[off + 6] & 0x30 != 0), // private 1 (AC-3/DTS/LPCM/subs), MPEG audio, video
        _ => None,                                          // nav (0xbf), padding (0xbe), system (0xbb)...
    }
}

/// The verdict from the samples: None if there were too few audio/video
/// packets to tell.
pub fn verdict(av_packets: usize, scrambled: usize) -> Option<bool> {
    if av_packets < 4 {
        return None;
    }
    // CSS rips: 20-35% in practice. Decrypted: 0. Allow a stray bit.
    Some(scrambled * 20 > av_packets)
}

/// Sector numbers to sample, spread evenly over the given extents
/// (start sector, length in sectors). At most `n`.
pub fn sample_points(extents: &[(u64, u64)], n: usize) -> Vec<u64> {
    let total: u64 = extents.iter().map(|e| e.1).fold(0u64, |a, b| a.saturating_add(b));
    if total == 0 || n == 0 {
        return Vec::new();
    }
    let n = (n as u64).min(total);
    let mut out = Vec::with_capacity(n as usize);
    for i in 0..n {
        // Middle of each of n equal slices of the concatenated extents.
        let mut k = (total / n) * i + total / n / 2;
        for &(start, len) in extents {
            if k < len {
                out.push(start.saturating_add(k));
                break;
            }
            k -= len;
        }
    }
    out
}

/// A title VOB name: VTS_nn_m.VOB with m in 1..9 (m = 0 is the menu VOB,
/// which is often clear even on CSS discs). An ISO 9660 ";1" version suffix
/// is allowed. Case-insensitive.
pub fn is_title_vob(name: &str) -> bool {
    let name = name.split(';').next().unwrap_or("");
    let b = name.as_bytes();
    b.len() == 12
        && b[..4].eq_ignore_ascii_case(b"VTS_")
        && b[4].is_ascii_digit()
        && b[5].is_ascii_digit()
        && b[6] == b'_'
        && (b'1'..=b'9').contains(&b[7])
        && b[8..].eq_ignore_ascii_case(b".VOB")
}

/// Check a disc folder: samples the title VOBs in its VIDEO_TS. None if
/// there aren't any (or too few audio/video packets to tell).
pub fn check_folder(disc: &std::path::Path) -> std::io::Result<Option<bool>> {
    use std::fs;
    let video_ts = match fs::read_dir(disc)?.flatten().find(|e| {
        e.file_name().to_str().is_some_and(|n| n.eq_ignore_ascii_case("VIDEO_TS"))
            && e.file_type().is_ok_and(|t| t.is_dir())
    }) {
        Some(e) => e.path(),
        None if crate::vdisc::is_flat_dvd(disc) => disc.to_path_buf(),
        None => return Ok(None),
    };
    let mut files = Vec::new();
    for e in fs::read_dir(video_ts)?.flatten() {
        let Ok(t) = e.file_type() else { continue };
        if !t.is_file() || !e.file_name().to_str().is_some_and(is_title_vob) {
            continue; // links and anything else are skipped
        }
        let len = e.metadata()?.len() / SECTOR as u64;
        if len > 0 {
            files.push((e.path(), len));
        }
    }
    files.sort();
    if files.len() > 99 * 9 {
        return Ok(None); // not a real VIDEO_TS
    }
    // One extent per file, numbered consecutively.
    let mut extents = Vec::with_capacity(files.len());
    let mut at = 0u64;
    for (_, len) in &files {
        extents.push((at, *len));
        at += len;
    }
    let mut av = 0;
    let mut scr = 0;
    let mut open: Option<(usize, fs::File)> = None;
    for s in sample_points(&extents, SAMPLES) {
        let Some(i) = extents.iter().position(|&(st, len)| s >= st && s < st + len) else { continue };
        if open.as_ref().map(|(j, _)| *j) != Some(i) {
            open = Some((i, fs::File::open(&files[i].0)?));
        }
        let f = &open.as_ref().unwrap().1;
        let mut b = [0u8; SECTOR];
        if crate::isoprobe::read_exact_at(f, &mut b, (s - extents[i].0) * SECTOR as u64).is_err() {
            continue; // file shrank meanwhile
        }
        if let Some(x) = sector_scrambled(&b) {
            av += 1;
            scr += x as usize;
        }
    }
    Ok(verdict(av, scr))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pack(stream: u8, scrambled: bool, stuffing: u8) -> [u8; SECTOR] {
        let mut b = [0u8; SECTOR];
        b[..4].copy_from_slice(&[0, 0, 1, 0xba]);
        b[4] = 0x44;
        b[13] = 0xf8 | stuffing;
        let o = 14 + stuffing as usize;
        b[o..o + 4].copy_from_slice(&[0, 0, 1, stream]);
        b[o + 6] = if scrambled { 0x90 } else { 0x80 };
        b
    }

    #[test]
    fn classifies_packets() {
        assert_eq!(sector_scrambled(&pack(0xe0, true, 0)), Some(true));
        assert_eq!(sector_scrambled(&pack(0xbd, false, 7)), Some(false));
        assert_eq!(sector_scrambled(&pack(0xbf, true, 0)), None); // nav pack
        assert_eq!(sector_scrambled(&[0u8; SECTOR]), None);
        assert_eq!(sector_scrambled(&[0xffu8; SECTOR]), None);
    }

    #[test]
    fn verdicts() {
        assert_eq!(verdict(3, 3), None);
        assert_eq!(verdict(60, 0), Some(false));
        assert_eq!(verdict(60, 2), Some(false));
        assert_eq!(verdict(64, 14), Some(true));
    }

    #[test]
    fn samples_spread_over_extents() {
        let p = sample_points(&[(100, 10), (1000, 10)], 4);
        assert_eq!(p.len(), 4);
        assert!(p[..2].iter().all(|&s| (100..110).contains(&s)));
        assert!(p[2..].iter().all(|&s| (1000..1010).contains(&s)));
        assert_eq!(sample_points(&[(0, 3)], 48).len(), 3);
        assert!(sample_points(&[], 48).is_empty());
        assert!(sample_points(&[(u64::MAX - 1, u64::MAX)], 48).len() <= 48);
    }

    #[test]
    fn title_vob_names() {
        assert!(is_title_vob("VTS_01_1.VOB"));
        assert!(is_title_vob("vts_12_9.vob;1"));
        assert!(!is_title_vob("VTS_01_0.VOB"));
        assert!(!is_title_vob("VIDEO_TS.VOB"));
        assert!(!is_title_vob("VTS_01_1.VOB.bak"));
    }
}
