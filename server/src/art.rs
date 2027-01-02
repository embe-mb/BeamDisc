//! Posters the user chose themselves, in place of the film database's.
//!
//! The client sends the picture itself (from a file, or fetched by the
//! client from an address the user gave): the server never opens an address
//! it is handed. A picture is stored under the hash of its contents, so one
//! used for every disc of a set is kept once, and a changed poster has a new
//! name that no client has cached. Files are in <data>/art.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

use crate::crypto::{hex, sha256};

/// The largest picture taken.
pub const MAX_ART: usize = 10 * 1024 * 1024;

/// The formats every client can show, told by their first bytes: what a file
/// is called doesn't matter.
fn extension(b: &[u8]) -> Option<&'static str> {
    if b.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("jpg")
    } else if b.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("png")
    } else if b.starts_with(b"GIF87a") || b.starts_with(b"GIF89a") {
        Some("gif")
    } else if b.len() > 12 && b.starts_with(b"RIFF") && &b[8..12] == b"WEBP" {
        Some("webp")
    } else if b.len() > 26 && b.starts_with(b"BM") && b[6..10] == [0; 4] {
        Some("bmp")
    } else {
        None
    }
}

pub fn is_picture(b: &[u8]) -> bool {
    extension(b).is_some()
}

/// A name this store gave out: 32 hex digits and one of its extensions.
pub fn valid_name(name: &str) -> bool {
    name.split_once('.').is_some_and(|(stem, ext)| {
        stem.len() == 32
            && stem.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            && matches!(ext, "jpg" | "png" | "gif" | "webp" | "bmp")
    })
}

pub fn content_type(name: &str) -> &'static str {
    match name.rsplit_once('.').map(|(_, e)| e) {
        Some("jpg") => "image/jpeg",
        Some("png") => "image/png",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("bmp") => "image/bmp",
        _ => "application/octet-stream",
    }
}

pub struct ArtStore {
    dir: PathBuf,
    lock: Mutex<()>,
}

impl ArtStore {
    pub fn open(dir: &Path) -> ArtStore {
        ArtStore { dir: dir.to_path_buf(), lock: Mutex::new(()) }
    }

    /// Hold this from storing a picture until a disc points to it, and while
    /// deleting unused ones, so that one can't be deleted in between.
    pub fn lock(&self) -> MutexGuard<'_, ()> {
        self.lock.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Store a picture and return its name, or None if it isn't one.
    pub fn save(&self, data: &[u8]) -> io::Result<Option<String>> {
        let Some(ext) = extension(data).filter(|_| data.len() <= MAX_ART) else { return Ok(None) };
        let name = format!("{}.{ext}", &hex(&sha256(data))[..32]);
        let file = self.dir.join(&name);
        if !file.is_file() {
            fs::create_dir_all(&self.dir)?;
            let tmp = self.dir.join(format!("{name}.tmp{}", std::process::id()));
            if let Err(e) = fs::write(&tmp, data).and_then(|()| fs::rename(&tmp, &file)) {
                let _ = fs::remove_file(&tmp);
                return Err(e);
            }
        }
        Ok(Some(name))
    }

    pub fn has(&self, name: &str) -> bool {
        valid_name(name) && self.dir.join(name).is_file()
    }

    pub fn read(&self, name: &str) -> Option<Vec<u8>> {
        valid_name(name).then(|| fs::read(self.dir.join(name)).ok()).flatten()
    }

    pub fn delete(&self, name: &str) {
        if valid_name(name) {
            let _ = fs::remove_file(self.dir.join(name));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stores_pictures_only() {
        let dir = std::env::temp_dir().join(format!("bd-art-{}", std::process::id()));
        let s = ArtStore::open(&dir);
        let png = b"\x89PNG\r\n\x1a\nrest of it";
        let name = s.save(png).unwrap().unwrap();
        assert!(valid_name(&name) && name.ends_with(".png"));
        // The same picture again is the same file.
        assert_eq!(s.save(png).unwrap().as_deref(), Some(name.as_str()));
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        assert_eq!(s.read(&name).as_deref(), Some(&png[..]));
        for bad in [&b"<html>"[..], b"", b"<svg xmlns=", b"RIFFxxxxWAVEfmt ", b"MZ"] {
            assert_eq!(s.save(bad).unwrap(), None);
        }
        for bad in ["../meta/x.png", "a.png", "", ".png", &format!("{}.exe", "a".repeat(32)), &format!("{}/x.png", "a".repeat(30))] {
            assert!(!valid_name(bad), "{bad}");
            assert!(s.read(bad).is_none() && !s.has(bad));
        }
        s.delete(&name);
        assert!(!s.has(&name));
        let _ = fs::remove_dir_all(&dir);
    }
}
