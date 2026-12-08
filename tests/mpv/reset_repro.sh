ISO="/isos/${DVD_ISO:?set DVD_ISO to a DVD-Video .iso in /isos}"
gcc -O1 -o /tmp/r_stock /tests/reset_repro.c $(pkg-config --cflags --libs dvdnav)
gcc -O1 -o /tmp/r_fixed /tests/reset_repro.c $(PKG_CONFIG_PATH=/out/dvdnav/lib/pkgconfig pkg-config --cflags --libs dvdnav) -Wl,-rpath,/out/dvdnav/lib
for css in with without; do
  [ $css = without ] && rm -f /usr/lib/libdvdcss.so*
  echo "== libdvdcss $css"
  echo -n "stock libdvdnav: "; /tmp/r_stock "$ISO" 2>/dev/null | tr '\n' ' '; echo "exit=$?"
  echo -n "fixed libdvdnav: "; /tmp/r_fixed "$ISO" 2>/dev/null | tr '\n' ' '; echo "exit=$?"
done
