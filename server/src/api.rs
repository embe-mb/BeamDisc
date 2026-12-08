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
//!   POST /api/v1/libraries                (admin) name, path: add a library
//!   PUT  /api/v1/libraries/{id}           (admin) name and/or path
//!   DELETE /api/v1/libraries/{id}         (admin) stop showing a library
//!   GET  /api/v1/browse[?path=P]          (admin) the folders in P (drives
//!                                         or / without P), to pick a library
//!   GET  /api/v1/discs[?library=N]        all discs (or one library's)
//!   GET  /api/v1/discs/{id}               one disc
//!   GET  /api/v1/discs/{id}/image.iso     the disc image (Range supported)
//!   GET  /api/v1/discs/{id}/structure     titles, lengths, languages, menus
//!   GET  /api/v1/discs/{id}/meta          the film's metadata, watched state
//!   PUT  /api/v1/discs/{id}/meta          (admin) replace the metadata (form
//!                                         body, fields checked in meta.rs)
//!   DELETE /api/v1/discs/{id}/meta        (admin) forget the metadata
//!   PUT  /api/v1/discs/{id}/watched?value=1|0   the signed-in user's own
//!   PUT  /api/v1/discs/{id}/resume?title=&pos=&dur=   where the user
//!                                         stopped (DELETE forgets it)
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
use std::time::{Instant, SystemTime};

use crate::accounts::{Accounts, AuthError, User};
use crate::http::{RangeSource, Request, Response};
use crate::json::{opt_string, string};
use crate::library::{Disc, Library, Source};
use crate::meta::{form_pairs, parse_form, MetaStore};
use crate::vdisc::{DiscKind, VirtualImage};

const VIMAGE_CACHE: usize = 16;

pub struct Api {
    pub lib: Arc<Library>,
    pub accounts: Accounts,
    pub server_name: String,
    pub meta: MetaStore,
    vimages: Mutex<HashMap<String, (Arc<VirtualImage>, Instant)>>,
}

impl Api {
    pub fn new(lib: Arc<Library>, accounts: Accounts, server_name: String, meta: MetaStore) -> Arc<Api> {
        Arc::new(Api { lib, accounts, server_name, meta, vimages: Mutex::new(HashMap::new()) })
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
            (["", "api", "v1", "discs", id, "structure"], true, _) => self.structure(id),
            (["", "api", "v1", "discs", id, "meta"], true, _) => self.meta_get(id, &user),
            (["", "api", "v1", "discs", id, "meta"], false, "PUT") => admin(&|| self.meta_put(id, req, &user)),
            (["", "api", "v1", "discs", id, "meta"], false, "DELETE") => admin(&|| self.meta_clear(id, &user)),
            (["", "api", "v1", "discs", id, "watched"], false, "PUT") => self.watched(id, req, &user),
            (["", "api", "v1", "discs", id, "resume"], false, "PUT") => self.resume(id, req, &user, true),
            (["", "api", "v1", "discs", id, "resume"], false, "DELETE") => self.resume(id, req, &user, false),
            (["", "api", "v1", "scan"], true, _) => self.scan_status(),
            (["", "api", "v1", "scan"], false, "POST") => admin(&|| self.scan_start(req)),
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
        signed_in(self.accounts.login(req.peer, get("name"), get("password")))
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
            Ok(()) => Response::json(200, "{}".into()),
            Err(e) => auth_error(e),
        }
    }

    fn libraries(&self, user: &User) -> Response {
        let cat = self.lib.catalog();
        let items: Vec<String> = cat.roots.iter().enumerate().map(|(i, r)| {
            let n = cat.discs.iter().filter(|d| d.library == i).count();
            let path = if user.admin { format!(",\"path\":{}", string(&r.path.to_string_lossy())) } else { String::new() };
            format!("{{\"id\":{i},\"name\":{}{path},\"discs\":{n}}}", string(&r.name))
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
        roots.push(crate::library::LibraryRoot { name, path });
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
                self.meta.forget(&ids);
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
                                    resume.get(&d.id).map(|r| (r.title, r.pos, r.dur))))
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
                self.accounts.resume_at(&user.id, id).map(|r| (r.title, r.pos, r.dur)))),
            None => Response::error(404, "no such disc"),
        }
    }

    fn disc_json(&self, d: &Disc, watched_at: Option<i64>, resume: Option<(u32, u32, u32)>) -> String {
        // Folders: report the image size once it has been built.
        let size = d.size.or_else(|| {
            self.vimages.lock().unwrap().get(&d.id).map(|(v, _)| v.size())
        });
        format!(
            "{{\"id\":{},\"title\":{},\"library\":{},\"path\":{},\"source\":{},\"kind\":{},\"size\":{},\"added\":{},\"encrypted\":{},\"image\":{},\"meta\":{}}}",
            string(&d.id), string(&d.title), d.library, string(&d.rel_path),
            string(match d.source { Source::Iso => "iso", Source::Folder => "folder" }),
            opt_string(d.kind.map(kind_name)),
            size.map(|s| s.to_string()).unwrap_or_else(|| "null".into()),
            d.added,
            d.encrypted,
            string(&format!("/api/v1/discs/{}/image.iso", d.id)),
            self.meta.get(&d.id).for_user(watched_at, resume).summary_json())
    }

    fn user_meta(&self, id: &str, user: &User) -> String {
        let resume = self.accounts.resume_at(&user.id, id).map(|r| (r.title, r.pos, r.dur));
        self.meta.get(id).for_user(self.accounts.watched_at(&user.id, id), resume).to_json()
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
        match self.meta.set_fields(id, fields) {
            Ok(_) => Response::json(200, self.user_meta(id, user)),
            Err(_) => Response::error(500, "the metadata couldn't be saved"),
        }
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
    /// where the user stopped in a disc.
    fn resume(&self, id: &str, req: &Request, user: &User, set: bool) -> Response {
        if self.lib.catalog().get(id).is_none() {
            return Response::error(404, "no such disc");
        }
        let value = if set {
            let num = |k| query_param(&req.query, k).and_then(|v| v.parse::<u32>().ok());
            match (num("title"), num("pos"), num("dur")) {
                (Some(t), Some(p), Some(d)) => match crate::accounts::Resume::new(t, p, d) {
                    Some(r) => Some(r),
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

    /// What the disc holds: titles, lengths, languages, menus (structure.rs).
    fn structure(&self, id: &str) -> Response {
        let cat = self.lib.catalog();
        let Some(d) = cat.get(id) else { return Response::error(404, "no such disc") };
        match self.lib.structure(&cat, d) {
            Some(json) => Response::json(200, json),
            None => Response::error(404, "the disc's structure can't be read"),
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

    fn scan_start(&self, req: &Request) -> Response {
        let full = req.query_flag("full");
        if self.lib.start_scan(full) {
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

fn known_path(parts: &[&str]) -> bool {
    matches!(parts, ["", "api", "v1", "info" | "libraries" | "discs" | "scan" | "users" | "browse"]
                  | ["", "api", "v1", "libraries", _]
                  | ["", "api", "v1", "auth", "profiles" | "setup" | "login" | "me" | "logout" | "password"]
                  | ["", "api", "v1", "users", _]
                  | ["", "api", "v1", "discs", _]
                  | ["", "api", "v1", "discs", _, "image.iso" | "structure" | "meta" | "watched" | "resume"])
}

pub fn kind_name(k: DiscKind) -> &'static str {
    match k {
        DiscKind::DvdVideo => "dvd-video",
        DiscKind::DvdAudio => "dvd-audio",
        DiscKind::Bluray => "bluray",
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
fn read_exact_at(f: &File, buf: &mut [u8], off: u64) -> io::Result<()> {
    use std::os::unix::fs::FileExt;
    f.read_exact_at(buf, off)
}

#[cfg(windows)]
fn read_exact_at(f: &File, buf: &mut [u8], mut off: u64) -> io::Result<()> {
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
