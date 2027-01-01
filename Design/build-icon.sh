#!/bin/bash
# Renders the icon and assembles Resources/AppIcon.icns with every size macOS
# expects. Usage: ./build-icon.sh [variant]   (default: d)
set -euo pipefail

VARIANT="${1:-d}"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
MASTER="$DIR/icon-1024.png"
SET="$DIR/AppIcon.iconset"

echo "▶ Renderizando icono (variante $VARIANT)…"
cd "$DIR"
swift GenerateIcon.swift "$MASTER" "$VARIANT" >/dev/null

echo "▶ Generando tamaños…"
rm -rf "$SET"; mkdir -p "$SET"
render() { sips -z "$1" "$1" "$MASTER" --out "$SET/$2" >/dev/null 2>&1; }
render 16    icon_16x16.png
render 32    icon_16x16@2x.png
render 32    icon_32x32.png
render 64    icon_32x32@2x.png
render 128   icon_128x128.png
render 256   icon_128x128@2x.png
render 256   icon_256x256.png
render 512   icon_256x256@2x.png
render 512   icon_512x512.png
cp "$MASTER" "$SET/icon_512x512@2x.png"

echo "▶ Empaquetando .icns…"
mkdir -p "$ROOT/Resources"
iconutil -c icns "$SET" -o "$ROOT/Resources/AppIcon.icns"
rm -rf "$SET"

echo "✅ $ROOT/Resources/AppIcon.icns"
