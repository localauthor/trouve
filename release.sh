#!/bin/bash
# Makes a Trouvé download other people can open: builds the app for Apple silicon and Intel,
# signs it with your Apple Developer ID, has Apple notarize it, and zips it.
# Nothing is published: the last line printed is the command that does that.
# First add a "## <version>" section to CHANGELOG.md saying what's new, and commit and push it.
#
# Usage:  ./release.sh 0.1        (the version number)
#
# Before the first time, once:
# 1. A "Developer ID Application" certificate in your keychain (developer.apple.com ▸
#    Certificates; it needs a paid Apple Developer membership).
# 2. An app-specific password (account.apple.com ▸ Sign-In and Security), saved in your
#    keychain with the command below. It asks for your Apple ID, the password and your Team ID:
#        xcrun notarytool store-credentials trouve-notary
#
# RELEASE_IDENTITY picks a certificate if you have several; NOTARY_PROFILE another saved password.
# (For building the app for yourself, use build.sh.)
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "error: $1" >&2; exit 1; }

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "give the version number, like: ./release.sh 0.1"
PROFILE="${NOTARY_PROFILE:-trouve-notary}"
OUT="build/release"
APP="$OUT/Trouvé.app"
ZIP="$OUT/Trouve-$VERSION.zip"

# --- Checks, before anything slow ---

# What's new: the lines under "## $VERSION" in CHANGELOG.md, up to the next version.
CHANGES="$(awk -v heading="## $VERSION" '$0 == heading { found = 1; next } /^## / { found = 0 } found' CHANGELOG.md)"
[[ "$CHANGES" =~ [^[:space:]] ]] || fail "CHANGELOG.md says nothing about ${VERSION}. Add a \"## $VERSION\" section, then commit and push it."

# The download has to match the source code it's published with (the GPL asks for that too).
[ -z "$(git status --porcelain)" ] || fail "there are changes that aren't committed. Commit or undo them first."
git fetch --quiet origin
COMMIT="$(git rev-parse HEAD)"
[ -n "$(git branch --remotes --contains "$COMMIT")" ] || fail "this commit isn't on GitHub yet. Push it first."

xcrun --find notarytool >/dev/null 2>&1 || fail "notarytool is missing. Update the Command Line Tools (or install Xcode)."
xcrun --find stapler >/dev/null 2>&1 || fail "stapler is missing. Update the Command Line Tools (or install Xcode)."

IDENTITY="${RELEASE_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    FOUND="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | sort -u)"
    [ -n "$FOUND" ] || fail "no \"Developer ID Application\" certificate in your keychain (see the top of this script)."
    [ "$(printf '%s\n' "$FOUND" | wc -l)" -eq 1 ] || fail "several certificates found. Pick one with RELEASE_IDENTITY=\"…\":
$FOUND"
    IDENTITY="$FOUND"
fi

xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || fail "can't sign in to Apple's notary service. Save your app-specific password with:
    xcrun notarytool store-credentials $PROFILE"

# --- Build ---

# Each processor separately, then joined: building both at once needs the full Xcode.
BINARIES=()   # the app
HELPERS=()    # trouve-search, the command-line search for Emacs, which goes inside the app
for ARCH in arm64 x86_64; do
    echo "Compiling for ${ARCH}…"
    # A build folder for each, because Swift can mix up the two (and build.sh's) in a shared one.
    BUILD=(swift build -c release --triple "$ARCH-apple-macosx14.0" --scratch-path ".build/download-$ARCH")
    "${BUILD[@]}" --product Trouve
    "${BUILD[@]}" --product trouve-search
    BIN="$("${BUILD[@]}" --show-bin-path)"
    BINARIES+=("$BIN/Trouve")
    HELPERS+=("$BIN/trouve-search")
done

echo "Assembling ${APP}…"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
HELPER="$APP/Contents/Helpers/trouve-search"
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Trouve"
lipo -create "${HELPERS[@]}" -output "$HELPER"
# Leave out the debug symbols: they name the folders on this Mac, and so your user name.
for BINARY in "$APP/Contents/MacOS/Trouve" "$HELPER"; do
    strip -S "$BINARY"
    if grep -aqF "$HOME/" "$BINARY"; then
        fail "$(basename "$BINARY") still contains the path of your home folder."
    fi
done
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"

# --- Sign ---

# Notarizing needs the hardened runtime and a timestamp. The hardened runtime blocks
# controlling other apps unless the entitlement allows it: Trouvé asks Finder to save comments.
echo "Signing as ${IDENTITY}…"
# What's inside first: the app's signature covers it. trouve-search needs no entitlement.
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$HELPER"
codesign --force --options runtime --timestamp --entitlements Trouve.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
"$HELPER" --help >/dev/null || fail "trouve-search doesn't run once signed."

# --- Notarize ---

echo "Sending it to Apple (usually a few minutes)…"
ditto -c -k --keepParent "$APP" "$ZIP"
RESULT="$OUT/notary-result.plist"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait --output-format plist > "$RESULT" \
    || fail "sending it to Apple didn't work. See $RESULT"
STATUS="$(/usr/libexec/PlistBuddy -c 'Print :status' "$RESULT")"
if [ "$STATUS" != "Accepted" ]; then
    ID="$(/usr/libexec/PlistBuddy -c 'Print :id' "$RESULT")"
    xcrun notarytool log "$ID" --keychain-profile "$PROFILE" >&2 || true
    fail "Apple didn't accept it (${STATUS}). The reasons are above."
fi

# Attach Apple's approval to the app, so it opens without internet too, and zip it again.
xcrun stapler staple "$APP"
rm "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type exec --verbose "$APP"

NOTES="$OUT/notes.md"
printf '%s\n\n%s\n' "$CHANGES" "An early release: use it at your own risk, and keep backups. Needs macOS 14 or later." > "$NOTES"

echo
echo "Done: $ZIP"
echo "Try it first: unzip it somewhere else and open the app. Then publish it as an early release with:"
echo
echo "gh release create v$VERSION \"$ZIP\" --target $COMMIT --prerelease --title \"Trouvé $VERSION (early release)\" --notes-file \"$NOTES\""
