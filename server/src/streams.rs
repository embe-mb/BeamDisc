//! What a DVD title's sound really is, read from the sound itself: the
//! number of speakers, and whether two channels hide surround sound.
//!
//! A title set's table (structure.rs) declares a channel count for each
//! audio stream, but some discs get it wrong, and it can't tell plain stereo
//! from Dolby Surround. Every audio format starts each frame with a header
//! that does, so a few short stretches of the film are looked at. Only the
//! headers are read: nothing is decoded or kept.
//!
//! The data is untrusted: every offset is checked, and the amount read is
//! fixed. Encrypted packs are passed over.

use std::collections::HashMap;

use crate::discfs::{DiscFs, Entry};
use crate::structure::{be16, u8at};

/// Places looked at, spread over the film, and blocks read at each (half a
/// megabyte: enough for every audio stream to have come by).
const PLACES: u64 = 4;
const BLOCKS: u64 = 256;

/// One audio stream, as its headers describe it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct Sound {
    /// Speakers, without the subwoofer.
    pub main: u8,
    pub subwoofer: bool,
    /// Marked as Dolby Surround: two channels holding four.
    pub surround: bool,
}

impl Sound {
    pub fn channels(self) -> u8 {
        self.main + self.subwoofer as u8
    }

    /// "5.1", "2.0", "1.0"...
    pub fn layout(self) -> String {
        format!("{}.{}", self.main, self.subwoofer as u8)
    }
}

/// The audio streams found in a title made of `cells` (first and last VOBU
/// of each, in blocks from the start of the title set's video), by the
/// stream ids structure.rs uses.
pub fn listen(fs: &dyn DiscFs, entries: &[Entry], vts: u8, cells: &[(u32, u32)]) -> HashMap<u16, Sound> {
    let total: u64 = cells.iter().map(|&(a, b)| (b as u64 + 1).saturating_sub(a as u64)).sum();
    let mut want = Vec::new();
    for k in 0..PLACES {
        // The middle of each share: the very start is often a logo.
        let mut at = total * (2 * k + 1) / (2 * PLACES);
        for &(a, b) in cells {
            let len = (b as u64 + 1).saturating_sub(a as u64);
            if at < len {
                want.extend((0..BLOCKS).map(|n| a as u64 + at + n));
                break;
            }
            at -= len;
        }
    }
    want.sort_unstable();
    want.dedup();
    let mut votes: HashMap<(u16, Sound), usize> = HashMap::new();
    // The video is split over VTS_nn_1.VOB to VTS_nn_9.VOB, counted as one.
    let mut base = 0;
    for part in 1..=9 {
        let name = format!("VTS_{vts:02}_{part}.VOB");
        let Some(e) = entries.iter().find(|e| !e.is_dir && e.name.eq_ignore_ascii_case(&name)) else { break };
        let end = base + e.size / 2048;
        let here: Vec<u64> = want.iter().filter(|&&n| n >= base && n < end).map(|n| n - base).collect();
        if !here.is_empty() {
            for b in fs.blocks(&["VIDEO_TS", &name], &here).unwrap_or_default().into_iter().flatten() {
                if let Some(found) = pack(&b) {
                    *votes.entry(found).or_default() += 1;
                }
            }
        }
        base = end;
    }
    // What most of a stream's headers say: a logo or a damaged frame can differ.
    let mut votes: Vec<_> = votes.into_iter().collect();
    votes.sort_by_key(|&((id, s), n)| (n, id, s.main, s.subwoofer, s.surround));
    votes.into_iter().map(|((id, s), _)| (id, s)).collect()
}

/// The audio header in one 2048-byte pack, if it holds one.
fn pack(b: &[u8]) -> Option<(u16, Sound)> {
    if b.get(..4)? != [0, 0, 1, 0xBA] {
        return None;
    }
    let p = 14 + (u8at(b, 13)? & 7) as usize;
    if b.get(p..p + 3)? != [0, 0, 1] || u8at(b, p + 6)? & 0x30 != 0 {
        return None; // not a packet, or encrypted
    }
    let id = u8at(b, p + 3)?;
    let end = (p + 6 + be16(b, p + 4)? as usize).min(b.len());
    let data = b.get(p + 9 + u8at(b, p + 8)? as usize..end)?;
    if id & 0xF8 == 0xC0 {
        return Some((0x1C0 + (id & 7) as u16, mpeg(data)?));
    }
    if id != 0xBD {
        return None;
    }
    let sub = u8at(data, 0)?;
    // Where the first frame starts, counted from the header's own last byte.
    let frame = |d: &[u8]| Some(be16(d, 2)?).filter(|&n| n > 0).map(|n| 3 + n as usize);
    let s = match sub {
        0x80..=0x87 => ac3(data.get(frame(data)?..)?)?,
        0x88..=0x8F => dts(data.get(frame(data)?..)?)?,
        0xA0..=0xA7 => Sound { main: (u8at(data, 5)? & 7) + 1, ..Default::default() },
        _ => return None,
    };
    Some((sub as u16, s))
}

fn ac3(b: &[u8]) -> Option<Sound> {
    if be16(b, 0)? != 0x0B77 || u8at(b, 5)? >> 3 > 10 {
        return None;
    }
    // acmod (3 bits), then two each for a centre, surrounds and, with plain
    // left and right, the Dolby Surround mark; then the subwoofer.
    let bits = be16(b, 6)?;
    let mode = bits >> 13;
    let mut at = 13;
    if mode & 1 != 0 && mode != 1 {
        at -= 2;
    }
    if mode & 4 != 0 {
        at -= 2;
    }
    let mut surround = false;
    if mode == 2 {
        at -= 2;
        surround = (bits >> at) & 3 == 2;
    }
    Some(Sound { main: [2, 1, 2, 3, 3, 4, 4, 5][mode as usize], subwoofer: (bits >> (at - 1)) & 1 == 1, surround })
}

fn dts(b: &[u8]) -> Option<Sound> {
    if b.get(..4)? != [0x7F, 0xFE, 0x80, 0x01] {
        return None;
    }
    let bits = b.get(4..12)?.iter().fold(0u64, |a, &x| a << 8 | x as u64);
    let take = |at: u32, n: u32| (bits >> (64 - at - n)) & ((1 << n) - 1);
    let main = match take(28, 6) { 0 => 1, 1..=4 => 2, 5 | 6 => 3, 7 | 8 => 4, 9 => 5, 10..=12 => 6, _ => return None };
    Some(Sound { main, subwoofer: matches!(take(53, 2), 1 | 2), surround: false })
}

fn mpeg(b: &[u8]) -> Option<Sound> {
    // Frames start anywhere in the packet. A header: 11 bits set, layer II,
    // a real bit rate and sample rate.
    let h = b.windows(4).find(|h| h[0] == 0xFF && h[1] & 0xFE == 0xFC && !matches!(h[2] >> 4, 0 | 15) && h[2] & 0x0C == 4)?;
    Some(Sound { main: if h[3] >> 6 == 3 { 1 } else { 2 }, ..Default::default() })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sound(main: u8, subwoofer: bool, surround: bool) -> Sound {
        Sound { main, subwoofer, surround }
    }

    /// A pack with one private stream packet holding `data`.
    fn packed(data: &[u8]) -> Vec<u8> {
        let mut b = vec![0, 0, 1, 0xBA];
        b.resize(14, 0);
        b.extend([0, 0, 1, 0xBD]);
        b.extend((data.len() as u16 + 3).to_be_bytes());
        b.extend([0x80, 0, 0]);
        b.extend(data);
        b
    }

    #[test]
    fn ac3_headers() {
        let h = |bits: u16| [0x0B, 0x77, 0, 0, 0, 0x40, (bits >> 8) as u8, bits as u8];
        assert_eq!(ac3(&h(0b111_01_01_1 << 8)), Some(sound(5, true, false)));
        assert_eq!(ac3(&h(0b111_01_01_0 << 8)), Some(sound(5, false, false)));
        assert_eq!(ac3(&h(0b010_10_0_00 << 8)), Some(sound(2, false, true)));
        assert_eq!(ac3(&h(0b010_01_0_00 << 8)), Some(sound(2, false, false)));
        assert_eq!(ac3(&h(0b001_0_0000 << 8)), Some(sound(1, false, false)));
        assert_eq!(ac3(&[0; 8]), None);
        assert_eq!((sound(5, true, false).layout(), sound(5, true, false).channels()), ("5.1".into(), 6));
    }

    #[test]
    fn dts_headers() {
        // Six channels as five and a subwoofer: AMODE 9, LFF 2.
        let bits: u64 = 9 << (64 - 34) | 2 << (64 - 55);
        let mut b = vec![0x7F, 0xFE, 0x80, 0x01];
        b.extend(bits.to_be_bytes());
        assert_eq!(dts(&b), Some(sound(5, true, false)));
    }

    #[test]
    fn packs() {
        // The frame starts after the end of an earlier one.
        let d = [0x81, 1, 0, 3, 0xAA, 0xAA, 0x0B, 0x77, 0, 0, 0, 0x40, 0b0101_0000, 0];
        assert_eq!(pack(&packed(&d)), Some((0x81, sound(2, false, true))));
        let mut locked = packed(&d);
        locked[14 + 6] |= 0x10;
        assert_eq!(pack(&locked), None);
        assert_eq!(pack(&packed(&[0xA0, 7, 0, 4, 0, 0x01, 0x80, 0])), Some((0xA0, sound(2, false, false))));
    }

    #[test]
    fn junk_doesnt_panic() {
        let mut x = 1u32;
        for _ in 0..20_000 {
            let mut b: Vec<u8> = (0..64).map(|_| {
                x = x.wrapping_mul(1664525).wrapping_add(1013904223);
                (x >> 24) as u8
            }).collect();
            let _ = (ac3(&b), dts(&b), mpeg(&b));
            b[..4].copy_from_slice(&[0, 0, 1, 0xBA]);
            b[13] = 0;
            b[14..18].copy_from_slice(&[0, 0, 1, 0xBD]);
            b[20] = 0;
            let _ = pack(&b);
            b.truncate(x as usize % 64);
            let _ = pack(&b);
        }
    }
}
