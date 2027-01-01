import AppKit
import CoreAudio
import Foundation
import Observation

/// Single owner of the audio graph.
///
/// The EQ and the per-app volumes used to run two separate engines, each with
/// its own taps and its own IOProc on the output device. They are one graph now:
/// a global tap carries everything that isn't individually controlled, per-app
/// taps carry the rest with their own gain, and the EQ is applied to the mix.
///
/// Everything that can change the graph funnels through `sync()`, so there is
/// one place that decides what should be running.
@MainActor
@Observable
final class EngineCoordinator {

    private let engine = AudioTapEngine()
    private let devices: AudioDeviceManager
    private let processes: AudioProcessMonitor
    let eqStore: EQStore
    let appStore: AppVolumeStore

    /// Surfaced to the UI when something stops the engine from running.
    private(set) var lastError: String?
    /// UID of the output whose EQ is live (nil = no EQ running).
    private(set) var activeEQDeviceUID: String?

    init(eqStore: EQStore, appStore: AppVolumeStore,
         devices: AudioDeviceManager, processes: AudioProcessMonitor) {
        self.eqStore = eqStore
        self.appStore = appStore
        self.devices = devices
        self.processes = processes

        processes.onChange = { [weak self] in self?.sync() }

        // Devices change → the output we play to may have changed, and a
        // reconnected device comes back with a fresh AudioObjectID.
        NotificationCenter.default.addObserver(
            forName: AudioDeviceManager.devicesChanged, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }

        // Sleep invalidates taps and IOProcs; rebuild from scratch on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.rebuild()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.engine.stop() } }

        sync()
    }

    var isRunning: Bool { engine.isRunning }

    // MARK: - The single decision point

    func sync() {
        // The output we're feeding is whatever the system is playing through.
        let outputID = devices.defaultOutputID
        let output = devices.outputs.first { $0.id == outputID }

        // EQ applies to the device currently in use, if it has one enabled.
        var preset: EQPreset?
        if let output, eqStore.isEnabled(uid: output.uid) {
            preset = eqStore.config(forUID: output.uid).preset
            activeEQDeviceUID = output.uid
        } else {
            activeEQDeviceUID = nil
        }

        let apps = processes.apps.compactMap { app -> (bundleID: String, process: AudioObjectID, gain: Float)? in
            guard let bundleID = app.bundleID, appStore.isControlled(bundleID) else { return nil }
            return (bundleID, app.processObjectID, appStore.setting(for: bundleID).gain)
        }.sorted { $0.bundleID < $1.bundleID }   // stable channel order

        engine.sync(eqPreset: preset, apps: apps, outputDevice: outputID)

        lastError = (preset != nil || !apps.isEmpty) && !engine.isRunning
            ? "No se pudo iniciar el motor de audio. Revisa el permiso de grabación de audio en Ajustes del Sistema."
            : nil
    }

    /// Force a full rebuild (wake, or anything that invalidates the taps).
    func rebuild() {
        engine.stop()
        processes.refresh()
        devices.reload()
        sync()
    }

    /// Live EQ tweak without rebuilding the graph.
    func eqCurveChanged(for device: AudioDevice) {
        guard activeEQDeviceUID == device.uid else { return }
        engine.apply(preset: eqStore.config(forUID: device.uid).preset)
    }
}
