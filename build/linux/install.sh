#!/bin/sh
# Adds BeamDisc to the desktop's application menu for the current user.
# Run it from the unpacked BeamDisc folder:   ./install.sh
# Remove the menu entry again with:            ./install.sh --uninstall
# If you move the BeamDisc folder later, run ./install.sh again.
set -e

DIR=$(cd "$(dirname "$0")" && pwd -P)
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ENTRY="$APPS/beamdisc.desktop"

if [ "$1" = "--uninstall" ]; then
  rm -f "$ENTRY"
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APPS" 2>/dev/null || true
  echo "Removed the BeamDisc menu entry."
  exit 0
fi

if [ ! -x "$DIR/beamdisc" ]; then
  echo "install.sh must stay in the BeamDisc folder, next to the beamdisc program." >&2
  exit 1
fi

# Desktop Entry spec: inside a quoted Exec argument, \ " ` $ are escaped with a backslash.
EXEC=$(printf '%s' "$DIR/beamdisc" | sed 's/[\\"`$]/\\&/g')
if [ -f "$DIR/beamdisc.png" ]; then ICON="$DIR/beamdisc.png"; else ICON=media-optical; fi

mkdir -p "$APPS"
cat > "$ENTRY" <<EOF
[Desktop Entry]
Type=Application
Name=BeamDisc
Comment=Play your DVD and Blu-ray backups from a BeamDisc server
Exec="$EXEC"
Path=$DIR
Icon=$ICON
Terminal=false
StartupWMClass=app.beamdisc.beamdisc
Categories=AudioVideo;Video;Player;
EOF
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APPS" 2>/dev/null || true
echo "BeamDisc is now in your application menu."
