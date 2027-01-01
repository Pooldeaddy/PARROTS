#!/bin/bash
# Builds macSpeaker and assembles a runnable menu-bar .app bundle.
# Usage: ./build.sh [debug|release]  (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="macSpeaker"
APP_DIR="$ROOT/$APP_NAME.app"

echo "▶ Compilando ($CONFIG)…"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"

echo "▶ Ensamblando $APP_NAME.app…"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

# Ad-hoc signing so macOS lets it run locally (personal use).
echo "▶ Firmando (ad-hoc)…"
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "✅ Listo: $APP_DIR"
echo "   Ejecuta:  open \"$APP_DIR\""
