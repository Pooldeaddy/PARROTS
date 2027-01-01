# macSpeaker

Un controlador de audio **gratuito** para macOS en la barra de menús: volumen por dispositivo y por aplicación, cambio rápido de entrada/salida y un ecualizador de 10 bandas por dispositivo.

**[Descargar la última versión](https://github.com/Pooldeaddy/PARROTS/releases/latest)** · macOS 14.4 o posterior · Apple Silicon e Intel

## Funciones

- **Dispositivos** — volumen y silencio de cada entrada y salida, agrupadas por tipo (integrado, Bluetooth, USB, HDMI…). Cambio de dispositivo activo con un clic.
- **Multi-dispositivo** — reproduce por varias salidas a la vez, con corrección de deriva para Bluetooth.
- **Ecualizador** — 10 bandas y preamplificador, con presets propios, por dispositivo de salida.
- **Volumen por aplicación** — baja o silencia cada app por separado.
- **Auriculares** — al conectarlos, el sonido pasa a ellos; al desconectarlos, vuelve a la salida anterior.

## Instalar

1. Abre el DMG y arrastra macSpeaker a Aplicaciones.
2. Ábrela y concede el permiso de **grabación de audio**. Es el único que necesita: lee el audio que sale del Mac para ecualizarlo y ajustar el volumen por app. No usa el micrófono.

Si falta ese permiso, macOS no da ningún error: entrega silencio.

## Compilar

Requiere macOS 14.4+ y Xcode.

```bash
./build.sh release        # compila y ensambla macSpeaker.app
./Design/build-icon.sh d  # regenera el icono
```

El audio va por *Core Audio process taps*: `app → tap → ganancia → mezcla → ecualizador → salida`.
