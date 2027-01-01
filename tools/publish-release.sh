#!/bin/bash
# Publishes the signed, notarized DMG as a GitHub release, which is also what
# the app's update check reads.
#
# The version and the minimum macOS are read from the built bundle, so they
# can't drift from what you ship. The app parses the "Requiere macOS X.Y" line
# in the notes: don't reword it without changing UpdateManager.parse().
#
#   ./tools/publish-release.sh "Notas de la versión"
#   SKIP_BUILD=1 ./tools/publish-release.sh "…"     # reuse the DMG in dist/
#
# Needs the GitHub CLI, logged in once with `gh auth login`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="Pooldeaddy/PARROTS"
APP="$ROOT/dist/macSpeaker.app"
NOTES="${1:?Uso: publish-release.sh \"Notas de la versión\"}"

command -v gh >/dev/null || { echo "❌ Falta GitHub CLI: https://cli.github.com"; exit 1; }

# The tag must point at the code the DMG was built from.
cd "$ROOT"
[ -z "$(git status --porcelain)" ] || { echo "❌ Hay cambios sin commitear."; exit 1; }
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || { echo "❌ HEAD no coincide con origin/main. Haz push antes."; exit 1; }

[ "${SKIP_BUILD:-0}" = "1" ] || "$ROOT/release.sh"

PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
MIN_SYSTEM="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"
SOURCE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
DMG="$ROOT/dist/macSpeaker-$VERSION.dmg"

[ "$VERSION" = "$SOURCE_VERSION" ] || { echo "❌ dist/ es la $VERSION y el código la $SOURCE_VERSION."; exit 1; }
xcrun stapler validate "$DMG" >/dev/null || { echo "❌ $DMG no está notarizado."; exit 1; }

gh release create "v$VERSION" "$DMG" -R "$REPO" --target "$(git rev-parse HEAD)" \
    --title "macSpeaker $VERSION" --notes "$NOTES

Requiere macOS $MIN_SYSTEM o posterior."
