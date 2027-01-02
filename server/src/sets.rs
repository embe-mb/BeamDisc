//! Which title each disc belongs to: the folder layout of its library says.
//!
//! Every library is either Movies or TV Shows, and its folders follow one
//! layout, so grouping costs nothing at scan time and never guesses:
//!
//! Movies: one folder per film, holding its discs.
//!     <Library>/<Film (Year)>/Disc 1.iso
//!     <Library>/<Film (Year)>/Disc 2/VIDEO_TS        (or BDMV)
//!     <Library>/<Film (Year)>/VIDEO_TS               (a film on one disc)
//! TV Shows: one folder per show, one folder per season, the discs in it.
//!     <Library>/<Show (Year)>/Season 1/Disc 1.iso
//!     <Library>/<Show (Year)>/Season 1/Disc 2/VIDEO_TS
//!     <Library>/<Show (Year)>/Season 2/VIDEO_TS      (a season on one disc)
//!
//! A film's or season's own VIDEO_TS with a "Disc 2" beside it is disc 1.
//!
//! Every disc under a film's or show's folder is a disc of that title,
//! however deep and however named; "Specials" is season 0. A disc's number
//! comes from its name ("Disc 2", "D2", "S01D02") when it has one.

use std::collections::HashMap;

/// What a library holds; it decides how its folders are read.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum LibraryKind {
    #[default]
    Movies,
    Tv,
}

impl LibraryKind {
    pub fn name(self) -> &'static str {
        match self {
            LibraryKind::Movies => "movies",
            LibraryKind::Tv => "tv",
        }
    }

    pub fn parse(s: &str) -> Option<LibraryKind> {
        match s.trim().to_ascii_lowercase().as_str() {
            "movies" | "movie" | "films" => Some(LibraryKind::Movies),
            "tv" | "shows" | "tv shows" | "series" => Some(LibraryKind::Tv),
            _ => None,
        }
    }
}

/// Where a disc sits in its title.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SetInfo {
    /// Opaque key shared by every disc of the title.
    pub key: String,
    /// The film's or show's folder name, to look it up by.
    pub name: String,
    pub tv: bool,
    /// The season (TV), from the season folder; None for a disc outside one.
    pub season: Option<u16>,
    /// The disc's number, from its own name.
    pub disc: Option<u16>,
    /// The disc's own name ("Disc 1", "Season 2", "Bonus Features"); empty
    /// when the disc is the title's folder itself.
    pub label: String,
    /// The disc to offer after this one, if there is one.
    pub next: Option<String>,
}

/// A file that is a whole disc: an .iso, or the .cue of a BIN/CUE copy.
pub fn is_image_name(name: &str) -> bool {
    let end = name.len().checked_sub(4).filter(|n| *n > 0).map(|n| &name.as_bytes()[n..]);
    end.is_some_and(|e| e.eq_ignore_ascii_case(b".iso") || e.eq_ignore_ascii_case(b".cue"))
}

/// One disc's place, from its path inside the library ("Film/Disc 1.iso").
/// None only for a path with no folder (discs loose in the library folder
/// aren't listed at all).
pub fn place(library: usize, rel: &str, kind: LibraryKind, iso: bool) -> Option<SetInfo> {
    let parts: Vec<&str> = rel.split('/').filter(|s| !s.is_empty()).collect();
    let title = *parts.first()?;
    let own = *parts.last()?;
    let own = if iso && is_image_name(own) {
        &own[..own.len() - 4]
    } else {
        own
    };
    let tv = kind == LibraryKind::Tv;
    // TV: the folder right under the show's is the season's.
    let season = if tv && parts.len() >= 2 { parse_season(parts[1]) } else { None };
    // The title's own folder, or a season's, being the disc: no own name.
    let is_container = parts.len() == 1 || (season.is_some() && parts.len() == 2);
    let label = if parts.len() == 1 { String::new() } else { own.replace('_', " ").split_whitespace().collect::<Vec<_>>().join(" ") };
    let disc = if is_container { None } else { parse_disc(own).map(|d| d.number) };
    Some(SetInfo {
        key: key(library, title, kind.name()),
        name: title.to_string(),
        tv,
        season,
        disc,
        label,
        next: None,
    })
}

/// Fill in each disc's `next`: the following disc of the same title, by
/// season then disc number; for a series, the first disc of the next season
/// after a season's last. `items` is (disc id, its place, name to sort ties).
pub fn link(items: &mut [(String, Option<SetInfo>, String)]) {
    let mut by_set: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, (_, s, _)) in items.iter().enumerate() {
        if let Some(s) = s {
            by_set.entry(s.key.clone()).or_default().push(i);
        }
    }
    for members in by_set.values_mut() {
        // The folder itself is the first disc, when others are numbered from 2.
        for &i in members.iter() {
            let s = items[i].1.as_ref().unwrap();
            let own = s.label.is_empty() || (s.season.is_some() && parse_season(&s.label) == s.season);
            if s.disc.is_some() || !own {
                continue;
            }
            let others: Vec<u16> = members.iter().map(|&j| items[j].1.as_ref().unwrap())
                .filter(|o| o.season == s.season).filter_map(|o| o.disc).collect();
            if !others.is_empty() && !others.contains(&1) {
                items[i].1.as_mut().unwrap().disc = Some(1);
            }
        }
        members.sort_by(|&a, &b| {
            let (sa, sb) = (items[a].1.as_ref().unwrap(), items[b].1.as_ref().unwrap());
            (season_order(sa.season), sa.disc.unwrap_or(u16::MAX), items[a].2.to_lowercase())
                .cmp(&(season_order(sb.season), sb.disc.unwrap_or(u16::MAX), items[b].2.to_lowercase()))
        });
        for w in members.windows(2) {
            let (this, then) = (items[w[0]].1.as_ref().unwrap().season, items[w[1]].1.as_ref().unwrap().season);
            // A series' last season doesn't lead on into its specials.
            if this != then && season_order(then) >= SPECIALS {
                continue;
            }
            let next_id = items[w[1]].0.clone();
            items[w[0]].1.as_mut().unwrap().next = Some(next_id);
        }
    }
}

const SPECIALS: u32 = 1 << 16;

/// Seasons in order, then specials, then discs outside a season folder.
pub fn season_order(season: Option<u16>) -> u32 {
    match season {
        Some(0) => SPECIALS,
        Some(n) => n as u32,
        None => SPECIALS + 1,
    }
}

fn key(library: usize, rel: &str, extra: &str) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in library.to_string().bytes().chain([0u8]).chain(rel.bytes()).chain([0u8]).chain(extra.bytes()) {
        h = (h ^ b as u64).wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

/// Whether a name is only a disc number ("Disc 2", "DISC_02", "CD1"),
/// saying nothing of the film.
pub fn is_disc_name(name: &str) -> bool {
    parse_disc(name).is_some_and(|d| {
        name[..d.start].chars().all(|c| !c.is_alphanumeric()) && name[d.end..].chars().all(|c| !c.is_alphanumeric())
    })
}

struct DiscNo {
    number: u16,
    start: usize,
    end: usize,
}

const WORDS: &[&str] = &["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"];

/// The disc number in a name: "Disc 2", "disc_02", "DISK-3", "CD1",
/// "Disc Two", "Title_D2", "S01D02". The last one in the name wins.
fn parse_disc(name: &str) -> Option<DiscNo> {
    let lower = name.to_ascii_lowercase();
    let b = lower.as_bytes();
    let mut found = None;
    for (prefix, words, bare) in [("disc", true, false), ("disk", true, false), ("cd", false, false), ("d", false, true)] {
        let mut from = 0;
        while let Some(off) = lower[from..].find(prefix) {
            let start = from + off;
            from = start + 1;
            let before = if start == 0 { None } else { Some(b[start - 1]) };
            let ok_before = match before {
                None => true,
                Some(c) if !c.is_ascii_alphanumeric() => true,
                // "S01D02": a season number right before the D.
                Some(c) if bare && c.is_ascii_digit() => season_digits_before(b, start),
                _ => false,
            };
            if !ok_before {
                continue;
            }
            let mut i = start + prefix.len();
            if !bare {
                while i < b.len() && i < start + prefix.len() + 3 && matches!(b[i], b' ' | b'.' | b'_' | b'-' | b'#') {
                    i += 1;
                }
            }
            let digits_start = i;
            while i < b.len() && b[i].is_ascii_digit() && i - digits_start < 3 {
                i += 1;
            }
            let number = if i > digits_start {
                if i < b.len() && b[i].is_ascii_digit() {
                    continue;
                }
                lower[digits_start..i].parse::<u16>().ok()
            } else if words {
                WORDS.iter().position(|w| lower[i..].starts_with(w)).map(|n| {
                    i += WORDS[n].len();
                    n as u16 + 1
                })
            } else {
                None
            };
            let Some(number) = number.filter(|n| (1..=99).contains(n)) else { continue };
            if i < b.len() && b[i].is_ascii_alphabetic() {
                continue;
            }
            if found.as_ref().map_or(true, |f: &DiscNo| start > f.start) {
                found = Some(DiscNo { number, start, end: i });
            }
        }
    }
    found
}

/// "s01" ends right before `at`, itself after a separator or the start.
fn season_digits_before(b: &[u8], at: usize) -> bool {
    let mut i = at;
    while i > 0 && b[i - 1].is_ascii_digit() {
        i -= 1;
    }
    at - i <= 3 && i > 0 && b[i - 1] == b's' && (i == 1 || !b[i - 2].is_ascii_alphanumeric())
}

/// The season a folder name stands for: "Season 1", "Season 01",
/// "Series 2", "S03", "Show Name - Season 4", "Specials".
pub fn parse_season(name: &str) -> Option<u16> {
    let lower = name.trim().to_ascii_lowercase();
    if lower == "specials" || lower == "season 0" {
        return Some(0);
    }
    for word in ["season", "series"] {
        if let Some(p) = lower.rfind(word) {
            if p > 0 && lower.as_bytes()[p - 1].is_ascii_alphanumeric() {
                continue;
            }
            let rest = lower[p + word.len()..].trim_start_matches([' ', '.', '_', '-']);
            let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
            if !digits.is_empty() && digits.len() <= 3 && rest[digits.len()..].chars().all(|c| !c.is_alphanumeric()) {
                return digits.parse().ok();
            }
        }
    }
    // A bare "S03", alone or at the end.
    let last = lower.rsplit([' ', '.', '_', '-']).next()?;
    let digits = last.strip_prefix('s')?;
    if !digits.is_empty() && digits.len() <= 3 && digits.bytes().all(|c| c.is_ascii_digit()) {
        return digits.parse().ok();
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn disc(n: &str) -> Option<u16> {
        parse_disc(n).map(|d| d.number)
    }

    #[test]
    fn disc_numbers() {
        assert_eq!(disc("Epic Saga Disc 1"), Some(1));
        assert_eq!(disc("EPIC_SAGA_DISC_2"), Some(2));
        assert_eq!(disc("Epic.Saga.Disk-3"), Some(3));
        assert_eq!(disc("Epic Saga CD1"), Some(1));
        assert_eq!(disc("Epic Saga Disc Two"), Some(2));
        assert_eq!(disc("EPIC_SAGA_D2"), Some(2));
        assert_eq!(disc("Show S01D02"), Some(2));
        assert_eq!(disc("Show.S1.D3"), Some(3));
        assert_eq!(disc("Disc 1"), Some(1));
        assert_eq!(disc("disc01"), Some(1));
        // Not disc numbers.
        assert_eq!(disc("Discovery 2"), None);
        assert_eq!(disc("The Discount 3"), None);
        assert_eq!(disc("Mad Max 2"), None);
        assert_eq!(disc("Film 3D"), None);
        assert_eq!(disc("Disc 2020"), None);
        assert_eq!(disc("Discworld"), None);
        assert_eq!(disc("Dead Man D"), None);
        assert_eq!(disc("ID4 Movie"), None);
    }

    #[test]
    fn seasons() {
        assert_eq!(parse_season("Season 1"), Some(1));
        assert_eq!(parse_season("Season 01"), Some(1));
        assert_eq!(parse_season("season_12"), Some(12));
        assert_eq!(parse_season("Series 2"), Some(2));
        assert_eq!(parse_season("S03"), Some(3));
        assert_eq!(parse_season("Some Show - Season 4"), Some(4));
        assert_eq!(parse_season("Specials"), Some(0));
        assert_eq!(parse_season("Seasons of Love"), None);
        assert_eq!(parse_season("Season 1 Extras"), None);
        assert_eq!(parse_season("Films"), None);
        assert_eq!(parse_season("Sx"), None);
    }

    #[test]
    fn tv_discs() {
        let tv = LibraryKind::Tv;
        let p = place(0, "Some Show (2004)/Season 2/Disc 3.iso", tv, true).unwrap();
        assert!(p.tv);
        assert_eq!((p.season, p.disc, p.label.as_str()), (Some(2), Some(3), "Disc 3"));
        assert_eq!(p.name, "Some Show (2004)");
        let q = place(0, "Some Show (2004)/Season 1/Disc 1", tv, false).unwrap();
        assert_eq!(p.key, q.key, "every season of a show is one title");
        // A season on one disc: the season's folder is the disc.
        let r = place(0, "Some Show (2004)/Season 3", tv, false).unwrap();
        assert_eq!((r.season, r.disc, r.label.as_str()), (Some(3), None, "Season 3"));
        assert_eq!(r.key, p.key);
        // Discs outside a season folder still belong to the show.
        let s = place(0, "Some Show (2004)/Bonus_Disc.iso", tv, true).unwrap();
        assert_eq!((s.season, s.label.as_str(), s.key == p.key), (None, "Bonus Disc", true));
        let o = place(0, "Other Show/Season 1/Disc 1.iso", tv, true).unwrap();
        assert_ne!(o.key, p.key);
        assert_eq!(place(0, "Some Show (2004)/Specials/Disc 1.iso", tv, true).unwrap().season, Some(0));
    }

    #[test]
    fn film_discs() {
        let mv = LibraryKind::Movies;
        let a = place(0, "Epic Saga (2001)/Disc 1.iso", mv, true).unwrap();
        let b = place(0, "Epic Saga (2001)/Disc 2", mv, false).unwrap();
        assert!(!a.tv);
        assert_eq!(a.name, "Epic Saga (2001)");
        assert_eq!(a.key, b.key);
        assert_eq!((a.disc, b.disc), (Some(1), Some(2)));
        // However the discs are named, they're the film's.
        let x = place(0, "Epic Saga (2001)/EPIC_SAGA_BONUS.ISO", mv, true).unwrap();
        assert_eq!((x.key == a.key, x.disc, x.label.as_str()), (true, None, "EPIC SAGA BONUS"));
        // A film on one disc kept as a disc folder: the film's folder is it.
        let f = place(0, "Single Film (1999)", mv, false).unwrap();
        assert_eq!((f.name.as_str(), f.disc, f.label.as_str()), ("Single Film (1999)", None, ""));
        // A "Season 1" folder means nothing in a movie library.
        assert_eq!(place(0, "Film/Season 1/Disc 1.iso", mv, true).unwrap().season, None);
        // The same folder name in a TV library is a different title.
        assert_ne!(place(0, "Epic Saga (2001)/Disc 1.iso", LibraryKind::Tv, true).unwrap().key, a.key);
        assert!(place(0, "", mv, false).is_none());
    }

    #[test]
    fn a_folder_with_later_discs_is_disc_1() {
        let mut items: Vec<(String, Option<SetInfo>, String)> = [
            ("b", "Show/Season 1/Disc 2", LibraryKind::Tv), ("a", "Show/Season 1", LibraryKind::Tv),
            ("c", "Show/Season 2", LibraryKind::Tv),
            ("e", "Epic/Disc 2", LibraryKind::Movies), ("d", "Epic", LibraryKind::Movies),
        ]
        .iter()
        .map(|(id, rel, k)| (id.to_string(), place(0, rel, *k, false), rel.to_string()))
        .collect();
        link(&mut items);
        let at = |id: &str| items.iter().find(|i| i.0 == id).unwrap().1.clone().unwrap();
        assert_eq!((at("a").disc, at("a").next.as_deref()), (Some(1), Some("b")));
        assert_eq!(at("b").next.as_deref(), Some("c"));
        assert_eq!(at("c").disc, None);
        assert_eq!((at("d").disc, at("d").next.as_deref()), (Some(1), Some("e")));
    }

    #[test]
    fn next_discs() {
        let mut items: Vec<(String, Option<SetInfo>, String)> = [
            ("a", "Show/Season 2/Disc 1", LibraryKind::Tv), ("b", "Show/Season 1/Disc 2", LibraryKind::Tv),
            ("c", "Show/Season 1/Disc 1", LibraryKind::Tv), ("s", "Show/Specials/Disc 1", LibraryKind::Tv),
            ("d", "Epic/Disc 2.iso", LibraryKind::Movies), ("e", "Epic/Disc 1.iso", LibraryKind::Movies),
            ("f", "Alone/Alone.iso", LibraryKind::Movies),
        ]
        .iter()
        .map(|(id, rel, k)| (id.to_string(), place(0, rel, *k, rel.ends_with(".iso")), rel.to_string()))
        .collect();
        link(&mut items);
        let next = |id: &str| items.iter().find(|i| i.0 == id).unwrap().1.as_ref().and_then(|s| s.next.clone());
        assert_eq!(next("c").as_deref(), Some("b"));
        assert_eq!(next("b").as_deref(), Some("a"));
        assert_eq!(next("a"), None, "the last season doesn't run on into the specials");
        assert_eq!(next("e").as_deref(), Some("d"));
        assert_eq!(next("d"), None);
        assert_eq!(next("f"), None);
    }
}
