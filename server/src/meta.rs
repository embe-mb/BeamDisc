//! What is known about the film on each disc (title, year, overview,
//! artwork...) and whether it has been watched.
//!
//! Clients fill it in: from an online film database, or by hand. The server
//! only checks and stores it. Every field has a fixed shape (a year is four
//! digits, artwork is a path in the film database's image store, never a
//! URL), so what is stored can't point a client anywhere else.
//!
//! Stored as one small text file per disc in <data>/meta: "key=value"
//! lines, the value with %, CR and LF percent-encoded. Read once at start,
//! rewritten whole (temp file, then rename) on each change.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::accounts::Resume;
use crate::json::string;

/// Request bodies are at most this big (http.rs enforces it).
pub const MAX_BODY: usize = 32 * 1024;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Kind {
    /// Free text, at most this many characters, on one line.
    Line(usize),
    /// Free text that may have line breaks.
    Text(usize),
    Year,
    Date,
    /// Digits only, at most this many.
    Digits(usize),
    /// "7", "7.4", "10.0".
    Rating,
    /// "tt" and digits.
    Imdb,
    /// A path in the film database's image store: "/abc123.jpg".
    ImagePath,
    /// A path in fanart.tv's image store, folders and all:
    /// "/fanart/movies/1/moviedisc/some-name.png".
    FanartPath,
    /// One of a fixed set of words.
    Word(&'static [&'static str]),
    Bool,
    /// A language and country, "ja-JP".
    Locale,
}

/// The metadata fields, in output order.
const FIELDS: &[(&str, Kind)] = &[
    ("title", Kind::Line(300)),
    ("original_title", Kind::Line(300)),
    ("year", Kind::Year),
    ("release", Kind::Date),
    ("runtime", Kind::Digits(4)),
    ("rating", Kind::Rating),
    ("certification", Kind::Line(20)),
    ("genres", Kind::Line(300)),
    ("tagline", Kind::Line(500)),
    ("overview", Kind::Text(5000)),
    ("director", Kind::Line(300)),
    ("cast", Kind::Line(1000)),
    ("studio", Kind::Line(300)),
    ("tmdb", Kind::Digits(10)),
    // What the tmdb id names: a film, or a TV series (then title, year and
    // artwork are the series', or the season's when it has its own).
    ("media", Kind::Word(&["movie", "tv"])),
    ("season_name", Kind::Line(300)),
    ("imdb", Kind::Imdb),
    ("poster", Kind::ImagePath),
    // A series' own poster, when "poster" is the season's.
    ("show_poster", Kind::ImagePath),
    ("backdrop", Kind::ImagePath),
    // The film's name as drawn on its posters, from the film database or
    // else from fanart.tv; and a picture of the disc itself.
    ("logo", Kind::ImagePath),
    ("fanart_logo", Kind::FanartPath),
    ("disc_art", Kind::FanartPath),
    // Where logos and disc art have been looked for already (a client's own
    // number), so that each disc is asked about once.
    ("artwork", Kind::Digits(4)),
    // Where it came from ("tmdb" or "user"), whether the user changed it
    // (then automatic matching leaves it alone), and when automatic matching
    // last tried and found nothing (unix seconds).
    ("source", Kind::Word(&["tmdb", "user"])),
    ("edited", Kind::Bool),
    ("tried", Kind::Digits(12)),
    // Which country's edition the information was looked up for ("ja-JP"),
    // chosen by the user; refreshing uses it again.
    ("region", Kind::Locale),
];

/// The few fields the disc list carries for every disc.
const SUMMARY: &[&str] = &["title", "year", "tmdb", "media", "poster", "show_poster", "artwork", "source", "edited", "tried",
    // (to sort by)
    "runtime", "rating"];

/// The fields that can be changed without sending all the others.
pub const ARTWORK: &[&str] = &["show_poster", "logo", "fanart_logo", "disc_art", "artwork"];

/// The pictures a user can choose for a disc themselves.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Own {
    Poster,
    /// The whole show's, where Poster is one season's.
    ShowPoster,
    Logo,
    DiscArt,
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Meta {
    fields: BTreeMap<&'static str, String>,
    /// The poster the user chose (a name in art.rs's store), shown instead of
    /// the film database's. Set by its own requests, so that looking the film
    /// up again or editing its details leaves it alone.
    pub cover: Option<String>,
    /// The same, for the whole show, the logo and the picture of the disc.
    pub own_show_poster: Option<String>,
    pub own_logo: Option<String>,
    pub own_disc_art: Option<String>,
    /// The artwork beside the disc (localart.rs): never stored here.
    pub local: Vec<(&'static str, String)>,
    pub watched: bool,
    /// Unix seconds when it was last marked watched.
    pub watched_at: i64,
    /// Where this user stopped. Per user, never stored here.
    pub resume: Option<Resume>,
}

impl Meta {
    pub fn get(&self, key: &str) -> Option<&str> {
        self.fields.get(key).map(|s| s.as_str())
    }

    pub fn own(&self, which: Own) -> &Option<String> {
        match which {
            Own::Poster => &self.cover,
            Own::ShowPoster => &self.own_show_poster,
            Own::Logo => &self.own_logo,
            Own::DiscArt => &self.own_disc_art,
        }
    }

    /// The chosen pictures, by the names they're stored and sent under.
    fn pictures(&self) -> impl Iterator<Item = (&'static str, &String)> {
        [("cover", &self.cover), ("own_show_poster", &self.own_show_poster), ("own_logo", &self.own_logo), ("own_disc_art", &self.own_disc_art)]
            .into_iter()
            .filter_map(|(k, v)| v.as_ref().map(|v| (k, v)))
    }

    /// The chosen pictures' names in art.rs's store.
    pub fn picture_names(&self) -> Vec<String> {
        self.pictures().map(|(_, v)| v.clone()).collect()
    }

    fn json(&self, keys: Option<&[&str]>) -> String {
        let mut parts = Vec::new();
        for (k, kind) in FIELDS {
            if keys.is_some_and(|ks| !ks.contains(k)) {
                continue;
            }
            let Some(v) = self.fields.get(k) else { continue };
            let val = match kind {
                Kind::Digits(_) | Kind::Year => v.clone(),
                Kind::Bool => (v == "1").to_string(),
                _ => string(v),
            };
            parts.push(format!("{}:{val}", string(k)));
        }
        for (k, name) in self.pictures() {
            parts.push(format!("{}:{}", string(k), string(name)));
        }
        for (k, name) in &self.local {
            parts.push(format!("{}:{}", string(k), string(name)));
        }
        parts.push(format!("\"watched\":{}", self.watched));
        if self.watched_at > 0 {
            parts.push(format!("\"watched_at\":{}", self.watched_at));
        }
        if let Some(r) = self.resume {
            let mut s = format!("\"title\":{},\"pos\":{},\"dur\":{}", r.title, r.pos, r.dur);
            for (k, id) in [("audio", r.audio), ("sub", r.sub)] {
                if let Some(id) = id {
                    s += &format!(",\"{k}\":{id}");
                }
            }
            parts.push(format!("\"resume\":{{{s}}}"));
        }
        format!("{{{}}}", parts.join(","))
    }

    /// Show a user's own watched state and resume position.
    pub fn for_user(mut self, watched_at: Option<i64>, resume: Option<Resume>) -> Meta {
        self.watched = watched_at.is_some();
        self.watched_at = watched_at.unwrap_or(0);
        self.resume = resume;
        self
    }

    pub fn with_local(mut self, art: &crate::localart::LocalArt, id: &str) -> Meta {
        self.local = art.of(id).map(|(k, n)| (k, n.clone())).collect();
        self
    }

    /// Every field, for one disc.
    pub fn to_json(&self) -> String {
        self.json(None)
    }

    /// What the disc list shows.
    pub fn summary_json(&self) -> String {
        self.json(Some(SUMMARY))
    }

    fn to_file(&self) -> String {
        let mut s = String::new();
        for (k, v) in &self.fields {
            s += &format!("{k}={}\n", encode(v));
        }
        for (k, name) in self.pictures() {
            s += &format!("{k}={name}\n");
        }
        if self.watched {
            s += &format!("watched=1\nwatched_at={}\n", self.watched_at);
        }
        s
    }

    fn from_file(text: &str) -> Meta {
        let mut m = Meta::default();
        for line in text.lines() {
            let Some((k, v)) = line.split_once('=') else { continue };
            let Some(v) = decode(v) else { continue };
            match k {
                "cover" => m.cover = Some(v).filter(|v| crate::art::valid_name(v)),
                "own_show_poster" => m.own_show_poster = Some(v).filter(|v| crate::art::valid_name(v)),
                "own_logo" => m.own_logo = Some(v).filter(|v| crate::art::valid_name(v)),
                "own_disc_art" => m.own_disc_art = Some(v).filter(|v| crate::art::valid_name(v)),
                "watched" => m.watched = v == "1",
                "watched_at" => m.watched_at = v.parse().unwrap_or(0),
                _ => {
                    // A file edited by hand, or from another version: keep
                    // only what passes the same checks as a request.
                    if let Some((key, kind)) = FIELDS.iter().find(|(f, _)| *f == k) {
                        if let Ok(v) = check(*kind, &v) {
                            m.fields.insert(key, v);
                        }
                    }
                }
            }
        }
        m
    }
}

/// Why a request's metadata was refused.
#[derive(Debug, PartialEq)]
pub enum Invalid {
    Body,
    UnknownField(String),
    Repeated(String),
    Value(&'static str),
}

impl std::fmt::Display for Invalid {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Invalid::Body => write!(f, "the body must be form-encoded UTF-8"),
            Invalid::UnknownField(k) => write!(f, "unknown field \"{}\"", k.chars().take(40).collect::<String>()),
            Invalid::Repeated(k) => write!(f, "field \"{k}\" given twice"),
            Invalid::Value(k) => write!(f, "field \"{k}\" has a value of the wrong shape"),
        }
    }
}

/// Parse a form-encoded body (key=value&...) into checked fields. An empty
/// value leaves the field out.
pub fn parse_form(body: &[u8]) -> Result<BTreeMap<&'static str, String>, Invalid> {
    let text = std::str::from_utf8(body).map_err(|_| Invalid::Body)?;
    let mut out = BTreeMap::new();
    for pair in text.split('&').filter(|p| !p.is_empty()) {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        let k = form_decode(k).ok_or(Invalid::Body)?;
        let v = form_decode(v).ok_or(Invalid::Body)?;
        // Older apps send back every field they were given.
        if matches!(k.as_str(), "cover" | "own_show_poster" | "own_logo" | "own_disc_art") || k.starts_with("local_") {
            continue;
        }
        let Some((key, kind)) = FIELDS.iter().find(|(f, _)| *f == k) else {
            return Err(Invalid::UnknownField(k));
        };
        if out.contains_key(key) {
            return Err(Invalid::Repeated(k));
        }
        let v = v.trim();
        if v.is_empty() {
            out.insert(*key, String::new());
            continue;
        }
        out.insert(*key, check(*kind, v).map_err(|_| Invalid::Value(key))?);
    }
    out.retain(|_, v| !v.is_empty());
    Ok(out)
}

fn check(kind: Kind, v: &str) -> Result<String, ()> {
    let v = v.trim();
    let digits = |s: &str, n: usize| !s.is_empty() && s.len() <= n && s.bytes().all(|b| b.is_ascii_digit());
    let ok = match kind {
        Kind::Line(n) => v.chars().count() <= n && !v.chars().any(char::is_control),
        Kind::Text(n) => v.chars().count() <= n && !v.chars().any(|c| c.is_control() && c != '\n'),
        Kind::Year => digits(v, 4) && v.len() == 4 && (1870..=2200).contains(&v.parse::<u32>().unwrap_or(0)),
        Kind::Date => {
            let b = v.as_bytes();
            b.len() == 10 && b[4] == b'-' && b[7] == b'-'
                && digits(&v[0..4], 4) && digits(&v[5..7], 2) && digits(&v[8..10], 2)
        }
        Kind::Digits(n) => digits(v, n),
        Kind::Rating => {
            let (a, b) = v.split_once('.').unwrap_or((v, "0"));
            digits(a, 2) && digits(b, 2) && v.parse::<f32>().map(|r| (0.0..=10.0).contains(&r)).unwrap_or(false)
        }
        Kind::Imdb => v.strip_prefix("tt").is_some_and(|d| d.len() >= 5 && digits(d, 10)),
        Kind::ImagePath => {
            let name = v.strip_prefix('/').unwrap_or("");
            let (stem, ext) = name.rsplit_once('.').unwrap_or(("", ""));
            !stem.is_empty() && stem.len() <= 80
                && stem.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
                && matches!(ext, "jpg" | "jpeg" | "png" | "webp")
        }
        Kind::FanartPath => {
            let (stem, ext) = v.rsplit_once('.').unwrap_or(("", ""));
            v.len() <= 200 && matches!(ext, "png" | "jpg")
                && stem.strip_prefix("/fanart/").is_some_and(|rest| rest.split('/').all(|part| {
                    !part.is_empty() && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
                }))
        }
        Kind::Word(words) => words.contains(&v),
        Kind::Bool => v == "0" || v == "1" || v == "true" || v == "false",
        Kind::Locale => {
            let b = v.as_bytes();
            b.len() == 5 && b[2] == b'-' && b[..2].iter().all(u8::is_ascii_lowercase)
                && b[3..].iter().all(u8::is_ascii_uppercase)
        }
    };
    if !ok {
        return Err(());
    }
    Ok(match kind {
        Kind::Bool => if v == "1" || v == "true" { "1" } else { "0" }.to_string(),
        Kind::Text(_) => v.replace("\r\n", "\n"),
        _ => v.to_string(),
    })
}

/// A form-encoded body as key/value pairs, keys unique. None if it isn't
/// valid UTF-8 form encoding or repeats a key.
pub fn form_pairs(body: &[u8]) -> Option<BTreeMap<String, String>> {
    let text = std::str::from_utf8(body).ok()?;
    let mut out = BTreeMap::new();
    for pair in text.split('&').filter(|p| !p.is_empty()) {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        if out.insert(form_decode(k)?, form_decode(v)?).is_some() {
            return None;
        }
    }
    Some(out)
}

/// application/x-www-form-urlencoded: '+' is a space, %XX a byte.
fn form_decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'+' => out.push(b' '),
            b'%' => {
                let h = b.get(i + 1..i + 3)?;
                out.push(u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok()?);
                i += 2;
            }
            c => out.push(c),
        }
        i += 1;
    }
    String::from_utf8(out).ok()
}

pub(crate) fn encode(s: &str) -> String {
    s.replace('%', "%25").replace('\r', "%0D").replace('\n', "%0A")
}

pub(crate) fn decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let h = b.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok()?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

pub(crate) fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// Disc ids are hex (library.rs); anything else never names a file.
pub(crate) fn safe_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.bytes().all(|b| b.is_ascii_hexdigit())
}

pub struct MetaStore {
    dir: PathBuf,
    all: Mutex<HashMap<String, Meta>>,
}

impl MetaStore {
    pub fn open(dir: &Path) -> MetaStore {
        let mut all = HashMap::new();
        if let Ok(rd) = fs::read_dir(dir) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().to_string();
                let Some(id) = name.strip_suffix(".txt") else { continue };
                if !safe_id(id) {
                    continue;
                }
                // Small files only: a huge one isn't ours.
                if e.metadata().map(|m| m.len() > 64 * 1024).unwrap_or(true) {
                    continue;
                }
                if let Ok(text) = fs::read_to_string(e.path()) {
                    all.insert(id.to_string(), Meta::from_file(&text));
                }
            }
        }
        MetaStore { dir: dir.to_path_buf(), all: Mutex::new(all) }
    }

    pub fn get(&self, id: &str) -> Meta {
        self.all.lock().unwrap().get(id).cloned().unwrap_or_default()
    }

    /// Replace the metadata fields (watched state stays).
    pub fn set_fields(&self, id: &str, fields: BTreeMap<&'static str, String>) -> io::Result<Meta> {
        self.update(id, |m| m.fields = fields)
    }

    /// Replace the artwork fields alone (see ARTWORK).
    pub fn set_artwork(&self, id: &str, fields: BTreeMap<&'static str, String>) -> io::Result<Meta> {
        self.update(id, |m| {
            m.fields.retain(|k, _| !ARTWORK.contains(k));
            m.fields.extend(fields.into_iter().filter(|(k, _)| ARTWORK.contains(k)));
        })
    }

    /// Forget the metadata fields (watched state stays).
    pub fn clear(&self, id: &str) -> io::Result<Meta> {
        self.update(id, |m| m.fields.clear())
    }

    /// The picture the user chose for this disc (None: the usual one).
    pub fn set_own(&self, id: &str, which: Own, name: Option<String>) -> io::Result<Meta> {
        self.update(id, |m| match which {
            Own::Poster => m.cover = name,
            Own::ShowPoster => m.own_show_poster = name,
            Own::Logo => m.own_logo = name,
            Own::DiscArt => m.own_disc_art = name,
        })
    }

    /// Whether any disc uses this picture.
    pub fn picture_used(&self, name: &str) -> bool {
        self.all.lock().unwrap().values().any(|m| m.pictures().any(|(_, n)| n == name))
    }

    /// Delete everything stored for these discs.
    pub fn forget(&self, ids: &[String]) {
        let mut all = self.all.lock().unwrap();
        for id in ids.iter().filter(|id| safe_id(id)) {
            all.remove(id);
            let _ = fs::remove_file(self.dir.join(format!("{id}.txt")));
        }
    }

    pub fn set_watched(&self, id: &str, watched: bool) -> io::Result<Meta> {
        self.update(id, |m| {
            m.watched = watched;
            m.watched_at = if watched { now() } else { 0 };
        })
    }

    fn update(&self, id: &str, f: impl FnOnce(&mut Meta)) -> io::Result<Meta> {
        if !safe_id(id) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        // Held while writing, so two changes to one disc can't interleave.
        let mut all = self.all.lock().unwrap();
        let mut m = all.get(id).cloned().unwrap_or_default();
        f(&mut m);
        fs::create_dir_all(&self.dir)?;
        let file = self.dir.join(format!("{id}.txt"));
        if m == Meta::default() {
            match fs::remove_file(&file) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
                _ => {}
            }
        } else {
            let tmp = self.dir.join(format!("{id}.tmp{}", std::process::id()));
            fs::write(&tmp, m.to_file())?;
            if let Err(e) = fs::rename(&tmp, &file) {
                let _ = fs::remove_file(&tmp);
                return Err(e);
            }
        }
        all.insert(id.to_string(), m.clone());
        Ok(m)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn form_fields_are_checked() {
        let f = parse_form(b"title=The+Long+Summer&year=1965&poster=%2Fab-C_1.jpg&rating=7.7&edited=1").unwrap();
        assert_eq!(f["title"], "The Long Summer");
        assert_eq!(f["year"], "1965");
        assert_eq!(f["poster"], "/ab-C_1.jpg");
        assert_eq!(f["edited"], "1");

        assert_eq!(parse_form(b"nope=1"), Err(Invalid::UnknownField("nope".into())));
        assert_eq!(parse_form(b"year=1965&year=1966"), Err(Invalid::Repeated("year".into())));
        assert_eq!(parse_form(b"year=65"), Err(Invalid::Value("year")));
        assert_eq!(parse_form(b"rating=11"), Err(Invalid::Value("rating")));
        assert_eq!(parse_form(b"title=a%0Ab"), Err(Invalid::Value("title")));
        assert_eq!(parse_form(b"title=%ZZ"), Err(Invalid::Body));
        assert_eq!(parse_form(b"title=%FF"), Err(Invalid::Body));
        assert_eq!(parse_form(&[b't', b'=', 0xC3]), Err(Invalid::Body));
        // Artwork is a bare image path, never a URL or a path out of the store.
        for bad in ["http%3A%2F%2Fevil%2Fx.jpg", "%2F..%2F..%2Fx.jpg", "%2Fa%2Fb.jpg", "x.jpg", "%2Fa.exe", "%2F.jpg"] {
            assert_eq!(parse_form(format!("poster={bad}").as_bytes()), Err(Invalid::Value("poster")), "{bad}");
        }
        assert!(parse_form(b"overview=Line+one%0ALine+two").is_ok());
        assert_eq!(parse_form(b"source=evil"), Err(Invalid::Value("source")));
        assert_eq!(parse_form(b"region=ja-JP").unwrap().get("region").map(String::as_str), Some("ja-JP"));
        for bad in ["region=ja", "region=JA-jp", "region=ja-JPN", "region=..%2F..", "region=ja_JP"] {
            assert_eq!(parse_form(bad.as_bytes()), Err(Invalid::Value("region")), "{bad}");
        }
        // Empty values drop the field.
        assert!(parse_form(b"title=&year=").unwrap().is_empty());
    }

    #[test]
    fn file_round_trip() {
        let mut m = Meta::default();
        m.fields.insert("title", "A % b".into());
        m.fields.insert("overview", "one\ntwo".into());
        m.watched = true;
        m.watched_at = 1234;
        assert_eq!(Meta::from_file(&m.to_file()), m);
        // A hand-edited file can't smuggle in what a request couldn't.
        let m2 = Meta::from_file("poster=http://x/y.jpg\ntitle=ok\nbogus=1\n");
        assert_eq!(m2.get("poster"), None);
        assert_eq!(m2.get("title"), Some("ok"));
    }

    #[test]
    fn json_output() {
        let mut m = Meta::default();
        m.fields.insert("title", "Say \"hi\"".into());
        m.fields.insert("year", "1999".into());
        m.fields.insert("overview", "long".into());
        m.fields.insert("edited", "1".into());
        assert_eq!(m.summary_json(), "{\"title\":\"Say \\\"hi\\\"\",\"year\":1999,\"edited\":true,\"watched\":false}");
        assert!(m.to_json().contains("\"overview\":\"long\""));
    }

    #[test]
    fn store_persists() {
        let dir = std::env::temp_dir().join(format!("beamdisc-meta-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let s = MetaStore::open(&dir);
        assert!(s.set_fields("../x", BTreeMap::new()).is_err());
        s.set_fields("abc123", parse_form(b"title=Ants+Afloat&year=1998").unwrap()).unwrap();
        s.set_watched("abc123", true).unwrap();
        let s2 = MetaStore::open(&dir);
        let m = s2.get("abc123");
        assert_eq!(m.get("title"), Some("Ants Afloat"));
        assert!(m.watched);
        s2.clear("abc123").unwrap();
        s2.set_watched("abc123", false).unwrap();
        assert!(!dir.join("abc123.txt").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_chosen_poster_outlives_new_details() {
        let dir = std::env::temp_dir().join(format!("bd-cover-{}", std::process::id()));
        let name = format!("{}.jpg", "0a".repeat(16));
        let s = MetaStore::open(&dir);
        s.set_own("ab12", Own::Poster, Some(name.clone())).unwrap();
        // An older app sends the field back with the rest.
        s.set_fields("ab12", parse_form(format!("title=A&poster=%2Fx.jpg&cover={name}&local_cover=local-1.jpg").as_bytes()).unwrap()).unwrap();
        s.clear("ab12").unwrap();
        let s = MetaStore::open(&dir);
        assert_eq!(s.get("ab12").cover.as_deref(), Some(name.as_str()));
        assert!(s.get("ab12").summary_json().contains(&format!("\"cover\":\"{name}\"")));
        assert!(s.picture_used(&name));
        s.set_own("ab12", Own::Poster, None).unwrap();
        assert!(!s.picture_used(&name));
        assert_eq!(Meta::from_file("cover=../../x.jpg\n").cover, None);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn artwork_changes_alone() {
        let dir = std::env::temp_dir().join(format!("bd-artwork-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let own = format!("{}.png", "0b".repeat(16));
        let s = MetaStore::open(&dir);
        s.set_fields("ab12", parse_form(b"title=A&logo=%2Fold.png").unwrap()).unwrap();
        s.set_own("ab12", Own::DiscArt, Some(own.clone())).unwrap();
        // A show's poster and its season's are apart.
        s.set_own("ab12", Own::ShowPoster, Some(own.clone())).unwrap();
        assert_eq!(s.get("ab12").cover, None);
        assert!(s.get("ab12").summary_json().contains("own_show_poster"));
        assert_eq!(Meta::from_file(&s.get("ab12").to_file()).own_show_poster.as_deref(), Some(own.as_str()));
        s.set_own("ab12", Own::ShowPoster, None).unwrap();
        // The other fields stay, even if some are sent along.
        s.set_artwork("ab12", parse_form(b"title=B&disc_art=%2Ffanart%2Fmovies%2F1%2Fmoviedisc%2Fa-1.png&artwork=2").unwrap()).unwrap();
        let m = MetaStore::open(&dir).get("ab12");
        assert_eq!((m.get("title"), m.get("logo")), (Some("A"), None));
        assert_eq!(m.get("disc_art"), Some("/fanart/movies/1/moviedisc/a-1.png"));
        assert_eq!(m.own_disc_art.as_deref(), Some(own.as_str()));
        assert!(m.summary_json().contains("\"artwork\":2") && !m.summary_json().contains("disc_art\":\"/"));
        assert_eq!(m.picture_names(), [own.clone()]);
        assert!(s.picture_used(&own));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_list_has_what_it_sorts_by() {
        let m = Meta::from_file("title=A\nruntime=97\nrating=7.7\noverview=Long\n").summary_json();
        assert!(m.contains("runtime") && m.contains("7.7") && !m.contains("Long"), "{m}");
    }

    #[test]
    fn fanart_paths_stay_in_their_store() {
        for bad in ["/x.png", "/fanart/", "/fanart/.png", "/fanart/../a.png", "/fanart//a.png", "/fanart/a.svg", "//evil/fanart/a.png",
                    "/fanart/a.png?x", "https://assets.fanart.tv/fanart/a.png", "/fanart/a/b.c.png"] {
            assert!(check(Kind::FanartPath, bad).is_err(), "{bad}");
        }
        assert!(check(Kind::FanartPath, "/fanart/some-film-5f1.png").is_ok());
    }
}
