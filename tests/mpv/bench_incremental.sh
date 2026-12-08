#!/bin/sh
# Requires /lib from bench_library.sh in the same container.
L=/library; Q="/out/beamdisc --library Lib=$L --data /tmp/data --threads 8 --bench-quick"
rm -rf /tmp/data; mkdir -p /tmp/data
/out/beamdisc --library "Lib=$L" --data /tmp/data --threads 8 --bench | head -1
sleep 6   # let the scan's folders age past the "recently changed" window
echo "== nothing changed:"; $Q
echo "== add an .iso, delete a Blu-ray folder, add a DVD folder deep in a new tree, rename an .iso:"
touch "$L/Genre 05/Year 1960/New film.iso"
rm -rf "$L/Genre 00/Year 1950/Film 4"
mkdir -p "$L/Genre 39/New/Box set/Disc 1/VIDEO_TS"
mv "$L/Genre 01/Year 1951/Film 521.iso" "$L/Genre 01/Year 1951/Renamed film.iso"
$Q; echo "   expected 20000 + 1 - 1 + 1 = 20001 discs"
echo "== same again right away (changed folders are re-read once more, by design):"; $Q
sleep 6; echo "== and after they've aged:"; $Q
