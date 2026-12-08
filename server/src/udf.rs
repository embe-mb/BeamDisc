//! Encoders for the ECMA-167 / UDF 1.02 structures the virtual image needs.
//!
//! Everything here writes into fixed-size buffers that the caller sizes from
//! constants, so a bad input can't make a descriptor grow past its block.

use std::time::{SystemTime, UNIX_EPOCH};

pub const BLOCK: usize = 2048;

// Tag identifiers (ECMA-167 3/7.2.1, 4/7.2.1).
pub const TAG_PVD: u16 = 1;
pub const TAG_AVDP: u16 = 2;
pub const TAG_PD: u16 = 5;
pub const TAG_LVD: u16 = 6;
pub const TAG_USD: u16 = 7;
pub const TAG_TD: u16 = 8;
pub const TAG_LVID: u16 = 9;
pub const TAG_FSD: u16 = 256;
pub const TAG_FID: u16 = 257;
pub const TAG_FE: u16 = 261;

pub const UDF_REVISION: u16 = 0x0102;
const DESCRIPTOR_VERSION: u16 = 2; // NSR02 / UDF 1.02

/// CRC-ITU-T (polynomial 0x1021, initial value 0), as ECMA-167 3/7.2.6.
pub fn crc_itut(data: &[u8]) -> u16 {
    let mut crc: u16 = 0;
    for &b in data {
        crc ^= (b as u16) << 8;
        for _ in 0..8 {
            crc = if crc & 0x8000 != 0 { (crc << 1) ^ 0x1021 } else { crc << 1 };
        }
    }
    crc
}

pub fn put_u16(buf: &mut [u8], off: usize, v: u16) {
    buf[off..off + 2].copy_from_slice(&v.to_le_bytes());
}
pub fn put_u32(buf: &mut [u8], off: usize, v: u32) {
    buf[off..off + 4].copy_from_slice(&v.to_le_bytes());
}
pub fn put_u64(buf: &mut [u8], off: usize, v: u64) {
    buf[off..off + 8].copy_from_slice(&v.to_le_bytes());
}

/// Fill in the 16-byte descriptor tag at the start of `desc`, with a CRC over
/// the `desc.len() - 16` bytes after it. Call last, once the body is final.
pub fn finish_tag(desc: &mut [u8], id: u16, location: u32) {
    assert!(desc.len() >= 16 && desc.len() - 16 <= u16::MAX as usize);
    put_u16(desc, 0, id);
    put_u16(desc, 2, DESCRIPTOR_VERSION);
    desc[5] = 0;
    put_u16(desc, 6, 1); // tag serial number
    let crc = crc_itut(&desc[16..]);
    put_u16(desc, 8, crc);
    put_u16(desc, 10, (desc.len() - 16) as u16);
    put_u32(desc, 12, location);
    let sum = desc[..16]
        .iter()
        .enumerate()
        .filter(|(i, _)| *i != 4)
        .fold(0u8, |s, (_, b)| s.wrapping_add(*b));
    desc[4] = sum;
}

/// charspec "OSTA Compressed Unicode" (UDF 2.1.2), 64 bytes.
pub fn put_charspec(buf: &mut [u8], off: usize) {
    buf[off] = 0;
    let id = b"OSTA Compressed Unicode";
    buf[off + 1..off + 1 + id.len()].copy_from_slice(id);
}

/// d-string of `len` bytes (ECMA-167 1/7.2.12) with 8-bit compressed
/// unicode. `text` must be ASCII and fit; callers sanitize names first.
pub fn put_dstring(buf: &mut [u8], off: usize, len: usize, text: &str) {
    let field = &mut buf[off..off + len];
    field.fill(0);
    let bytes = text.as_bytes();
    assert!(text.is_ascii() && bytes.len() <= len - 2);
    if bytes.is_empty() {
        return;
    }
    field[0] = 8;
    field[1..1 + bytes.len()].copy_from_slice(bytes);
    field[len - 1] = (1 + bytes.len()) as u8;
}

/// File identifier bytes for a FID: compression id 8, then the name.
pub fn file_identifier(name: &str) -> Vec<u8> {
    assert!(name.is_ascii() && !name.is_empty() && name.len() <= 254);
    let mut v = Vec::with_capacity(1 + name.len());
    v.push(8);
    v.extend_from_slice(name.as_bytes());
    v
}

/// regid / entity identifier (ECMA-167 1/7.4), 32 bytes.
pub fn put_regid(buf: &mut [u8], off: usize, ident: &[u8], suffix: &[u8]) {
    assert!(ident.len() <= 23 && suffix.len() <= 8);
    buf[off..off + 32].fill(0);
    buf[off + 1..off + 1 + ident.len()].copy_from_slice(ident);
    buf[off + 24..off + 24 + suffix.len()].copy_from_slice(suffix);
}

pub fn put_domain_regid(buf: &mut [u8], off: usize) {
    let rev = UDF_REVISION.to_le_bytes();
    put_regid(buf, off, b"*OSTA UDF Compliant", &[rev[0], rev[1], 0]);
}

pub fn put_impl_regid(buf: &mut [u8], off: usize) {
    put_regid(buf, off, b"*BeamDisc", &[]);
}

/// extent_ad (ECMA-167 3/7.1): length in bytes, location in sectors.
pub fn put_extent_ad(buf: &mut [u8], off: usize, len: u32, loc: u32) {
    put_u32(buf, off, len);
    put_u32(buf, off + 4, loc);
}

/// long_ad (ECMA-167 4/14.14.2) on partition 0. `unique_id` goes in the
/// implementation use field as UDF 2.3.4.3 describes.
pub fn put_long_ad(buf: &mut [u8], off: usize, len: u32, lbn: u32, unique_id: u32) {
    put_u32(buf, off, len);
    put_u32(buf, off + 4, lbn);
    put_u16(buf, off + 8, 0);
    put_u16(buf, off + 10, 0); // flags
    put_u32(buf, off + 12, unique_id);
}

/// short_ad (ECMA-167 4/14.14.1), recorded and allocated.
pub fn put_short_ad(buf: &mut [u8], off: usize, len: u32, lbn: u32) {
    assert!(len < (1 << 30));
    put_u32(buf, off, len);
    put_u32(buf, off + 4, lbn);
}

/// timestamp (ECMA-167 1/7.3), UTC.
pub fn put_timestamp(buf: &mut [u8], off: usize, t: SystemTime) {
    let secs = t.duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) as i64;
    let (y, mo, d) = civil_from_days(secs.div_euclid(86400));
    let rem = secs.rem_euclid(86400);
    put_u16(buf, off, 1 << 12); // type 1 (local time), offset 0 = UTC
    put_u16(buf, off + 2, y.clamp(1, 9999) as u16);
    buf[off + 4] = mo as u8;
    buf[off + 5] = d as u8;
    buf[off + 6] = (rem / 3600) as u8;
    buf[off + 7] = (rem / 60 % 60) as u8;
    buf[off + 8] = (rem % 60) as u8;
    buf[off + 9] = 0;
    buf[off + 10] = 0;
    buf[off + 11] = 0;
}

// Days since 1970-01-01 to (year, month, day). Howard Hinnant's algorithm.
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crc_known_value() {
        // CRC-ITU-T of "123456789" with init 0 (XMODEM) is 0x31C3.
        assert_eq!(crc_itut(b"123456789"), 0x31C3);
    }

    #[test]
    fn dates() {
        assert_eq!(civil_from_days(0), (1970, 1, 1));
        assert_eq!(civil_from_days(19723), (2024, 1, 1));
        assert_eq!(civil_from_days(-1), (1969, 12, 31));
    }

    #[test]
    fn tag_checksum_and_crc() {
        let mut d = vec![0u8; 512];
        d[100] = 7;
        finish_tag(&mut d, TAG_TD, 42);
        let sum = d[..16].iter().enumerate().filter(|(i, _)| *i != 4)
            .fold(0u8, |s, (_, b)| s.wrapping_add(*b));
        assert_eq!(sum, d[4]);
        assert_eq!(u16::from_le_bytes([d[8], d[9]]), crc_itut(&d[16..]));
        assert_eq!(u32::from_le_bytes([d[12], d[13], d[14], d[15]]), 42);
    }

    #[test]
    fn dstring_layout() {
        let mut b = [0u8; 32];
        put_dstring(&mut b, 0, 32, "DISC");
        assert_eq!(&b[..5], b"\x08DISC");
        assert_eq!(b[31], 5);
    }
}
