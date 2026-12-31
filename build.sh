#!/bin/bash
# Builds Trouvé.app (with trouve-search inside it) into the "build" folder.
# Usage:  ./build.sh
# The file and folder names inside are spelled "Trouve": accents in them are fragile.
set -euo pipefail
cd "$(dirname "$0")"

echo "Compiling…"
swift build -c release

BUILD_DIR="${BUILD_DIR:-build}"           # where the app goes
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"    # where trouve-search goes
APP="$BUILD_DIR/Trouvé.app"
echo "Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Trouve" "$APP/Contents/MacOS/Trouve"
cp "Info.plist" "$APP/Contents/Info.plist"
# The version in About Trouvé: the last release's number (its tag, "v0.2") and the number of
# commits, as release.sh counts them. Without git or a tag, Info.plist's own numbers stay.
if TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)"; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${TAG#v}" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$APP/Contents/Info.plist"
fi
cp "Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # made by Icon/make-icon.sh

# Sign with the same certificate every time, so macOS remembers the folder access you
# allowed instead of asking again after each build (an ad-hoc signature changes every build).
# A Developer ID certificate comes first, if you have one: it names your Apple team, which the
# keychain needs to remember "Always Allow" for the BookOrbit key from one build to the next.
# Otherwise it's the one make-signing-identity.sh makes. SIGN_IDENTITY picks another.
DEVELOPER_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | sort -u | sed -n 1p)"
IDENTITY="${SIGN_IDENTITY:-${DEVELOPER_ID:-Trouve Local Signing}}"
if security find-identity -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY\""; then
    SIGN="$IDENTITY"
else
    echo "warning: no signing identity \"$IDENTITY\" (run ./make-signing-identity.sh)." >&2
    echo "warning: signing ad hoc, so macOS will ask for folder access again." >&2
    SIGN="-"
fi
echo "Signing with: $SIGN"
# The command-line search for Emacs (emacs/consult-trouve.el) goes inside the app too, as in
# the download. It's signed first: the app's signature covers what's inside it.
mkdir -p "$APP/Contents/Helpers"
cp ".build/release/trouve-search" "$APP/Contents/Helpers/trouve-search"
codesign --force --timestamp=none --sign "$SIGN" "$APP/Contents/Helpers/trouve-search" >/dev/null
codesign --force --timestamp=none --sign "$SIGN" "$APP" >/dev/null

# And a copy on its own, which consult-trouve.el uses before the one in the app.
mkdir -p "$BIN_DIR"
cp ".build/release/trouve-search" "$BIN_DIR/trouve-search"
codesign --force --timestamp=none --sign "$SIGN" "$BIN_DIR/trouve-search" >/dev/null
echo "Installed trouve-search in $BIN_DIR"

echo "Done. Open it with:  open \"$APP\""
