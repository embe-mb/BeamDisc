//! Things a disc holds for the player's own screens: the pictures a player
//! shows for it on its menu (BDMV/META/DL, named by the disc's bdmt_xxx.xml),
//! and PlayStation 3 themes (.p3t). A DVD's picture for the player is a video
//! still (JACKET_P), and its DVD-ROM part can hold pictures, things to print
//! and clips. They're only found here and handed over as they are; the client
//! reads them. Programs on a disc aren't listed.

use std::collections::HashSet;
use std::io;
use std::path::Path;

use crate::discfs::DiscFs;
use crate::hddvd::Object;
use crate::json::string;

/// A theme can hold several large backgrounds.
pub const MAX_FILE: u64 = 48 << 20;
const MAX_PICTURE: u64 = 8 << 20;
const MAX_FOUND: usize = 16;
/// Folders looked through for themes, and how deep.
const MAX_FOLDERS: usize = 200;
const MAX_DEPTH: usize = 4;
/// DVD-ROM files listed, and how deep they're looked for.
const MAX_FILES: usize = 400;
const MAX_FILE_DEPTH: usize = 8;
/// Smaller pictures and clips are the buttons and sounds of the disc's own
/// web pages.
const LEAST_IMAGE: u64 = 30 << 10;
const LEAST_VIDEO: u64 = 100 << 10;

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Kind {
    Picture,
    Theme,
    /// A DVD's picture for the player: one MPEG picture.
    Jacket,
    Image,
    Document,
    Video,
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Kind::Picture => "picture",
            Kind::Theme => "ps3-theme",
            Kind::Jacket => "jacket",
            Kind::Image => "image",
            Kind::Document => "document",
            Kind::Video => "video",
        }
    }
}

#[derive(Debug, PartialEq, Clone)]
pub struct Extra {
    pub kind: Kind,
    pub path: Vec<String>,
    pub size: u64,
}

/// `folder`: the disc is a folder, where its owner can have put pictures of
/// their own beside the film's.
pub fn find(fs: &dyn DiscFs, folder: bool) -> io::Result<Vec<Extra>> {
    let mut out = Vec::new();
    let dvd = fs.list(&["VIDEO_TS"])?.is_some();
    if dvd {
        out.extend(jacket(fs)?);
    }
    let said = crate::bdmeta::pictures(fs)?;
    let mut pics: Vec<_> = fs.list(&["BDMV", "META", "DL"])?.unwrap_or_default().into_iter()
        .filter(|e| !e.is_dir && e.size > 0 && e.size <= MAX_PICTURE)
        .filter(|e| ends(&e.name, &[".jpg", ".jpeg", ".png"]))
        .collect();
    // Those the disc names first, the largest of them ahead.
    pics.sort_by_key(|e| (!said.iter().any(|s| s.eq_ignore_ascii_case(&e.name)), std::cmp::Reverse(e.size), e.name.clone()));
    for e in pics.into_iter().take(MAX_FOUND) {
        out.push(Extra { kind: Kind::Picture, path: ["BDMV", "META", "DL", &e.name].map(String::from).to_vec(), size: e.size });
    }
    let mut seen = HashSet::new();
    let depth = if dvd { MAX_FILE_DEPTH } else { MAX_DEPTH };
    let mut folders = vec![Vec::<String>::new()];
    let mut at = 0;
    while at < folders.len() && at < MAX_FOLDERS {
        let here = folders[at].clone();
        at += 1;
        let path: Vec<&str> = here.iter().map(String::as_str).collect();
        // One folder that can't be read doesn't hide the others.
        for e in fs.list(&path).ok().flatten().unwrap_or_default() {
            let mut p = here.clone();
            p.push(e.name.clone());
            if e.is_dir {
                // The film's own folders have thousands of files and no themes.
                let film = here.is_empty() && ["BDMV", "CERTIFICATE", "AACS", "VIDEO_TS", "AUDIO_TS", "HVDVD_TS", "JACKET_P"].iter().any(|n| n.eq_ignore_ascii_case(&e.name));
                // Pictures for installing the disc's programs.
                let setup = dvd && e.name.eq_ignore_ascii_case("SETUP");
                if !film && !setup && p.len() <= depth && folders.len() < MAX_FOLDERS {
                    folders.push(p);
                }
            } else if ends(&e.name, &[".p3t"]) {
                let themes = out.iter().filter(|x| x.kind == Kind::Theme).count();
                if e.size > 0 && e.size <= MAX_FILE && themes < MAX_FOUND {
                    out.push(Extra { kind: Kind::Theme, path: p, size: e.size });
                }
            } else if let Some(kind) = rom_file(&e.name, e.size).filter(|k| dvd && !(folder && here.is_empty() && *k == Kind::Image)) {
                // The same file is often there once for Windows and once for
                // the Mac.
                if out.len() < MAX_FILES && seen.insert((e.name.to_ascii_lowercase(), e.size)) {
                    out.push(Extra { kind, path: p, size: e.size });
                }
            }
        }
    }
    Ok(out)
}

/// The largest of a DVD's pictures for the player. Their names end in the
/// system (5: NTSC, 6: PAL) and the size.
fn jacket(fs: &dyn DiscFs) -> io::Result<Option<Extra>> {
    let all = fs.list(&["JACKET_P"])?.unwrap_or_default();
    Ok(all.into_iter()
        .filter(|e| !e.is_dir && e.size > 0 && e.size <= MAX_PICTURE && ends(&e.name, &["l.mp2", "m.mp2", "s.mp2"]))
        .max_by_key(|e| e.size)
        .map(|e| Extra { kind: Kind::Jacket, size: e.size, path: vec!["JACKET_P".into(), e.name] }))
}

fn rom_file(name: &str, size: u64) -> Option<Kind> {
    if ends(name, &[".jpg", ".jpeg", ".png", ".gif", ".bmp"]) {
        (LEAST_IMAGE..=MAX_PICTURE).contains(&size).then_some(Kind::Image)
    } else if ends(name, &[".pdf"]) {
        (size > 0).then_some(Kind::Document)
    } else if ends(name, &[".mov", ".avi", ".mpg", ".mpeg", ".wmv", ".mp4"]) {
        (size >= LEAST_VIDEO).then_some(Kind::Video)
    } else {
        None
    }
}

fn ends(name: &str, with: &[&str]) -> bool {
    let n = name.to_ascii_lowercase();
    with.iter().any(|w| n.ends_with(w))
}

pub fn read(fs: &dyn DiscFs, e: &Extra) -> io::Result<Option<Vec<u8>>> {
    let path: Vec<&str> = e.path.iter().map(String::as_str).collect();
    fs.read(&path, MAX_FILE)
}

/// A file to send a part at a time. `disc` is the image or folder `fs` is of.
pub fn open(fs: &dyn DiscFs, disc: &Path, e: &Extra) -> io::Result<Option<Object>> {
    let path: Vec<&str> = e.path.iter().map(String::as_str).collect();
    let Some((file, runs)) = fs.place(&path)? else { return Ok(None) };
    Object::open(file.as_deref().unwrap_or(disc), runs).map(Some)
}

pub fn to_json(list: &[Extra]) -> String {
    let items: Vec<String> = list.iter()
        .map(|e| format!("{{\"kind\":\"{}\",\"name\":{},\"folder\":{},\"size\":{}}}", e.kind.name(), string(e.path.last().map_or("", |n| n)),
                       string(&e.path[..e.path.len().saturating_sub(1)].join("/")), e.size))
        .collect();
    format!("{{\"extras\":[{}]}}", items.join(","))
}

/// What a file is, by its first bytes: it's never sent as anything a
/// browser would run.
pub fn content_type(b: &[u8]) -> &'static str {
    match b {
        [0xFF, 0xD8, 0xFF, ..] => "image/jpeg",
        [0x89, b'P', b'N', b'G', ..] => "image/png",
        [b'G', b'I', b'F', b'8', ..] => "image/gif",
        [b'B', b'M', ..] => "image/bmp",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pictures_and_themes_are_found() {
        let dir = std::env::temp_dir().join(format!("beamdisc-extras-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let put = |p: &str, n: usize| {
            let f = dir.join(p);
            std::fs::create_dir_all(f.parent().unwrap()).unwrap();
            std::fs::write(f, vec![1; n]).unwrap();
        };
        put("BDMV/META/DL/small.jpg", 10);
        put("BDMV/META/DL/Large.JPG", 90);
        put("BDMV/META/DL/other.jpg", 500);
        std::fs::write(dir.join("BDMV/META/DL/bdmt_eng.xml"),
            r#"<d><di:description><di:thumbnail href="small.jpg" size="1x1"/><di:thumbnail size="2x2" href='./large.jpg' /></di:description></d>"#).unwrap();
        put("BDMV/STREAM/no.p3t", 5);
        put("PS3_CONTENT/THEMEDIR/A.P3T", 7);
        put("a/b/c/d/e/deep.p3t", 7);
        let fs = crate::discfs::open(&dir, false).unwrap();
        let x = find(&*fs, true).unwrap();
        assert_eq!(x.iter().map(|e| e.path.join("/")).collect::<Vec<_>>(),
            ["BDMV/META/DL/Large.JPG", "BDMV/META/DL/small.jpg", "BDMV/META/DL/other.jpg", "PS3_CONTENT/THEMEDIR/A.P3T"]);
        assert_eq!(read(&*fs, &x[3]).unwrap().unwrap().len(), 7);
        assert!(to_json(&x).starts_with(r#"{"extras":[{"kind":"picture","name":"Large.JPG","folder":"BDMV/META/DL","size":90}"#));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_dvds_picture_and_files_are_found() {
        let dir = std::env::temp_dir().join(format!("beamdisc-rom-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let put = |p: &str, n: usize| {
            let f = dir.join(p);
            std::fs::create_dir_all(f.parent().unwrap()).unwrap();
            std::fs::write(f, (0..n).map(|i| i as u8).collect::<Vec<_>>()).unwrap();
        };
        put("VIDEO_TS/VIDEO_TS.IFO", 10);
        put("VIDEO_TS/large.jpg", 50_000);
        put("JACKET_P/J00___5S.MP2", 10);
        put("JACKET_P/J00___5L.MP2", 90);
        put("JACKET_P/other.txt", 900);
        put("poster.jpg", 50_000); // the owner's
        put("SETUP.EXE", 50_000);
        put("WIN/wall.jpg", 50_000);
        put("MAC/WALL.JPG", 50_000); // the same again
        put("WIN/button.gif", 300);
        put("WIN/Setup/setup.bmp", 50_000);
        put("WIN/a/b/c/maze.pdf", 300);
        put("WIN/clip.mov", 200_000);
        let fs = crate::discfs::open(&dir, false).unwrap();
        let x = find(&*fs, true).unwrap();
        let mut got: Vec<_> = x.iter().map(|e| (e.kind.name(), e.path.last().unwrap().to_lowercase())).collect();
        assert_eq!(got.remove(0), ("jacket", "j00___5l.mp2".into()));
        got.sort();
        assert_eq!(got, [("document", "maze.pdf".into()), ("image", "wall.jpg".into()), ("video", "clip.mov".to_string())]);
        assert!(find(&*fs, false).unwrap().iter().any(|e| e.path == ["poster.jpg"]));
        use crate::http::RangeSource;
        let clip = x.iter().find(|e| e.kind == Kind::Video).unwrap();
        let o = open(&*fs, &dir, clip).unwrap().unwrap();
        let mut b = [0; 4];
        o.read_exact_at(1000, &mut b).unwrap();
        assert_eq!((o.size(), b), (200_000, [232, 233, 234, 235]));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
