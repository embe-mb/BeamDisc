//! Print what a disc holds, as the server caches it (structure.rs).
//!   discinfo <disc.iso | disc folder>
use std::path::Path;

fn main() {
    let Some(arg) = std::env::args().nth(1) else {
        eprintln!("usage: discinfo <disc.iso | disc folder>");
        std::process::exit(2);
    };
    let p = Path::new(&arg);
    let t = std::time::Instant::now();
    let fs = match beamdisc::discfs::open(p, p.is_file()) {
        Ok(f) => f,
        Err(e) => {
            eprintln!("can't open: {e}");
            std::process::exit(1);
        }
    };
    match beamdisc::structure::read(fs.as_ref()) {
        Ok(Some(s)) => {
            let j = s.to_json();
            println!("{j}");
            eprintln!("{} bytes, {:?}", j.len(), t.elapsed());
        }
        Ok(None) => {
            eprintln!("not a DVD-Video or Blu-ray");
            std::process::exit(1);
        }
        Err(e) => {
            eprintln!("read error: {e}");
            std::process::exit(1);
        }
    }
}
