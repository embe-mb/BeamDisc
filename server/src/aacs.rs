//! Is a Blu-ray still AACS-encrypted?
//!
//! BeamDisc plays decrypted backups. The AACS folder doesn't say whether one
//! is: most decrypted copies keep it. The video does. A Blu-ray stream is
//! made of 6144-byte units of 32 packets, 192 bytes each, and every packet
//! has the byte 0x47 at its fifth place. Encryption leaves only the first 16
//! bytes of a unit readable, so on an encrypted disc the first packet has
//! its 0x47 and the others don't.
//!
//! A few units spread over the largest stream are enough. Nothing is
//! decrypted, and only fixed offsets inside one block are read.

use crate::discfs::DiscFs;

const SAMPLES: u64 = 16;
/// Blocks of 2048 bytes in a unit.
const UNIT: u64 = 3;

/// Some(true) for the first block of an encrypted unit, Some(false) for a
/// clear one, None if it isn't the start of a unit.
pub fn unit_encrypted(b: &[u8; 2048]) -> Option<bool> {
    if b[4] != 0x47 {
        return None;
    }
    let synced = (1..10).filter(|i| b[4 + i * 192] == 0x47).count();
    match synced {
        9 => Some(false),
        // By chance one byte in 256 is right.
        0..=2 => Some(true),
        _ => None, // damaged
    }
}

/// Check a disc by its largest stream. None if there's nothing to tell by.
pub fn check(fs: &dyn DiscFs) -> Option<bool> {
    let streams = fs.list(&["BDMV", "STREAM"]).ok()??;
    let big = streams.iter()
        .filter(|e| !e.is_dir && e.name.to_ascii_uppercase().ends_with(".M2TS"))
        .max_by_key(|e| e.size)?;
    let units = big.size / (UNIT * 2048);
    let n = SAMPLES.min(units);
    let at: Vec<u64> = (0..n).map(|i| (units / n * i + units / n / 2) * UNIT).collect();
    let blocks = fs.blocks(&["BDMV", "STREAM", &big.name], &at).ok()?;
    let seen: Vec<bool> = blocks.iter().flatten().filter_map(unit_encrypted).collect();
    if seen.len() < 4 {
        return None;
    }
    Some(seen.iter().filter(|&&x| x).count() * 2 > seen.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn units() {
        let mut clear = [0u8; 2048];
        for i in 0..11 {
            clear[(4 + i * 192).min(2047)] = 0x47;
        }
        assert_eq!(unit_encrypted(&clear), Some(false));
        let mut enc = [0xA5u8; 2048];
        enc[4] = 0x47;
        assert_eq!(unit_encrypted(&enc), Some(true));
        assert_eq!(unit_encrypted(&[0u8; 2048]), None);
        assert_eq!(unit_encrypted(&[0x47u8; 2048]), Some(false));
    }
}
