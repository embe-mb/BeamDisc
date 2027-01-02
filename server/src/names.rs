//! Names for what a disc doesn't name itself: its extras, and what each of
//! its audio and subtitle tracks is for ("Director's commentary").
//!
//! Two sets are kept apart for each disc: the user's own, and those a client
//! found in an online disc database. The user's always win, and looking a
//! disc up again only replaces the found ones. As with meta.rs, clients do
//! the looking up; the server only checks and stores.
//!
//! What a name belongs to is written "t3" (title or playlist 3), "a3.128"
//! or "s3.32" (the audio or subtitle stream 128 or 32 of title 3, numbered
//! as players number them), or "c3.5" (its fifth chapter).
//!
//! One small text file per disc in <data>/names: "own t3=...", "found
//! a3.128=..." lines, the value with %, CR and LF percent-encoded.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::json::string;
use crate::meta::{decode, encode, form_pairs, now, safe_id};

/// Request bodies are at most this big: a disc can have hundreds of tracks
/// and chapters.
pub const MAX_BODY: usize = 256 * 1024;
const MAX_NAMES: usize = 4000;
const MAX_NAME: usize = 200;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Set {
    Own,
    Found,
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Names {
    own: BTreeMap<String, String>,
    found: BTreeMap<String, String>,
    /// Unix seconds when the disc was last looked up (0: never), and whether
    /// the database had it.
    looked_up: i64,
    listed: bool,
}

/// "t3", "a3.128", "s3.32", "c3.5".
fn is_key(k: &str) -> bool {
    let number = |s: &str, max: usize| !s.is_empty() && s.len() <= max && s.bytes().all(|b| b.is_ascii_digit());
    match (k.as_bytes().first(), k.get(1..)) {
        (Some(b't'), Some(n)) => number(n, 5),
        (Some(b'a' | b's' | b'c'), Some(n)) => n.split_once('.').is_some_and(|(t, s)| number(t, 5) && number(s, 6)),
        _ => false,
    }
}

/// The name as it's kept, None when it's not acceptable. Empty: no name.
fn clean(v: &str) -> Option<String> {
    let v = v.trim();
    (v.chars().count() <= MAX_NAME && !v.chars().any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')))
        .then(|| v.to_string())
}

/// The names in a form-encoded body, or None if any of it isn't one.
pub fn parse(body: &[u8]) -> Option<BTreeMap<String, String>> {
    let pairs = form_pairs(body)?;
    if pairs.len() > MAX_NAMES {
        return None;
    }
    let mut out = BTreeMap::new();
    for (k, v) in pairs {
        let v = clean(&v).filter(|_| is_key(&k))?;
        if !v.is_empty() {
            out.insert(k, v);
        }
    }
    Some(out)
}

impl Names {
    pub fn to_json(&self) -> String {
        let map = |m: &BTreeMap<String, String>| m.iter().map(|(k, v)| format!("{}:{}", string(k), string(v))).collect::<Vec<_>>().join(",");
        format!("{{\"own\":{{{}}},\"found\":{{{}}},\"looked_up\":{},\"listed\":{}}}", map(&self.own), map(&self.found), self.looked_up, self.listed)
    }

    fn to_file(&self) -> String {
        let mut s = String::new();
        if self.looked_up > 0 {
            s += &format!("looked_up={}\nlisted={}\n", self.looked_up, self.listed as u8);
        }
        for (set, m) in [("own", &self.own), ("found", &self.found)] {
            for (k, v) in m {
                s += &format!("{set} {k}={}\n", encode(v));
            }
        }
        s
    }

    fn from_file(text: &str) -> Names {
        let mut n = Names::default();
        for l in text.lines() {
            let Some((k, v)) = l.split_once('=') else { continue };
            match k {
                "looked_up" => n.looked_up = v.parse().unwrap_or(0),
                "listed" => n.listed = v == "1",
                _ => {
                    let Some((set, key)) = k.split_once(' ') else { continue };
                    let Some(v) = decode(v).and_then(|v| clean(&v)).filter(|v| !v.is_empty() && is_key(key)) else { continue };
                    match set {
                        "own" => n.own.insert(key.into(), v),
                        "found" => n.found.insert(key.into(), v),
                        _ => None,
                    };
                }
            }
        }
        n
    }
}

pub struct NameStore {
    dir: PathBuf,
    all: Mutex<HashMap<String, Names>>,
}

impl NameStore {
    pub fn open(dir: &Path) -> NameStore {
        let mut all = HashMap::new();
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            let Some(id) = name.strip_suffix(".txt").filter(|id| safe_id(id)) else { continue };
            // Small files only: a huge one isn't ours.
            if e.metadata().map(|m| m.len() > 2 * 1024 * 1024).unwrap_or(true) {
                continue;
            }
            if let Ok(text) = fs::read_to_string(e.path()) {
                all.insert(id.to_string(), Names::from_file(&text));
            }
        }
        NameStore { dir: dir.to_path_buf(), all: Mutex::new(all) }
    }

    pub fn get(&self, id: &str) -> Names {
        self.all.lock().unwrap().get(id).cloned().unwrap_or_default()
    }

    /// Replace one of the disc's two sets. [listed]: whether the database
    /// had the disc, for the found ones.
    pub fn set(&self, id: &str, set: Set, names: BTreeMap<String, String>, listed: bool) -> io::Result<Names> {
        if !safe_id(id) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        // Held while writing, so two changes to one disc can't interleave.
        let mut all = self.all.lock().unwrap();
        let mut n = all.get(id).cloned().unwrap_or_default();
        match set {
            Set::Own => n.own = names,
            Set::Found => {
                n.found = names;
                n.looked_up = now();
                n.listed = listed;
            }
        }
        let file = self.dir.join(format!("{id}.txt"));
        if n == Names::default() {
            match fs::remove_file(&file) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
                _ => {}
            }
        } else {
            fs::create_dir_all(&self.dir)?;
            let tmp = self.dir.join(format!("{id}.tmp{}", std::process::id()));
            fs::write(&tmp, n.to_file())?;
            if let Err(e) = fs::rename(&tmp, &file) {
                let _ = fs::remove_file(&tmp);
                return Err(e);
            }
        }
        all.insert(id.to_string(), n.clone());
        Ok(n)
    }

    /// Delete everything stored for these discs.
    pub fn forget(&self, ids: &[String]) {
        let mut all = self.all.lock().unwrap();
        for id in ids.iter().filter(|id| safe_id(id)) {
            all.remove(id);
            let _ = fs::remove_file(self.dir.join(format!("{id}.txt")));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_names_are_taken() {
        let n = parse(b"c1.12=The+end&t3=The+making+of&a1.128=Director%27s+commentary&s1.98304=+Notes+&s1.33=").unwrap();
        assert_eq!(n.get("t3").map(String::as_str), Some("The making of"));
        assert_eq!(n.get("a1.128").map(String::as_str), Some("Director's commentary"));
        assert_eq!(n.get("s1.98304").map(String::as_str), Some("Notes"));
        assert_eq!(n.get("c1.12").map(String::as_str), Some("The end"));
        assert_eq!(n.len(), 4); // an empty one is no name
        for bad in [&b"x3=a"[..], b"t=a", b"t3.1=a", b"c3=a", b"a3=a", b"a3.=a", b"a3.1x=a", b"t123456=a", b"t1=a%0Ab", b"t1=%E2%80%AEa", b"t1=%FF", b"=a", b"t1=a&t1=b"] {
            assert_eq!(parse(bad), None, "{}", String::from_utf8_lossy(bad));
        }
        assert_eq!(parse(format!("t1={}", "a".repeat(201)).as_bytes()), None);
    }

    #[test]
    fn the_two_sets_stay_apart() {
        let dir = std::env::temp_dir().join(format!("beamdisc-names-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let of = |k: &str, v: &str| BTreeMap::from([(k.to_string(), v.to_string())]);
        let s = NameStore::open(&dir);
        s.set("ab12", Set::Own, of("a1.128", "100% mine = yes"), false).unwrap();
        s.set("ab12", Set::Found, of("a1.128", "Commentary"), true).unwrap();
        s.set("ab12", Set::Found, of("t2", "Trailer"), true).unwrap();
        assert!(s.set("../x", Set::Own, of("t1", "a"), false).is_err());
        let n = NameStore::open(&dir).get("ab12");
        assert_eq!(n, s.get("ab12"));
        assert_eq!((n.own.len(), n.found.len(), n.listed), (1, 1, true));
        assert!(n.looked_up > 0);
        assert!(n.to_json().starts_with(r#"{"own":{"a1.128":"100% mine = yes"},"found":{"t2":"Trailer"},"looked_up":"#));
        // Not listed is remembered too, so it isn't asked about every time.
        s.set("cd34", Set::Found, BTreeMap::new(), false).unwrap();
        assert!(NameStore::open(&dir).get("cd34").looked_up > 0);
        s.set("ef56", Set::Own, of("t1", "a"), false).unwrap();
        s.set("ef56", Set::Own, BTreeMap::new(), false).unwrap();
        assert!(!dir.join("ef56.txt").exists());
        s.forget(&["ab12".into()]);
        assert_eq!(NameStore::open(&dir).get("ab12"), Names::default());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn damaged_files_dont_matter() {
        let n = Names::from_file("junk\nown =x\nown t1=%\nown t2=ok\nfound q=1\nlooked_up=abc\nelse t1=a\n");
        assert_eq!(n.own, BTreeMap::from([("t2".to_string(), "ok".to_string())]));
        assert_eq!((n.found.len(), n.looked_up), (0, 0));
    }
}
