import SwiftUI
import CoreAudio

/// The panel shown when the user clicks the menu bar icon.
struct MenuContentView: View {
    @Bindable var manager: AudioDeviceManager
    @Bindable var eq: EQController
    @Bindable var appVolume: AppVolumeController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            Divider()

            ApplicationsSection(appVolume: appVolume)

            Divider()

            DeviceSection(
                title: "Salida",
                systemImage: "speaker.wave.2.fill",
                direction: .output,
                devices: manager.outputs,
                manager: manager,
                eq: eq
            )

            Divider()

            DeviceSection(
                title: "Entrada",
                systemImage: "mic.fill",
                direction: .input,
                devices: manager.inputs,
                manager: manager,
                eq: nil
            )

            Divider()

            footer
        }
        .padding(14)
        .frame(width: 350)
    }

    private var header: some View {
        HStack {
            // Mirrors whatever icon the user picked for the menu bar.
            Image(systemName: AppearanceSettings.shared.menuBarIcon.symbolName)
                .foregroundStyle(.tint)
            Text("macSpeaker")
                .font(.title2.weight(.semibold))
            Spacer()
            Button {
                manager.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Actualizar dispositivos")
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                SetupCenter.settings.show()
            } label: {
                Label("Ajustes", systemImage: "gearshape")
                    .frame(maxWidth: .infinity)
            }
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Sonido", systemImage: "speaker.wave.2")
                    .frame(maxWidth: .infinity)
            }
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Salir", systemImage: "power")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}

/// Per-application volume: one row per app that's playing (or already tuned).
private struct ApplicationsSection: View {
    @Bindable var appVolume: AppVolumeController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Aplicaciones", systemImage: "app.badge")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)

            let apps = appVolume.visibleApps
            if apps.isEmpty {
                Text("Ninguna aplicación está emitiendo sonido ahora.")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(apps) { app in
                    AppVolumeRow(app: app, appVolume: appVolume)
                }
            }
        }
    }
}

private struct AppVolumeRow: View {
    let app: AudioApp
    @Bindable var appVolume: AppVolumeController

    private var setting: AppVolumeStore.Setting { appVolume.setting(for: app) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "app.fill").frame(width: 18)
                }
                Text(app.name)
                    .font(.title3)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if app.isPlaying {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
                Spacer(minLength: 4)
                Text("\(Int(setting.gain * 100))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    appVolume.toggleMute(for: app)
                } label: {
                    Image(systemName: setting.muted ? "speaker.slash.fill" : "speaker.fill")
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)

                Slider(
                    value: Binding(
                        get: { Double(setting.volume) },
                        set: { appVolume.setVolume(Float($0), for: app) }
                    ),
                    in: 0...1
                )
                .disabled(setting.muted)
            }
            .padding(.leading, 25)
        }
    }
}

/// A titled group of devices (all inputs or all outputs), split by category.
private struct DeviceSection: View {
    let title: String
    let systemImage: String
    let direction: AudioDirection
    let devices: [AudioDevice]
    @Bindable var manager: AudioDeviceManager
    let eq: EQController?

    private var groups: [(DeviceCategory, [AudioDevice])] {
        Dictionary(grouping: devices, by: \.category)
            .sorted { $0.key.sortOrder < $1.key.sortOrder }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if manager.isCombined(direction) {
                    Label("Combinado", systemImage: "square.stack.3d.up.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }

            if devices.isEmpty {
                Text("No hay dispositivos disponibles.")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(groups, id: \.0) { category, items in
                    Text(category.rawValue.uppercased())
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                    ForEach(items) { device in
                        DeviceRow(device: device, manager: manager, eq: eq)
                    }
                }
            }
        }
    }
}

/// One device: name, active toggle, mute, and a volume slider.
private struct DeviceRow: View {
    let device: AudioDevice
    @Bindable var manager: AudioDeviceManager
    let eq: EQController?

    @State private var showEQ = false

    private var isActive: Bool { manager.isSelected(device) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Name on its own row, volume underneath: keeps the menu narrow
            // even with long device names.
            Button {
                manager.toggleSelection(device)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    Text(device.name)
                        .font(.title3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    // Fallback indicator: what the system is actually playing
                    // through right now, even if it isn't your selection.
                    if !isActive && manager.isSystemDefault(device) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Sonando ahora (temporal)")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Activar o desactivar este dispositivo")

            if device.canSetVolume {
                HStack(spacing: 8) {
                    Button {
                        manager.toggleMute(for: device.id, direction: device.direction)
                    } label: {
                        Image(systemName: manager.isMuted(for: device)
                              ? "speaker.slash.fill" : "speaker.fill")
                            .frame(width: 16)
                    }
                    .buttonStyle(.borderless)

                    Slider(
                        value: Binding(
                            get: { Double(manager.volume(for: device)) },
                            set: { manager.setVolume(Float($0), for: device.id, direction: device.direction) }
                        ),
                        in: 0...1
                    )
                    .disabled(manager.isMuted(for: device))
                }
                .padding(.leading, 24)
            }

            // EQ affordance (output devices only).
            if let eq {
                Button {
                    showEQ.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.vertical.3")
                        Text("Ecualizador")
                        if eq.store.isEnabled(uid: device.uid) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 6))
                                .foregroundStyle(eq.isActive(uid: device.uid) ? .green : .secondary)
                        }
                        Spacer()
                        Image(systemName: showEQ ? "chevron.down" : "chevron.right")
                    }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 22)

                if showEQ {
                    EQPanelView(device: device, eq: eq)
                        .padding(.leading, 22)
                }
            }
        }
    }
}
