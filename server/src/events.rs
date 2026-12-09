//! The server's log of what happened (scans, discs that can't be read,
//! film lookups, playback, sign-ins, errors), for the Dashboard, and its play
//! statistics.
//!
//! The log is kept as one file a day in `logs/` (YYYY-MM-DD.log, by UTC
//! date), one event a line, and files older than [KEEP_DAYS] are deleted.
//! The latest events are also kept in memory. Play statistics are a small
//! text file, `plays.txt`, saved every few minutes and when a disc stops.

use std::collections::{HashMap, VecDeque};
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use crate::json::{opt_string, string};

/// Days of log files kept.
pub const KEEP_DAYS: i64 = 90;
/// Events kept in memory (today's and the end of yesterday's).
const RECENT: usize = 2000;
/// Longest message kept.
const MAX_MESSAGE: usize = 400;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Level {
    Info,
    Success,
    Warning,
    Error,
}

impl Level {
    pub fn name(self) -> &'static str {
        match self {
            Level::Info => "info",
            Level::Success => "success",
            Level::Warning => "warning",
            Level::Error => "error",
        }
    }

    pub fn parse(s: &str) -> Option<Level> {
        Some(match s {
            "info" => Level::Info,
            "success" => Level::Success,
            "warning" => Level::Warning,
            "error" => Level::Error,
            _ => return None,
        })
    }
}

/// What an event is about.
pub const CATEGORIES: &[&str] = &["server", "scan", "disc", "lookup", "playback", "account", "app"];

#[derive(Clone, Debug)]
pub struct Event {
    pub time: i64,
    pub level: Level,
    pub category: String,
    pub message: String,
    pub user: Option<String>,
    pub disc: Option<String>,
}

impl Event {
    pub fn to_json(&self) -> String {
        format!(
            "{{\"time\":{},\"level\":\"{}\",\"category\":{},\"message\":{},\"user\":{},\"disc\":{}}}",
            self.time,
            self.level.name(),
            string(&self.category),
            string(&self.message),
            opt_string(self.user.as_deref()),
            opt_string(self.disc.as_deref())
        )
    }

    fn to_line(&self) -> String {
        format!(
            "{}\t{}\t{}\t{}\t{}\t{}\n",
            self.time,
            self.level.name(),
            clean(&self.category, 20),
            clean(self.user.as_deref().unwrap_or(""), 100),
            clean(self.disc.as_deref().unwrap_or(""), 40),
            clean(&self.message, MAX_MESSAGE)
        )
    }

    fn from_line(line: &str) -> Option<Event> {
        let mut f = line.splitn(6, '\t');
        let time = f.next()?.parse().ok()?;
        let level = Level::parse(f.next()?)?;
        let category = f.next()?.to_string();
        let user = Some(f.next()?.to_string()).filter(|s| !s.is_empty());
        let disc = Some(f.next()?.to_string()).filter(|s| !s.is_empty());
        let message = f.next()?.trim_end().to_string();
        Some(Event { time, level, category, message, user, disc })
    }
}

/// One line of text, at most [max] characters, without tabs or control
/// characters.
pub fn clean(s: &str, max: usize) -> String {
    s.chars().map(|c| if c.is_control() { ' ' } else { c }).take(max).collect::<String>().trim().to_string()
}

pub fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// "YYYY-MM-DD" (UTC) for a time in seconds since 1970.
pub fn day_of(t: i64) -> String {
    let (y, m, d) = civil(t.div_euclid(86400));
    format!("{y:04}-{m:02}-{d:02}")
}

/// Days since 1970 to (year, month, day), proleptic Gregorian.
fn civil(z: i64) -> (i64, u32, u32) {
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

/// Whether [s] is a day as the log names its files.
pub fn is_day(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 10
        && b[4] == b'-'
        && b[7] == b'-'
        && b.iter().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())
}

pub struct EventLog {
    dir: PathBuf,
    recent: Mutex<VecDeque<Event>>,
    file: Mutex<Option<(String, File)>>,
}

impl EventLog {
    pub fn open(data: &Path) -> EventLog {
        let dir = data.join("logs");
        let _ = fs::create_dir_all(&dir);
        let log = EventLog { dir, recent: Mutex::new(VecDeque::new()), file: Mutex::new(None) };
        // Pick up where the last run left off.
        let now = unix_now();
        let mut recent = VecDeque::new();
        for day in [day_of(now - 86400), day_of(now)] {
            for e in log.read_day(&day) {
                recent.push_back(e);
                if recent.len() > RECENT {
                    recent.pop_front();
                }
            }
        }
        *log.recent.lock().unwrap() = recent;
        log.prune();
        log
    }

    /// Note an event, in memory and in today's file.
    pub fn log(&self, level: Level, category: &str, message: &str, user: Option<&str>, disc: Option<&str>) {
        let e = Event {
            time: unix_now(),
            level,
            category: clean(category, 20),
            message: clean(message, MAX_MESSAGE),
            user: user.map(|u| clean(u, 100)).filter(|u| !u.is_empty()),
            disc: disc.map(|d| clean(d, 40)).filter(|d| !d.is_empty()),
        };
        let day = day_of(e.time);
        {
            let mut f = self.file.lock().unwrap();
            if f.as_ref().map(|(d, _)| d != &day).unwrap_or(true) {
                *f = OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(self.dir.join(format!("{day}.log")))
                    .ok()
                    .map(|file| (day.clone(), file));
                drop(f);
                self.prune();
                f = self.file.lock().unwrap();
            }
            if let Some((_, file)) = f.as_mut() {
                let _ = file.write_all(e.to_line().as_bytes());
            }
        }
        let mut r = self.recent.lock().unwrap();
        r.push_back(e);
        if r.len() > RECENT {
            r.pop_front();
        }
    }

    pub fn info(&self, category: &str, message: &str) {
        self.log(Level::Info, category, message, None, None);
    }

    pub fn warn(&self, category: &str, message: &str, disc: Option<&str>) {
        self.log(Level::Warning, category, message, None, disc);
    }

    /// Whether the same message was logged today or yesterday (so a restart
    /// doesn't report the same problem again).
    pub fn seen_recently(&self, message: &str) -> bool {
        let m = clean(message, MAX_MESSAGE);
        self.recent.lock().unwrap().iter().any(|e| e.message == m)
    }

    /// A day's events, oldest first (today's from memory).
    pub fn day(&self, day: &str) -> Vec<Event> {
        if day == day_of(unix_now()) {
            return self.recent.lock().unwrap().iter().filter(|e| day_of(e.time) == day).cloned().collect();
        }
        self.read_day(day)
    }

    fn read_day(&self, day: &str) -> Vec<Event> {
        if !is_day(day) {
            return Vec::new();
        }
        fs::read_to_string(self.dir.join(format!("{day}.log")))
            .map(|s| s.lines().filter_map(Event::from_line).collect())
            .unwrap_or_default()
    }

    /// The days there are logs for, newest first.
    pub fn days(&self) -> Vec<String> {
        let mut days: Vec<String> = fs::read_dir(&self.dir)
            .map(|rd| {
                rd.flatten()
                    .filter_map(|e| e.file_name().to_str().and_then(|n| n.strip_suffix(".log")).map(str::to_string))
                    .filter(|d| is_day(d))
                    .collect()
            })
            .unwrap_or_default();
        let today = day_of(unix_now());
        if !days.contains(&today) {
            days.push(today);
        }
        days.sort_unstable_by(|a, b| b.cmp(a));
        days
    }

    /// Today's (errors, warnings).
    pub fn today_counts(&self) -> (usize, usize) {
        let today = day_of(unix_now());
        let r = self.recent.lock().unwrap();
        let today: Vec<&Event> = r.iter().filter(|e| day_of(e.time) == today).collect();
        (
            today.iter().filter(|e| e.level == Level::Error).count(),
            today.iter().filter(|e| e.level == Level::Warning).count(),
        )
    }

    /// Delete log files older than KEEP_DAYS.
    fn prune(&self) {
        let oldest = day_of(unix_now() - KEEP_DAYS * 86400);
        if let Ok(rd) = fs::read_dir(&self.dir) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if let Some(d) = name.strip_suffix(".log") {
                    if is_day(d) && d < oldest.as_str() {
                        let _ = fs::remove_file(e.path());
                    }
                }
            }
        }
    }
}

// ---- Play statistics ---------------------------------------------------------

#[derive(Clone, Copy, Default)]
pub struct Tally {
    pub plays: u64,
    pub seconds: u64,
}

#[derive(Default)]
struct PlayData {
    discs: HashMap<String, Tally>,
    users: HashMap<String, Tally>,
    days: HashMap<String, Tally>,
}

pub struct PlayStats {
    path: PathBuf,
    data: Mutex<PlayData>,
    saved: Mutex<Instant>,
}

/// Days of the daily play counts kept.
const KEEP_PLAY_DAYS: i64 = 400;

impl PlayStats {
    pub fn open(data: &Path) -> PlayStats {
        let path = data.join("plays.txt");
        let mut d = PlayData::default();
        if let Ok(s) = fs::read_to_string(&path) {
            for line in s.lines() {
                let f: Vec<&str> = line.split('\t').collect();
                if f.len() != 4 {
                    continue;
                }
                let (Ok(plays), Ok(seconds)) = (f[2].parse(), f[3].parse()) else { continue };
                let t = Tally { plays, seconds };
                match f[0] {
                    "d" => d.discs.insert(f[1].to_string(), t),
                    "u" => d.users.insert(f[1].to_string(), t),
                    "day" if is_day(f[1]) => d.days.insert(f[1].to_string(), t),
                    _ => None,
                };
            }
        }
        PlayStats { path, data: Mutex::new(d), saved: Mutex::new(Instant::now()) }
    }

    /// A disc started playing.
    pub fn started(&self, disc: &str, user: &str) {
        let mut d = self.data.lock().unwrap();
        let day = day_of(unix_now());
        d.discs.entry(disc.to_string()).or_default().plays += 1;
        d.users.entry(clean(user, 100)).or_default().plays += 1;
        d.days.entry(day).or_default().plays += 1;
    }

    /// [seconds] more of a disc watched.
    pub fn watched(&self, disc: &str, user: &str, seconds: u64) {
        if seconds == 0 {
            return;
        }
        {
            let mut d = self.data.lock().unwrap();
            let day = day_of(unix_now());
            d.discs.entry(disc.to_string()).or_default().seconds += seconds;
            d.users.entry(clean(user, 100)).or_default().seconds += seconds;
            d.days.entry(day).or_default().seconds += seconds;
        }
        if self.saved.lock().unwrap().elapsed().as_secs() >= 300 {
            self.save();
        }
    }

    pub fn save(&self) {
        *self.saved.lock().unwrap() = Instant::now();
        let mut d = self.data.lock().unwrap();
        let oldest = day_of(unix_now() - KEEP_PLAY_DAYS * 86400);
        d.days.retain(|k, _| k.as_str() >= oldest.as_str());
        let mut out = String::new();
        for (k, t) in &d.discs {
            out.push_str(&format!("d\t{}\t{}\t{}\n", clean(k, 40), t.plays, t.seconds));
        }
        for (k, t) in &d.users {
            out.push_str(&format!("u\t{}\t{}\t{}\n", clean(k, 100), t.plays, t.seconds));
        }
        for (k, t) in &d.days {
            out.push_str(&format!("day\t{k}\t{}\t{}\n", t.plays, t.seconds));
        }
        drop(d);
        let tmp = self.path.with_extension(format!("tmp{}", std::process::id()));
        if fs::write(&tmp, out).is_ok() && fs::rename(&tmp, &self.path).is_err() {
            let _ = fs::remove_file(&tmp);
        }
    }

    pub fn total(&self) -> Tally {
        let d = self.data.lock().unwrap();
        d.users.values().fold(Tally::default(), |a, t| Tally { plays: a.plays + t.plays, seconds: a.seconds + t.seconds })
    }

    pub fn discs(&self) -> Vec<(String, Tally)> {
        self.data.lock().unwrap().discs.iter().map(|(k, v)| (k.clone(), *v)).collect()
    }

    pub fn users(&self) -> Vec<(String, Tally)> {
        self.data.lock().unwrap().users.iter().map(|(k, v)| (k.clone(), *v)).collect()
    }

    pub fn day(&self, day: &str) -> Tally {
        self.data.lock().unwrap().days.get(day).copied().unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days() {
        assert_eq!(day_of(0), "1970-01-01");
        assert_eq!(day_of(951_782_400), "2000-02-29");
        assert_eq!(day_of(1_796_806_234), "2026-12-09");
        assert!(is_day("2026-12-09") && !is_day("2026-12-9") && !is_day("../etc/pass"));
    }

    #[test]
    fn log_round_trip() {
        let dir = std::env::temp_dir().join(format!("beamdisc-events-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let log = EventLog::open(&dir);
        log.log(Level::Warning, "lookup", "No match for\tFilm\nName", Some("ann"), Some("abc123"));
        log.info("server", "Started");
        let today = day_of(unix_now());
        let again = EventLog::open(&dir);
        let ev = again.day(&today);
        assert_eq!(ev.len(), 2);
        assert_eq!(ev[0].message, "No match for Film Name");
        assert_eq!((ev[0].user.as_deref(), ev[0].disc.as_deref()), (Some("ann"), Some("abc123")));
        assert_eq!(again.today_counts(), (0, 1));
        assert!(again.days().contains(&today));
        assert!(again.day("../../x").is_empty());
        // An old file is pruned.
        fs::write(dir.join("logs").join("2000-01-01.log"), "1\tinfo\tserver\t\t\told\n").unwrap();
        let _ = EventLog::open(&dir);
        assert!(!dir.join("logs").join("2000-01-01.log").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn plays_saved() {
        let dir = std::env::temp_dir().join(format!("beamdisc-plays-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let p = PlayStats::open(&dir);
        p.started("d1", "ann");
        p.watched("d1", "ann", 600);
        p.save();
        let q = PlayStats::open(&dir);
        assert_eq!(q.total().plays, 1);
        assert_eq!(q.total().seconds, 600);
        assert_eq!(q.day(&day_of(unix_now())).seconds, 600);
        let _ = fs::remove_dir_all(&dir);
    }
}
