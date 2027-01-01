#!/bin/bash
# Installs macSpeaker on this Mac: builds the app + driver, puts the driver in
# place and restarts CoreAudio. Run it once per machine.
#
#   ./install.sh
#
# Needs your admin password (the audio driver lives in a system folder).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DRIVER_SRC="$ROOT/macSpeakerAudio.driver"
DRIVER_DST="/Library/Audio/Plug-Ins/HAL"
APP="$ROOT/macSpeaker.app"

echo "╭──────────────────────────────────────────╮"
echo "│  macSpeaker · instalación                │"
echo "╰──────────────────────────────────────────╯"

# 1. Build ------------------------------------------------------------------
echo ""
echo "▶ 1/4  Compilando la app…"
"$ROOT/build.sh" release >/dev/null
echo "   ✅ $APP"

echo "▶ 2/4  Compilando el driver de audio…"
"$ROOT/build-driver.sh" >/dev/null
echo "   ✅ $DRIVER_SRC"

# 2. Install the driver (needs sudo) ----------------------------------------
echo ""
echo "▶ 3/4  Instalando el driver (te pedirá tu contraseña de administrador)…"
sudo rm -rf "$DRIVER_DST/macSpeakerAudio.driver"
sudo cp -R "$DRIVER_SRC" "$DRIVER_DST/"
echo "   ✅ instalado en $DRIVER_DST"

echo "▶ 4/4  Reiniciando CoreAudio (el sonido se cortará 1-2 s)…"
sudo killall coreaudiod
sleep 3

# 3. Verify -----------------------------------------------------------------
echo ""
if system_profiler SPAudioDataType 2>/dev/null | grep -q "macSpeaker Audio"; then
    echo "✅ El dispositivo «macSpeaker Audio» está activo."
else
    echo "⚠️  No veo «macSpeaker Audio» todavía. Espera unos segundos y comprueba"
    echo "    en Ajustes del Sistema › Sonido. Si no aparece, reinicia el Mac."
fi

cat <<'EOF'

──────────────────────────────────────────────
Queda un paso que solo puedes dar tú (macOS lo
exige por privacidad). Abre la app y:

  • Al activar el ECUALIZADOR por primera vez,
    concede el permiso de MICRÓFONO.
  • Al bajar el volumen de una APP por primera
    vez, concede el permiso de GRABACIÓN DE
    AUDIO (captura del audio de apps).

Si no aparecen los diálogos, actívalos a mano en
Ajustes del Sistema › Privacidad y seguridad.

Sin esos permisos macOS NO da error: simplemente
entrega silencio.
──────────────────────────────────────────────

Para que arranque sola al encender el Mac:
  1. Mueve macSpeaker.app a /Applications
  2. Ajustes del Sistema › General › Ítems de inicio

EOF

echo "▶ Abriendo la app…"
open "$APP"
