import AppKit
import SwiftUI

struct GeneralTab: View {
    @Bindable private var updater = UpdateManager.shared
    @Bindable private var appearance = AppearanceSettings.shared
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var audioGranted = AudioCapturePermission.isGranted
    @State private var legacyDriver = DriverInstaller()
    // Read live by AudioDeviceManager on every device change, so no wiring needed.
    @AppStorage(AudioDeviceManager.autoSwitchDefaultsKey) private var autoSwitch = true

    var body: some View {
        Form {
            Section {
                Toggle("Abrir macSpeaker al iniciar sesión", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, new in
                        loginError = LoginItem.setEnabled(new)
                        // Reflect what the system actually did.
                        launchAtLogin = LoginItem.isEnabled
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.orange)
                } else {
                    Text("La app se iniciará sola y quedará esperando en la barra de menús.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Dispositivos") {
                Toggle("Cambiar a los auriculares al conectarlos", isOn: $autoSwitch)
                Text("Al conectar unos AirPods u otro dispositivo, el sonido pasa solo a él. Al desconectarlo, vuelve a la salida que tenías antes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Icono en la barra de menús") {
                Picker("Icono", selection: $appearance.menuBarIcon) {
                    ForEach(MenuBarIcon.allCases) { icon in
                        Label(icon.displayName, systemImage: icon.symbolName)
                            .tag(icon)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("Permiso de audio") {
                HStack {
                    Image(systemName: audioGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(audioGranted ? .green : .orange)
                    Text(audioGranted ? "Concedido" : "Falta el permiso de grabación de audio")
                        .font(.callout)
                    Spacer()
                    if !audioGranted {
                        Button("Abrir Ajustes") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                Text("macSpeaker lee el audio que sale de tu Mac para ecualizarlo y ajustar el volumen por app. No accede al micrófono.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Only shown to people upgrading from 1.0, who still have the old
            // virtual driver sitting in /Library doing nothing.
            if legacyDriver.isInstalled {
                Section("Driver antiguo") {
                    Text("macSpeaker ya no necesita el driver de audio que instalaba la versión 1.0. Puedes quitarlo.")
                        .font(.callout)
                    if let error = legacyDriver.lastError {
                        Text(error).font(.caption).foregroundStyle(.orange)
                    }
                    HStack {
                        if legacyDriver.isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Desinstalar driver…", role: .destructive) {
                                Task { await legacyDriver.uninstall() }
                            }
                        }
                        Spacer()
                    }
                }
            }

            Section("Actualizaciones") {
                HStack {
                    Text(updateText).font(.callout)
                    Spacer()
                    if updater.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Buscar ahora") {
                            Task { await updater.check(userInitiated: true) }
                        }
                    }
                }
                if case .update(let info) = updater.lastResult {
                    Button("Descargar macSpeaker \(info.version)") {
                        NSWorkspace.shared.open(info.url)
                    }
                    .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = LoginItem.isEnabled
            audioGranted = AudioCapturePermission.isGranted
        }
    }

    private var updateText: String {
        switch updater.lastResult {
        case .update(let info): return "Disponible la versión \(info.version)"
        case .upToDate:         return "Estás en la última versión (\(updater.currentVersion))"
        case .error:            return "No se pudo comprobar"
        case nil:               return "Versión \(updater.currentVersion)"
        }
    }
}
