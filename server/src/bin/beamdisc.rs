//! BeamDisc server.
//!
//!   beamdisc [--library "Movies=D:\Discs" --library "tv:Shows=D:\Shows" ...]
//!            Libraries are managed in the app (admins); --library only sets
//!            the first ones, when the server has none saved yet.
//!              [--port 18080] [--bind 0.0.0.0] [--data DIR]
//!              [--rescan-minutes 15] [--threads N] [--name NAME]
//!              [--no-tray]     Windows: no icon by the clock
//!              [--at-startup]  Windows: started with Windows, so don't point
//!                              out the icon (its menu sets this up)
//!   beamdisc --library ... --bench        time a full and a quick scan, then exit
//!   beamdisc --library ... --bench-quick  time one quick scan (uses the saved index)

// Windows: no window of its own, just an icon by the clock (tray.rs).
#![cfg_attr(windows, windows_subsystem = "windows")]

use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::time::Duration;

use beamdisc::api::Api;
use beamdisc::library::{Library, LibraryRoot, ScanStats};

struct Config {
    libraries: Vec<LibraryRoot>,
    bind: IpAddr,
    port: u16,
    data: PathBuf,
    rescan: Option<Duration>,
    threads: usize,
    name: String,
    bench: bool,
    bench_quick: bool,
    #[cfg_attr(not(windows), allow(dead_code))]
    tray: bool,
    #[cfg_attr(not(windows), allow(dead_code))]
    at_startup: bool,
}

fn usage(msg: &str) -> ! {
    eprintln!("beamdisc: {msg}");
    eprintln!("usage: beamdisc --library [tv:]NAME=PATH [--library ...] [--port 18080] [--bind 0.0.0.0]");
    eprintln!("                  [--data DIR] [--rescan-minutes 15] [--threads N]");
    eprintln!("                  [--name NAME] [--bench] [--no-tray]");
    tell(msg);
    std::process::exit(2);
}

/// Why the server didn't start, where someone who double-clicked it sees it.
/// Not with --no-tray, where nobody may be there to close the box.
fn tell(_msg: &str) {
    #[cfg(windows)]
    if !std::env::args().any(|a| a == "--no-tray") {
        beamdisc::tray::error_box(&format!("The server couldn't start.\n\n{_msg}"));
    }
}

fn parse_args() -> Config {
    let mut c = Config {
        libraries: Vec::new(),
        bind: "0.0.0.0".parse().unwrap(),
        port: 18080,
        data: PathBuf::from("beamdisc-data"),
        rescan: Some(Duration::from_secs(15 * 60)),
        threads: std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4).clamp(2, 16),
        name: "BeamDisc".into(),
        bench: false,
        bench_quick: false,
        tray: true,
        at_startup: false,
    };
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        let mut val = || args.next().unwrap_or_else(|| usage(&format!("{a} needs a value")));
        match a.as_str() {
            "--library" => {
                let v = val();
                let (name, path) = v.split_once('=').unwrap_or_else(|| usage("--library takes [tv:]NAME=PATH"));
                // "tv:Shows=D:\Shows" for a TV library; movies otherwise.
                let (kind, name) = match name.split_once(':') {
                    Some((k, n)) => (beamdisc::sets::LibraryKind::parse(k)
                        .unwrap_or_else(|| usage("--library kind is movies: or tv:")), n),
                    None => (beamdisc::sets::LibraryKind::Movies, name),
                };
                let path = PathBuf::from(path);
                if let Err(e) = beamdisc::library::check_library_folder(&path, &c.libraries) {
                    usage(&e);
                }
                c.libraries.push(LibraryRoot { name: name.to_string(), path, kind });
            }
            "--port" => c.port = val().parse().unwrap_or_else(|_| usage("bad --port")),
            "--bind" => c.bind = val().parse().unwrap_or_else(|_| usage("bad --bind address")),
            "--data" => c.data = PathBuf::from(val()),
            "--token" => usage("--token is gone: the server now has user accounts (see the setup code it prints)"),
            "--rescan-minutes" => {
                let m: u64 = val().parse().unwrap_or_else(|_| usage("bad --rescan-minutes"));
                c.rescan = (m > 0).then(|| Duration::from_secs(m * 60));
            }
            "--threads" => c.threads = val().parse::<usize>().unwrap_or_else(|_| usage("bad --threads")).clamp(1, 64),
            "--name" => c.name = val(),
            "--bench" => c.bench = true,
            "--bench-quick" => c.bench_quick = true,
            "--no-tray" => c.tray = false,
            "--at-startup" => c.at_startup = true,
            _ => usage(&format!("unknown option {a}")),
        }
    }
    if (c.bench || c.bench_quick) && c.libraries.is_empty() {
        usage("--bench needs --library");
    }
    c
}

fn print_stats(label: &str, s: &ScanStats) {
    println!("{label}: {} discs in {:.1} ms ({} folders read, {} unchanged folders skipped, {} new .iso files to identify)",
             s.discs, s.duration.as_secs_f64() * 1000.0, s.dirs_read, s.dirs_cached, s.isos_to_probe);
}

fn main() {
    #[cfg(windows)]
    beamdisc::tray::use_terminal();
    let c = parse_args();
    if let Err(e) = std::fs::create_dir_all(&c.data) {
        usage(&format!("can't create data folder {}: {e}", c.data.display()));
    }
    let lib = Library::new(c.libraries.clone(), &c.data, c.threads);
    let events = std::sync::Arc::new(beamdisc::events::EventLog::open(&c.data));

    if c.bench_quick {
        print_stats("quick scan", &lib.run_scan(false));
        println!("discs now: {}", lib.catalog().discs.len());
        return;
    }
    if c.bench {
        // Full scan, including identifying every .iso.
        let t = std::time::Instant::now();
        let s = lib.run_scan(true);
        print_stats("full scan  ", &s);
        println!("             + identifying .iso files: {:.1} ms total", t.elapsed().as_secs_f64() * 1000.0);
        for i in 1..=3 {
            print_stats(&format!("quick scan {i}"), &lib.run_scan(false));
        }
        let cat = lib.catalog();
        let mut kinds = std::collections::BTreeMap::new();
        for d in &cat.discs {
            *kinds.entry(d.kind.map(beamdisc::api::kind_name).unwrap_or("unknown")).or_insert(0) += 1;
        }
        println!("kinds: {kinds:?}");
        return;
    }

    let n = lib.catalog().discs.len();
    let libs = lib.roots().len();
    if libs == 0 {
        println!("no libraries yet: an admin adds them in BeamDisc (Settings > Libraries)");
    } else {
        println!("{libs} library folder(s); {n} discs from the last scan");
    }
    let accounts = beamdisc::accounts::Accounts::open(&c.data);
    if let Some(code) = accounts.setup_code() {
        println!();
        println!("  No admin account yet. To set this server up, open BeamDisc, connect");
        println!("  to it and enter this setup code (also in {}):", c.data.join("setup-code.txt").display());
        println!();
        println!("      {code}");
        println!();
    } else {
        println!("{} user account(s)", accounts.users().len());
    }
    events.info("server", &format!("BeamDisc {} started: {} discs in {libs} libraries", env!("CARGO_PKG_VERSION"), n));
    lib.set_events(events.clone());
    lib.start_scan(false);
    if let Some(every) = c.rescan {
        let lib = lib.clone();
        std::thread::spawn(move || loop {
            std::thread::sleep(every);
            lib.start_scan(false);
        });
    }

    let meta = beamdisc::meta::MetaStore::open(&c.data.join("meta"));
    let names = beamdisc::names::NameStore::open(&c.data.join("names"));
    let saves = beamdisc::saves::SaveStore::open(&c.data.join("saves"));
    let art = beamdisc::art::ArtStore::open(&c.data.join("art"));
    let plays = beamdisc::events::PlayStats::open(&c.data);
    let api = Api::new(lib, accounts, c.name, meta, names, saves, art, events.clone(), plays,
                       beamdisc::convert::Converter::new(&c.data));
    let addr = SocketAddr::new(c.bind, c.port);
    println!("listening on http://{addr}/api/v1/");
    // After a restart from the Dashboard the old server may still be letting
    // go of the port for a moment.
    let restarted = std::env::var_os("BEAMDISC_RESTARTED").is_some();
    #[cfg(windows)]
    // Not when the port is taken (most likely by a server already running):
    // that's reported below instead.
    if c.tray && (restarted || std::net::TcpListener::bind(addr).is_ok()) {
        beamdisc::tray::start(api.clone(), c.data.clone(), c.bind, c.port, !restarted && !c.at_startup);
    }
    let t = std::time::Instant::now();
    loop {
        match beamdisc::http::serve(addr, 256, beamdisc::api::handler(api.clone()), beamdisc::api::body_limit(api.clone())) {
            Err(e) if restarted && e.kind() == std::io::ErrorKind::AddrInUse && t.elapsed() < Duration::from_secs(20) => {
                std::thread::sleep(Duration::from_millis(250));
            }
            Err(e) => {
                events.log(beamdisc::events::Level::Error, "server", &format!("Can't listen on {addr}: {e}"), None, None);
                eprintln!("beamdisc: can't listen on {addr}: {e}");
                #[cfg(windows)]
                beamdisc::tray::remove();
                tell(&if e.kind() == std::io::ErrorKind::AddrInUse {
                    format!("Port {} is in use. BeamDisc Server may already be running: look for its icon by the clock.", c.port)
                } else {
                    format!("It can't listen on {addr}: {e}")
                });
                std::process::exit(1);
            }
            Ok(()) => return,
        }
    }
}
