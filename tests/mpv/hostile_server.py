"""Misbehaving HTTP server for testing the remote disc reader.

Usage: python hostile_server.py <real.iso> <port>
Every path ends in /disc.iso so mpv's auto-detection takes it:
  /good/        honest server with range support
  /norange/     ignores Range, always sends 200 with the whole file
  /short/       advertises the full size, then closes after 3 MiB of each reply
  /tiny/        a 4 KiB "image"
  /huge/        claims a 1 TiB image (real data, zeros past the end)
  /redir-file/  302 redirect to file:///etc/passwd
  /redir-ftp/   302 redirect to an ftp:// URL
  /garbage/     64 MiB of random bytes
  /mutant/      real image, but every 7th reply is replaced with random bytes
                (the disc "changes" between reads, mimicking a malicious server)
  /fuzz/        real image with random bytes flipped at random offsets in the
                first 16 MiB (corrupted IFO/UDF structures)
  /sizeflip/    real image, but every reply after the first few claims the
                image is 2 KiB bigger (a new connection sees another size)
"""
import os, random, re, sys
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

ISO = sys.argv[1]
PORT = int(sys.argv[2])
REAL_SIZE = os.path.getsize(ISO)
GARBAGE = random.Random(1).randbytes(64 << 20)
counter = {"n": 0}

# Corruption table for /fuzz/: offset -> byte, seeded for reproducibility.
FUZZ_SEED = int(os.environ.get("FUZZ_SEED", "1"))
_fr = random.Random(FUZZ_SEED)
FUZZ = {_fr.randrange(0, 16 << 20): _fr.randrange(256) for _ in range(4000)}
# Also corrupt every UDF/IFO-ish hot spot a little more aggressively.
for base in (16 * 2048, 256 * 2048):
    for i in range(0, 2048, 7):
        FUZZ[base + i] = _fr.randrange(256)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_HEAD(self):
        self.go(True)

    def do_GET(self):
        self.go(False)

    def data(self, mode, start, length):
        if mode == "garbage":
            return GARBAGE[start:start + length]
        with open(ISO, "rb") as f:
            f.seek(start)
            b = bytearray(f.read(length))
        b += bytes(length - len(b))  # zeros past the real end (/huge/)
        if mode == "fuzz":
            for off, val in FUZZ.items():
                if start <= off < start + length:
                    b[off - start] = val
        if mode == "mutant":
            counter["n"] += 1
            if counter["n"] % 7 == 0:
                b = bytearray(random.randbytes(length))
        return bytes(b)

    def go(self, head):
        m = re.fullmatch(r"/([a-z-]+)/disc\.iso", self.path)
        if not m:
            self.send_error(404)
            return
        mode = m.group(1)
        if mode == "redir-file":
            self.send_response(302)
            self.send_header("Location", "file:///etc/passwd")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if mode == "redir-ftp":
            self.send_response(302)
            self.send_header("Location", "ftp://127.0.0.1:1/disc.iso")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        size = {"tiny": 4096, "huge": 1 << 40, "garbage": len(GARBAGE)}.get(mode, REAL_SIZE)
        if mode == "sizeflip":
            counter["n"] += 1
            if counter["n"] > 3:
                size += 2048
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        ranged = rng and mode != "norange"
        if ranged:
            rm = re.fullmatch(r"bytes=(\d+)-(\d*)", rng.strip())
            if not rm or int(rm.group(1)) >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start = int(rm.group(1))
            if rm.group(2):
                end = min(int(rm.group(2)), size - 1)
        length = end - start + 1
        self.send_response(206 if ranged else 200)
        if mode != "norange":
            self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if ranged:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if head:
            return
        limit = (3 << 20) if mode == "short" else length
        sent = 0
        try:
            while sent < min(length, limit):
                n = min(1 << 20, length - sent, limit - sent)
                self.wfile.write(self.data(mode, start + sent, n))
                sent += n
        except (BrokenPipeError, ConnectionResetError):
            return
        if sent < length:
            self.close_connection = True


ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
