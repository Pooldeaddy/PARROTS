#!/bin/bash
# Builds macSpeaker from source and opens it. No admin password needed.
#   ./install.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/macSpeaker.app"

"$ROOT/build.sh" release

cat <<'EOF'

La primera vez, concede el permiso de GRABACIÓN DE AUDIO.
Sin él macOS no da error: simplemente entrega silencio.

Para que pueda arrancar al iniciar sesión, mueve macSpeaker.app
a /Applications y actívalo en los Ajustes de la app.
EOF

open "$APP"
