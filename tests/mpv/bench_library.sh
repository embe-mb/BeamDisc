#!/bin/sh
# Synthetic library on the container's own filesystem: 20,000 discs.
L=/library; rm -rf $L; mkdir -p $L
python3 - <<'PY'
import os, random
random.seed(1)
L="/library"
n=0
for g in range(40):                       # genres
    for y in range(25):                   # years / collections
        d=f"{L}/Genre {g:02d}/Year {1950+y}"
        os.makedirs(d, exist_ok=True)
        for k in range(20):               # 20 discs per folder = 20,000
            t=n%4; n+=1
            if t<2:                       # .iso (sparse, 4 GB / 40 GB)
                with open(f"{d}/Film {n}.iso","wb") as f: f.truncate((4 if t==0 else 40)<<30)
            elif t==2:                    # DVD folder: ~30 files
                v=f"{d}/Film {n}/VIDEO_TS"; os.makedirs(v)
                for i in range(30): open(f"{v}/VTS_{i:02d}_1.VOB","w").close()
            else:                         # Blu-ray folder: BDMV tree, ~150 files
                b=f"{d}/Film {n}/BDMV"
                for s in ("STREAM","CLIPINF","PLAYLIST","JAR/00000","BDJO","META/DL"):
                    os.makedirs(f"{b}/{s}")
                for i in range(50):
                    open(f"{b}/STREAM/{i:05d}.m2ts","w").close(); open(f"{b}/CLIPINF/{i:05d}.clpi","w").close(); open(f"{b}/PLAYLIST/{i:05d}.mpls","w").close()
                open(f"{b}/index.bdmv","w").close()
        os.makedirs(f"{d}/Extras/Behind the scenes", exist_ok=True)
        for i in range(10): open(f"{d}/Extras/Behind the scenes/clip{i}.mkv","w").close()
os.makedirs(f"{L}/.hidden/x"); os.makedirs(f"{L}/@eaDir/y")
PY
echo "files on disk: $(find $L -type f | wc -l), folders: $(find $L -type d | wc -l)"
mkdir -p /tmp/data && rm -f /tmp/data/*
/out/beamdisc --library "Lib=$L" --data /tmp/data --bench --threads 8
echo "== after adding 1 iso and removing 1 DVD folder:"
touch "/library/Genre 05/Year 1960/New film.iso"; rm -rf "/library/Genre 07/Year 1970/Film 3002"
/out/beamdisc --library "Lib=$L" --data /tmp/data --bench --threads 8 2>&1 | sed -n '3,4p'
