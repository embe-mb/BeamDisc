"""Spike: serve ISO files over HTTP with Range support, logging every request.

Usage: python iso_server.py <iso-or-folder> [port]
Each ISO is served at /disc/<n>.iso ; GET / lists them.
The log shows exactly which byte ranges mpv asks for, so we can see whether
its disc backends read the image over the network (and how chattily).
"""
import os, re, sys, time, threading
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

src = sys.argv[1]
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8096
if os.path.isdir(src):
    isos = sorted(os.path.join(src, f) for f in os.listdir(src) if f.lower().endswith(".iso"))
else:
    isos = [src]

stats = {"requests": 0, "bytes": 0}
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_HEAD(self):
        self.handle_req(head=True)

    def do_GET(self):
        self.handle_req(head=False)

    def handle_req(self, head):
        if self.path == "/":
            body = "\n".join(f"/disc/{i}.iso  {os.path.basename(p)}" for i, p in enumerate(isos)).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if not head:
                self.wfile.write(body)
            return
        m = re.fullmatch(r"/disc/(\d+)\.iso", self.path)
        if not m or int(m.group(1)) >= len(isos):
            self.send_error(404)
            return
        path = isos[int(m.group(1))]
        size = os.path.getsize(path)
        start, end, status = 0, size - 1, 200
        rng = self.headers.get("Range")
        if rng:
            rm = re.fullmatch(r"bytes=(\d*)-(\d*)", rng.strip())
            if not rm:
                self.send_error(416)
                return
            if rm.group(1):
                start = int(rm.group(1))
                if rm.group(2):
                    end = min(int(rm.group(2)), size - 1)
            else:
                start = max(0, size - int(rm.group(2)))
            if start >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            status = 206
        length = end - start + 1
        self.send_response(status)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(length))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        t0 = time.time()
        sent = 0
        if not head:
            try:
                with open(path, "rb") as f:
                    f.seek(start)
                    while sent < length:
                        chunk = f.read(min(1 << 20, length - sent))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        sent += len(chunk)
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                pass
        with lock:
            stats["requests"] += 1
            stats["bytes"] += sent
            n = stats["requests"]
        print(f"#{n:5d} {self.command} {rng or '(no range)':>28}  sent {sent/1e6:9.2f} MB  "
              f"{(time.time()-t0)*1000:7.0f} ms  total {stats['bytes']/1e6:9.1f} MB", flush=True)


print(f"Serving {len(isos)} ISO(s) on http://127.0.0.1:{port}/", flush=True)
for i, p in enumerate(isos):
    print(f"  /disc/{i}.iso  {p}", flush=True)
ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
