//! Test tool: serve disc folders as virtual .iso images over HTTP.
//!
//! Usage: vdisc serve <port> <disc folder>...
//! Each folder is served at /disc/<n>.iso (with Range support).

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use beamdisc::vdisc::VirtualImage;

const MAX_HEADER_BYTES: usize = 16 * 1024;
const CHUNK: usize = 1 << 20;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 4 || args[1] != "serve" {
        eprintln!("usage: vdisc serve <port> <disc folder>...");
        std::process::exit(2);
    }
    let port: u16 = args[2].parse().expect("port");
    let mut images = Vec::new();
    for (i, folder) in args[3..].iter().enumerate() {
        match VirtualImage::from_folder(Path::new(folder)) {
            Ok(img) => {
                println!("/disc/{i}.iso  {:?} {} ({:.2} GB)  {folder}", img.kind, img.label,
                         img.size() as f64 / 1e9);
                images.push(img);
            }
            Err(e) => {
                eprintln!("{folder}: {e}");
                std::process::exit(1);
            }
        }
    }
    let images = Arc::new(images);
    let listener = TcpListener::bind(("0.0.0.0", port)).expect("bind");
    println!("listening on port {port}");
    for conn in listener.incoming().flatten() {
        let images = images.clone();
        std::thread::spawn(move || {
            let _ = conn.set_read_timeout(Some(Duration::from_secs(60)));
            let _ = handle(conn, &images);
        });
    }
}

fn handle(conn: TcpStream, images: &[VirtualImage]) -> std::io::Result<()> {
    let mut reader = BufReader::new(conn.try_clone()?);
    let mut out = conn;
    loop {
        // Request line and headers, bounded.
        let mut head = Vec::new();
        loop {
            let mut line = Vec::new();
            let n = (&mut reader).take((MAX_HEADER_BYTES - head.len()) as u64 + 1)
                .read_until(b'\n', &mut line)?;
            if n == 0 {
                return Ok(());
            }
            if head.len() + line.len() > MAX_HEADER_BYTES {
                return respond(&mut out, 431, &[], b"");
            }
            let end = line == b"\r\n" || line == b"\n";
            head.extend_from_slice(&line);
            if end {
                break;
            }
        }
        let text = String::from_utf8_lossy(&head);
        let mut lines = text.lines();
        let req: Vec<&str> = lines.next().unwrap_or("").split(' ').collect();
        let (method, path) = (req.first().copied().unwrap_or(""), req.get(1).copied().unwrap_or(""));
        let mut range = None;
        let mut close = false;
        for l in lines {
            let Some((k, v)) = l.split_once(':') else { continue };
            if k.eq_ignore_ascii_case("range") {
                range = Some(v.trim().to_string());
            } else if k.eq_ignore_ascii_case("connection") && v.trim().eq_ignore_ascii_case("close") {
                close = true;
            }
        }
        if method != "GET" && method != "HEAD" {
            respond(&mut out, 405, &[], b"")?;
            return Ok(());
        }
        let img = path.strip_prefix("/disc/").and_then(|p| p.strip_suffix(".iso"))
            .and_then(|n| n.parse::<usize>().ok()).and_then(|n| images.get(n));
        let Some(img) = img else {
            respond(&mut out, 404, &[], b"")?;
            continue;
        };
        let size = img.size();
        let (start, end, partial) = match range.as_deref().map(|r| parse_range(r, size)) {
            None => (0, size - 1, false),
            Some(Some((s, e))) => (s, e, true),
            Some(None) => {
                respond(&mut out, 416, &[("Content-Range", format!("bytes */{size}"))], b"")?;
                continue;
            }
        };
        let len = end - start + 1;
        let mut headers = vec![
            ("Accept-Ranges", "bytes".to_string()),
            ("Content-Type", "application/octet-stream".to_string()),
            ("Content-Length", len.to_string()),
        ];
        if partial {
            headers.push(("Content-Range", format!("bytes {start}-{end}/{size}")));
        }
        write_head(&mut out, if partial { 206 } else { 200 }, &headers)?;
        if method == "GET" {
            let mut buf = vec![0u8; CHUNK];
            let mut pos = start;
            while pos <= end {
                let n = ((end - pos + 1) as usize).min(CHUNK);
                match img.read_at(pos, &mut buf[..n]) {
                    Ok(got) if got == n => out.write_all(&buf[..n])?,
                    // The image can't be served consistently: drop the
                    // connection rather than send a short or wrong body.
                    _ => return Ok(()),
                }
                pos += n as u64;
            }
        }
        if close {
            return Ok(());
        }
    }
}

// "bytes=a-b", "bytes=a-" or "bytes=-n" for an image of `size` bytes.
fn parse_range(r: &str, size: u64) -> Option<(u64, u64)> {
    let spec = r.strip_prefix("bytes=")?;
    if spec.contains(',') {
        return None; // no multi-range
    }
    let (a, b) = spec.split_once('-')?;
    let (start, end) = if a.is_empty() {
        let n: u64 = b.parse().ok()?;
        if n == 0 {
            return None;
        }
        (size.saturating_sub(n), size - 1)
    } else {
        let s: u64 = a.parse().ok()?;
        let e: u64 = if b.is_empty() { size - 1 } else { b.parse::<u64>().ok()?.min(size - 1) };
        (s, e)
    };
    (start <= end && start < size).then_some((start, end))
}

fn write_head(out: &mut TcpStream, code: u16, headers: &[(&str, String)]) -> std::io::Result<()> {
    let reason = match code {
        200 => "OK", 206 => "Partial Content", 404 => "Not Found", 405 => "Method Not Allowed",
        416 => "Range Not Satisfiable", 431 => "Request Header Fields Too Large", _ => "Error",
    };
    let mut s = format!("HTTP/1.1 {code} {reason}\r\n");
    for (k, v) in headers {
        s.push_str(&format!("{k}: {v}\r\n"));
    }
    s.push_str("\r\n");
    out.write_all(s.as_bytes())
}

fn respond(out: &mut TcpStream, code: u16, extra: &[(&str, String)], body: &[u8]) -> std::io::Result<()> {
    let mut h: Vec<(&str, String)> = extra.to_vec();
    h.push(("Content-Length", body.len().to_string()));
    write_head(out, code, &h)?;
    out.write_all(body)
}

#[cfg(test)]
mod tests {
    use super::parse_range;
    #[test]
    fn ranges() {
        assert_eq!(parse_range("bytes=0-99", 1000), Some((0, 99)));
        assert_eq!(parse_range("bytes=990-", 1000), Some((990, 999)));
        assert_eq!(parse_range("bytes=-10", 1000), Some((990, 999)));
        assert_eq!(parse_range("bytes=500-5000", 1000), Some((500, 999)));
        assert_eq!(parse_range("bytes=1000-", 1000), None);
        assert_eq!(parse_range("bytes=5-1", 1000), None);
        assert_eq!(parse_range("bytes=0-1,5-6", 1000), None);
        assert_eq!(parse_range("bytes=-0", 1000), None);
        assert_eq!(parse_range("bytes=99999999999999999999-", 1000), None);
    }
}
