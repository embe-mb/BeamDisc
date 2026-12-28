//! A small HTTP/1.1 server: enough for a JSON API and Range requests on
//! disc images. Thread per connection, with caps on connections (in total
//! and per client address) and on request header size, and timeouts so idle
//! clients can't pin threads.

use std::collections::HashMap;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const MAX_HEADER_BYTES: usize = 16 * 1024;
const MAX_HEADERS: usize = 64;
const CHUNK: usize = 1 << 20;
/// How long a client may take to send a request (or stay idle between two).
const READ_TIMEOUT: Duration = Duration::from_secs(20);
/// How long a client may take to accept response data.
const WRITE_TIMEOUT: Duration = Duration::from_secs(60);
/// One client (mpv opens up to 6 connections per disc) can't take them all.
const MAX_CONNS_PER_IP: usize = 32;

pub struct Request {
    pub method: String,
    pub path: String,
    pub query: String,
    headers: Vec<(String, String)>,
    /// PUT and POST only, at most crate::meta::MAX_BODY bytes unless the
    /// server's BodyLimit allows this request more.
    pub body: Vec<u8>,
    /// The address the request came from.
    pub peer: IpAddr,
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
    }

    pub fn query_flag(&self, name: &str) -> bool {
        self.query.split('&').any(|kv| {
            let (k, v) = kv.split_once('=').unwrap_or((kv, "1"));
            k == name && v != "0" && v != "false"
        })
    }
}

/// Something that can be served in byte ranges (an .iso, a virtual image).
pub trait RangeSource: Send + Sync {
    fn size(&self) -> u64;
    /// Fill buf completely from offset, or fail. offset + buf.len() <= size().
    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()>;
    /// Called when a read failed, so a cached source can be dropped.
    fn on_error(&self) {}
}

pub enum Body {
    Bytes(Vec<u8>),
    Range { src: Arc<dyn RangeSource>, start: u64, len: u64 },
    /// Something whose length isn't known yet, sent in chunks as it comes.
    Stream(Box<dyn Read + Send>),
}

pub struct Response {
    pub status: u16,
    pub headers: Vec<(&'static str, String)>,
    pub body: Body,
}

impl Response {
    pub fn json(status: u16, body: String) -> Response {
        Response {
            status,
            headers: vec![("Content-Type", "application/json; charset=utf-8".into())],
            body: Body::Bytes(body.into_bytes()),
        }
    }

    pub fn empty(status: u16) -> Response {
        Response { status, headers: vec![], body: Body::Bytes(Vec::new()) }
    }

    pub fn error(status: u16, msg: &str) -> Response {
        Response::json(status, format!("{{\"error\":{}}}", crate::json::string(msg)))
    }

    /// 200 with the whole source, or 206 / 416 according to the Range header.
    pub fn ranged(req: &Request, src: Arc<dyn RangeSource>, content_type: &str) -> Response {
        let size = src.size();
        let mut headers = vec![
            ("Accept-Ranges", "bytes".to_string()),
            ("Content-Type", content_type.to_string()),
        ];
        let (status, start, len) = match req.header("Range") {
            None => (200, 0, size),
            Some(r) => match parse_range(r, size) {
                Some((s, e)) => {
                    headers.push(("Content-Range", format!("bytes {s}-{e}/{size}")));
                    (206, s, e - s + 1)
                }
                None => {
                    headers.push(("Content-Range", format!("bytes */{size}")));
                    return Response { status: 416, headers, body: Body::Bytes(Vec::new()) };
                }
            },
        };
        Response { status, headers, body: Body::Range { src, start, len } }
    }
}

/// "bytes=a-b", "bytes=a-" or "bytes=-n" for a resource of `size` bytes.
/// Returns the inclusive range, or None if unsatisfiable or malformed.
pub fn parse_range(r: &str, size: u64) -> Option<(u64, u64)> {
    let spec = r.trim().strip_prefix("bytes=")?;
    if spec.contains(',') || size == 0 {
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

pub type Handler = Arc<dyn Fn(&Request) -> Response + Send + Sync>;

/// How long a body this request may have, asked (with only the headers read)
/// when it announces more than crate::meta::MAX_BODY.
pub type BodyLimit = Arc<dyn Fn(&Request) -> usize + Send + Sync>;

/// Accept connections forever. At most max_conns are served at once, and at
/// most MAX_CONNS_PER_IP from one address; more are closed right away.
pub fn serve(addr: SocketAddr, max_conns: usize, handler: Handler, limit: BodyLimit) -> io::Result<()> {
    let listener = TcpListener::bind(addr)?;
    let active: Arc<Mutex<(usize, HashMap<IpAddr, usize>)>> = Arc::default();
    for conn in listener.incoming() {
        let Ok(conn) = conn else { continue };
        let Ok(peer) = conn.peer_addr() else { continue };
        let ip = peer.ip();
        {
            let mut a = active.lock().unwrap();
            let per = a.1.get(&ip).copied().unwrap_or(0);
            if a.0 >= max_conns || per >= MAX_CONNS_PER_IP {
                drop(conn);
                continue;
            }
            a.0 += 1;
            a.1.insert(ip, per + 1);
        }
        let (active, handler, limit) = (active.clone(), handler.clone(), limit.clone());
        std::thread::spawn(move || {
            let _ = conn.set_read_timeout(Some(READ_TIMEOUT));
            let _ = conn.set_write_timeout(Some(WRITE_TIMEOUT));
            let _ = conn.set_nodelay(true);
            let _ = handle_conn(conn, ip, &handler, &limit);
            let mut a = active.lock().unwrap();
            a.0 -= 1;
            if let Some(n) = a.1.get_mut(&ip) {
                *n -= 1;
                if *n == 0 {
                    a.1.remove(&ip);
                }
            }
        });
    }
    Ok(())
}

fn handle_conn(conn: TcpStream, peer: IpAddr, handler: &Handler, limit: &BodyLimit) -> io::Result<()> {
    let mut reader = BufReader::new(conn.try_clone()?);
    let mut out = conn;
    loop {
        let req = match read_request(&mut reader)? {
            ReadResult::Request(r) => r,
            ReadResult::Closed => return Ok(()),
            ReadResult::Bad(code) => {
                write_response(&mut out, false, Response::empty(code), true)?;
                return Ok(());
            }
        };
        // A body only on PUT and POST, small, with an exact length: anything
        // else is refused and the connection closed, so it can't desync the
        // stream. (No chunked bodies.)
        let mut req = req;
        req.peer = peer;
        let len = match req.header("Content-Length").map(str::trim) {
            None | Some("0") => Some(0),
            Some(v) if !v.is_empty() && v.len() <= 8 && v.bytes().all(|b| b.is_ascii_digit()) => v.parse::<usize>().ok(),
            Some(_) => None,
        };
        let may_have_body = req.method == "PUT" || req.method == "POST";
        let ok = match len {
            Some(0) => true,
            Some(n) => may_have_body && (n <= crate::meta::MAX_BODY || n <= limit(&req)),
            None => false,
        };
        if !ok || req.header("Transfer-Encoding").is_some() {
            write_response(&mut out, false, Response::error(413, "request body not accepted"), true)?;
            return Ok(());
        }
        if let Some(n) = len.filter(|n| *n > 0) {
            let mut body = vec![0u8; n];
            if reader.read_exact(&mut body).is_err() {
                return Ok(()); // short body or timeout: drop the connection
            }
            req.body = body;
        }
        let close = req.header("Connection").map(|v| v.eq_ignore_ascii_case("close")).unwrap_or(false);
        let head_only = req.method == "HEAD";
        let resp = handler(&req);
        if !write_response(&mut out, head_only, resp, close)? || close {
            return Ok(());
        }
    }
}

enum ReadResult {
    Request(Request),
    Closed,
    Bad(u16),
}

fn read_request(reader: &mut BufReader<TcpStream>) -> io::Result<ReadResult> {
    let mut lines: Vec<String> = Vec::new();
    let mut total = 0usize;
    loop {
        let mut line = Vec::new();
        let limit = (MAX_HEADER_BYTES - total) as u64 + 1;
        let n = match reader.by_ref().take(limit).read_until(b'\n', &mut line) {
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock || e.kind() == io::ErrorKind::TimedOut => {
                return Ok(ReadResult::Closed)
            }
            Err(e) => return Err(e),
        };
        if n == 0 {
            return Ok(ReadResult::Closed);
        }
        total += n;
        if total > MAX_HEADER_BYTES || lines.len() > MAX_HEADERS {
            return Ok(ReadResult::Bad(431));
        }
        if !line.ends_with(b"\n") {
            return Ok(ReadResult::Bad(400));
        }
        let s = match String::from_utf8(line) {
            Ok(s) => s.trim_end_matches(['\r', '\n']).to_string(),
            Err(_) => return Ok(ReadResult::Bad(400)),
        };
        if s.is_empty() {
            if lines.is_empty() {
                continue; // tolerate a stray CRLF between requests
            }
            break;
        }
        lines.push(s);
    }
    let mut parts = lines[0].split(' ');
    let (Some(method), Some(target), Some(version)) = (parts.next(), parts.next(), parts.next()) else {
        return Ok(ReadResult::Bad(400));
    };
    if !version.starts_with("HTTP/1.") {
        return Ok(ReadResult::Bad(505));
    }
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let mut headers = Vec::new();
    for l in &lines[1..] {
        let Some((k, v)) = l.split_once(':') else {
            return Ok(ReadResult::Bad(400));
        };
        headers.push((k.trim().to_string(), v.trim().to_string()));
    }
    Ok(ReadResult::Request(Request {
        method: method.to_string(),
        path: path.to_string(),
        query: query.to_string(),
        headers,
        body: Vec::new(),
        peer: IpAddr::from([0, 0, 0, 0]),
    }))
}

fn reason(code: u16) -> &'static str {
    match code {
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        206 => "Partial Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        409 => "Conflict",
        413 => "Payload Too Large",
        416 => "Range Not Satisfiable",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error",
        503 => "Service Unavailable",
        505 => "HTTP Version Not Supported",
        _ => "Status",
    }
}

/// Returns false if the connection must be closed (the body couldn't be sent
/// in full, so the client must not see a short body as a complete one).
fn write_response(out: &mut TcpStream, head_only: bool, resp: Response, close: bool) -> io::Result<bool> {
    let len = match &resp.body {
        Body::Bytes(b) => b.len() as u64,
        Body::Range { len, .. } => *len,
        Body::Stream(_) => 0,
    };
    let stream = matches!(resp.body, Body::Stream(_));
    let mut head = format!("HTTP/1.1 {} {}\r\n", resp.status, reason(resp.status));
    for (k, v) in &resp.headers {
        head.push_str(&format!("{k}: {v}\r\n"));
    }
    if stream {
        head.push_str("Transfer-Encoding: chunked\r\n");
    } else {
        head.push_str(&format!("Content-Length: {len}\r\n"));
    }
    head.push_str("X-Content-Type-Options: nosniff\r\n");
    if close {
        head.push_str("Connection: close\r\n");
    }
    head.push_str("\r\n");
    out.write_all(head.as_bytes())?;
    if head_only {
        return Ok(true);
    }
    match resp.body {
        Body::Bytes(b) => out.write_all(&b)?,
        Body::Range { src, start, len } => {
            let mut buf = vec![0u8; CHUNK.min(len as usize).max(1)];
            let mut done = 0u64;
            while done < len {
                let n = ((len - done) as usize).min(buf.len());
                if src.read_exact_at(start + done, &mut buf[..n]).is_err() {
                    src.on_error();
                    return Ok(false);
                }
                out.write_all(&buf[..n])?;
                done += n as u64;
            }
        }
        Body::Stream(mut src) => {
            let mut buf = vec![0u8; 64 * 1024];
            loop {
                // Cut off without the last, empty chunk if it fails, so what
                // was sent can't be taken for all of it.
                let Ok(n) = src.read(&mut buf) else { return Ok(false) };
                out.write_all(format!("{n:x}\r\n").as_bytes())?;
                out.write_all(&buf[..n])?;
                out.write_all(b"\r\n")?;
                if n == 0 {
                    break;
                }
            }
        }
    }
    Ok(true)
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
        assert_eq!(parse_range("bytes=0-", 0), None);
        assert_eq!(parse_range("bytes=99999999999999999999-", 1000), None);
        assert_eq!(parse_range("items=0-1", 1000), None);
    }
}
