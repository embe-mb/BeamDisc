//! The HTTP API.
//!
//! Open to anyone (signing in):
//!   GET  /api/v1/info                     server name, version, whether setup is needed
//!   GET  /api/v1/auth/profiles            the profiles to pick from when signing in
//!   POST /api/v1/auth/setup               first admin: code, name, password
//!   POST /api/v1/auth/login               name, password -> {token, user}
//!
//! Everything else needs "Authorization: Bearer <session token>" (mpv:
//! --http-header-fields):
//!   GET  /api/v1/auth/me                  the signed-in user
//!   POST /api/v1/auth/logout              end this session
//!   POST /api/v1/auth/password            current, new: change own password
//!   GET  /api/v1/users                    (admin) every user
//!   POST /api/v1/users                    (admin) name, password, admin, hidden
//!   PUT  /api/v1/users/{id}               (admin) any of those
//!   DELETE /api/v1/users/{id}             (admin)
//!
//!   GET  /api/v1/libraries                libraries, with disc counts (and
//!                                         folders, for admins)
//!   POST /api/v1/libraries                (admin) name, path, kind (movies
//!                                         or tv): add a library
//!   PUT  /api/v1/libraries/{id}           (admin) any of name, path, kind
//!   DELETE /api/v1/libraries/{id}         (admin) stop showing a library
//!   GET  /api/v1/browse[?path=P]          (admin) the folders in P (drives
//!                                         or / without P), to pick a library
//!   GET  /api/v1/discs[?library=N]        all discs (or one library's)
//!   GET  /api/v1/discs/{id}               one disc
//!   GET  /api/v1/discs/{id}/image.iso     the disc image (Range supported)
//!   GET  /api/v1/discs/{id}/title/{n}.evo a title of an HD DVD (hddvd.rs; Range supported)
//!   GET  /api/v1/discs/{id}/title/{n}.txt its chapters
//!   GET  /api/v1/discs/{id}/adv/list.json   the files an HD DVD's menus are made of
//!   GET  /api/v1/discs/{id}/adv/{i}         one of them (Range supported)
//!   GET  /api/v1/discs/{id}/video.mpg     a Video CD's film (vcd.rs; Range supported)
//!   GET  /api/v1/discs/{id}/chapters.txt  and its chapters
//!   GET  /api/v1/discs/{id}/menu.json     its menus, if any, and what they play:
//!   GET  /api/v1/discs/{id}/item/{n}.mpg  a track, entry point or menu picture
//!   GET  /api/v1/discs/{id}/structure     titles, lengths, languages, menus
//!   GET  /api/v1/discs/{id}/meta          the film's metadata, watched state
//!   PUT  /api/v1/discs/{id}/meta          (admin) replace the metadata (form
//!                                         body, fields checked in meta.rs)
//!                                         (?only=artwork: those fields alone)
//!   DELETE /api/v1/discs/{id}/meta        (admin) forget the metadata
//!   PUT  /api/v1/discs/{id}/poster        (admin) the user's own poster: the
//!                                         picture as the body, or ?art=NAME
//!                                         for one already here (art.rs)
//!   DELETE /api/v1/discs/{id}/poster      (admin) back to the database's
//!   PUT, DELETE .../logo, .../disc-art      (admin) the same for the film's logo
//!                                         and the picture of the disc
//!   GET  /api/v1/art/{name}               such a picture
//!   PUT  /api/v1/discs/{id}/watched?value=1|0   the signed-in user's own
//!   PUT  /api/v1/discs/{id}/resume?title=&pos=&dur=&audio=&sub=   where the
//!                                         user stopped, and with which
//!                                         tracks (DELETE forgets it)
//!   GET  /api/v1/convert                  whether this server can convert
//!                                         Blu-rays for slow connections, and
//!                                         the qualities (convert.rs)
//!   POST /api/v1/discs/{id}/convert       title, rate, audio, sub (a form):
//!                                         start converting a film
//!   GET  /api/v1/convert/{id}             it again (and it's still watched)
//!   GET  /api/v1/convert/{id}/film.m3u8   that film, for a player
//!   GET  /api/v1/convert/{id}/{n}.ts      a piece of it
//!   DELETE /api/v1/convert/{id}           stop
//!   GET  /api/v1/scan                     scan status and last scan's numbers
//!   POST /api/v1/scan[?full=1]            (admin) start a scan
//!
//! Discs are addressed by opaque id only: no path from a request ever
//! reaches the filesystem.

use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// "1:02:03" or "2:03".
fn clock(s: u32) -> String {
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

use crate::accounts::{Accounts, AuthError, User};
use crate::convert::{Ask, Converter, Refused, RATES};
use crate::events::{EventLog, Level, PlayStats};
use crate::http::{Body, RangeSource, Request, Response};
use crate::extras::Kind;
use crate::json::{opt_string, string};
use crate::library::{Disc, Library, Source};
use crate::art::ArtStore;
use crate::meta::{form_pairs, parse_form, MetaStore, Own};
use crate::names::NameStore;
use crate::vdisc::{DiscKind, VirtualImage};

const VIMAGE_CACHE: usize = 16;

pub struct Api {
    pub lib: Arc<Library>,
    pub accounts: Accounts,
    pub server_name: String,
    pub meta: MetaStore,
    names: NameStore,
    saves: crate::saves::SaveStore,
    art: ArtStore,
    vimages: Mutex<HashMap<String, (Arc<VirtualImage>, Instant)>>,
    /// Video CDs looked at lately: a player asks for many pieces of one.
    vcds: Mutex<HashMap<String, Arc<crate::vcd::Vcd>>>,
    hddvds: Mutex<HashMap<String, Arc<crate::hddvd::HdDvd>>>,
    /// Who is playing what, as the players report it: (user id, disc id).
    playing: Mutex<HashMap<(String, String), Playing>>,
    /// What happened, for the Dashboard (events.rs).
    pub events: Arc<EventLog>,
    pub plays: PlayStats,
    /// Unix seconds when the server started.
    started: i64,
    /// Events each user's apps have sent this minute: (minute, count).
    reports: Mutex<HashMap<String, (i64, u32)>>,
    convert: Arc<Converter>,
}

/// Events one user's apps may send a minute.
const REPORTS_PER_MINUTE: u32 = 30;

/// A player's last report of where it is in a disc.
struct Playing {
    user: String,
    since: i64,
    pos: u32,
    dur: u32,
    paused: bool,
    seen: Instant,
}

/// A player that hasn't reported for this long has stopped.
const PLAYING_TIMEOUT: Duration = Duration::from_secs(45);
/// At most this many players at once are tracked.
const PLAYING_MAX: usize = 64;

impl Api {
    pub fn new(lib: Arc<Library>, accounts: Accounts, server_name: String, meta: MetaStore, names: NameStore, saves: crate::saves::SaveStore, art: ArtStore,
               events: Arc<EventLog>, plays: PlayStats, convert: Arc<Converter>) -> Arc<Api> {
        Arc::new(Api {
            lib,
            accounts,
            server_name,
            meta,
            names,
            saves,
            art,
            vimages: Mutex::new(HashMap::new()),
            vcds: Mutex::new(HashMap::new()),
            hddvds: Mutex::new(HashMap::new()),
            playing: Mutex::new(HashMap::new()),
            events,
            plays,
            started: unix_now(),
            reports: Mutex::new(HashMap::new()),
            convert,
        })
    }

    pub fn handle(self: &Arc<Self>, req: &Request) -> Response {
        let parts: Vec<&str> = req.path.trim_end_matches('/').split('/').collect();
        let get = req.method == "GET" || req.method == "HEAD";
        let m = req.method.as_str();

        // Open routes: what's needed to sign in.
        match (parts.as_slice(), get, m) {
            (["", "api", "v1", "info"], true, _) => return self.info(),
            (["", "api", "v1", "auth", "profiles"], true, _) => return self.profiles(),
            (["", "api", "v1", "auth", "setup"], false, "POST") => return self.setup(req),
            (["", "api", "v1", "auth", "login"], false, "POST") => return self.login(req),
            _ => {}
        }
        if !known_path(&parts) {
            return Response::error(404, "not found");
        }
        let token = bearer(req);
        let Some(user) = token.and_then(|t| self.accounts.session_user(t)) else {
            let mut r = Response::error(401, "sign in required");
            r.headers.push(("WWW-Authenticate", "Bearer".into()));
            return r;
        };
        let token = token.unwrap_or_default();
        let admin = |f: &dyn Fn() -> Response| if user.admin { f() } else { Response::error(403, "only an admin can do this") };

        match (parts.as_slice(), get, m) {
            (["", "api", "v1", "auth", "me"], true, _) => Response::json(200, user.to_json()),
            (["", "api", "v1", "auth", "logout"], false, "POST") => {
                self.accounts.logout(token);
                Response::json(200, "{}".into())
            }
            (["", "api", "v1", "auth", "password"], false, "POST") => self.own_password(req, &user, token),
            (["", "api", "v1", "users"], true, _) => admin(&|| self.users_list()),
            (["", "api", "v1", "users"], false, "POST") => admin(&|| self.user_create(req)),
            (["", "api", "v1", "users", id], false, "PUT") => admin(&|| self.user_update(id, req, token)),
            (["", "api", "v1", "users", id], false, "DELETE") => admin(&|| self.user_delete(id, &user)),
            (["", "api", "v1", "libraries"], true, _) => self.libraries(&user),
            (["", "api", "v1", "libraries"], false, "POST") => admin(&|| self.library_add(req)),
            (["", "api", "v1", "libraries", id], false, "PUT") => admin(&|| self.library_update(id, req)),
            (["", "api", "v1", "libraries", id], false, "DELETE") => admin(&|| self.library_remove(id)),
            (["", "api", "v1", "browse"], true, _) => admin(&|| browse(req)),
            (["", "api", "v1", "discs"], true, _) => self.discs(req, &user),
            (["", "api", "v1", "discs", id], true, _) => self.disc(id, &user),
            (["", "api", "v1", "discs", id, "image.iso"], true, _) => self.image(req, id),
            (["", "api", "v1", "discs", id, "video.mpg"], true, _) => self.vcd(id, |v| match crate::vcd::Source::new(v) {
                Ok(s) => Response::ranged(req, Arc::new(s), "video/mpeg"),
                Err(_) => Response::error(404, "disc image is not available"),
            }),
            (["", "api", "v1", "discs", id, "item", n], true, _) => self.vcd(id, |v| match n.strip_suffix(".mpg").and_then(|n| n.parse().ok()).and_then(|n| crate::vcd::Source::item(v, n)) {
                Some(s) => Response::ranged(req, Arc::new(s), "video/mpeg"),
                None => Response::error(404, "no such item"),
            }),
            (["", "api", "v1", "discs", id, "title", n], true, _) => self.hddvd(id, |d| match n.split_once('.').and_then(|(n, e)| Some((n.parse().ok()?, e))) {
                Some((n, "evo")) => match crate::hddvd::Source::new(d, n) {
                    Ok(Some(s)) => Response::ranged(req, Arc::new(s), "video/mpeg"),
                    Ok(None) => Response::error(404, "no such title"),
                    Err(_) => Response::error(404, "disc image is not available"),
                },
                Some((n, "txt")) => match d.chapter_file(n) {
                    Some(s) => Response { status: 200, headers: vec![("Content-Type", "text/plain; charset=utf-8".into())], body: Body::Bytes(s.into_bytes()) },
                    None => Response::error(404, "no such title"),
                },
                _ => Response::error(404, "no such title"),
            }),
            (["", "api", "v1", "discs", id, "adv", "list.json"], true, _) => self.hddvd(id, |d| Response::json(200, d.objects_json())),
            (["", "api", "v1", "discs", id, "adv", n], true, _) => self.hddvd(id, |d| match n.parse().ok().map(|i| d.object(i)) {
                Some(Ok(Some(o))) => Response::ranged(req, Arc::new(o), "application/octet-stream"),
                Some(Err(_)) => Response::error(404, "disc image is not available"),
                _ => Response::error(404, "no such file"),
            }),
            (["", "api", "v1", "discs", id, "menu.json"], true, _) => self.vcd(id, |v| match &v.menu {
                Some(m) => Response::json(200, m.clone()),
                None => Response::error(404, "this disc has no menus"),
            }),
            (["", "api", "v1", "discs", id, "chapters.txt"], true, _) => self.vcd(id, |v| Response {
                status: 200, headers: vec![("Content-Type", "text/plain; charset=utf-8".into())], body: Body::Bytes(v.chapter_file().into_bytes()) }),
            (["", "api", "v1", "convert"], true, _) => self.convert_info(),
            (["", "api", "v1", "discs", id, "convert"], false, "POST") => self.convert_start(id, req, &user),
            (["", "api", "v1", "convert", id], true, _) => match self.convert.get(id, &user.id) {
                Some(s) => {
                    s.touch();
                    Response::json(200, s.to_json())
                }
                None => Response::error(404, "no such conversion"),
            },
            (["", "api", "v1", "convert", id, name], true, _) => self.convert_get(id, name, &user, m == "HEAD"),
            (["", "api", "v1", "convert", id], false, "DELETE") => {
                if self.convert.get(id, &user.id).is_some() {
                    self.convert.end(id);
                }
                Response::json(200, "{}".into())
            }
            (["", "api", "v1", "discs", id, "structure"], true, _) => self.structure(id),
            (["", "api", "v1", "discs", id, "meta"], true, _) => self.meta_get(id, &user),
            (["", "api", "v1", "discs", id, "meta"], false, "PUT") => admin(&|| self.meta_put(id, req, &user)),
            (["", "api", "v1", "discs", id, "meta"], false, "DELETE") => admin(&|| self.meta_clear(id, &user)),
            (["", "api", "v1", "discs", id, kind @ ("poster" | "show-poster" | "logo" | "disc-art")], false, "PUT") => admin(&|| self.picture_put(id, own(kind), req, &user)),
            (["", "api", "v1", "discs", id, kind @ ("poster" | "show-poster" | "logo" | "disc-art")], false, "DELETE") => admin(&|| self.set_picture(id, own(kind), None, &user, self.art.lock())),
            (["", "api", "v1", "discs", id, "names"], false, "PUT") => admin(&|| self.names_put(id, req)),
            (["", "api", "v1", "art", name], true, _) => self.art_get(name),
            (["", "api", "v1", "discs", id, "extras"], true, _) => self.extras(id, req, None),
            (["", "api", "v1", "discs", id, "extras", n], true, _) => match n.parse() {
                Ok(n) => self.extras(id, req, Some(n)),
                Err(_) => Response::error(404, "no such file"),
            },
            (["", "api", "v1", "saves"], true, _) => match self.saves.get(&user.id) {
                Ok(b) => Response { status: 200, headers: vec![("Content-Type", "application/octet-stream".into()), ("Cache-Control", "no-store".into())], body: Body::Bytes(b) },
                Err(_) => Response::error(500, "what discs saved can't be read"),
            },
            (["", "api", "v1", "saves"], false, "PUT") => match self.saves.change(&user.id, &req.body) {
                Ok(()) => Response::json(200, "{}".into()),
                Err(crate::saves::Error::Bad) => Response::error(400, "that isn't what a disc saved"),
                Err(crate::saves::Error::Full) => Response::error(507, "this profile's memory for discs is full"),
                Err(crate::saves::Error::Io) => Response::error(500, "what the disc saved couldn't be kept"),
            },
            (["", "api", "v1", "discs", id, "watched"], false, "PUT") => self.watched(id, req, &user),
            (["", "api", "v1", "discs", id, "resume"], false, "PUT") => self.resume(id, req, &user, true),
            (["", "api", "v1", "discs", id, "resume"], false, "DELETE") => self.resume(id, req, &user, false),
            (["", "api", "v1", "scan"], true, _) => self.scan_status(),
            (["", "api", "v1", "activity"], true, _) => self.activity(&user),
            (["", "api", "v1", "discs", id, "playing"], false, "PUT") => self.playing(id, req, &user, true),
            (["", "api", "v1", "discs", id, "playing"], false, "DELETE") => self.playing(id, req, &user, false),
            (["", "api", "v1", "scan"], false, "POST") => admin(&|| self.scan_start(req)),
            (["", "api", "v1", "events"], false, "POST") => self.report(req, &user),
            (["", "api", "v1", "dashboard"], true, _) => admin(&|| self.dashboard()),
            (["", "api", "v1", "logs"], true, _) => admin(&|| self.logs(req)),
            (["", "api", "v1", "server", "restart"], false, "POST") => admin(&|| self.stop_server(&user, true)),
            (["", "api", "v1", "server", "shutdown"], false, "POST") => admin(&|| self.stop_server(&user, false)),
            _ => Response::error(405, "method not allowed"),
        }
    }

    fn info(&self) -> Response {
        Response::json(200, format!(
            "{{\"name\":{},\"server\":\"beamdisc\",\"version\":{},\"api\":2,\"setup\":{}}}",
            string(&self.server_name), string(env!("CARGO_PKG_VERSION")), self.accounts.needs_setup()))
    }

    // ---- accounts ------------------------------------------------------------

    fn profiles(&self) -> Response {
        let items: Vec<String> = self.accounts.users().iter().filter(|u| !u.hidden).map(User::public_json).collect();
        Response::json(200, format!("{{\"profiles\":[{}]}}", items.join(",")))
    }

    fn setup(&self, req: &Request) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        let get = |k: &str| f.get(k).map(String::as_str).unwrap_or("");
        signed_in(self.accounts.setup(req.peer, get("code"), get("name"), get("password")))
    }

    fn login(&self, req: &Request) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        let get = |k: &str| f.get(k).map(String::as_str).unwrap_or("");
        let r = self.accounts.login(req.peer, get("name"), get("password"));
        let name = crate::events::clean(get("name"), 60);
        match &r {
            Ok((_, u)) => self.events.log(Level::Info, "account", &format!("{} signed in from {}", u.name, req.peer), Some(&u.name), None),
            Err(AuthError::BadLogin) => self.events.log(Level::Warning, "account",
                &format!("Wrong name or password for \"{name}\" from {}", req.peer), None, None),
            Err(AuthError::Wait(s)) => self.events.log(Level::Warning, "account",
                &format!("Sign-ins for \"{name}\" from {} paused for {s} s after repeated wrong passwords", req.peer), None, None),
            Err(_) => {}
        }
        signed_in(r)
    }

    fn own_password(&self, req: &Request, user: &User, token: &str) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        let get = |k: &str| f.get(k).map(String::as_str).unwrap_or("");
        match self.accounts.change_own_password(req.peer, user, get("current"), get("new"), token) {
            Ok(()) => Response::json(200, "{}".into()),
            Err(e) => auth_error(e),
        }
    }

    fn users_list(&self) -> Response {
        let items: Vec<String> = self.accounts.users().iter().map(User::to_json).collect();
        Response::json(200, format!("{{\"users\":[{}]}}", items.join(",")))
    }

    fn user_create(&self, req: &Request) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        if let Some(k) = f.keys().find(|k| !matches!(k.as_str(), "name" | "password" | "admin" | "hidden")) {
            return Response::error(400, &format!("unknown field {k}"));
        }
        let get = |k: &str| f.get(k).map(String::as_str).unwrap_or("");
        let flag = |k: &str| matches!(get(k), "1" | "true");
        match self.accounts.create_user(get("name"), get("password"), flag("admin"), flag("hidden")) {
            Ok(u) => Response::json(201, u.to_json()),
            Err(e) => auth_error(e),
        }
    }

    fn user_update(&self, id: &str, req: &Request, token: &str) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        if let Some(k) = f.keys().find(|k| !matches!(k.as_str(), "name" | "password" | "admin" | "hidden")) {
            return Response::error(400, &format!("unknown field {k}"));
        }
        let flag = |k: &str| f.get(k).map(|v| matches!(v.as_str(), "1" | "true"));
        let r = self.accounts.update_user(
            id, f.get("name").map(String::as_str), f.get("password").map(String::as_str),
            flag("admin"), flag("hidden"), Some(token));
        match r {
            Ok(u) => Response::json(200, u.to_json()),
            Err(e) => auth_error(e),
        }
    }

    fn user_delete(&self, id: &str, me: &User) -> Response {
        if id == me.id {
            return Response::error(409, "you can't remove your own account");
        }
        match self.accounts.delete_user(id) {
            Ok(()) => {
                self.saves.forget(id);
                Response::json(200, "{}".into())
            }
            Err(e) => auth_error(e),
        }
    }

    fn libraries(&self, user: &User) -> Response {
        let cat = self.lib.catalog();
        let items: Vec<String> = cat.roots.iter().enumerate().map(|(i, r)| {
            let n = cat.discs.iter().filter(|d| d.library == i).count();
            let path = if user.admin { format!(",\"path\":{}", string(&r.path.to_string_lossy())) } else { String::new() };
            format!("{{\"id\":{i},\"name\":{}{path},\"kind\":{},\"discs\":{n}}}", string(&r.name), string(r.kind.name()))
        }).collect();
        let s = self.lib.status();
        Response::json(200, format!("{{\"libraries\":[{}],\"scanning\":{}}}", items.join(","), s.scanning || s.probing > 0))
    }

    fn library_add(&self, req: &Request) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        let get = |k: &str| f.get(k).map(|v| v.trim()).unwrap_or("");
        let name = match crate::library::check_library_name(get("name")) {
            Ok(n) => n,
            Err(e) => return Response::error(400, &e),
        };
        // Asked every time: it decides how the folder's layout is read.
        let Some(kind) = crate::sets::LibraryKind::parse(get("kind")) else {
            return Response::error(400, "say whether the library holds movies or TV shows");
        };
        let mut roots = (*self.lib.roots()).clone();
        if roots.len() >= 64 {
            return Response::error(400, "a server has at most 64 libraries");
        }
        if roots.iter().any(|r| r.name.eq_ignore_ascii_case(&name)) {
            return Response::error(400, "there is already a library with that name");
        }
        let path = std::path::PathBuf::from(get("path"));
        if !path.is_absolute() {
            return Response::error(400, "choose a folder on the server");
        }
        if let Err(e) = crate::library::check_library_folder(&path, &roots) {
            return Response::error(400, &e);
        }
        roots.push(crate::library::LibraryRoot { name, path, kind });
        self.set_roots(roots)
    }

    fn library_update(&self, id: &str, req: &Request) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        let mut roots = (*self.lib.roots()).clone();
        let Some(i) = id.parse::<usize>().ok().filter(|i| *i < roots.len()) else {
            return Response::error(404, "no such library");
        };
        if let Some(n) = f.get("name") {
            let n = match crate::library::check_library_name(n) {
                Ok(n) => n,
                Err(e) => return Response::error(400, &e),
            };
            if roots.iter().enumerate().any(|(j, r)| j != i && r.name.eq_ignore_ascii_case(&n)) {
                return Response::error(400, "there is already a library with that name");
            }
            roots[i].name = n;
        }
        if let Some(p) = f.get("path") {
            let path = std::path::PathBuf::from(p.trim());
            let others: Vec<_> = roots.iter().enumerate().filter(|(j, _)| *j != i).map(|(_, r)| r.clone()).collect();
            if !path.is_absolute() {
                return Response::error(400, "choose a folder on the server");
            }
            if let Err(e) = crate::library::check_library_folder(&path, &others) {
                return Response::error(400, &e);
            }
            roots[i].path = path;
        }
        if let Some(k) = f.get("kind") {
            let Some(kind) = crate::sets::LibraryKind::parse(k) else {
                return Response::error(400, "kind is movies or tv");
            };
            roots[i].kind = kind;
        }
        self.set_roots(roots)
    }

    /// Remove a library and everything worked out about its discs (film
    /// information, structures, scan records, watched marks). The folder
    /// and the discs in it are left alone.
    fn library_remove(&self, id: &str) -> Response {
        let Some(i) = id.parse::<usize>().ok().filter(|i| *i < self.lib.roots().len()) else {
            return Response::error(404, "no such library");
        };
        match self.lib.remove_root(i) {
            Ok(ids) => {
                let _lock = self.art.lock();
                let covers: Vec<String> = ids.iter().flat_map(|id| self.meta.get(id).picture_names()).collect();
                self.meta.forget(&ids);
                self.names.forget(&ids);
                self.drop_unused(covers);
                self.accounts.forget_discs(&ids);
                Response::json(200, format!("{{\"forgotten\":{}}}", ids.len()))
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Response::error(404, "no such library"),
            Err(_) => Response::error(500, "the libraries couldn't be saved"),
        }
    }

    fn set_roots(&self, roots: Vec<crate::library::LibraryRoot>) -> Response {
        match self.lib.set_roots(roots) {
            Ok(()) => Response::json(200, "{}".into()),
            Err(_) => Response::error(500, "the libraries couldn't be saved"),
        }
    }

    fn discs(&self, req: &Request, user: &User) -> Response {
        let filter = query_param(&req.query, "library").map(|v| v.parse::<usize>());
        let filter = match filter {
            None => None,
            Some(Ok(n)) => Some(n),
            Some(Err(_)) => return Response::error(400, "library must be a number"),
        };
        let cat = self.lib.catalog();
        let watched = self.accounts.watched_map(&user.id);
        let resume = self.accounts.resume_map(&user.id);
        let items: Vec<String> = cat.discs.iter()
            .filter(|d| filter.map(|f| d.library == f).unwrap_or(true))
            .map(|d| self.disc_json(d, watched.get(&d.id).copied(),
                                    resume.get(&d.id).copied()))
            .collect();
        let mut out = String::with_capacity(items.iter().map(|s| s.len() + 1).sum::<usize>() + 32);
        out.push_str("{\"discs\":[");
        out.push_str(&items.join(","));
        out.push_str("]}");
        Response::json(200, out)
    }

    fn disc(&self, id: &str, user: &User) -> Response {
        let cat = self.lib.catalog();
        match cat.get(id) {
            Some(d) => Response::json(200, self.disc_json(d, self.accounts.watched_at(&user.id, id),
                self.accounts.resume_at(&user.id, id))),
            None => Response::error(404, "no such disc"),
        }
    }

    fn disc_json(&self, d: &Disc, watched_at: Option<i64>, resume: Option<crate::accounts::Resume>) -> String {
        // Folders: report the image size once it has been built.
        let size = d.size.or_else(|| {
            self.vimages.lock().unwrap().get(&d.id).map(|(v, _)| v.size())
        });
        format!(
            "{{\"id\":{},\"title\":{},\"library\":{},\"path\":{},\"source\":{},\"kind\":{},\"size\":{},\"added\":{},\"encrypted\":{},\"uhd\":{},\"image\":{},\"set\":{},\"meta\":{}}}",
            string(&d.id), string(&d.title), d.library, string(&d.rel_path),
            string(match d.source { Source::Iso => "iso", Source::Folder => "folder" }),
            opt_string(d.kind.map(kind_name)),
            size.map(|s| s.to_string()).unwrap_or_else(|| "null".into()),
            d.added,
            d.encrypted,
            self.lib.is_uhd(&d.id),
            string(&format!("/api/v1/discs/{}/{}", d.id, if d.kind == Some(DiscKind::VideoCd) { "video.mpg" } else { "image.iso" })),
            set_json(d.set.as_ref()),
            self.meta.get(&d.id).for_user(watched_at, resume).with_local(&self.lib.local_art(), &d.id).summary_json())
    }

    /// What people know the disc as: the film's title if known, else its
    /// folder's name, and which disc of a set it is.
    fn shown_title(&self, d: &Disc) -> String {
        let meta = self.meta.get(&d.id);
        let mut s = meta.get("title").unwrap_or(d.set.as_ref().map_or(&d.title, |s| &s.name)).to_string();
        if let Some(set) = &d.set {
            match set.season {
                Some(0) => s += ", Specials",
                Some(n) => s += &format!(", Season {n}"),
                None => {}
            }
            if let Some(n) = set.disc {
                s += &format!(", Disc {n}");
            }
        }
        s
    }

    fn user_meta(&self, id: &str, user: &User) -> String {
        let resume = self.accounts.resume_at(&user.id, id);
        self.meta.get(id).for_user(self.accounts.watched_at(&user.id, id), resume).with_local(&self.lib.local_art(), id).to_json()
    }

    fn meta_get(&self, id: &str, user: &User) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        Response::json(200, self.user_meta(id, user))
    }

    fn meta_put(&self, id: &str, req: &Request, user: &User) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let fields = match parse_form(&req.body) {
            Ok(f) => f,
            Err(e) => return Response::error(400, &e.to_string()),
        };
        // Only the artwork: what else is known stays, whoever changed it.
        if query_param(&req.query, "only") == Some("artwork") {
            if fields.keys().any(|k| !crate::meta::ARTWORK.contains(k)) {
                return Response::error(400, "only artwork can be sent this way");
            }
            return match self.meta.set_artwork(id, fields) {
                Ok(_) => Response::json(200, self.user_meta(id, user)),
                Err(_) => Response::error(500, "the metadata couldn't be saved"),
            };
        }
        let title = self.lib.catalog().get(id).map(|d| d.title.clone()).unwrap_or_default();
        let was = self.meta.get(id);
        match self.meta.set_fields(id, fields) {
            Ok(m) => {
                let film = |m: &crate::meta::Meta| match (m.get("title"), m.get("year")) {
                    (Some(t), Some(y)) => format!("{t} ({y})"),
                    (Some(t), None) => t.to_string(),
                    _ => String::new(),
                };
                if m.get("tried").is_some() && m.get("source").is_none() {
                    if was.get("tried").is_none() {
                        self.events.log(Level::Warning, "lookup",
                            &format!("No film information found for \"{title}\": use Identify on its page"), Some(&user.name), Some(id));
                    }
                } else if m.get("edited") == Some("1") {
                    self.events.log(Level::Info, "lookup", &format!("Film information for \"{title}\" edited"), Some(&user.name), Some(id));
                } else if film(&m) != film(&was) && !film(&m).is_empty() {
                    self.events.log(Level::Success, "lookup", &format!("\"{title}\" matched to {}", film(&m)), Some(&user.name), Some(id));
                }
                Response::json(200, self.user_meta(id, user))
            }
            Err(_) => Response::error(500, "the metadata couldn't be saved"),
        }
    }

    /// Replace the user's own names for what's on the disc (?of=own), or
    /// those an online database gave (?of=found&listed=0 or 1).
    fn names_put(&self, id: &str, req: &Request) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let set = match query_param(&req.query, "of") {
            Some("own") => crate::names::Set::Own,
            Some("found") => crate::names::Set::Found,
            _ => return Response::error(400, "of must be own or found"),
        };
        let Some(names) = crate::names::parse(&req.body) else {
            return Response::error(400, "one of the names is too long or has characters that can't be used");
        };
        match self.names.set(id, set, names, query_param(&req.query, "listed") == Some("1")) {
            Ok(n) => Response::json(200, n.to_json()),
            Err(_) => Response::error(500, "the names couldn't be saved"),
        }
    }

    fn picture_put(&self, id: &str, which: Own, req: &Request, user: &User) -> Response {
        // Held until the disc points to the picture (see ArtStore::lock);
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let lock = self.art.lock();
        let name = if req.body.is_empty() {
            match query_param(&req.query, "art").filter(|n| self.art.has(n)) {
                Some(n) => n.to_string(),
                None => return Response::error(400, "no picture was sent"),
            }
        } else {
            match self.art.save(&req.body) {
                Ok(Some(n)) => n,
                Ok(None) => return Response::error(400, "that isn't a JPEG, PNG, WebP, GIF or BMP picture"),
                Err(_) => return Response::error(500, "the picture couldn't be saved"),
            }
        };
        self.set_picture(id, which, Some(name), user, lock)
    }

    fn set_picture(&self, id: &str, which: Own, name: Option<String>, user: &User, _lock: std::sync::MutexGuard<'_, ()>) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let was = self.meta.get(id).own(which).clone();
        let saved = self.meta.set_own(id, which, name.clone());
        // Whichever of the two is no longer used, also when saving failed.
        self.drop_unused(was.into_iter().chain(name));
        match saved {
            Ok(_) => Response::json(200, self.user_meta(id, user)),
            Err(_) => Response::error(500, "the picture couldn't be saved"),
        }
    }

    fn drop_unused(&self, names: impl IntoIterator<Item = String>) {
        for n in names {
            if !self.meta.picture_used(&n) {
                self.art.delete(&n);
            }
        }
    }

    fn art_get(&self, name: &str) -> Response {
        let Some(data) = self.art.read(name).or_else(|| self.lib.local_art().read(name)) else {
            return Response::error(404, "no such picture");
        };
        Response {
            status: 200,
            headers: vec![
                ("Content-Type", crate::art::content_type(name).to_string()),
                // The name changes with the contents.
                ("Cache-Control", "private, max-age=31536000, immutable".to_string()),
            ],
            body: crate::http::Body::Bytes(data),
        }
    }

    /// Only an admin sending a picture may send more than a small form.
    fn body_limit(&self, req: &Request) -> usize {
        let parts: Vec<&str> = req.path.trim_end_matches('/').split('/').collect();
        let picture = req.method == "PUT" && matches!(parts.as_slice(), ["", "api", "v1", "discs", _, "poster" | "show-poster" | "logo" | "disc-art"]);
        let admin = || bearer(req).and_then(|t| self.accounts.session_user(t)).is_some_and(|u| u.admin);
        let names = req.method == "PUT" && matches!(parts.as_slice(), ["", "api", "v1", "discs", _, "names"]);
        // What discs save is each profile's own.
        if req.method == "PUT" && matches!(parts.as_slice(), ["", "api", "v1", "saves"]) && bearer(req).and_then(|t| self.accounts.session_user(t)).is_some() {
            return crate::saves::MAX_BODY;
        }
        if picture && admin() { crate::art::MAX_ART } else if names && admin() { crate::names::MAX_BODY } else { crate::meta::MAX_BODY }
    }

    fn meta_clear(&self, id: &str, user: &User) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        match self.meta.clear(id) {
            Ok(_) => Response::json(200, self.user_meta(id, user)),
            Err(_) => Response::error(500, "the metadata couldn't be saved"),
        }
    }

    fn watched(&self, id: &str, req: &Request, user: &User) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let value = match query_param(&req.query, "value") {
            Some("1") | Some("true") => true,
            Some("0") | Some("false") => false,
            _ => return Response::error(400, "value must be 1 or 0"),
        };
        match self.accounts.set_watched(&user.id, id, value) {
            Ok(_) => Response::json(200, self.user_meta(id, user)),
            Err(_) => Response::error(500, "the watched state couldn't be saved"),
        }
    }

    /// Remember (PUT ?title=&pos=&dur=, whole seconds) or forget (DELETE)
    /// where the user stopped in a disc. &audio= and &sub=: the streams they
    /// had on (0: subtitles off).
    fn resume(&self, id: &str, req: &Request, user: &User, set: bool) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let value = if set {
            let num = |k| query_param(&req.query, k).and_then(|v| v.parse::<u32>().ok());
            match (num("title"), num("pos"), num("dur")) {
                (Some(t), Some(p), Some(d)) => match crate::accounts::Resume::new(t, p, d) {
                    Some(r) => {
                        let id = |k| query_param(&req.query, k).and_then(|v| v.parse::<u16>().ok());
                        Some(r.with_tracks(id("audio"), id("sub")))
                    }
                    None => return Response::error(400, "title, pos or dur out of range"),
                },
                _ => return Response::error(400, "title, pos and dur must be whole numbers"),
            }
        } else {
            None
        };
        match self.accounts.set_resume(&user.id, id, value) {
            Ok(()) => Response::json(200, self.user_meta(id, user)),
            Err(_) => Response::error(500, "the position couldn't be saved"),
        }
    }

    fn image(self: &Arc<Self>, req: &Request, id: &str) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id) else { return Response::error(404, "no such disc") };
        let path = cat.path(d);
        let src: Arc<dyn RangeSource> = match d.source {
            Source::Iso => match IsoFile::open(&path) {
                Ok(f) => Arc::new(f),
                Err(_) => return Response::error(404, "disc image is not available"),
            },
            Source::Folder => match self.virtual_image(&d.id, &path) {
                Ok(v) => Arc::new(VSource { img: v, id: d.id.clone(), api: Arc::downgrade(self) }),
                Err(e) => return Response::error(409, &format!("disc folder can't be served: {e}")),
            },
        };
        Response::ranged(req, src, "application/octet-stream")
    }

    /// Answer with something of a Video CD.
    fn vcd(&self, id: &str, answer: impl FnOnce(Arc<crate::vcd::Vcd>) -> Response) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id).filter(|d| d.kind == Some(DiscKind::VideoCd)) else {
            return Response::error(404, "no such Video CD");
        };
        let known = self.vcds.lock().unwrap().get(id).cloned();
        if let Some(v) = known.filter(|v| v.unchanged()) {
            return answer(v);
        }
        let Ok(v) = crate::vcd::Vcd::open(&cat.path(d)) else {
            return Response::error(404, "disc image is not available");
        };
        let v = Arc::new(v);
        let mut all = self.vcds.lock().unwrap();
        if all.len() >= VIMAGE_CACHE {
            all.clear();
        }
        all.insert(id.to_string(), v.clone());
        drop(all);
        answer(v)
    }

    /// Answer with something of an HD DVD.
    fn hddvd(&self, id: &str, answer: impl FnOnce(Arc<crate::hddvd::HdDvd>) -> Response) -> Response {
        self.hddvd_of(id).map_or_else(|| Response::error(404, "no such HD DVD, or it's not available"), answer)
    }

    fn hddvd_of(&self, id: &str) -> Option<Arc<crate::hddvd::HdDvd>> {
        let cat = self.lib.catalog();
        let d = cat.get(id).filter(|d| d.kind == Some(DiscKind::HdDvd))?;
        let known = self.hddvds.lock().unwrap().get(id).cloned();
        if let Some(v) = known.filter(|v| v.unchanged()) {
            return Some(v);
        }
        let v = crate::hddvd::HdDvd::open(&cat.path(d), d.source == Source::Iso).ok()?;
        let v = Arc::new(v);
        let mut all = self.hddvds.lock().unwrap();
        if all.len() >= VIMAGE_CACHE {
            all.clear();
        }
        all.insert(id.to_string(), v.clone());
        Some(v)
    }

    // ---- converting (convert.rs) -----------------------------------------------

    fn convert_info(&self) -> Response {
        let can = self.convert.can();
        let rates: Vec<String> = RATES.iter().map(|r| r.to_string()).collect();
        Response::json(200, format!("{{\"hd\":{},\"uhd\":{},\"hddvd\":{},\"rates\":[{}]}}", can.hd, can.uhd, can.hd, rates.join(",")))
    }

    /// Form: title (as in the structure), rate (Mbit/s), audio and sub (their
    /// packet numbers; without: the first sound track, no subtitles).
    fn convert_start(&self, id: &str, req: &Request, user: &User) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id) else { return Response::error(404, "no such disc") };
        if !matches!(d.kind, Some(DiscKind::Bluray | DiscKind::HdDvd)) || d.encrypted {
            return Response::error(409, "only a Blu-ray's or HD DVD's film can be converted");
        }
        let hd = if d.kind == Some(DiscKind::HdDvd) {
            let Some(h) = self.hddvd_of(id) else { return Response::error(404, "disc image is not available") };
            Some(h)
        } else {
            None
        };
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        if let Some(k) = f.keys().find(|k| !matches!(k.as_str(), "title" | "rate" | "audio" | "sub")) {
            return Response::error(400, &format!("unknown field {k}"));
        }
        let num = |k: &str| f.get(k).map(|v| v.parse::<u32>()).transpose();
        let (Ok(Some(title)), Ok(Some(rate)), Ok(audio), Ok(sub)) = (num("title"), num("rate"), num("audio"), num("sub")) else {
            return Response::error(400, "title, rate, audio and sub must be whole numbers");
        };
        let pid = |v: Option<u32>| v.map(|v| u16::try_from(v).unwrap_or(0));
        let ask = Ask { title, rate, audio: pid(audio), sub: pid(sub) };
        match self.convert.open(&user.id, player(req), id, &cat.path(d), d.source == Source::Iso, hd, &ask) {
            Ok(s) => {
                self.events.log(Level::Info, "playback",
                    &format!("Converting \"{}\" to {rate} Mbit/s for {}", self.shown_title(&d), user.name), Some(&user.name), Some(id));
                Response::json(201, s.to_json())
            }
            Err(Refused::Busy) => Response::error(503, "the server is already converting as many films as it can"),
            Err(Refused::Unable) => Response::error(409, "this server can't convert this disc"),
            Err(Refused::Bad(e)) => Response::error(400, e),
        }
    }

    fn convert_get(&self, id: &str, name: &str, user: &User, head: bool) -> Response {
        let Some(s) = self.convert.get(id, &user.id) else { return Response::error(404, "no such conversion") };
        let answer = |kind: &str, body| Response { status: 200, headers: vec![("Content-Type", kind.into()), ("Cache-Control", "no-store".into())], body };
        if name == "film.m3u8" {
            return answer("application/vnd.apple.mpegurl", Body::Bytes(s.playlist().into_bytes()));
        }
        let Some(n) = name.strip_suffix(".ts").filter(|n| n.len() < 7).and_then(|n| n.parse::<usize>().ok()) else {
            return Response::error(404, "not found");
        };
        if head {
            return answer("video/mp2t", Body::Bytes(Vec::new()));
        }
        match s.piece(n) {
            Ok(r) => answer("video/mp2t", Body::Stream(Box::new(r))),
            Err(e) => {
                let e = crate::events::clean(&e, 300);
                eprintln!("beamdisc: converting piece {n}: {e}");
                Response::error(if n < s.pieces() { 500 } else { 404 }, &e)
            }
        }
    }

    /// What the disc holds: titles, lengths, languages, menus (structure.rs).
    fn structure(&self, id: &str) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id) else { return Response::error(404, "no such disc") };
        match self.lib.structure(&cat, d) {
            Some(mut json) => {
                // What the disc says, with the names given to it.
                if json.pop() == Some('}') {
                    json += &format!(",\"names\":{}}}", self.names.get(id).to_json());
                    Response::json(200, json)
                } else {
                    Response::error(500, "the disc's structure can't be read")
                }
            }
            None => Response::error(404, "the disc's structure can't be read"),
        }
    }

    /// The pictures and themes a disc holds for the player's own screens:
    /// the list, or one of them.
    fn extras(&self, id: &str, req: &Request, n: Option<usize>) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id) else { return Response::error(404, "no such disc") };
        let none = || Response::error(404, "no such file");
        let Ok(fs) = crate::discfs::open(&d.abs_path(&cat.roots), d.source == Source::Iso) else { return none() };
        let list = crate::extras::find(&*fs, d.source != Source::Iso).unwrap_or_default();
        let Some(n) = n else { return Response::json(200, crate::extras::to_json(&list)) };
        // What a player opens by itself is sent a part at a time.
        if let Some(e) = list.get(n).filter(|e| matches!(e.kind, Kind::Jacket | Kind::Document | Kind::Video)) {
            return match crate::extras::open(&*fs, &d.abs_path(&cat.roots), e) {
                Ok(Some(o)) => Response::ranged(req, Arc::new(o), if e.kind == Kind::Document { "application/pdf" } else { "application/octet-stream" }),
                _ => none(),
            };
        }
        match list.get(n).map(|e| crate::extras::read(&*fs, e)) {
            Some(Ok(Some(b))) => Response {
                status: 200,
                headers: vec![("Content-Type", crate::extras::content_type(&b).into()), ("Cache-Control", "private, max-age=86400".into())],
                body: Body::Bytes(b),
            },
            _ => none(),
        }
    }

    fn virtual_image(&self, id: &str, path: &Path) -> Result<Arc<VirtualImage>, crate::vdisc::Error> {
        if let Some((v, used)) = self.vimages.lock().unwrap().get_mut(id) {
            *used = Instant::now();
            return Ok(v.clone());
        }
        // Built outside the lock: a large Blu-ray folder takes a moment, and
        // other discs shouldn't wait for it.
        let v = Arc::new(VirtualImage::from_folder(path)?);
        let mut cache = self.vimages.lock().unwrap();
        if cache.len() >= VIMAGE_CACHE {
            if let Some(oldest) = cache.iter().min_by_key(|(_, (_, t))| *t).map(|(k, _)| k.clone()) {
                cache.remove(&oldest);
            }
        }
        cache.insert(id.to_string(), (v.clone(), Instant::now()));
        Ok(v)
    }

    fn forget_image(&self, id: &str) {
        self.vimages.lock().unwrap().remove(id);
    }

    fn scan_status(&self) -> Response {
        let s = self.lib.status();
        let last = match &s.last {
            None => "null".to_string(),
            Some(l) => format!(
                "{{\"full\":{},\"ms\":{},\"dirs_read\":{},\"dirs_cached\":{},\"discs\":{},\"isos_probed\":{},\"skipped\":{}}}",
                l.full, l.duration.as_millis(), l.dirs_read, l.dirs_cached, l.discs, l.isos_to_probe, l.skipped),
        };
        Response::json(200, format!("{{\"scanning\":{},\"probing\":{},\"last\":{last}}}", s.scanning, s.probing))
    }

    /// A player reports where it is (every few seconds), or that it stopped.
    fn playing(&self, id: &str, req: &Request, user: &User, on: bool) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        if on {
            self.convert.playing(&user.id, player(req), id);
        }
        let key = (user.id.clone(), id.to_string());
        let title = self.lib.catalog().get(id).map(|d| self.shown_title(d)).unwrap_or_default();
        let mut p = self.playing.lock().unwrap();
        p.retain(|_, v| v.seen.elapsed() < PLAYING_TIMEOUT);
        if !on {
            if let Some(v) = p.remove(&key) {
                drop(p);
                self.plays.save();
                self.events.log(Level::Info, "playback",
                    &format!("{} stopped \"{title}\" at {}", user.name, clock(v.pos)), Some(&user.name), Some(id));
            }
            return Response::json(200, "{}".into());
        }
        let num = |k| query_param(&req.query, k).and_then(|v| v.parse::<u32>().ok()).unwrap_or(0);
        let (pos, dur) = (num("pos").min(1_000_000), num("dur").min(1_000_000));
        let paused = query_param(&req.query, "paused").as_deref() == Some("1");
        if !p.contains_key(&key) && p.len() >= PLAYING_MAX {
            return Response::error(429, "too many players");
        }
        let since = match p.get(&key) {
            Some(v) => {
                // Time watched since the last report (players report every
                // 10 s; a longer gap counts for at most 30 s).
                if !v.paused {
                    self.plays.watched(id, &user.name, v.seen.elapsed().as_secs().min(30));
                }
                v.since
            }
            None => {
                self.plays.started(id, &user.name);
                self.events.log(Level::Info, "playback", &format!("{} started \"{title}\"", user.name), Some(&user.name), Some(id));
                unix_now()
            }
        };
        p.insert(key, Playing { user: user.name.clone(), since, pos, dur, paused, seen: Instant::now() });
        Response::json(200, "{}".into())
    }

    // ---- dashboard -------------------------------------------------------------

    /// An event from an app: a playback error, a crash. POST form: level
    /// (info, success, warning, error), category (playback, lookup, app),
    /// message, and optionally disc.
    fn report(&self, req: &Request, user: &User) -> Response {
        let Some(f) = form_pairs(&req.body) else { return Response::error(400, "bad form") };
        if let Some(k) = f.keys().find(|k| !matches!(k.as_str(), "level" | "category" | "message" | "disc")) {
            return Response::error(400, &format!("unknown field {k}"));
        }
        let Some(level) = f.get("level").and_then(|l| Level::parse(l)) else {
            return Response::error(400, "level must be info, success, warning or error");
        };
        let category = f.get("category").map(String::as_str).unwrap_or("app");
        if !matches!(category, "playback" | "lookup" | "app") {
            return Response::error(400, "category must be playback, lookup or app");
        }
        let message = crate::events::clean(f.get("message").map(String::as_str).unwrap_or(""), 400);
        if message.is_empty() {
            return Response::error(400, "message is empty");
        }
        let disc = f.get("disc").filter(|d| self.lib.catalog().get(d).is_some());
        {
            let minute = unix_now() / 60;
            let mut r = self.reports.lock().unwrap();
            if r.len() > 1000 {
                r.retain(|_, (m, _)| *m == minute);
            }
            let e = r.entry(user.id.clone()).or_insert((minute, 0));
            if e.0 != minute {
                *e = (minute, 0);
            }
            if e.1 >= REPORTS_PER_MINUTE {
                return Response::error(429, "too many events: try again in a minute");
            }
            e.1 += 1;
        }
        self.events.log(level, category, &message, Some(&user.name), disc.map(String::as_str));
        Response::json(201, "{}".into())
    }

    /// The server's figures for the Dashboard.
    fn dashboard(&self) -> Response {
        let cat = self.lib.catalog();
        let status = self.lib.status();
        let now = unix_now();
        let num = |v: usize| v.to_string();

        // The library.
        let mut dvd = 0;
        let mut bluray = 0;
        let mut vcd = 0;
        let mut hddvd = 0;
        let mut other = 0;
        let mut size = 0u64;
        let mut films = std::collections::HashSet::new();
        let mut shows = std::collections::HashSet::new();
        let mut matched = 0;
        let mut edited = 0;
        let mut unmatched = 0;
        let mut waiting = 0;
        for d in &cat.discs {
            match d.kind {
                Some(DiscKind::DvdVideo) | Some(DiscKind::DvdAudio) => dvd += 1,
                Some(DiscKind::Bluray) => bluray += 1,
                Some(DiscKind::VideoCd) => vcd += 1,
                Some(DiscKind::HdDvd) => hddvd += 1,
                None => other += 1,
            }
            size += d.size.unwrap_or(0);
            match &d.set {
                Some(s) if s.tv => {
                    shows.insert(s.key.clone());
                }
                Some(s) => {
                    films.insert(s.key.clone());
                }
                None => {
                    films.insert(d.id.clone());
                }
            }
            let m = self.meta.get(&d.id);
            if m.get("edited") == Some("1") {
                edited += 1;
            } else if m.get("source").is_some() {
                matched += 1;
            } else if m.get("tried").is_some() {
                unmatched += 1;
            } else {
                waiting += 1;
            }
        }
        let encrypted = cat.discs.iter().filter(|d| d.encrypted).count();
        let libraries: Vec<String> = cat.roots.iter().enumerate().map(|(i, r)| {
            let n = cat.discs.iter().filter(|d| d.library == i).count();
            format!("{{\"name\":{},\"discs\":{n},\"found\":{}}}", string(&r.name), r.path.is_dir())
        }).collect();
        let recent: Vec<String> = {
            let mut v: Vec<&Disc> = cat.discs.iter().collect();
            v.sort_by(|a, b| b.added.cmp(&a.added));
            v.iter().take(8).map(|d| format!("{{\"id\":{},\"title\":{},\"added\":{}}}", string(&d.id), string(&self.shown_title(d)), d.added)).collect()
        };

        // Playing.
        let title_of = |id: &str| cat.get(id).map(|d| self.shown_title(d));
        let tally = |t: crate::events::Tally| format!("\"plays\":{},\"seconds\":{}", t.plays, t.seconds);
        let mut top: Vec<(String, crate::events::Tally)> = self.plays.discs().into_iter().filter(|(id, _)| cat.get(id).is_some()).collect();
        top.sort_by(|a, b| b.1.plays.cmp(&a.1.plays).then(b.1.seconds.cmp(&a.1.seconds)));
        let top: Vec<String> = top.iter().take(10).map(|(id, t)| {
            format!("{{\"id\":{},\"title\":{},{}}}", string(id), string(&title_of(id).unwrap_or_default()), tally(*t))
        }).collect();
        let mut users: Vec<(String, crate::events::Tally)> = self.plays.users();
        users.sort_by(|a, b| b.1.seconds.cmp(&a.1.seconds));
        let users: Vec<String> = users.iter().map(|(u, t)| format!("{{\"name\":{},{}}}", string(u), tally(*t))).collect();
        let days: Vec<String> = (0..30).rev().map(|i| {
            let day = crate::events::day_of(now - i * 86400);
            let t = self.plays.day(&day);
            format!("{{\"day\":{},{}}}", string(&day), tally(t))
        }).collect();
        let now_playing = {
            let mut p = self.playing.lock().unwrap();
            p.retain(|_, v| v.seen.elapsed() < PLAYING_TIMEOUT);
            p.len()
        };
        let (errors, warnings) = self.events.today_counts();
        let accounts = self.accounts.users();
        let last = status.last.as_ref().map(|s| format!(
            "{{\"full\":{},\"ms\":{},\"folders\":{},\"discs\":{}}}",
            s.full, s.duration.as_millis(), s.dirs_read + s.dirs_cached, s.discs)).unwrap_or_else(|| "null".into());

        Response::json(200, format!(
            concat!("{{\"server\":{{\"name\":{},\"version\":{},\"os\":{},\"started\":{},\"now\":{},\"keep_days\":{}}},",
                    "\"today\":{{\"errors\":{},\"warnings\":{}}},",
                    "\"library\":{{\"discs\":{},\"dvd\":{},\"bluray\":{},\"vcd\":{},\"hddvd\":{},\"other\":{},\"films\":{},\"shows\":{},\"encrypted\":{},",
                    "\"bytes\":{},\"libraries\":[{}],\"recent\":[{}],\"scanning\":{},\"last_scan\":{}}},",
                    "\"info\":{{\"matched\":{},\"edited\":{},\"unmatched\":{},\"waiting\":{}}},",
                    "\"users\":{{\"count\":{},\"admins\":{}}},",
                    "\"plays\":{{{},\"playing\":{},\"top\":[{}],\"users\":[{}],\"days\":[{}]}}}}"),
            string(&self.server_name), string(env!("CARGO_PKG_VERSION")), string(std::env::consts::OS), self.started, now,
            crate::events::KEEP_DAYS,
            errors, warnings,
            num(cat.discs.len()), dvd, bluray, vcd, hddvd, other, films.len(), shows.len(), encrypted,
            size, libraries.join(","), recent.join(","), status.scanning || status.probing > 0, last,
            matched, edited, unmatched, waiting,
            accounts.len(), accounts.iter().filter(|u| u.admin).count(),
            tally(self.plays.total()), now_playing, top.join(","), users.join(","), days.join(",")))
    }

    /// A day's log (?day=YYYY-MM-DD, today if left out), newest first, and
    /// the days there are logs for.
    fn logs(&self, req: &Request) -> Response {
        let today = crate::events::day_of(unix_now());
        let day = query_param(&req.query, "day").unwrap_or(&today);
        if !crate::events::is_day(day) {
            return Response::error(400, "day must be YYYY-MM-DD");
        }
        let mut ev = self.events.day(day);
        ev.reverse();
        let items: Vec<String> = ev.iter().map(|e| e.to_json()).collect();
        let days: Vec<String> = self.events.days().iter().map(|d| string(d)).collect();
        Response::json(200, format!("{{\"day\":{},\"events\":[{}],\"days\":[{}]}}", string(day), items.join(","), days.join(",")))
    }

    /// Restart the server (the same program, with the same options) or shut
    /// it down, just after answering.
    fn stop_server(&self, user: &User, restart: bool) -> Response {
        self.stop(Some(&user.name), restart);
        Response::json(202, format!("{{\"restarting\":{restart}}}"))
    }

    /// How many discs are playing right now.
    pub fn now_playing(&self) -> usize {
        let mut p = self.playing.lock().unwrap();
        p.retain(|_, v| v.seen.elapsed() < PLAYING_TIMEOUT);
        p.len()
    }

    /// Restart or stop, half a second from now. `user`: who asked for it in
    /// the Dashboard, or None at the server itself (its icon's menu).
    pub fn stop(&self, user: Option<&str>, restart: bool) {
        self.events.log(Level::Info, "server",
            &format!("{} the server", match (user, restart) {
                (Some(u), true) => format!("{u} restarted"),
                (Some(u), false) => format!("{u} shut down"),
                (None, true) => "Restarted".into(),
                (None, false) => "Shut down".into(),
            }), user, None);
        self.plays.save();
        self.convert.end_all();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(500));
            if restart {
                let started = std::env::current_exe().and_then(|exe| {
                    std::process::Command::new(exe)
                        .args(std::env::args_os().skip(1))
                        .env("BEAMDISC_RESTARTED", "1")
                        .spawn()
                });
                if let Err(e) = started {
                    eprintln!("beamdisc: couldn't restart: {e}");
                    return;
                }
            }
            println!("beamdisc: {}", if restart { "restarting" } else { "shut down" });
            #[cfg(windows)]
            crate::tray::remove();
            std::process::exit(0);
        });
    }

    /// What the server is doing: scanning, reading discs, and who is playing
    /// what (everyone's for an admin, a user's own otherwise). `version`
    /// changes whenever the list of discs does.
    fn activity(&self, user: &User) -> Response {
        let s = self.lib.status();
        let cat = self.lib.catalog();
        let mut p = self.playing.lock().unwrap();
        p.retain(|_, v| v.seen.elapsed() < PLAYING_TIMEOUT);
        let mut rows: Vec<_> = p
            .iter()
            .filter(|((uid, _), _)| user.admin || *uid == user.id)
            .filter_map(|((_, did), v)| cat.get(did).map(|d| (d, v)))
            .collect();
        rows.sort_by_key(|(_, v)| v.since);
        let playing: Vec<String> = rows
            .iter()
            .map(|(d, v)| {
                format!(
                    "{{\"user\":{},\"disc\":{},\"title\":{},\"since\":{},\"pos\":{},\"dur\":{},\"paused\":{}}}",
                    string(&v.user), string(&d.id), string(&self.shown_title(d)), v.since, v.pos, v.dur, v.paused)
            })
            .collect();
        Response::json(200, format!(
            "{{\"version\":{},\"scanning\":{},\"probing\":{},\"structures\":{},\"discs\":{},\"playing\":[{}]}}",
            s.version, s.scanning, s.probing, s.structures_left, cat.discs.len(), playing.join(",")))
    }

    fn scan_start(&self, req: &Request) -> Response {
        let full = req.query_flag("full");
        if self.lib.start_scan(full) {
            // Disc folders are read again as they are now, not as cached.
            if full {
                self.vimages.lock().unwrap().clear();
            }
            Response::json(202, format!("{{\"started\":true,\"full\":{full}}}"))
        } else {
            Response::error(409, "a scan is already running")
        }
    }
}

/// The request handler for http::serve.
pub fn handler(api: Arc<Api>) -> crate::http::Handler {
    Arc::new(move |req| api.handle(req))
}

pub fn body_limit(api: Arc<Api>) -> crate::http::BodyLimit {
    Arc::new(move |req| api.body_limit(req))
}

/// Which running app a request comes from, so that two devices with the same
/// account each get their own conversion. Only ever compared.
fn player(req: &Request) -> &str {
    req.header("X-BeamDisc-Player").filter(|p| p.len() <= 64).unwrap_or("")
}

/// The folders inside a folder on the server, for choosing a library. Only
/// folder names are listed (no files), links are left out, and the listing
/// is capped.
fn browse(req: &Request) -> Response {
    let q = form_pairs(req.query.as_bytes()).unwrap_or_default();
    let path = q.get("path").map(|p| p.trim()).unwrap_or("");
    let mut dirs: Vec<String> = Vec::new();
    if path.is_empty() {
        #[cfg(windows)]
        for letter in b'C'..=b'Z' {
            let d = format!("{}:\\", letter as char);
            if std::path::Path::new(&d).is_dir() {
                dirs.push(d);
            }
        }
        #[cfg(not(windows))]
        dirs.push("/".into());
        let items: Vec<String> = dirs.iter().map(|d| string(d)).collect();
        return Response::json(200, format!("{{\"path\":null,\"parent\":null,\"dirs\":[{}],\"roots\":true}}", items.join(",")));
    }
    let p = std::path::Path::new(path);
    if !p.is_absolute() {
        return Response::error(400, "not a full path");
    }
    let rd = match std::fs::read_dir(p) {
        Ok(rd) => rd,
        Err(_) => return Response::error(404, "that folder can't be opened"),
    };
    for e in rd.flatten().take(5000) {
        let Ok(ft) = e.file_type() else { continue };
        if !ft.is_dir() || ft.is_symlink() {
            continue;
        }
        let Some(name) = e.file_name().to_str().map(str::to_string) else { continue };
        if name.starts_with('.') || name.starts_with('$') || name.eq_ignore_ascii_case("System Volume Information") {
            continue;
        }
        dirs.push(name);
    }
    dirs.sort_by_key(|d| d.to_lowercase());
    // "" when the parent is the list of drives.
    let parent = p.parent().map(|pp| pp.to_string_lossy().into_owned());
    let items: Vec<String> = dirs.iter().map(|d| string(d)).collect();
    Response::json(200, format!(
        "{{\"path\":{},\"parent\":{},\"dirs\":[{}],\"roots\":false}}",
        string(&p.to_string_lossy()),
        parent.map(|x| string(&x)).unwrap_or_else(|| "\"\"".into()),
        items.join(",")))
}

fn bearer(req: &Request) -> Option<&str> {
    req.header("Authorization").and_then(|v| v.strip_prefix("Bearer ")).map(str::trim).filter(|t| !t.is_empty())
}

/// The answer to signing in or setting up: a session token and who it is.
fn signed_in(r: Result<(String, User), AuthError>) -> Response {
    match r {
        Ok((token, user)) => {
            let mut resp = Response::json(200, format!("{{\"token\":{},\"user\":{}}}", string(&token), user.to_json()));
            resp.headers.push(("Cache-Control", "no-store".into()));
            resp
        }
        Err(e) => auth_error(e),
    }
}

fn auth_error(e: AuthError) -> Response {
    let code = match e {
        AuthError::BadLogin => 401,
        AuthError::Wait(_) => 429,
        AuthError::BadSetupCode => 403,
        AuthError::AlreadySetUp | AuthError::LastAdmin => 409,
        AuthError::Invalid(_) => 400,
        AuthError::NotFound => 404,
        AuthError::Io => 500,
    };
    let mut r = Response::error(code, &e.to_string());
    if let AuthError::Wait(s) = e {
        r.headers.push(("Retry-After", s.to_string()));
    }
    r
}

/// The picture a request's path names.
fn own(kind: &str) -> Own {
    match kind {
        "show-poster" => Own::ShowPoster,
        "logo" => Own::Logo,
        "disc-art" => Own::DiscArt,
        _ => Own::Poster,
    }
}

fn known_path(parts: &[&str]) -> bool {
    matches!(parts, ["", "api", "v1", "info" | "libraries" | "discs" | "convert" | "scan" | "activity" | "users" | "browse"
                                     | "events" | "dashboard" | "logs" | "saves"]
                  | ["", "api", "v1", "server", "restart" | "shutdown"]
                  | ["", "api", "v1", "libraries", _]
                  | ["", "api", "v1", "convert", _]
                  | ["", "api", "v1", "convert", _, _]
                  | ["", "api", "v1", "auth", "profiles" | "setup" | "login" | "me" | "logout" | "password"]
                  | ["", "api", "v1", "users", _]
                  | ["", "api", "v1", "discs", _]
                  | ["", "api", "v1", "discs", _, "image.iso" | "video.mpg" | "chapters.txt" | "menu.json" | "convert" | "structure" | "meta" | "names" | "poster" | "show-poster" | "logo" | "disc-art" | "watched" | "resume" | "playing" | "extras"]
                  | ["", "api", "v1", "discs", _, "item" | "title" | "adv" | "extras", _]
                  | ["", "api", "v1", "art", _])
}


/// The title a disc belongs to and its place in it (sets.rs), or null.
fn set_json(s: Option<&crate::sets::SetInfo>) -> String {
    let Some(s) = s else { return "null".into() };
    let num = |n: Option<u16>| n.map(|n| n.to_string()).unwrap_or_else(|| "null".into());
    format!("{{\"key\":{},\"name\":{},\"tv\":{},\"season\":{},\"disc\":{},\"label\":{},\"next\":{}}}",
            string(&s.key), string(&s.name), s.tv, num(s.season), num(s.disc), string(&s.label),
            opt_string(s.next.as_deref()))
}
pub fn kind_name(k: DiscKind) -> &'static str {
    match k {
        DiscKind::DvdVideo => "dvd-video",
        DiscKind::DvdAudio => "dvd-audio",
        DiscKind::Bluray => "bluray",
        DiscKind::VideoCd => "vcd",
        DiscKind::HdDvd => "hddvd",
    }
}

fn query_param<'a>(q: &'a str, name: &str) -> Option<&'a str> {
    q.split('&').find_map(|kv| kv.split_once('=').filter(|(k, _)| *k == name).map(|(_, v)| v))
}

/// An .iso file on disk. Size and mtime are fixed when it's opened: if the
/// file changes during the response, the read fails and the connection is
/// closed rather than sending a mix of old and new data.
struct IsoFile {
    f: File,
    size: u64,
    mtime: Option<SystemTime>,
}

impl IsoFile {
    fn open(path: &Path) -> io::Result<IsoFile> {
        let m = std::fs::symlink_metadata(path)?;
        if !m.is_file() || m.file_type().is_symlink() {
            return Err(io::ErrorKind::NotFound.into());
        }
        let f = File::open(path)?;
        let m = f.metadata()?;
        Ok(IsoFile { size: m.len(), mtime: m.modified().ok(), f })
    }
}

impl RangeSource for IsoFile {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        let m = self.f.metadata()?;
        if m.len() != self.size || m.modified().ok() != self.mtime {
            return Err(io::Error::other("disc image changed while being served"));
        }
        read_exact_at(&self.f, buf, offset)
    }
}

struct VSource {
    img: Arc<VirtualImage>,
    id: String,
    api: std::sync::Weak<Api>,
}

impl RangeSource for VSource {
    fn size(&self) -> u64 {
        self.img.size()
    }

    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        let n = self.img.read_at(offset, buf)?;
        if n != buf.len() {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        Ok(())
    }

    // A file in the folder changed: drop the cached image so the next
    // request rebuilds it from the folder as it is now.
    fn on_error(&self) {
        if let Some(api) = self.api.upgrade() {
            api.forget_image(&self.id);
        }
    }
}

#[cfg(unix)]
pub(crate) fn read_exact_at(f: &File, buf: &mut [u8], off: u64) -> io::Result<()> {
    use std::os::unix::fs::FileExt;
    f.read_exact_at(buf, off)
}

#[cfg(windows)]
pub(crate) fn read_exact_at(f: &File, buf: &mut [u8], mut off: u64) -> io::Result<()> {
    use std::os::windows::fs::FileExt;
    let mut done = 0;
    while done < buf.len() {
        let n = f.seek_read(&mut buf[done..], off)?;
        if n == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        done += n;
        off += n as u64;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn query() {
        assert_eq!(query_param("a=1&library=2", "library"), Some("2"));
        assert_eq!(query_param("libraryx=2", "library"), None);
    }
}
