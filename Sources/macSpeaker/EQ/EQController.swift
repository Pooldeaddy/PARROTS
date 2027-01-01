import CoreAudio
import Foundation
import Observation

/// UI-facing API for the per-device equaliser.
///
/// Since 1.1 the audio path is a global process tap rather than a virtual
/// driver, so this no longer routes anything: it edits the stored curve and
/// asks the coordinator to re-sync. No default-device hijack means nothing to
/// repair when a device disappears or the app is force-quit.
@MainActor
@Observable
final class EQController {

    private let engine: EngineCoordinator
    var store: EQStore { engine.eqStore }

    init(engine: EngineCoordinator) {
        self.engine = engine
    }

    /// Whether this device's EQ is the one currently being applied.
    func isActive(uid: String) -> Bool { engine.activeEQDeviceUID == uid }

    var lastError: String? { engine.lastError }

    func setEnabled(_ enabled: Bool, for device: AudioDevice) {
        store.setEnabled(enabled, uid: device.uid)
        engine.sync()
    }

    /// A preset swap or a band drag: update the running curve without rebuilding.
    func presetChanged(for device: AudioDevice) {
        engine.eqCurveChanged(for: device)
    }
}
