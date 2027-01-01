#!/bin/bash
# Signs macSpeaker.app (and its embedded driver) with Developer ID + hardened
# runtime, ready for notarization. Run ./build.sh first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/macSpeaker.app"
IDENTITY="Developer ID Application: JOSE MANUEL MONTES MENDIA (39A739K44P)"
ENTITLEMENTS="$ROOT/Resources/macSpeaker.entitlements"
DRIVER="$APP/Contents/Resources/macSpeakerAudio.driver"

[ -d "$APP" ] || { echo "❌ No existe $APP. Ejecuta ./build.sh release primero."; exit 1; }

sign() {  # sign <path> [extra args...]
    codesign --force --options runtime --timestamp \
        --sign "$IDENTITY" "$@"
}

echo "▶ Firmando el driver embebido…"
sign "$DRIVER/Contents/MacOS/macSpeakerAudio"
sign "$DRIVER"

echo "▶ Firmando el ejecutable de la app…"
sign "$APP/Contents/MacOS/macSpeaker"

echo "▶ Firmando la app (con entitlements)…"
sign --entitlements "$ENTITLEMENTS" "$APP"

echo "▶ Verificando…"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -3
echo ""
codesign -dvvv "$APP" 2>&1 | grep -E "Authority|TeamIdentifier|Runtime" | head -5
echo ""
echo "✅ Firmado. Comprobación de Gatekeeper:"
spctl -a -vvv --type exec "$APP" 2>&1 | head -3 || echo "  (spctl rechaza hasta notarizar — es esperado)"
