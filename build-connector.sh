#!/bin/bash
# Makes build/Trouve.mcpb: double-click it to let the Claude desktop app search your library
# (see "Asking Claude about your library" in README.md).
# Usage:  ./build-connector.sh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product trouve-search

OUT="$PWD/build/Trouve.mcpb"
BUNDLE="$(mktemp -d)"
trap 'rm -rf "$BUNDLE"' EXIT
mkdir -p "$BUNDLE/server" build
cp Connector/manifest.json LICENSE "$BUNDLE/"
cp .build/release/trouve-search "$BUNDLE/server/"
sips -s format png -z 512 512 Icon/AppIcon.icns --out "$BUNDLE/icon.png" >/dev/null
rm -f "$OUT"
(cd "$BUNDLE" && zip -qrX "$OUT" .)   # an .mcpb is a zip with the manifest at its top
echo "Done: $OUT"
echo "Double-click it, or drag it into the Claude app, and choose the folders Claude may search."
