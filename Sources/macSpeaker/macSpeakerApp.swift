import AppKit
import SwiftUI

/// Shared setup pieces, so the AppDelegate can show the first-run panel at
/// launch and the menu can reopen it later.
@MainActor
enum SetupCenter {
    static let window = SetupWindow()
    static let settings = SettingsWindow()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            // First run (or after a driver update): walk the user through setup.
            SetupCenter.window.showIfNeeded()

            Task {
                // Throttled update check; only nags for a newer build.
                if let info = await UpdateManager.shared.checkInBackground() {
                    Self.presentUpdate(info)
                }
            }
        }
    }

    @MainActor
    private static func presentUpdate(_ info: UpdateInfo) {
        let alert = NSAlert()
        alert.messageText = "macSpeaker \(info.version) disponible"
        alert.informativeText = info.notes ?? "Hay una versión más reciente de macSpeaker."
        alert.addButton(withTitle: "Descargar")
        alert.addButton(withTitle: "Ahora no")
        alert.addButton(withTitle: "Omitir esta versión")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(info.url)
        case .alertThirdButtonReturn:
            UpdateManager.shared.skip(info)
        default:
            break
        }
    }
}

@main
struct macSpeakerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    @State private var manager: AudioDeviceManager
    @State private var eq: EQController
    @State private var appVolume: AppVolumeController
    @State private var appearance = AppearanceSettings.shared

    init() {
        let devices = AudioDeviceManager()
        let monitor = AudioProcessMonitor()
        // One engine drives both features; the controllers are just its UI face.
        let engine = EngineCoordinator(eqStore: EQStore(), appStore: AppVolumeStore(),
                                       devices: devices, processes: monitor)
        _manager = State(initialValue: devices)
        _eq = State(initialValue: EQController(engine: engine))
        _appVolume = State(initialValue: AppVolumeController(engine: engine, monitor: monitor))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(manager: manager, eq: eq, appVolume: appVolume)
        } label: {
            Image(systemName: appearance.menuBarIcon.symbolName)
        }
        .menuBarExtraStyle(.window)
    }
}
