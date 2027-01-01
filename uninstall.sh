#!/bin/bash
# Removes the audio driver that macSpeaker 1.0 installed (1.1+ has none).
#   ./uninstall.sh
set -euo pipefail

echo "▶ Cerrando la app…"
pkill -f "macSpeaker.app/Contents/MacOS" 2>/dev/null || true

echo "▶ Quitando el driver (te pedirá tu contraseña)…"
sudo rm -rf /Library/Audio/Plug-Ins/HAL/macSpeakerAudio.driver

echo "▶ Reiniciando CoreAudio…"
sudo killall coreaudiod
sleep 2

echo "✅ Driver desinstalado. Tu audio vuelve a la normalidad."
echo "   (La app en sí puedes borrarla arrastrándola a la papelera.)"
