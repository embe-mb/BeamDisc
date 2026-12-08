import re, sys
rows = []
for l in open(sys.argv[1], errors="replace"):
    m = re.search(r"GET\s+(?:bytes=(\d+)-\S*|\(no range\))\s+sent\s+([\d.]+) MB", l)
    if m:
        rows.append((int(m.group(1) or 0), float(m.group(2))))
print(f"requests={len(rows)} transferred={sum(r[1] for r in rows):.0f} MB")
