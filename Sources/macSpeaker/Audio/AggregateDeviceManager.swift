import CoreAudio
import Foundation

/// Creates and tears down CoreAudio aggregate / multi-output devices so the
/// user can drive several physical devices at once.
///
/// - For **output** we build a *stacked* aggregate (a "Multi-Output Device"):
///   the same audio is duplicated to every sub-device.
/// - For **input** we build a standard aggregate that merges the sources.
///
/// The app owns at most one aggregate per direction and always cleans up the
/// previous one before creating a new one.
@MainActor
final class AggregateDeviceManager {

    private var outputAggregateID: AudioObjectID = kAudioObjectUnknown
    private var inputAggregateID: AudioObjectID = kAudioObjectUnknown

    private let outputUID = "com.pooldeaddy.macspeaker.multiout"
    private let inputUID  = "com.pooldeaddy.macspeaker.multiin"

    /// Returns the aggregate id currently owned for a direction (or unknown).
    func aggregateID(for direction: AudioDirection) -> AudioObjectID {
        direction == .output ? outputAggregateID : inputAggregateID
    }

    func isAggregate(_ id: AudioObjectID) -> Bool {
        id != kAudioObjectUnknown && (id == outputAggregateID || id == inputAggregateID)
    }

    // MARK: - Build

    /// Builds (or rebuilds) an aggregate from the given devices and returns its
    /// id, or nil on failure.
    ///
    /// The clock master is the first **non-Bluetooth** sub-device when possible
    /// (Bluetooth clocks are unstable), and every follower gets drift
    /// compensation — the key fix that stops Bluetooth outputs going silent in
    /// a multi-output setup.
    @discardableResult
    func buildAggregate(
        direction: AudioDirection,
        subDevices: [AudioDevice]
    ) -> AudioObjectID? {
        // Always start clean so we never leak stale aggregates.
        destroyAggregate(direction: direction)
        guard subDevices.count >= 2 else { return nil }

        let stacked = direction == .output
        let name = stacked ? "macSpeaker · Salida combinada" : "macSpeaker · Entrada combinada"
        let uid = direction == .output ? outputUID : inputUID

        // Prefer a stable (wired/built-in) device as the clock master.
        let master = subDevices.first(where: { $0.category != .bluetooth }) ?? subDevices[0]

        let subDeviceList: [[String: Any]] = subDevices.map {
            [kAudioSubDeviceUIDKey as String: $0.uid]
        }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: name,
            kAudioAggregateDeviceUIDKey as String: uid,
            kAudioAggregateDeviceSubDeviceListKey as String: subDeviceList,
            kAudioAggregateDeviceMainSubDeviceKey as String: master.uid,
            // Stacked = duplicate audio to every sub-device (multi-output).
            kAudioAggregateDeviceIsStackedKey as String: stacked ? 1 : 0,
            // Visible in the system so the user can recognise it.
            kAudioAggregateDeviceIsPrivateKey as String: 0
        ]

        var newID: AudioObjectID = kAudioObjectUnknown
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newID)
        guard status == noErr, newID != kAudioObjectUnknown else {
            return nil
        }

        if direction == .output { outputAggregateID = newID } else { inputAggregateID = newID }

        // Drift compensation must be set on the aggregate's *internal* sub-device
        // objects after creation (the key is ignored in the creation dict). This
        // is what keeps the Bluetooth follower in sync instead of going silent.
        applyDriftCompensation(aggregateID: newID, master: master)

        return newID
    }

    /// Enables drift compensation on every follower sub-device of the aggregate.
    private func applyDriftCompensation(aggregateID: AudioObjectID, master: AudioDevice) {
        let owned = CA.array(
            aggregateID,
            CA.address(kAudioObjectPropertyOwnedObjects),
            of: AudioObjectID.self
        )
        for obj in owned {
            let cls = CA.value(obj, CA.address(kAudioObjectPropertyClass), default: AudioClassID(0))
            guard cls == kAudioSubDeviceClassID else { continue }
            let objUID = CA.string(obj, CA.address(kAudioDevicePropertyDeviceUID))
            let objName = CA.string(obj, CA.address(kAudioObjectPropertyName))
            // Skip the clock master; correct everyone else.
            if objUID == master.uid || objName == master.name { continue }
            CA.set(obj, CA.address(kAudioSubDevicePropertyDriftCompensation), UInt32(1))
        }
    }

    /// The UIDs currently backing the owned aggregate for a direction, so the
    /// caller can tell whether it already matches the desired selection.
    func subDeviceUIDs(for direction: AudioDirection) -> [String] {
        let id = aggregateID(for: direction)
        guard id != kAudioObjectUnknown else { return [] }
        var addr = CA.address(kAudioAggregateDevicePropertyFullSubDeviceList)
        var size = UInt32(MemoryLayout<CFArray?>.size)
        var arr: Unmanaged<CFArray>?
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &arr) == noErr,
              let list = arr?.takeRetainedValue() as? [String] else { return [] }
        return list
    }

    // MARK: - Destroy

    func destroyAggregate(direction: AudioDirection) {
        let id = direction == .output ? outputAggregateID : inputAggregateID
        guard id != kAudioObjectUnknown else { return }
        AudioHardwareDestroyAggregateDevice(id)
        if direction == .output { outputAggregateID = kAudioObjectUnknown }
        else { inputAggregateID = kAudioObjectUnknown }
    }

    func destroyAll() {
        destroyAggregate(direction: .output)
        destroyAggregate(direction: .input)
    }

    /// Removes any aggregates left over from a previous run of the app
    /// (matched by our reserved UIDs) so they don't accumulate.
    func cleanupOrphans() {
        let all = CA.array(
            AudioObjectID(kAudioObjectSystemObject),
            CA.address(kAudioHardwarePropertyDevices),
            of: AudioObjectID.self
        )
        for id in all {
            guard let uid = CA.string(id, CA.address(kAudioDevicePropertyDeviceUID)) else { continue }
            if uid == outputUID || uid == inputUID {
                AudioHardwareDestroyAggregateDevice(id)
            }
        }
    }
}
