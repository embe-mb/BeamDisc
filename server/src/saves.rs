//! What Blu-ray programs save: bookmarks, settings, scores. A disc player
//! has a small memory for this; here every profile has one of its own, and
//! it follows the profile to each device it watches on.
//!
//! A client gets the whole memory before a disc starts, puts it in a folder
//! for the disc's program to use, and sends back the files that changed.
//! The files are never taken apart here, nor stored under names a disc
//! chose: a profile's memory is one packed file, <data>/saves/<user id>.bin.
//!
//! Packed, there and in requests: for every file a line "path<TAB>size", then
//! its bytes and a line feed. In a request, size "-" deletes the file.

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::meta::safe_id;

/// All of a profile's files together. Discs were promised 64 KB each.
pub const MAX_TOTAL: usize = 16 << 20;
/// One request.
pub const MAX_BODY: usize = 8 << 20;
const MAX_FILES: usize = 2000;
const MAX_PATH: usize = 240;
const MAX_DEPTH: usize = 12;

type Files = BTreeMap<String, Vec<u8>>;

/// A relative path every client can make a file of: in "ada" (the program's
/// own files) or "buda" (what belongs to the disc), with "/" between plain
/// names.
fn good_path(p: &str) -> bool {
    let parts: Vec<&str> = p.split('/').collect();
    p.len() <= MAX_PATH && (2..=MAX_DEPTH).contains(&parts.len()) && matches!(parts[0], "ada" | "buda")
        && parts.iter().all(|n| {
            let stem = n.split('.').next().unwrap_or("").trim_end().to_ascii_uppercase();
            let device = matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
                || (stem.len() == 4 && (stem.starts_with("COM") || stem.starts_with("LPT")));
            !n.is_empty() && !device && !n.ends_with(['.', ' ']) && !n.starts_with(' ')
                && n.chars().all(|c| !c.is_control() && !"\\:*?\"<>|".contains(c))
        })
}

/// The files in a packed memory (None: deleted), or None if it's damaged.
fn unpack(mut b: &[u8]) -> Option<Vec<(String, Option<Vec<u8>>)>> {
    let mut out = Vec::new();
    while !b.is_empty() {
        let end = b.iter().take(MAX_PATH + 16).position(|c| *c == b'\n')?;
        let (path, size) = std::str::from_utf8(&b[..end]).ok()?.split_once('\t')?;
        if !good_path(path) || out.len() >= MAX_FILES {
            return None;
        }
        b = &b[end + 1..];
        if size == "-" {
            out.push((path.to_string(), None));
            continue;
        }
        if size.is_empty() || size.len() > 9 || !size.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        let n: usize = size.parse().ok()?;
        if b.get(n) != Some(&b'\n') {
            return None;
        }
        out.push((path.to_string(), Some(b[..n].to_vec())));
        b = &b[n + 1..];
    }
    Some(out)
}

fn pack(files: &Files) -> Vec<u8> {
    let mut out = Vec::new();
    for (p, d) in files {
        out.extend_from_slice(format!("{p}\t{}\n", d.len()).as_bytes());
        out.extend_from_slice(d);
        out.push(b'\n');
    }
    out
}

#[derive(Debug, PartialEq)]
pub enum Error {
    Bad,
    Full,
    Io,
}

pub struct SaveStore {
    dir: PathBuf,
    /// Held while a memory is read and written back.
    lock: Mutex<()>,
}

impl SaveStore {
    pub fn open(dir: &Path) -> SaveStore {
        SaveStore { dir: dir.to_path_buf(), lock: Mutex::new(()) }
    }

    fn file(&self, user: &str) -> Option<PathBuf> {
        safe_id(user).then(|| self.dir.join(format!("{user}.bin")))
    }

    fn load(&self, user: &str) -> io::Result<Files> {
        let file = self.file(user).ok_or(io::ErrorKind::InvalidInput)?;
        let b = match fs::read(&file) {
            Ok(b) => b,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Files::new()),
            Err(e) => return Err(e),
        };
        match unpack(&b) {
            Some(v) => Ok(v.into_iter().filter_map(|(p, d)| Some((p, d?))).collect()),
            // Kept aside: writing over it would lose what could be saved.
            None => {
                let _ = fs::rename(&file, file.with_extension("damaged"));
                Ok(Files::new())
            }
        }
    }

    /// Everything, packed.
    pub fn get(&self, user: &str) -> io::Result<Vec<u8>> {
        let _l = self.lock.lock().unwrap();
        Ok(pack(&self.load(user)?))
    }

    /// Put in (or delete) the files of a request, and leave the others.
    pub fn change(&self, user: &str, body: &[u8]) -> Result<(), Error> {
        let changes = unpack(body).ok_or(Error::Bad)?;
        let file = self.file(user).ok_or(Error::Bad)?;
        let _l = self.lock.lock().unwrap();
        let mut files = self.load(user).map_err(|_| Error::Io)?;
        for (p, d) in changes {
            match d {
                Some(d) => files.insert(p, d),
                None => files.remove(&p),
            };
        }
        if files.len() > MAX_FILES || files.iter().map(|(p, d)| p.len() + d.len() + 16).sum::<usize>() > MAX_TOTAL {
            return Err(Error::Full);
        }
        let write = || -> io::Result<()> {
            fs::create_dir_all(&self.dir)?;
            let tmp = file.with_extension(format!("tmp{}", std::process::id()));
            fs::write(&tmp, pack(&files))?;
            fs::rename(&tmp, &file).inspect_err(|_| {
                let _ = fs::remove_file(&tmp);
            })
        };
        write().map_err(|_| Error::Io)
    }

    pub fn forget(&self, user: &str) {
        let _l = self.lock.lock().unwrap();
        if let Some(f) = self.file(user) {
            let _ = fs::remove_file(f);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_memory_is_kept_and_changed() {
        let dir = std::env::temp_dir().join(format!("beamdisc-saves-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let s = SaveStore::open(&dir);
        assert_eq!(s.get("a1b2c3d4").unwrap(), b"");
        s.change("a1b2c3d4", b"ada/7fff/4000/1/Feature\t4\n\0\n\t1\nada/7fff/4000/1/b\t0\n\n").unwrap();
        s.change("a1b2c3d4", b"buda/7fff/x y.txt\t2\nhi\nada/7fff/4000/1/b\t-\n").unwrap();
        assert_eq!(SaveStore::open(&dir).get("a1b2c3d4").unwrap(), b"ada/7fff/4000/1/Feature\t4\n\0\n\t1\nbuda/7fff/x y.txt\t2\nhi\n");
        assert_eq!(s.get("a1b2c3d5").unwrap(), b"");
        assert_eq!(s.change("../u", b"ada/a\t0\n\n"), Err(Error::Bad));
        fs::write(dir.join("a1b2c3d6.bin"), b"junk").unwrap();
        assert_eq!(s.get("a1b2c3d6").unwrap(), b"");
        assert!(dir.join("a1b2c3d6.damaged").exists());
        s.forget("a1b2c3d4");
        assert_eq!(s.get("a1b2c3d4").unwrap(), b"");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn only_plain_files_are_taken() {
        for bad in ["ada", "x/a", "/ada/a", "ada//a", "ada/../a", "ada/.", "ada/a.", "ada/ a", "ada/a\\b", "ada/c:x", "ada/nul.txt", "ada/COM1", "ada/a\u{1}", "ada/a/"] {
            assert_eq!(unpack(format!("{bad}\t0\n\n").as_bytes()), None, "{bad}");
        }
        assert!(!good_path(&format!("ada/{}", "a".repeat(240))));
        assert!(!good_path(&format!("ada{}", "/a".repeat(12))));
        for bad in [&b"ada/a\t5\nhi\n"[..], b"ada/a\t2\nhi", b"ada/a\t-1\n", b"ada/a\t\n\n", b"ada/a 1\n", b"ada/a\t+1\na\n", b"ada/a\t99999999999999999999\n", b"\xff\t0\n\n"] {
            assert_eq!(unpack(bad), None);
        }
    }

    #[test]
    fn a_full_memory_takes_no_more() {
        let dir = std::env::temp_dir().join(format!("beamdisc-saves-full-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let s = SaveStore::open(&dir);
        let big = |n: usize| [format!("ada/{n}\t{}\n", 6 << 20).into_bytes(), vec![7; 6 << 20], b"\n".to_vec()].concat();
        s.change("a1b2c3d4", &big(1)).unwrap();
        s.change("a1b2c3d4", &big(2)).unwrap();
        assert_eq!(s.change("a1b2c3d4", &big(3)), Err(Error::Full));
        s.change("a1b2c3d4", &big(2)).unwrap();
        let _ = fs::remove_dir_all(&dir);
    }
}
