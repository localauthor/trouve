#!/bin/bash
# Builds Trouvé.app into the "build" folder.
# Usage:  ./build.sh
# The file and folder names inside are spelled "Trouve": accents in them are fragile.
set -euo pipefail
cd "$(dirname "$0")"

echo "Compiling…"
swift build -c release

BUILD_DIR="${BUILD_DIR:-build}"           # where the app goes
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"    # where trouve-search goes
APP="$BUILD_DIR/Trouvé.app"
rm -rf "$BUILD_DIR/Three-Pane.app"   # the app's old name
rm -rf "$BUILD_DIR/Trouver.app" "$BUILD_DIR/Trouvère.app"   # its earlier names
echo "Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Trouve" "$APP/Contents/MacOS/Trouve"
cp "Info.plist" "$APP/Contents/Info.plist"
cp "Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # made by Icon/make-icon.sh

# Sign with the same certificate every time, so macOS remembers the folder access you
# allowed instead of asking again after each build (an ad-hoc signature changes every build).
# The certificate is made once by make-signing-identity.sh; SIGN_IDENTITY picks another.
IDENTITY="${SIGN_IDENTITY:-Trouve Local Signing}"
# A certificate made when the app was called Trouver still does the job.
if [ -z "${SIGN_IDENTITY:-}" ] && ! security find-identity -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY\""; then
    if security find-identity -p codesigning 2>/dev/null | grep -qF '"Trouver Local Signing"'; then
        IDENTITY="Trouver Local Signing"
    fi
fi
if security find-identity -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY\""; then
    SIGN="$IDENTITY"
else
    echo "warning: no signing identity \"$IDENTITY\" (run ./make-signing-identity.sh)." >&2
    echo "warning: signing ad hoc, so macOS will ask for folder access again." >&2
    SIGN="-"
fi
codesign --force --sign "$SIGN" "$APP" >/dev/null

# The command-line search for Emacs (emacs/consult-trouve.el). It was called trouver-search:
# that name stays as a link, for anything still using it.
mkdir -p "$BIN_DIR"
cp ".build/release/trouve-search" "$BIN_DIR/trouve-search"
codesign --force --sign "$SIGN" "$BIN_DIR/trouve-search" >/dev/null
ln -sfn trouve-search "$BIN_DIR/trouver-search"
echo "Installed trouve-search in $BIN_DIR (trouver-search still works)"

echo "Done. Open it with:  open \"$APP\""
