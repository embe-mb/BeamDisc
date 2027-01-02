//! Posters and other artwork kept beside the discs.
//!
//! Media managers put pictures in a film's folder, and this finds them by the
//! usual names (none is written, moved or changed):
//!
//!  - the poster: poster, folder, cover, default or movie, or the disc's or
//!    its folder's own name, alone or with "-poster". A folder's only picture
//!    is its poster whatever it's called;
//!  - a season's poster: Season01 (also "season01-poster") beside the season,
//!    or a poster in the season's own folder;
//!  - the logo: logo or clearlogo; the disc: disc, discart or cdart.
//!
//! A folder's picture belongs to a disc only if every disc under the folder
//! is of the same title: a shared folder of films needs each picture named
//! after its film. Only a library's own folders are looked in, never inside
//! VIDEO_TS or BDMV, and links aren't followed.

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::crypto::{hex, sha256};
use crate::library::{is_plain_file, Catalog, Disc, Source};

/// Files looked at in one folder; a picture folder isn't a film's.
const MAX_FILES: usize = 2000;
const MAX_DEPTH: usize = 8;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Kind {
    Poster,
    ShowPoster,
    Logo,
    DiscArt,
}

const KINDS: [(Kind, &str); 4] = [
    (Kind::Poster, "local_cover"),
    (Kind::ShowPoster, "local_show_poster"),
    (Kind::Logo, "local_logo"),
    (Kind::DiscArt, "local_disc_art"),
];

/// The pictures found: by disc, and where each one is.
#[derive(Default, PartialEq)]
pub struct LocalArt {
    discs: HashMap<String, HashMap<Kind, String>>,
    files: HashMap<String, PathBuf>,
}

struct Picture {
    /// The file's name in small letters, without its ending.
    stem: String,
    name: String,
    path: PathBuf,
}

/// A name for the picture that changes when it does, so that clients can
/// keep what they've fetched.
fn public_name(path: &Path, len: u64, mtime: u128, ext: &str) -> String {
    format!("local-{}.{ext}", &hex(&sha256(format!("{}\0{len}\0{mtime}", path.display()).as_bytes()))[..32])
}

fn pictures(dir: &Path) -> Vec<Picture> {
    let mut out = Vec::new();
    for e in fs::read_dir(dir).into_iter().flatten().flatten().take(MAX_FILES) {
        let Ok(file) = e.file_name().into_string() else { continue };
        let Some((stem, ext)) = file.rsplit_once('.') else { continue };
        let ext = match ext.to_ascii_lowercase().as_str() {
            "jpg" | "jpeg" => "jpg",
            "png" => "png",
            "webp" => "webp",
            _ => continue,
        };
        // "._x.jpg": what macOS leaves beside x.jpg.
        if stem.is_empty() || stem.starts_with('.') {
            continue;
        }
        let Ok(m) = e.metadata() else { continue };
        if !is_plain_file(&m) || m.len() == 0 || m.len() > crate::art::MAX_ART as u64 {
            continue;
        }
        let mtime = m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_nanos());
        let path = e.path();
        out.push(Picture { stem: stem.to_lowercase(), name: public_name(&path, m.len(), mtime, ext), path });
    }
    out.sort_by(|a, b| a.stem.cmp(&b.stem).then_with(|| a.path.cmp(&b.path)));
    out
}

fn named<'a>(list: &'a [Picture], names: &[&str]) -> Option<&'a Picture> {
    names.iter().find_map(|n| list.iter().find(|p| p.stem == *n))
}

const LOGO: [&str; 2] = ["clearlogo", "logo"];
const DISC: [&str; 4] = ["disc", "discart", "cdart", "cd"];
/// Names of pictures that are something else.
const OTHER: [&str; 9] = ["fanart", "backdrop", "background", "art", "banner", "thumb", "landscape", "clearart", "theme"];

fn is_other(stem: &str) -> bool {
    let last = stem.rsplit(['-', '.', ' ', '_']).next().unwrap_or(stem);
    let last = last.trim_end_matches(|c: char| c.is_ascii_digit());
    OTHER.contains(&last) || LOGO.contains(&last) || DISC.contains(&stem) || DISC[1..].contains(&last) || last == "back"
}

/// The poster called after [own], a disc or its folder.
fn after<'a>(list: &'a [Picture], own: &str) -> Option<&'a Picture> {
    let own = own.to_lowercase();
    list.iter().find(|p| p.stem == own).or_else(|| list.iter().find(|p| p.stem.strip_prefix(&own) == Some("-poster")))
}

/// The poster a folder of one title has.
fn poster<'a>(list: &'a [Picture], folder: &str) -> Option<&'a Picture> {
    named(list, &["poster", "folder", "cover", "default", "movie", "show"]).or_else(|| after(list, folder)).or_else(|| match list {
        [p] if !is_other(&p.stem) && !p.stem.starts_with("season") => Some(p),
        _ => None,
    })
}

/// The poster for season [n] in a show's folder.
fn season_poster(list: &[Picture], n: u16) -> Option<&Picture> {
    let of = |stem: &str| {
        let s = stem.strip_suffix("-poster").unwrap_or(stem);
        let rest = s.strip_prefix("season")?.trim_start_matches([' ', '-', '_']);
        if rest == "specials" { Some(0) } else { rest.parse::<u16>().ok() }
    };
    list.iter().find(|p| of(&p.stem) == Some(n))
}

/// What a disc is a disc of: its title, and which season.
fn title_of(d: &Disc) -> (&str, Option<u16>) {
    d.set.as_ref().map_or((d.id.as_str(), None), |s| (s.key.as_str(), s.season))
}

/// Look beside every disc of [cat].
pub fn find(cat: &Catalog) -> LocalArt {
    let mut out = LocalArt::default();
    // Whose discs are under each folder: one title's (and season's), or None.
    type Whose<'a> = Option<(&'a str, Option<Option<u16>>)>;
    let mut under: HashMap<(usize, &str), Whose> = HashMap::new();
    for d in &cat.discs {
        let (title, season) = title_of(d);
        for (dir, _) in folders(d) {
            under.entry((d.library, dir)).and_modify(|w| {
                *w = match *w {
                    Some((t, s)) if t == title => Some((t, s.filter(|s| *s == season))),
                    _ => None,
                }
            }).or_insert(Some((title, Some(season))));
        }
    }
    let mut seen: HashMap<(usize, &str), Vec<Picture>> = HashMap::new();
    for d in &cat.discs {
        let mut mine: HashMap<Kind, String> = HashMap::new();
        let tv = d.set.as_ref().is_some_and(|s| s.tv);
        let mut take = |k: Kind, p: Option<&Picture>| {
            if let Some(p) = p {
                mine.entry(k).or_insert_with(|| {
                    out.files.insert(p.name.clone(), p.path.clone());
                    p.name.clone()
                });
            }
        };
        let (_, season) = title_of(d);
        // A picture may be called after the disc, or the folder below.
        let mut below = d.rel_path.rsplit('/').next().unwrap_or("");
        if d.source == Source::Iso {
            below = below.rsplit_once('.').map_or(below, |(s, _)| s);
        }
        let mut whole = true;
        for (dir, name) in folders(d) {
            let list = seen.entry((d.library, dir)).or_insert_with(|| {
                let mut p = cat.roots[d.library].path.clone();
                p.extend(dir.split('/').filter(|s| !s.is_empty()));
                pictures(&p)
            });
            let whose = under.get(&(d.library, dir)).copied().flatten();
            // The library's own folder is no title's.
            let ours = whole && !dir.is_empty() && whose.is_some();
            // The disc's own folder comes first in the list; nothing is below it.
            if !below.is_empty() && name != below {
                take(if tv && whose.is_none_or(|w| w.1.is_none()) && !ours { Kind::ShowPoster } else { Kind::Poster }, after(list, below));
            }
            if ours {
                if let (true, Some(n)) = (tv, season) {
                    take(Kind::Poster, season_poster(list, n));
                }
                let one_season = whose.is_some_and(|w| w.1.is_some());
                if !tv || (one_season && dir.contains('/')) {
                    take(Kind::Poster, poster(list, name));
                }
                if tv && !dir.contains('/') {
                    take(Kind::ShowPoster, poster(list, name));
                }
                take(Kind::Logo, named(list, &LOGO));
                take(Kind::DiscArt, named(list, &DISC));
            }
            whole = ours;
            below = name;
        }
        if !mine.is_empty() {
            out.discs.insert(d.id.clone(), mine);
        }
    }
    out
}

/// The folders to look in for [d], from its own up to the library's: each
/// one's path in the library and its name.
fn folders(d: &Disc) -> Vec<(&str, &str)> {
    let mut at = d.rel_path.as_str();
    if d.source == Source::Iso {
        at = at.rsplit_once('/').map_or("", |(p, _)| p);
    }
    let mut out = Vec::new();
    while out.len() < MAX_DEPTH {
        out.push((at, at.rsplit('/').next().unwrap_or("")));
        if at.is_empty() {
            break;
        }
        at = at.rsplit_once('/').map_or("", |(p, _)| p);
    }
    out
}

impl LocalArt {
    /// The pictures of disc [id], as the fields clients know them by.
    pub fn of(&self, id: &str) -> impl Iterator<Item = (&'static str, &String)> {
        let mine = self.discs.get(id);
        KINDS.iter().filter_map(move |(k, field)| mine?.get(k).map(|n| (*field, n)))
    }

    /// A picture's contents, by the name given out for it.
    pub fn read(&self, name: &str) -> Option<Vec<u8>> {
        let p = self.files.get(name)?;
        let m = fs::symlink_metadata(p).ok()?;
        if !is_plain_file(&m) || m.len() > crate::art::MAX_ART as u64 {
            return None;
        }
        fs::read(p).ok().filter(|b| crate::art::is_picture(b))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::{Library, LibraryRoot};
    use crate::sets::LibraryKind;

    #[test]
    fn pictures_beside_discs() {
        let d = std::env::temp_dir().join(format!("beamdisc-localart-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let jpg = b"\xFF\xD8\xFFpicture";
        let put = |p: &str, b: &[u8]| {
            let f = d.join(p);
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, b).unwrap();
        };
        // One film a folder: usual names, others beside them.
        put("M/Alpha (2001)/VIDEO_TS/VIDEO_TS.IFO", b"x");
        for n in ["poster.jpg", "fanart.jpg", "logo.png", "disc.png"] {
            put(&format!("M/Alpha (2001)/{n}"), jpg);
        }
        // Its only picture, in the disc's own folder.
        put("M/Beta (2002)/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Beta (2002)/scan 12.JPG", jpg);
        // Only a background: no poster.
        put("M/Gamma (2003)/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Gamma (2003)/Gamma (2003)-fanart.jpg", jpg);
        // Two discs of one film share its folder's.
        put("M/Delta (2004)/Disc 1/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Delta (2004)/Disc 2/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Delta (2004)/folder.jpg", jpg);
        // Not a picture, whatever it's called.
        put("M/Eps (2005)/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Eps (2005)/poster.jpg", b"<html>");
        // A picture in the library's own folder is only for its namesake.
        put("M/Zeta (2006)/VIDEO_TS/VIDEO_TS.IFO", b"x");
        put("M/Zeta (2006).jpg", jpg);
        put("M/poster.jpg", jpg);
        // A show: its own poster, and one for each season.
        for s in ["Season 1", "Season 2"] {
            put(&format!("T/Show/{s}/Disc 1/VIDEO_TS/VIDEO_TS.IFO"), b"x");
        }
        put("T/Show/poster.jpg", jpg);
        put("T/Show/Season01.jpg", jpg);
        put("T/Show/Season 2/cover.jpg", jpg);
        let root = |n: &str, kind| LibraryRoot { name: n.into(), path: d.join(n), kind };
        let lib = Library::new(vec![root("M", LibraryKind::Movies), root("T", LibraryKind::Tv)], &d.join("data"), 2);
        lib.run_scan(false);
        let cat = lib.catalog();
        let art = find(&cat);
        let of = |path: &str| -> Vec<(String, String)> {
            let id = &cat.discs.iter().find(|x| x.rel_path == path).unwrap_or_else(|| panic!("{path}")).id;
            art.of(id).map(|(k, n)| (k.trim_start_matches("local_").to_string(),
                art.files[n].strip_prefix(&d).unwrap().to_string_lossy().replace('\\', "/"))).collect()
        };
        let is = |path: &str, want: &[(&str, &str)]| {
            assert_eq!(of(path), want.iter().map(|(a, b)| (a.to_string(), b.to_string())).collect::<Vec<_>>(), "{path}")
        };
        is("Alpha (2001)", &[("cover", "M/Alpha (2001)/poster.jpg"), ("logo", "M/Alpha (2001)/logo.png"), ("disc_art", "M/Alpha (2001)/disc.png")]);
        is("Beta (2002)", &[("cover", "M/Beta (2002)/scan 12.JPG")]);
        is("Gamma (2003)", &[]);
        is("Delta (2004)/Disc 1", &[("cover", "M/Delta (2004)/folder.jpg")]);
        is("Delta (2004)/Disc 2", &[("cover", "M/Delta (2004)/folder.jpg")]);
        is("Zeta (2006)", &[("cover", "M/Zeta (2006).jpg")]);
        is("Show/Season 1/Disc 1", &[("cover", "T/Show/Season01.jpg"), ("show_poster", "T/Show/poster.jpg")]);
        is("Show/Season 2/Disc 1", &[("cover", "T/Show/Season 2/cover.jpg"), ("show_poster", "T/Show/poster.jpg")]);
        let name = |path: &str| art.of(&cat.discs.iter().find(|x| x.rel_path == path).unwrap().id).next().unwrap().1.clone();
        assert_eq!(art.read(&name("Beta (2002)")).unwrap(), jpg);
        assert_eq!(art.read(&name("Eps (2005)")), None);
        assert_eq!(art.read("../M/poster.jpg"), None);
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn a_shared_folder_needs_names() {
        let d = std::env::temp_dir().join(format!("beamdisc-localart2-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let mk = |id: &str, rel: &str| Disc { id: id.into(), library: 0, rel_path: rel.into(), title: id.into(), source: Source::Iso,
            kind: None, size: None, encrypted: false, added: 0, set: None };
        fs::create_dir_all(d.join("Films")).unwrap();
        for n in ["A.jpg", "B-poster.png", "folder.jpg"] {
            fs::write(d.join("Films").join(n), b"\xFF\xD8\xFF").unwrap();
        }
        let cat = Catalog::for_test(vec![mk("a", "Films/A.iso"), mk("b", "Films/B.iso"), mk("c", "Films/C.iso")],
            vec![LibraryRoot { name: "L".into(), path: d.clone(), kind: LibraryKind::Movies }]);
        let art = find(&cat);
        let file = |id: &str| art.of(id).next().map(|(_, n)| art.files[n].file_name().unwrap().to_string_lossy().into_owned());
        assert_eq!((file("a").as_deref(), file("b").as_deref(), file("c")), (Some("A.jpg"), Some("B-poster.png"), None));
        let _ = fs::remove_dir_all(&d);
    }
}
