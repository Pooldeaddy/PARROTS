import Foundation
import Observation

/// Owns EQ state: the per-output-device configuration and the user's custom
/// presets, persisted to `UserDefaults` as JSON. UI reads/writes through here;
/// the audio engine observes `config(forUID:)` to know what curve to apply.
@MainActor
@Observable
final class EQStore {

    private(set) var customPresets: [EQPreset] = []
    /// Keyed by output device UID.
    private(set) var deviceConfigs: [String: DeviceEQConfig] = [:]

    /// Bumped whenever a device's live curve changes, so observers can react.
    private(set) var revision: Int = 0

    private let defaults: UserDefaults
    private let customKey = "eq.customPresets"
    private let configKey = "eq.deviceConfigs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: - Queries

    /// All presets available to pick from: built-ins first, then custom.
    var allPresets: [EQPreset] { EQPresets.builtIn + customPresets }

    func config(forUID uid: String) -> DeviceEQConfig {
        deviceConfigs[uid] ?? .disabled
    }

    func isEnabled(uid: String) -> Bool {
        deviceConfigs[uid]?.enabled ?? false
    }

    /// UIDs of devices that currently have EQ switched on.
    var enabledUIDs: [String] {
        deviceConfigs.filter { $0.value.enabled }.map(\.key)
    }

    // MARK: - Mutations

    func setEnabled(_ enabled: Bool, uid: String) {
        var cfg = config(forUID: uid)
        cfg.enabled = enabled
        deviceConfigs[uid] = cfg
        bump()
    }

    func apply(preset: EQPreset, uid: String) {
        var cfg = config(forUID: uid)
        // Copy the curve in; keep the device's own enabled flag.
        cfg.preset = preset
        deviceConfigs[uid] = cfg
        bump()
    }

    func setBandGain(_ gain: Float, band: Int, uid: String) {
        guard band >= 0, band < EQConstants.bandCount else { return }
        var cfg = config(forUID: uid)
        var preset = cfg.preset
        preset.gains[band] = clamp(gain)
        // Editing a curve detaches it from a built-in identity.
        preset = detachIfBuiltIn(preset)
        cfg.preset = preset
        deviceConfigs[uid] = cfg
        bump()
    }

    func setPreamp(_ preamp: Float, uid: String) {
        var cfg = config(forUID: uid)
        var preset = cfg.preset
        preset.preamp = clamp(preamp)
        preset = detachIfBuiltIn(preset)
        cfg.preset = preset
        deviceConfigs[uid] = cfg
        bump()
    }

    func resetToFlat(uid: String) {
        apply(preset: .flat, uid: uid)
    }

    // MARK: - Custom presets

    /// Save the device's current curve as a new named custom preset.
    @discardableResult
    func saveCurrentAsCustom(named name: String, uid: String) -> EQPreset {
        let current = config(forUID: uid).preset
        let preset = EQPreset(name: name, gains: current.gains, preamp: current.preamp, isBuiltIn: false)
        customPresets.append(preset)
        // Attach the device to the freshly saved preset identity.
        apply(preset: preset, uid: uid)
        persist()
        return preset
    }

    func deleteCustom(id: String) {
        customPresets.removeAll { $0.id == id }
        persist()
        bump()
    }

    // MARK: - Helpers

    private func clamp(_ v: Float) -> Float {
        min(EQConstants.maxGain, max(EQConstants.minGain, v))
    }

    /// When the user edits a built-in preset, turn it into an unsaved custom
    /// curve so we never mutate the shared built-in identity.
    private func detachIfBuiltIn(_ preset: EQPreset) -> EQPreset {
        guard preset.isBuiltIn else { return preset }
        return EQPreset(name: "Personalizado", gains: preset.gains, preamp: preset.preamp, isBuiltIn: false)
    }

    private func bump() {
        revision &+= 1
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(customPresets) {
            defaults.set(data, forKey: customKey)
        }
        if let data = try? encoder.encode(deviceConfigs) {
            defaults.set(data, forKey: configKey)
        }
    }

    private func load() {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: customKey),
           let presets = try? decoder.decode([EQPreset].self, from: data) {
            customPresets = presets
        }
        if let data = defaults.data(forKey: configKey),
           let configs = try? decoder.decode([String: DeviceEQConfig].self, from: data) {
            deviceConfigs = configs
        }
    }
}
