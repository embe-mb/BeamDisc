/out/beamdisc --library "T=/t" --data /tmp/d --port 18080 > /dev/null 2>&1 & sleep 2
python3 - <<'PY'
import socket, time
def raw(b, wait=2):
    s=socket.create_connection(("127.0.0.1",18080)); s.sendall(b); s.settimeout(wait)
    try: r=s.recv(200).split(b"\r\n")[0].decode(errors="replace")
    except Exception as e: r="(no reply: %s)"%type(e).__name__
    s.close(); return r
print("  garbage line            ", raw(b"GARBAGE\r\n\r\n"))
print("  non-UTF-8 path          ", raw(b"GET /\xff HTTP/1.1\r\n\r\n"))
print("  HTTP/2 preface          ", raw(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"))
print("  header without colon    ", raw(b"GET /api/v1/info HTTP/1.1\r\nBogus\r\n\r\n"))
print("  100 headers             ", raw(b"GET /api/v1/info HTTP/1.1\r\n" + b"X: y\r\n"*100 + b"\r\n"))
print("  smuggling (TE+CL)       ", raw(b"GET /api/v1/info HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 4\r\n\r\n0\r\n\r\n"))
# Slow client: sends nothing; the server's idle timeout should free the thread later.
s=[]
for _ in range(300):
    try: s.append(socket.create_connection(("127.0.0.1",18080)))
    except OSError: pass
time.sleep(0.5)
print("  info with 300 idle conns", raw(b"GET /api/v1/info HTTP/1.1\r\n\r\n"))
for x in s: x.close()
time.sleep(0.5)
print("  info after they close   ", raw(b"GET /api/v1/info HTTP/1.1\r\n\r\n"))
# Two pipelined requests on one connection.
s=socket.create_connection(("127.0.0.1",18080)); s.sendall(b"GET /api/v1/info HTTP/1.1\r\n\r\nGET /api/v1/scan HTTP/1.1\r\nConnection: close\r\n\r\n")
d=b""; 
while True:
    c=s.recv(65536)
    if not c: break
    d+=c
print("  pipelined, 2 responses: ", d.count(b"HTTP/1.1 200"))
PY
python3 - <<'PY'
import socket, time
# 300 idle connections from 127.0.0.1, then a request from another address
# (the container's own IP), which must still be served.
ip=socket.gethostbyname(socket.gethostname())
s=[]
for _ in range(300):
    try: s.append(socket.create_connection(("127.0.0.1",18080)))
    except OSError: pass
time.sleep(0.5)
c=socket.create_connection((ip,18080)); c.sendall(b"GET /api/v1/info HTTP/1.1\r\nConnection: close\r\n\r\n")
print("  other client while one hogs:", c.recv(100).split(b"\r\n")[0].decode())
t=time.time(); 
for x in s[:1]:
    x.settimeout(30)
    try: x.recv(10)
    except Exception: pass
print("  idle connection closed by server after %.0f s" % (time.time()-t))
PY
