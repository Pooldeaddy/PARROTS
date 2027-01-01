import Foundation
import Observation

/// Per-application volume/mute settings, keyed by bundle identifier and
/// persisted to UserDefaults. An app is "controlled" (and therefore needs a
/// tap) only when its volume isn't 100 % or it's muted.
@MainActor
@Observable
final class AppVolumeStore {

    struct Setting: Codable, Equatable {
        var volume: Float = 1
        var muted: Bool = false

        var isControlled: Bool { muted || volume < 0.999 }
        /// Effective linear gain applied to the app's audio.
        var gain: Float { muted ? 0 : max(0, min(1, volume)) }
    }

    private(set) var settings: [String: Setting] = [:]

    /// Bumped whenever the *set* of controlled apps changes (needs a rebuild) vs.
    /// a plain volume tweak (live update).
    private(set) var controlledRevision = 0
    private(set) var volumeRevision = 0

    private let defaults: UserDefaults
    private let key = "appVolumes"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func setting(for bundleID: String) -> Setting {
        settings[bundleID] ?? Setting()
    }

    func isControlled(_ bundleID: String) -> Bool {
        setting(for: bundleID).isControlled
    }

    var controlledBundleIDs: Set<String> {
        Set(settings.filter { $0.value.isControlled }.map(\.key))
    }

    func setVolume(_ volume: Float, bundleID: String) {
        var s = setting(for: bundleID)
        let wasControlled = s.isControlled
        s.volume = max(0, min(1, volume))
        apply(s, bundleID: bundleID, wasControlled: wasControlled)
    }

    func setMuted(_ muted: Bool, bundleID: String) {
        var s = setting(for: bundleID)
        let wasControlled = s.isControlled
        s.muted = muted
        apply(s, bundleID: bundleID, wasControlled: wasControlled)
    }

    func toggleMuted(bundleID: String) {
        setMuted(!setting(for: bundleID).muted, bundleID: bundleID)
    }

    private func apply(_ s: Setting, bundleID: String, wasControlled: Bool) {
        settings[bundleID] = s
        if s.isControlled != wasControlled {
            controlledRevision &+= 1   // membership changed → engine must rebuild taps
        } else {
            volumeRevision &+= 1       // same membership → live gain update
        }
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }

    private func load() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: Setting].self, from: data) {
            settings = decoded
        }
    }
}
