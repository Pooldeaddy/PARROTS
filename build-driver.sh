#!/bin/bash
# Compiles the macSpeaker virtual audio driver into an ad-hoc-signed .driver
# bundle. Does NOT install it (that needs sudo — see install-driver.sh output).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
NAME="macSpeakerAudio"
DRIVER="$ROOT/$NAME.driver"

echo "▶ Compilando el driver ($NAME)…"
rm -rf "$DRIVER"
mkdir -p "$DRIVER/Contents/MacOS"

clang -arch arm64 -arch x86_64 \
    -bundle \
    -O2 \
    -fmodules \
    -framework CoreFoundation \
    -framework CoreAudio \
    -o "$DRIVER/Contents/MacOS/$NAME" \
    "$ROOT/Driver/macSpeakerAudio.c"

cp "$ROOT/Driver/Info.plist" "$DRIVER/Contents/Info.plist"

echo "▶ Firmando (ad-hoc)…"
codesign --force --sign - --timestamp=none "$DRIVER"

echo "✅ Driver listo: $DRIVER"
echo ""
echo "Para INSTALARLO (requiere tu contraseña de admin):"
echo "  sudo cp -R \"$DRIVER\" /Library/Audio/Plug-Ins/HAL/"
echo "  sudo killall coreaudiod"
