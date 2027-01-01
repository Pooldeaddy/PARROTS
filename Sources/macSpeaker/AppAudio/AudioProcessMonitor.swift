import AppKit
import CoreAudio
import Foundation
import Observation

/// One application that uses CoreAudio, as seen through the process-object API.
struct AudioApp: Identifiable, Equatable {
    let id: pid_t
    let processObjectID: AudioObjectID
    let bundleID: String?
    let name: String
    let icon: NSImage?
    let isPlaying: Bool

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.id == rhs.id && lhs.isPlaying == rhs.isPlaying && lhs.processObjectID == rhs.processObjectID
    }
}

/// Enumerates the apps CoreAudio knows about and tracks which are currently
/// emitting sound. Refreshes on the process-list change and on a light timer.
@MainActor
@Observable
final class AudioProcessMonitor {

    private(set) var apps: [AudioApp] = []

    /// Called whenever the app list changes, so the volume engine can re-sync.
    var onChange: (() -> Void)?

    private var timer: Timer?
    private var listenerInstalled = false
    private let queue = DispatchQueue.main

    init() {
        refresh()
        installListener()
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: - Enumeration

    func refresh() {
        let ids = CA.array(
            AudioObjectID(kAudioObjectSystemObject),
            CA.address(kAudioHardwarePropertyProcessObjectList),
            of: AudioObjectID.self
        )

        var result: [AudioApp] = []
        for id in ids {
            let pid = processPID(id)
            guard pid > 0, let running = NSRunningApplication(processIdentifier: pid) else { continue }
            // Only real, user-facing apps (skip daemons/agents).
            guard running.activationPolicy == .regular else { continue }
            guard let name = running.localizedName, !name.isEmpty else { continue }

            let playing = CA.value(id, CA.address(kAudioProcessPropertyIsRunningOutput), default: UInt32(0)) != 0
            result.append(AudioApp(
                id: pid,
                processObjectID: id,
                bundleID: running.bundleIdentifier,
                name: name,
                icon: running.icon,
                isPlaying: playing
            ))
        }

        // Playing apps first, then alphabetical.
        let sorted = result.sorted {
            if $0.isPlaying != $1.isPlaying { return $0.isPlaying && !$1.isPlaying }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if sorted != apps {
            apps = sorted
            onChange?()
        }
    }

    /// Apps currently emitting sound.
    var playingApps: [AudioApp] { apps.filter(\.isPlaying) }

    // MARK: - Helpers

    private func processPID(_ id: AudioObjectID) -> pid_t {
        CA.value(id, CA.address(kAudioProcessPropertyPID), default: pid_t(-1))
    }

    private func installListener() {
        guard !listenerInstalled else { return }
        var addr = CA.address(kAudioHardwarePropertyProcessObjectList)
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &addr, queue
        ) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        listenerInstalled = status == noErr
    }
}
