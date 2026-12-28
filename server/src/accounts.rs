//! User accounts, sign-in sessions and each user's watched discs.
//!
//! Passwords: PBKDF2-HMAC-SHA-256, 600,000 iterations, a random 16-byte salt
//! per password, so equal passwords never share a hash and each guess costs
//! an attacker the same work. The iteration count is stored with the hash
//! and can be raised later.
//!
//! Sessions: signing in returns a random 32-byte token. Only its SHA-256 is
//! stored, so the sessions file can't be used to sign in. A session ends
//! when unused for 90 days, on sign-out, or when the user's password
//! changes or the user is removed.
//!
//! First run: until there is an admin, the server shows a one-time setup
//! code (in its console and in <data>/setup-code.txt); creating the first
//! admin needs it, so whoever reaches the server first over the network
//! can't claim it.
//!
//! Files in the data folder, each rewritten whole through a temp file:
//!   users.txt     id, name, admin, hidden, created, salt, hash, iterations
//!   sessions.txt  token hash, user id, created, last used
//!   watched/<user id>.txt   "disc id<TAB>when"

use std::collections::HashMap;
use std::fs;
use std::io;
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::crypto::{ct_eq, hex, pbkdf2_sha256, random_bytes, sha256, unhex};
use crate::json::string;

pub const ITERATIONS: u32 = 600_000;
pub const MIN_PASSWORD: usize = 8;
const MAX_PASSWORD: usize = 256;
const MAX_NAME: usize = 32;
const MAX_USERS: usize = 200;
const SESSION_IDLE: i64 = 90 * 24 * 3600;
const MAX_SESSIONS_PER_USER: usize = 50;
/// Password hashes computed at once; more sign-ins wait their turn.
const HASH_SLOTS: usize = 2;
/// Wrong passwords allowed before a pause (per address and per name).
const FREE_FAILURES: u32 = 5;

#[derive(Clone, Debug)]
pub struct User {
    pub id: String,
    pub name: String,
    pub admin: bool,
    /// Left off the sign-in screen's list of profiles.
    pub hidden: bool,
    pub created: i64,
    salt: [u8; 16],
    hash: [u8; 32],
    iterations: u32,
}

impl User {
    pub fn to_json(&self) -> String {
        format!(
            "{{\"id\":{},\"name\":{},\"admin\":{},\"hidden\":{},\"created\":{}}}",
            string(&self.id), string(&self.name), self.admin, self.hidden, self.created)
    }

    /// For the sign-in screen: just who.
    pub fn public_json(&self) -> String {
        format!("{{\"id\":{},\"name\":{}}}", string(&self.id), string(&self.name))
    }

    fn check(&self, password: &str) -> bool {
        ct_eq(&pbkdf2_sha256(password.as_bytes(), &self.salt, self.iterations), &self.hash)
    }
}

struct Session {
    user: String,
    created: i64,
    used: i64,
}

#[derive(Debug, PartialEq)]
pub enum AuthError {
    /// Name or password wrong (never says which).
    BadLogin,
    /// Too many wrong attempts: try again in this many seconds.
    Wait(u64),
    BadSetupCode,
    AlreadySetUp,
    Invalid(String),
    NotFound,
    LastAdmin,
    Io,
}

impl std::fmt::Display for AuthError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            AuthError::BadLogin => write!(f, "wrong name or password"),
            AuthError::Wait(s) => write!(f, "too many attempts: try again in {s} seconds"),
            AuthError::BadSetupCode => write!(f, "the setup code is not right"),
            AuthError::AlreadySetUp => write!(f, "this server already has an admin"),
            AuthError::Invalid(m) => write!(f, "{m}"),
            AuthError::NotFound => write!(f, "no such user"),
            AuthError::LastAdmin => write!(f, "the server needs at least one admin"),
            AuthError::Io => write!(f, "the change couldn't be saved"),
        }
    }
}

/// Where a user stopped in a disc: the title (mpv edition) and seconds into
/// it, of how long it is; when, in unix seconds. And what they had on: the
/// streams (ids inside the disc's files) of the sound and the subtitles, where
/// 0 is subtitles off and None is not known.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Resume {
    pub title: u32,
    pub pos: u32,
    pub dur: u32,
    pub at: i64,
    pub audio: Option<u16>,
    pub sub: Option<u16>,
}

impl Resume {
    /// Checked values from a request: a sane title, a position inside a
    /// title of at most a day.
    pub fn new(title: u32, pos: u32, dur: u32) -> Option<Resume> {
        (title <= 999 && dur > 0 && dur <= 86_400 && pos <= dur).then(|| Resume { title, pos, dur, at: now(), audio: None, sub: None })
    }

    pub fn with_tracks(self, audio: Option<u16>, sub: Option<u16>) -> Resume {
        Resume { audio: audio.filter(|a| *a > 0), sub, ..self }
    }
}

/// Resume positions kept per user; the oldest go beyond this.
const MAX_RESUME: usize = 5000;

pub struct Accounts {
    dir: PathBuf,
    users: Mutex<Vec<User>>,
    sessions: Mutex<HashMap<[u8; 32], Session>>,
    /// Last time sessions.txt was written for "last used" alone.
    sessions_saved: Mutex<Instant>,
    watched: Mutex<HashMap<String, HashMap<String, i64>>>,
    resume: Mutex<HashMap<String, HashMap<String, Resume>>>,
    setup_code: Mutex<Option<String>>,
    failures: Mutex<HashMap<String, (u32, Instant)>>,
    slots: (Mutex<usize>, Condvar),
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

fn write_atomic(path: &Path, text: &str) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    fs::write(&tmp, text)?;
    fs::rename(&tmp, path).inspect_err(|_| {
        let _ = fs::remove_file(&tmp);
    })
}

fn enc(s: &str) -> String {
    s.replace('%', "%25").replace('\t', "%09").replace('\n', "%0A").replace('\r', "%0D")
}

fn dec(s: &str) -> String {
    s.replace("%09", "\t").replace("%0A", "\n").replace("%0D", "\r").replace("%25", "%")
}

fn new_id() -> String {
    let mut b = [0u8; 8];
    random_bytes(&mut b);
    hex(&b)
}

/// A user name: 1 to 32 characters, letters, digits, spaces and . - _ '
pub fn check_name(name: &str) -> Result<String, AuthError> {
    let n = name.trim();
    let ok = !n.is_empty()
        && n.chars().count() <= MAX_NAME
        && n.chars().all(|c| c.is_alphanumeric() || matches!(c, ' ' | '.' | '-' | '_' | '\''))
        && !n.contains("  ");
    if ok {
        Ok(n.to_string())
    } else {
        Err(AuthError::Invalid(format!(
            "a name is 1 to {MAX_NAME} letters, digits, spaces or . - _ '")))
    }
}

pub fn check_password(p: &str) -> Result<(), AuthError> {
    let n = p.chars().count();
    if n < MIN_PASSWORD || p.len() > MAX_PASSWORD {
        return Err(AuthError::Invalid(format!("a password is {MIN_PASSWORD} to {MAX_PASSWORD} characters")));
    }
    Ok(())
}

impl Accounts {
    pub fn open(dir: &Path) -> Accounts {
        let users = load_users(&dir.join("users.txt"));
        let sessions = load_sessions(&dir.join("sessions.txt"), &users);
        let a = Accounts {
            dir: dir.to_path_buf(),
            users: Mutex::new(users),
            sessions: Mutex::new(sessions),
            sessions_saved: Mutex::new(Instant::now()),
            watched: Mutex::new(HashMap::new()),
            resume: Mutex::new(HashMap::new()),
            setup_code: Mutex::new(None),
            failures: Mutex::new(HashMap::new()),
            slots: (Mutex::new(0), Condvar::new()),
        };
        if !a.users.lock().unwrap().iter().any(|u| u.admin) {
            let code = new_setup_code();
            let _ = write_atomic(&dir.join("setup-code.txt"), &format!("{code}\n"));
            *a.setup_code.lock().unwrap() = Some(code);
        } else {
            let _ = fs::remove_file(dir.join("setup-code.txt"));
        }
        a
    }

    /// The setup code while the server has no admin.
    pub fn setup_code(&self) -> Option<String> {
        self.setup_code.lock().unwrap().clone()
    }

    pub fn needs_setup(&self) -> bool {
        self.setup_code.lock().unwrap().is_some()
    }

    pub fn users(&self) -> Vec<User> {
        self.users.lock().unwrap().clone()
    }

    pub fn user(&self, id: &str) -> Option<User> {
        self.users.lock().unwrap().iter().find(|u| u.id == id).cloned()
    }

    // ---- passwords -----------------------------------------------------------

    /// Run a password hash, at most HASH_SLOTS at a time: each takes a large
    /// fraction of a second of CPU, and a flood of sign-ins mustn't take
    /// the whole machine.
    fn hashing<T>(&self, f: impl FnOnce() -> T) -> T {
        let (lock, cv) = &self.slots;
        let mut n = cv.wait_while(lock.lock().unwrap(), |n| *n >= HASH_SLOTS).unwrap();
        *n += 1;
        drop(n);
        let out = f();
        *lock.lock().unwrap() -= 1;
        cv.notify_one();
        out
    }

    fn hash_new(&self, password: &str) -> ([u8; 16], [u8; 32]) {
        let mut salt = [0u8; 16];
        random_bytes(&mut salt);
        let hash = self.hashing(|| pbkdf2_sha256(password.as_bytes(), &salt, ITERATIONS));
        (salt, hash)
    }

    // ---- throttling wrong attempts --------------------------------------------

    fn wait_left(&self, key: &str) -> Option<u64> {
        let f = self.failures.lock().unwrap();
        let (n, at) = f.get(key)?;
        if *n < FREE_FAILURES {
            return None;
        }
        // 30 s after the fifth, doubling after each further one, at most 15 min.
        let pause = Duration::from_secs((30u64 << (n - FREE_FAILURES).min(5)).min(15 * 60));
        let left = pause.checked_sub(at.elapsed())?;
        Some(left.as_secs().max(1))
    }

    fn failed(&self, keys: &[String]) {
        let mut f = self.failures.lock().unwrap();
        if f.len() > 10_000 {
            f.retain(|_, (_, at)| at.elapsed() < Duration::from_secs(3600));
        }
        for k in keys {
            let e = f.entry(k.clone()).or_insert((0, Instant::now()));
            e.0 += 1;
            e.1 = Instant::now();
        }
    }

    fn succeeded(&self, keys: &[String]) {
        let mut f = self.failures.lock().unwrap();
        for k in keys {
            f.remove(k);
        }
    }

    fn throttle(&self, keys: &[String]) -> Result<(), AuthError> {
        match keys.iter().filter_map(|k| self.wait_left(k)).max() {
            Some(s) => Err(AuthError::Wait(s)),
            None => Ok(()),
        }
    }

    // ---- setup, sign-in, sessions ----------------------------------------------

    /// Create the first admin. Needs the setup code; returns a session.
    pub fn setup(&self, ip: IpAddr, code: &str, name: &str, password: &str) -> Result<(String, User), AuthError> {
        let keys = [format!("ip:{ip}"), "setup".to_string()];
        self.throttle(&keys)?;
        let want = self.setup_code().ok_or(AuthError::AlreadySetUp)?;
        let norm = |s: &str| s.chars().filter(|c| c.is_ascii_alphanumeric()).collect::<String>().to_ascii_uppercase();
        if !ct_eq(norm(code).as_bytes(), norm(&want).as_bytes()) {
            self.failed(&keys);
            return Err(AuthError::BadSetupCode);
        }
        let user = self.create_user(name, password, true, false)?;
        self.succeeded(&keys);
        *self.setup_code.lock().unwrap() = None;
        let _ = fs::remove_file(self.dir.join("setup-code.txt"));
        Ok((self.new_session(&user.id)?, user))
    }

    pub fn login(&self, ip: IpAddr, name: &str, password: &str) -> Result<(String, User), AuthError> {
        let keys = [format!("ip:{ip}"), format!("name:{}", name.trim().to_lowercase())];
        self.throttle(&keys)?;
        let user = self.users.lock().unwrap().iter()
            .find(|u| u.name.to_lowercase() == name.trim().to_lowercase()).cloned();
        let ok = match &user {
            Some(u) => self.hashing(|| u.check(password)),
            None => {
                // Same work for a name that doesn't exist, so timing doesn't
                // tell which names do.
                self.hashing(|| pbkdf2_sha256(password.as_bytes(), &[0u8; 16], ITERATIONS));
                false
            }
        };
        match (ok, user) {
            (true, Some(u)) => {
                self.succeeded(&keys);
                Ok((self.new_session(&u.id)?, u))
            }
            _ => {
                self.failed(&keys);
                Err(AuthError::BadLogin)
            }
        }
    }

    fn new_session(&self, user: &str) -> Result<String, AuthError> {
        let mut token = [0u8; 32];
        random_bytes(&mut token);
        let t = now();
        {
            let mut s = self.sessions.lock().unwrap();
            // A user signed in on too many devices: drop the oldest.
            let mut mine: Vec<([u8; 32], i64)> =
                s.iter().filter(|(_, v)| v.user == user).map(|(k, v)| (*k, v.used)).collect();
            if mine.len() >= MAX_SESSIONS_PER_USER {
                mine.sort_by_key(|(_, used)| *used);
                for (k, _) in mine.iter().take(mine.len() + 1 - MAX_SESSIONS_PER_USER) {
                    s.remove(k);
                }
            }
            s.insert(sha256(&token), Session { user: user.to_string(), created: t, used: t });
        }
        self.save_sessions().map_err(|_| AuthError::Io)?;
        Ok(hex(&token))
    }

    /// The user a session token belongs to, if it's still good.
    pub fn session_user(&self, token: &str) -> Option<User> {
        let raw = unhex(token).filter(|b| b.len() == 32)?;
        let key = sha256(&raw);
        let t = now();
        let user_id = {
            let mut s = self.sessions.lock().unwrap();
            let sess = s.get_mut(&key)?;
            if t - sess.used > SESSION_IDLE {
                s.remove(&key);
                None
            } else {
                sess.used = t;
                Some(sess.user.clone())
            }
        }?;
        // "Last used" is saved now and then, not on every request.
        let save = {
            let mut at = self.sessions_saved.lock().unwrap();
            let due = at.elapsed() > Duration::from_secs(3600);
            if due {
                *at = Instant::now();
            }
            due
        };
        if save {
            let _ = self.save_sessions();
        }
        self.user(&user_id)
    }

    pub fn logout(&self, token: &str) {
        if let Some(raw) = unhex(token).filter(|b| b.len() == 32) {
            self.sessions.lock().unwrap().remove(&sha256(&raw));
            let _ = self.save_sessions();
        }
    }

    fn end_sessions_of(&self, user: &str, except: Option<&str>) {
        let keep = except.and_then(unhex).map(|raw| sha256(&raw));
        self.sessions.lock().unwrap().retain(|k, v| v.user != user || Some(*k) == keep);
        let _ = self.save_sessions();
    }

    // ---- managing users -----------------------------------------------------------

    pub fn create_user(&self, name: &str, password: &str, admin: bool, hidden: bool) -> Result<User, AuthError> {
        let name = check_name(name)?;
        check_password(password)?;
        {
            let users = self.users.lock().unwrap();
            if users.len() >= MAX_USERS {
                return Err(AuthError::Invalid(format!("a server has at most {MAX_USERS} users")));
            }
            if users.iter().any(|u| u.name.to_lowercase() == name.to_lowercase()) {
                return Err(AuthError::Invalid("there is already a user with that name".into()));
            }
        }
        let (salt, hash) = self.hash_new(password);
        let user = User { id: new_id(), name, admin, hidden, created: now(), salt, hash, iterations: ITERATIONS };
        let mut users = self.users.lock().unwrap();
        // Checked again: another request may have taken the name meanwhile.
        if users.iter().any(|u| u.name.to_lowercase() == user.name.to_lowercase()) {
            return Err(AuthError::Invalid("there is already a user with that name".into()));
        }
        users.push(user.clone());
        save_users(&self.dir.join("users.txt"), &users).map_err(|_| AuthError::Io)?;
        Ok(user)
    }

    /// Change a user. None leaves a field as it is. A new password ends the
    /// user's sessions, except [keep_session] (the one making the change).
    pub fn update_user(&self, id: &str, name: Option<&str>, password: Option<&str>, admin: Option<bool>,
                       hidden: Option<bool>, keep_session: Option<&str>) -> Result<User, AuthError> {
        let name = name.map(check_name).transpose()?;
        if let Some(p) = password {
            check_password(p)?;
        }
        let new_hash = password.map(|p| self.hash_new(p));
        let mut users = self.users.lock().unwrap();
        let i = users.iter().position(|u| u.id == id).ok_or(AuthError::NotFound)?;
        if let Some(n) = &name {
            if users.iter().any(|u| u.id != id && u.name.to_lowercase() == n.to_lowercase()) {
                return Err(AuthError::Invalid("there is already a user with that name".into()));
            }
        }
        if admin == Some(false) && users[i].admin && users.iter().filter(|u| u.admin).count() == 1 {
            return Err(AuthError::LastAdmin);
        }
        let u = &mut users[i];
        if let Some(n) = name {
            u.name = n;
        }
        if let Some(a) = admin {
            u.admin = a;
        }
        if let Some(h) = hidden {
            u.hidden = h;
        }
        if let Some((salt, hash)) = new_hash {
            u.salt = salt;
            u.hash = hash;
            u.iterations = ITERATIONS;
        }
        let out = u.clone();
        save_users(&self.dir.join("users.txt"), &users).map_err(|_| AuthError::Io)?;
        drop(users);
        if password.is_some() {
            self.end_sessions_of(id, keep_session);
        }
        Ok(out)
    }

    /// A user changing their own password: needs the current one.
    pub fn change_own_password(&self, ip: IpAddr, user: &User, current: &str, new: &str, session: &str)
                               -> Result<(), AuthError> {
        let keys = [format!("ip:{ip}"), format!("name:{}", user.name.to_lowercase())];
        self.throttle(&keys)?;
        let stored = self.user(&user.id).ok_or(AuthError::NotFound)?;
        if !self.hashing(|| stored.check(current)) {
            self.failed(&keys);
            return Err(AuthError::BadLogin);
        }
        self.succeeded(&keys);
        self.update_user(&user.id, None, Some(new), None, None, Some(session)).map(|_| ())
    }

    pub fn delete_user(&self, id: &str) -> Result<(), AuthError> {
        let mut users = self.users.lock().unwrap();
        let i = users.iter().position(|u| u.id == id).ok_or(AuthError::NotFound)?;
        if users[i].admin && users.iter().filter(|u| u.admin).count() == 1 {
            return Err(AuthError::LastAdmin);
        }
        users.remove(i);
        save_users(&self.dir.join("users.txt"), &users).map_err(|_| AuthError::Io)?;
        drop(users);
        self.end_sessions_of(id, None);
        self.watched.lock().unwrap().remove(id);
        let _ = fs::remove_file(self.watched_file(id));
        self.resume.lock().unwrap().remove(id);
        let _ = fs::remove_file(self.resume_file(id));
        Ok(())
    }

    // ---- watched discs ----------------------------------------------------------------

    fn watched_file(&self, user: &str) -> PathBuf {
        self.dir.join("watched").join(format!("{user}.txt"))
    }

    fn with_watched<T>(&self, user: &str, f: impl FnOnce(&mut HashMap<String, i64>) -> T) -> T {
        let mut all = self.watched.lock().unwrap();
        let w = all.entry(user.to_string()).or_insert_with(|| {
            fs::read_to_string(self.watched_file(user)).unwrap_or_default().lines()
                .filter_map(|l| {
                    let (d, t) = l.split_once('\t')?;
                    (d.len() <= 64 && d.bytes().all(|b| b.is_ascii_hexdigit()))
                        .then(|| (d.to_string(), t.parse().unwrap_or(0)))
                })
                .collect()
        });
        f(w)
    }

    /// When the user marked the disc watched, if they did.
    pub fn watched_at(&self, user: &str, disc: &str) -> Option<i64> {
        self.with_watched(user, |w| w.get(disc).copied())
    }

    pub fn watched_map(&self, user: &str) -> HashMap<String, i64> {
        self.with_watched(user, |w| w.clone())
    }

    pub fn set_watched(&self, user: &str, disc: &str, watched: bool) -> Result<Option<i64>, AuthError> {
        if !crate::crypto::unhex(disc).is_some_and(|b| !b.is_empty() && b.len() <= 32) {
            return Err(AuthError::NotFound);
        }
        let text = self.with_watched(user, |w| {
            if watched {
                w.insert(disc.to_string(), now());
            } else {
                w.remove(disc);
            }
            let mut lines: Vec<String> = w.iter().map(|(d, t)| format!("{d}\t{t}")).collect();
            lines.sort();
            lines.join("\n")
        });
        write_atomic(&self.watched_file(user), &text).map_err(|_| AuthError::Io)?;
        // Watched to the end: nothing left to resume.
        if watched && self.resume_at(user, disc).is_some() {
            self.set_resume(user, disc, None)?;
        }
        Ok(self.watched_at(user, disc))
    }

    /// Drop these discs from every user's watched list.
    pub fn forget_discs(&self, ids: &[String]) {
        if ids.is_empty() {
            return;
        }
        let gone: std::collections::HashSet<&str> = ids.iter().map(|s| s.as_str()).collect();
        for u in self.users() {
            let text = self.with_watched(&u.id, |w| {
                let before = w.len();
                w.retain(|d, _| !gone.contains(d.as_str()));
                (w.len() != before).then(|| {
                    let mut lines: Vec<String> = w.iter().map(|(d, t)| format!("{d}	{t}")).collect();
                    lines.sort();
                    lines.join("
")
                })
            });
            if let Some(text) = text {
                let _ = write_atomic(&self.watched_file(&u.id), &text);
            }
            let text = self.with_resume(&u.id, |r| {
                let before = r.len();
                r.retain(|d, _| !gone.contains(d.as_str()));
                (r.len() != before).then(|| resume_text(r))
            });
            if let Some(text) = text {
                let _ = write_atomic(&self.resume_file(&u.id), &text);
            }
        }
    }

    // ---- resume positions -------------------------------------------------------------

    fn resume_file(&self, user: &str) -> PathBuf {
        self.dir.join("resume").join(format!("{user}.txt"))
    }

    fn with_resume<T>(&self, user: &str, f: impl FnOnce(&mut HashMap<String, Resume>) -> T) -> T {
        let mut all = self.resume.lock().unwrap();
        let r = all.entry(user.to_string()).or_insert_with(|| {
            fs::read_to_string(self.resume_file(user)).unwrap_or_default().lines()
                .filter_map(|l| {
                    let f: Vec<&str> = l.split('\t').collect();
                    // The tracks came later: older lines end after the time.
                    let (d, t, p, du, at, audio, sub) = match f[..] {
                        [d, t, p, du, at] => (d, t, p, du, at, "", ""),
                        [d, t, p, du, at, audio, sub] => (d, t, p, du, at, audio, sub),
                        _ => return None,
                    };
                    if d.is_empty() || d.len() > 64 || !d.bytes().all(|b| b.is_ascii_hexdigit()) {
                        return None;
                    }
                    let mut r = Resume::new(t.parse().ok()?, p.parse().ok()?, du.parse().ok()?)?
                        .with_tracks(audio.parse().ok(), sub.parse().ok());
                    r.at = at.parse().ok()?;
                    Some((d.to_string(), r))
                })
                .collect()
        });
        f(r)
    }

    pub fn resume_at(&self, user: &str, disc: &str) -> Option<Resume> {
        self.with_resume(user, |r| r.get(disc).copied())
    }

    pub fn resume_map(&self, user: &str) -> HashMap<String, Resume> {
        self.with_resume(user, |r| r.clone())
    }

    /// Remember where the user stopped (None: forget it). Stopping partway
    /// through a disc marked watched means it's being watched again, so the
    /// mark goes: otherwise the new position would never be offered.
    pub fn set_resume(&self, user: &str, disc: &str, value: Option<Resume>) -> Result<(), AuthError> {
        if !crate::crypto::unhex(disc).is_some_and(|b| !b.is_empty() && b.len() <= 32) {
            return Err(AuthError::NotFound);
        }
        let text = self.with_resume(user, |r| {
            match value {
                Some(v) => {
                    r.insert(disc.to_string(), v);
                    while r.len() > MAX_RESUME {
                        let oldest = r.iter().min_by_key(|(_, v)| v.at).map(|(k, _)| k.clone());
                        match oldest {
                            Some(k) => r.remove(&k),
                            None => break,
                        };
                    }
                }
                None => {
                    r.remove(disc);
                }
            }
            resume_text(r)
        });
        write_atomic(&self.resume_file(user), &text).map_err(|_| AuthError::Io)?;
        if value.is_some() && self.watched_at(user, disc).is_some() {
            self.set_watched(user, disc, false)?;
        }
        Ok(())
    }

    fn save_sessions(&self) -> io::Result<()> {
        let text = {
            let s = self.sessions.lock().unwrap();
            let mut lines: Vec<String> =
                s.iter().map(|(k, v)| format!("{}\t{}\t{}\t{}", hex(k), v.user, v.created, v.used)).collect();
            lines.sort();
            lines.join("\n")
        };
        write_atomic(&self.dir.join("sessions.txt"), &text)
    }
}

fn resume_text(r: &HashMap<String, Resume>) -> String {
    let mut lines: Vec<String> =
        r.iter().map(|(d, v)| {
            let mut l = format!("{d}\t{}\t{}\t{}\t{}", v.title, v.pos, v.dur, v.at);
            if v.audio.is_some() || v.sub.is_some() {
                let id = |n: Option<u16>| n.map(|n| n.to_string()).unwrap_or_default();
                l += &format!("\t{}\t{}", id(v.audio), id(v.sub));
            }
            l
        }).collect();
    lines.sort();
    lines.join("\n")
}

fn new_setup_code() -> String {
    // No 0/O or 1/I: easy to read off a screen and type.
    const ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let mut b = [0u8; 8];
    random_bytes(&mut b);
    let c: String = b.iter().map(|x| ALPHABET[(*x as usize) % ALPHABET.len()] as char).collect();
    format!("{}-{}", &c[..4], &c[4..])
}

fn load_users(path: &Path) -> Vec<User> {
    let mut out: Vec<User> = Vec::new();
    for line in fs::read_to_string(path).unwrap_or_default().lines() {
        let f: Vec<&str> = line.split('\t').collect();
        let [id, name, admin, hidden, created, salt, hash, iters] = f[..] else { continue };
        let (Some(salt), Some(hash)) = (unhex(salt), unhex(hash)) else { continue };
        let (Ok(salt), Ok(hash)) = (<[u8; 16]>::try_from(salt), <[u8; 32]>::try_from(hash)) else { continue };
        let Ok(iterations) = iters.parse::<u32>() else { continue };
        let name = dec(name);
        if id.is_empty() || !id.bytes().all(|b| b.is_ascii_hexdigit()) || check_name(&name).is_err()
            || iterations == 0 || out.iter().any(|u| u.id == id)
        {
            continue;
        }
        out.push(User {
            id: id.to_string(), name, admin: admin == "1", hidden: hidden == "1",
            created: created.parse().unwrap_or(0), salt, hash, iterations,
        });
    }
    out
}

fn save_users(path: &Path, users: &[User]) -> io::Result<()> {
    let lines: Vec<String> = users.iter().map(|u| format!(
        "{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}", u.id, enc(&u.name), u.admin as u8, u.hidden as u8, u.created,
        hex(&u.salt), hex(&u.hash), u.iterations)).collect();
    write_atomic(path, &lines.join("\n"))
}

fn load_sessions(path: &Path, users: &[User]) -> HashMap<[u8; 32], Session> {
    let t = now();
    let mut out = HashMap::new();
    for line in fs::read_to_string(path).unwrap_or_default().lines() {
        let f: Vec<&str> = line.split('\t').collect();
        let [k, user, created, used] = f[..] else { continue };
        let Some(Ok(k)) = unhex(k).map(<[u8; 32]>::try_from) else { continue };
        let used: i64 = used.parse().unwrap_or(0);
        if t - used > SESSION_IDLE || !users.iter().any(|u| u.id == user) {
            continue;
        }
        out.insert(k, Session { user: user.to_string(), created: created.parse().unwrap_or(0), used });
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("beamdisc-acct-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        d
    }

    fn ip() -> IpAddr {
        "10.0.0.5".parse().unwrap()
    }

    #[test]
    fn setup_login_sessions() {
        let d = dir("main");
        let a = Accounts::open(&d);
        let code = a.setup_code().expect("a new server asks for setup");
        assert!(d.join("setup-code.txt").exists());
        assert_eq!(a.setup(ip(), "WRONG-CODE", "Admin", "correct horse").unwrap_err(), AuthError::BadSetupCode);
        assert!(matches!(a.setup(ip(), &code.to_lowercase(), "Admin", "short"), Err(AuthError::Invalid(_))));
        let (token, admin) = a.setup(ip(), &code.to_lowercase(), "Admin", "correct horse").unwrap();
        assert!(admin.admin);
        assert!(!a.needs_setup());
        assert!(!d.join("setup-code.txt").exists());
        assert_eq!(a.setup(ip(), &code, "Again", "correct horse").unwrap_err(), AuthError::AlreadySetUp);
        assert_eq!(a.session_user(&token).unwrap().id, admin.id);

        // Salted: the same password gives different hashes.
        let kid = a.create_user("Kid", "correct horse", false, false).unwrap();
        let users = a.users.lock().unwrap().clone();
        assert_ne!(users[0].salt, users[1].salt);
        assert_ne!(users[0].hash, users[1].hash);
        // Nothing in the files is the password or a token.
        let files = fs::read_to_string(d.join("users.txt")).unwrap() + &fs::read_to_string(d.join("sessions.txt")).unwrap();
        assert!(!files.contains("correct horse") && !files.contains(&token));

        assert_eq!(a.login(ip(), "kid", "wrong password").unwrap_err(), AuthError::BadLogin);
        assert_eq!(a.login(ip(), "nobody", "correct horse").unwrap_err(), AuthError::BadLogin);
        let (kt, k) = a.login(ip(), " KID ", "correct horse").unwrap();
        assert_eq!(k.id, kid.id);

        // Survives a restart.
        let a2 = Accounts::open(&d);
        assert!(!a2.needs_setup());
        assert_eq!(a2.session_user(&kt).unwrap().name, "Kid");
        assert!(a2.session_user("00").is_none() && a2.session_user(&"ab".repeat(32)).is_none());

        // A password change ends other sessions; sign-out ends this one.
        a2.update_user(&kid.id, None, Some("another password"), None, None, None).unwrap();
        assert!(a2.session_user(&kt).is_none());
        assert!(a2.login(ip(), "Kid", "another password").is_ok());
        a2.logout(&token);
        assert!(a2.session_user(&token).is_none());

        // The last admin stays.
        assert_eq!(a2.delete_user(&admin.id).unwrap_err(), AuthError::LastAdmin);
        assert_eq!(a2.update_user(&admin.id, None, None, Some(false), None, None).unwrap_err(), AuthError::LastAdmin);
        a2.delete_user(&kid.id).unwrap();
        assert!(a2.login(ip(), "Kid", "another password").is_err());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn resume_positions() {
        let d = dir("resume");
        let a = Accounts::open(&d);
        let code = a.setup_code().unwrap();
        let (_, u) = a.setup(ip(), &code, "Admin", "correct horse").unwrap();
        assert!(Resume::new(1, 50, 40).is_none() && Resume::new(1, 5, 0).is_none() && Resume::new(1000, 5, 9).is_none());
        a.set_resume(&u.id, "abcd", Resume::new(2, 600, 7200)).unwrap();
        assert!(a.set_resume(&u.id, "../x", Resume::new(2, 6, 7)).is_err());
        // Survives a restart.
        let a2 = Accounts::open(&d);
        let r = a2.resume_at(&u.id, "abcd").unwrap();
        assert_eq!((r.title, r.pos, r.dur), (2, 600, 7200));
        // Watched to the end clears it; so does forgetting the disc.
        a2.set_watched(&u.id, "abcd", true).unwrap();
        assert!(a2.resume_at(&u.id, "abcd").is_none());
        // Forgetting a position leaves the mark alone.
        a2.set_resume(&u.id, "abcd", None).unwrap();
        assert!(a2.watched_at(&u.id, "abcd").is_some());
        // Watching it again: a new position takes the mark away, for good.
        a2.set_watched(&u.id, "cafe", true).unwrap();
        a2.set_resume(&u.id, "abcd", Resume::new(2, 300, 7200)).unwrap();
        let a3 = Accounts::open(&d);
        assert!(a3.watched_at(&u.id, "abcd").is_none());
        assert_eq!(a3.resume_at(&u.id, "abcd").unwrap().pos, 300);
        assert!(a3.watched_at(&u.id, "cafe").is_some());
        // The tracks are kept with it, and go with it.
        for (audio, sub) in [(Some(4352), Some(4608)), (Some(128), Some(0)), (None, Some(0)), (Some(7), None)] {
            a2.set_resume(&u.id, "abcd", Resume::new(2, 300, 7200).map(|r| r.with_tracks(audio, sub))).unwrap();
            let r = Accounts::open(&d).resume_at(&u.id, "abcd").unwrap();
            assert_eq!((r.pos, r.audio, r.sub), (300, audio, sub));
        }
        a2.set_watched(&u.id, "abcd", true).unwrap();
        assert!(Accounts::open(&d).resume_at(&u.id, "abcd").is_none());
        a2.set_resume(&u.id, "beef", Resume::new(0, 1, 2)).unwrap();
        a2.forget_discs(&["beef".to_string()]);
        assert!(Accounts::open(&d).resume_at(&u.id, "beef").is_none());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn wrong_passwords_are_throttled() {
        let d = dir("throttle");
        let a = Accounts::open(&d);
        let code = a.setup_code().unwrap();
        a.setup(ip(), &code, "Admin", "correct horse").unwrap();
        for _ in 0..FREE_FAILURES {
            assert_eq!(a.login(ip(), "Admin", "nope nope").unwrap_err(), AuthError::BadLogin);
        }
        // Now even the right password waits.
        assert!(matches!(a.login(ip(), "Admin", "correct horse"), Err(AuthError::Wait(_))));
        // The name is throttled from another address too.
        assert!(matches!(a.login("10.0.0.9".parse().unwrap(), "admin", "correct horse"), Err(AuthError::Wait(_))));
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn names_and_watched() {
        assert!(check_name("Mum").is_ok() && check_name("Zoë O'Neil").is_ok());
        for bad in ["", "   ", "a\tb", "x".repeat(33).as_str(), "<script>", "a  b", "../x"] {
            assert!(check_name(bad).is_err(), "{bad:?}");
        }
        let d = dir("watched");
        let a = Accounts::open(&d);
        let code = a.setup_code().unwrap();
        let (_, u) = a.setup(ip(), &code, "Admin", "correct horse").unwrap();
        assert!(a.set_watched(&u.id, "../../x", true).is_err());
        a.set_watched(&u.id, "d9c843a06a33c737", true).unwrap();
        let a2 = Accounts::open(&d);
        assert!(a2.watched_at(&u.id, "d9c843a06a33c737").is_some());
        a2.set_watched(&u.id, "d9c843a06a33c737", false).unwrap();
        assert!(Accounts::open(&d).watched_at(&u.id, "d9c843a06a33c737").is_none());
        let _ = fs::remove_dir_all(&d);
    }
}
