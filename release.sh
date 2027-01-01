#!/bin/bash
# Builds a signed, notarized, stapled, universal macSpeaker.app and a DMG ready
# to hand to any Mac (Apple Silicon + Intel).
#
# PREREQUISITES (one-time):
#   1. Apple Developer Program membership.
#   2. A "Developer ID Application" certificate in your login keychain.
#   3. Full Xcode installed and its licence accepted (needed for the universal
#      build):  sudo xcodebuild -license accept
#   4. Notary credentials stored once:
#        xcrun notarytool store-credentials macspeaker-notary \
#            --apple-id "you@example.com" --team-id "TEAMID" \
#            --password "app-specific-password"
#
# USAGE:
#   ./release.sh              # uses the defaults below
#   DEV_ID_APP="…" NOTARY_PROFILE="…" ./release.sh
set -euo pipefail

APP_NAME="macSpeaker"
BUNDLE_ID="com.pooldeaddy.macspeaker"
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
STAGE="$DIST/dmg"
ENTITLEMENTS="$ROOT/Resources/macSpeaker.entitlements"

DEV_ID_APP="${DEV_ID_APP:-Developer ID Application: JOSE MANUEL MONTES MENDIA (39A739K44P)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-macspeaker-notary}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
DMG="$DIST/$APP_NAME-$VERSION.dmg"

echo "▶ 1/6  Compilación universal (arm64 + x86_64)"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"

echo "▶ 2/6  Ensamblando el bundle"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
lipo -info "$APP/Contents/MacOS/$APP_NAME"

echo "▶ 3/6  Firmando (Developer ID + Hardened Runtime)"
codesign --force --options runtime --timestamp --sign "$DEV_ID_APP" \
    "$APP/Contents/MacOS/$APP_NAME"
codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" \
    --sign "$DEV_ID_APP" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "▶ 4/6  Empaquetando el DMG"
# A visible /Applications alias matters here: the login item only works from
# the Applications folder, so the DMG has to invite the drag.
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Aplicaciones"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "▶ 5/6  Notarizando (sube a Apple y espera)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

echo "▶ 6/6  Grapando el ticket"
xcrun stapler staple "$APP"
xcrun stapler staple "$DMG"

echo ""
echo "✅ Listo. Comprobación de Gatekeeper:"
spctl --assess --type execute --verbose=4 "$APP" 2>&1 | head -3 || true
shasum -a 256 "$DMG"
echo "   Distribuir: $DMG"
