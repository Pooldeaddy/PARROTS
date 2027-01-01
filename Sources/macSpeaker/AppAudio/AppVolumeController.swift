import AppKit
import CoreAudio
import Foundation
import Observation

/// UI-facing API for per-application volume. The taps themselves live in the
/// shared engine, alongside the EQ.
@MainActor
@Observable
final class AppVolumeController {

    private let engine: EngineCoordinator
    private let monitor: AudioProcessMonitor
    var store: AppVolumeStore { engine.appStore }

    init(engine: EngineCoordinator, monitor: AudioProcessMonitor) {
        self.engine = engine
        self.monitor = monitor
    }

    /// Apps worth showing: anything currently playing, plus anything already
    /// given a custom volume (so it stays adjustable when paused).
    var visibleApps: [AudioApp] {
        monitor.apps.filter { app in
            app.isPlaying || (app.bundleID.map { store.isControlled($0) } ?? false)
        }
    }

    func setting(for app: AudioApp) -> AppVolumeStore.Setting {
        guard let bundleID = app.bundleID else { return .init() }
        return store.setting(for: bundleID)
    }

    func setVolume(_ volume: Float, for app: AudioApp) {
        guard let bundleID = app.bundleID else { return }
        store.setVolume(volume, bundleID: bundleID)
        engine.sync()
    }

    func toggleMute(for app: AudioApp) {
        guard let bundleID = app.bundleID else { return }
        store.toggleMuted(bundleID: bundleID)
        engine.sync()
    }
}
