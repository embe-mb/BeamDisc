#!/bin/bash
# Fail if a program or DLL beside the Windows client needs a DLL that is
# neither there nor part of Windows 10 and 11.
# Run in MSYS2 UCRT64:  check_dlls.sh <folder with beamdisc.exe>
set -euo pipefail
cd "$1"
sys=$(cygpath -S)
objdump -p *.exe *.dll | tr -d '\r' | awk -v have="$(ls)" -v sys="$(ls "$sys")" '
  BEGIN {
    n = split(tolower(have), a, "\n"); for (i = 1; i <= n; i++) ok[a[i]] = 1
    n = split(tolower(sys), a, "\n"); for (i = 1; i <= n; i++) {
      # In this Windows folder, but only because something installed it.
      if (a[i] !~ /^(msvcp|vcruntime|concrt|vcomp|mfc)/) ok[a[i]] = 1
    }
  }
  / file format / { file = $1; sub(/:$/, "", file) }
  /DLL Name:/ {
    d = tolower($3)
    if (d ~ /^(api|ext)-ms-/ || d in ok || seen[file, d]++) next
    print file " needs " d; bad = 1
  }
  END { if (!bad) print "every DLL is there"; exit bad }'
