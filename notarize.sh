#!/bin/bash
# Notarizes the signed macSpeaker.app with Apple and staples the ticket, so it
# opens with no Gatekeeper warnings on any Mac. Run ./sign.sh first.
#
# One-time setup (stores your credentials in the keychain):
#   xcrun notarytool store-credentials macspeaker-notary \
#       --apple-id "TU-APPLE-ID@email.com" \
#       --team-id 39A739K44P \
#       --password "xxxx-xxxx-xxxx-xxxx"   # app-specific password from appleid.apple.com
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/macSpeaker.app"
PROFILE="${1:-macspeaker-notary}"   # keychain profile name from store-credentials
ZIP="$ROOT/macSpeaker-notarize.zip"

[ -d "$APP" ] || { echo "❌ No existe $APP."; exit 1; }

echo "▶ Empaquetando para notarización…"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "▶ Enviando a Apple (puede tardar 1-5 min)…"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait

echo "▶ Grapando el ticket a la app…"
xcrun stapler staple "$APP"

echo "▶ Verificación final de Gatekeeper…"
spctl -a -vvv --type exec "$APP" 2>&1 | head -3
rm -f "$ZIP"
echo ""
echo "✅ macSpeaker.app notarizada y grapada. Se abrirá sin avisos en cualquier Mac."
