# Same output as verify_udf.c, computed from the original folder.
# Paths are upper-cased on both sides for comparison (case is checked separately).
import os, sys
root, top = sys.argv[1], sys.argv[2].split(",")
def fnv(h, b):
    for x in b: h = ((h ^ x) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return h
S = 8 << 20
def hr(f, off, n, h):
    f.seek(off); return fnv(h, f.read(n))
for t in sorted(os.listdir(root)):
    if t.upper() not in top: continue
    for dp, dn, fn in os.walk(os.path.join(root, t)):
        for name in fn:
            p = os.path.join(dp, name); size = os.path.getsize(p); h = 0xcbf29ce484222325
            with open(p, "rb") as f:
                if size <= 64 << 20: h = hr(f, 0, size, h)
                else: h = hr(f, 0, S, h); h = hr(f, size // 2 - S // 2, S, h); h = hr(f, size - S, S, h)
            print("/" + os.path.relpath(p, root).replace(os.sep, "/").upper(), size, "%016x" % h)
