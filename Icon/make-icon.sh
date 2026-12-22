#!/bin/bash
# Rebuilds AppIcon.icns from AppIcon.svg. Only needed after changing the SVG.
# Usage:  ./Icon/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
    swift render.swift AppIcon.svg "$SET/icon_${s}x${s}.png" $s
    swift render.swift AppIcon.svg "$SET/icon_${s}x${s}@2x.png" $((s * 2))
done
iconutil -c icns "$SET" -o AppIcon.icns
echo "Wrote Icon/AppIcon.icns"
