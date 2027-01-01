# CLAUDE.md — macSpeaker

Guía para agentes. Mantener corta y actualizada. **Léela antes de explorar el repo.**

## Qué es
App macOS de **barra de menús** (Swift + CoreAudio, sin dependencias) que da a macOS lo que
le falta: **volumen por aplicación**, **ecualizador de 10 bandas por dispositivo de salida**,
cambio rápido de entrada/salida y **multi-salida simultánea**.
**Gratuita.** Se distribuye solo por GitHub Releases (`Pooldeaddy/PARROTS`).

**Desde 1.1 todo el audio va por *Core Audio process taps*.** No hay driver que instalar, no
se pide micrófono y **no se toca el dispositivo por defecto**. El driver en C (`Driver/`) se
mantiene solo para desinstalarlo en quien venga de 1.0.

## Comandos
- **Compilar/chequear rápido:** `swift build`
- **Construir el .app:** `./build.sh release` → `macSpeaker.app` (firma ad-hoc, arch nativa)
- **Relanzar para probar:** `pkill -f "macSpeaker.app/Contents/MacOS"; open macSpeaker.app`
- **Regenerar icono:** `./Design/build-icon.sh d` (edita `Design/GenerateIcon.swift`)
- **Release firmado + notarizado:** `./release.sh` → `dist/macSpeaker-<versión>.dmg`
- **Publicar:** `./tools/publish-release.sh "notas"` → release de GitHub con el DMG (necesita `gh`;
  `SKIP_BUILD=1` reutiliza el DMG de `dist/`). Lee versión y macOS mínimo **del bundle**.

## Requisitos y firma
- **macOS 14.4+** obligatorio: los *process taps* (volumen por app) no existen antes.
  `Package.swift` y `LSMinimumSystemVersion` deben coincidir con eso.
- **Developer ID:** `JOSE MANUEL MONTES MENDIA (39A739K44P)`; perfil de notarización
  `macspeaker-notary`. Bundle ID `com.pooldeaddy.macspeaker` — **no cambiarlo**: es la
  identidad TCC y el dominio de UserDefaults.
- `coreaudiod` **no carga un driver sin firmar**. Ad-hoc vale para desarrollo.

## Arquitectura (no re-explorar)
```
Driver/macSpeakerAudio.c      LEGADO (≤1.0). Ya no se compila ni se distribuye.
Sources/macSpeaker/
  macSpeakerApp.swift         MenuBarExtra + AppDelegate (setup, updates)
  Audio/
    CoreAudioHelpers.swift    Wrapper del HAL (CA.value/array/string/set)
    AudioDeviceManager.swift  Enumera, volumen/mute, selección por UID, listeners
    AggregateDeviceManager.swift  Multi-salida (drift correction para Bluetooth)
    AudioTapEngine.swift      tap global + taps por app → ganancias → BiquadEQ → salida
    EngineCoordinator.swift   ÚNICO punto que decide qué debe estar sonando (sync())
    BiquadEQ.swift            10 biquads RBJ, buffers crudos (sin allocs en audio)
    FloatRing.swift           SPSC lock-free, acotado, con corrección de deriva
  AppAudio/                   Volumen por app: monitor de procesos, taps, motor, store
  EQ/                         Modelo, presets, store y EQController (orquestación)
  Settings/                   LoginItem, AppearanceSettings (icono), ventana de ajustes
  Setup/                      Onboarding (1 permiso) + DriverInstaller (solo desinstala)
  Updating/UpdateManager      Consulta la última release de GitHub
  Views/                      MenuContentView, EQPanelView
tools/                        publish-release.sh
```

## Gotchas críticos (aprendidos a base de fallos)

### TCC: un solo permiso, y falla EN SILENCIO
macOS **no da error** si falta: entrega **ceros** (silencio). Si algo "no suena" pero todo
devuelve `status=0`, es esto.
- `NSAudioCaptureUsageDescription` → único permiso necesario desde 1.1.
- Hasta 1.0 hacía falta **además** `NSMicrophoneUsageDescription`, porque capturábamos la
  entrada de un dispositivo. Los taps no lo necesitan: por eso se quitó.
- Depurar leyendo la BD de TCC:
  `sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "select service,auth_value from access where client='com.pooldeaddy.macspeaker'"` (2 = concedido).

### AVAudioEngine NO sirve aquí
No engancha su *input* a nuestro dispositivo virtual (`StartIO` nunca se dispara) y siempre
inicializa su `inputNode`, creando `CADefaultDeviceAggregate-<pid>` que **rompe la salida
Bluetooth**. Todo el camino de audio usa `AudioDeviceIOProc` crudo. No reintroducirlo.

### Audio en tiempo real (Swift 6)
- Los bloques de IO/render **deben** crearse en una fábrica `nonisolated static` que capture
  solo estado `Sendable`. Un closure dentro de un método `@MainActor` hereda el aislamiento
  y hace **SIGTRAP** en el hilo de audio.
- Nada de reservas ni liberaciones en el callback: `Scratch` prealocado, y `BiquadEQ` usa
  buffers crudos con doble búfer (copiar un `Array` bajo el lock provocaba `free()` en audio).

### Taps (el corazón de 1.1)
- Aggregate **SOLO de taps**. Meter el dispositivo de salida como sub-dispositivo desplaza
  la numeración de canales cuando ese dispositivo también tiene entrada (el micro de los
  AirPods) y descuadra el mapeo. Canal `ch` → tap `ch/2` (par = L, impar = R).
- **Hay que excluirse a uno mismo del tap global** o el motor se realimenta: lo que
  escribimos por IOProc SÍ lo captura el tap (verificado: RMS 0.178 → 0.000 al excluirnos).
- Una app con tap propio hay que excluirla también del global, o se mezcla dos veces.
- Orden de los taps = orden de las ganancias: primero los por-app, el global al final.

### Driver (legado ≤1.0, no tocar salvo para migrar)
Quien actualice desde 1.0 llega con el driver instalado **y la salida del sistema apuntando
a él** → silencio. `AudioDeviceManager.migrateAwayFromLegacyDriver()` lo devuelve a un
dispositivo real al arrancar, y Ajustes ofrece desinstalarlo. Las teclas de volumen ya no
necesitan nada especial: la salida por defecto vuelve a ser el dispositivo real.

### Hot-plug (1.1)
Al **aparecer** una salida (Bluetooth/USB/jack) pasa a ser la única y se recuerda lo que
reemplaza; al **desaparecer** se restaura, salvo que el usuario hubiera cambiado a otra cosa.
Lo presente al arrancar no cuenta como "recién conectado". Excluye HDMI/AirPlay/combinados
(`DeviceCategory.followsOnConnect`). Solo salidas. Desactivable en Ajustes
(`audio.autoSwitchOnConnect`). Vive en `AudioDeviceManager.applyHotPlugPolicy()`.

### Bluetooth
Reloj maestro = primer dispositivo **no-Bluetooth**; los seguidores necesitan *drift
compensation*, y hay que fijarla en el **sub-dispositivo interno** del aggregate tras crearlo
(el key del diccionario de creación se ignora). La selección se guarda por **UID**, no por
`AudioObjectID`: al reconectar, el ID cambia.

## Regla de oro al publicar
El tag de la release (`vX.Y.Z`) y la versión del bundle **deben coincidir**, o la app avisará de
una actualización permanentemente. La app lee el macOS mínimo de la línea «Requiere macOS X.Y»
de las notas. `publish-release.sh` rellena ambas cosas a partir del bundle.
