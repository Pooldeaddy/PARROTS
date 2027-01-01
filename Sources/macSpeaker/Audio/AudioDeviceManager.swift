import AppKit
import CoreAudio
import Foundation
import Observation

/// Central hub: enumerates CoreAudio devices, reflects live volume/mute/default
/// state, and pushes changes to it. Observed by the SwiftUI menu.
@MainActor
@Observable
final class AudioDeviceManager {

    // Published state -------------------------------------------------------
    private(set) var outputs: [AudioDevice] = []
    private(set) var inputs: [AudioDevice] = []
    private(set) var defaultOutputID: AudioObjectID = kAudioObjectUnknown
    private(set) var defaultInputID: AudioObjectID = kAudioObjectUnknown

    /// The user's intent, tracked by device **UID** so it survives a
    /// disconnect/reconnect (a Bluetooth device gets a fresh AudioObjectID each
    /// time it reconnects, but its UID is stable). When 2+ selected devices are
    /// present we route them through an aggregate; a single one becomes the
    /// system default.
    private(set) var selectedOutputUIDs: Set<String> = []
    private(set) var selectedInputUIDs: Set<String> = []

    let aggregates = AggregateDeviceManager()

    /// Guards against the reload→reconcile→(CoreAudio change)→reload loop.
    private var isReconciling = false

    /// Output UIDs present at the previous enumeration. `nil` until the first
    /// one completes, so devices already there at launch don't count as
    /// "just plugged in".
    private var knownOutputUIDs: Set<String>?

    /// Hot-plug bookkeeping: a device we switched to automatically → the
    /// selection it replaced, so unplugging it puts things back.
    private var autoSwitchPrevious: [String: Set<String>] = [:]

    /// User preference: follow a newly connected device (AirPods, a headset…)
    /// the way macOS does, and return to the previous output when it goes.
    static let autoSwitchDefaultsKey = "audio.autoSwitchOnConnect"
    var autoSwitchOnConnect: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoSwitchDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoSwitchDefaultsKey) }
    }

    /// The virtual driver shipped up to 1.0. The audio path no longer uses it,
    /// but anyone upgrading still has it installed, so keep it out of the lists
    /// (and let Settings offer to remove it).
    static let driverUID = "macSpeakerAudio:0"
    private(set) var driverDeviceID: AudioObjectID = kAudioObjectUnknown
    var hasLegacyDriver: Bool { driverDeviceID != kAudioObjectUnknown }

    /// Posted after every device re-enumeration. The EQ and per-app engines both
    /// listen: they need to notice when the device they're driving vanished or
    /// came back with a fresh AudioObjectID — while routing is suspended nothing
    /// else repairs the output path.
    static let devicesChanged = Notification.Name("macSpeaker.devicesChanged")

    /// Cached volume/mute so the UI has values without re-reading on every draw.
    /// Keyed by (device, direction) so duplex devices don't collide.
    struct DeviceKey: Hashable {
        let id: AudioObjectID
        let direction: AudioDirection
    }
    private(set) var volume: [DeviceKey: Float] = [:]
    private(set) var muted: [DeviceKey: Bool] = [:]

    func volume(for device: AudioDevice) -> Float {
        volume[DeviceKey(id: device.id, direction: device.direction)] ?? 0
    }
    func isMuted(for device: AudioDevice) -> Bool {
        muted[DeviceKey(id: device.id, direction: device.direction)] ?? false
    }

    // Listener bookkeeping --------------------------------------------------
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let listenerQueue = DispatchQueue.main

    init() {
        aggregates.cleanupOrphans()
        reload()
        migrateAwayFromLegacyDriver()
        seedSelectionFromDefaults()
        installSystemListeners()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForQuit() }
        }
    }

    /// Up to 1.0 the EQ worked by making our virtual driver the system output.
    /// Someone upgrading with the EQ on would land here with the output still
    /// pointing at a driver nothing is feeding any more — i.e. silence. Hand it
    /// back to a real device.
    private func migrateAwayFromLegacyDriver() {
        guard hasLegacyDriver, defaultOutputID == driverDeviceID,
              let fallback = outputs.first else { return }
        setDefaultDevice(fallback.id, direction: .output)
        selectedOutputUIDs = [fallback.uid]
    }

    /// Restore a normal default device and remove combined devices on quit.
    func prepareForQuit() {
        for direction in [AudioDirection.output, .input] where isCombined(direction) {
            if let firstReal = presentSelected(direction).first {
                setDefaultDevice(firstReal.id, direction: direction)
            }
        }
        aggregates.destroyAll()
    }

    /// On launch, mirror whatever the system currently uses as defaults.
    private func seedSelectionFromDefaults() {
        if let out = outputs.first(where: { $0.id == defaultOutputID }) {
            selectedOutputUIDs = [out.uid]
        }
        if let inp = inputs.first(where: { $0.id == defaultInputID }) {
            selectedInputUIDs = [inp.uid]
        }
    }

    // MARK: - Enumeration

    func reload() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let deviceIDs = CA.array(
            systemObject,
            CA.address(kAudioHardwarePropertyDevices),
            of: AudioObjectID.self
        )

        var newOutputs: [AudioDevice] = []
        var newInputs: [AudioDevice] = []

        for id in deviceIDs {
            if let dev = makeDevice(id: id, direction: .output) {
                newOutputs.append(dev)
                volume[DeviceKey(id: id, direction: .output)] = readVolume(id, .output)
                muted[DeviceKey(id: id, direction: .output)] = readMute(id, .output)
            }
            if let dev = makeDevice(id: id, direction: .input) {
                newInputs.append(dev)
                volume[DeviceKey(id: id, direction: .input)] = readVolume(id, .input)
                muted[DeviceKey(id: id, direction: .input)] = readMute(id, .input)
            }
        }

        // Track the legacy driver so it stays out of the user-facing lists.
        driverDeviceID = newOutputs.first { $0.uid == Self.driverUID }?.id ?? kAudioObjectUnknown

        // Hide the app's own aggregates and the EQ driver from the toggle lists;
        // they are implementation details, not user-facing choices.
        var hidden: Set<AudioObjectID> = [
            aggregates.aggregateID(for: .output),
            aggregates.aggregateID(for: .input)
        ]
        if driverDeviceID != kAudioObjectUnknown { hidden.insert(driverDeviceID) }
        outputs = sort(newOutputs.filter { !hidden.contains($0.id) })
        inputs = sort(newInputs.filter { !hidden.contains($0.id) })
        defaultOutputID = readDefaultDevice(.output)
        defaultInputID = readDefaultDevice(.input)

        // Note: we deliberately do NOT prune selections for devices that just
        // disappeared. Keeping the UID means that when the device comes back
        // (e.g. you put your AirPods on again) it is restored automatically.

        // Watch each device's own volume/mute so external changes (AirPods wheel,
        // media keys, Sound settings) are reflected live in the UI.
        refreshDeviceListeners()

        // Follow whatever just got plugged in, and fall back when it leaves.
        applyHotPlugPolicy()

        // Bring CoreAudio routing back in line with the current selection — this
        // repairs a zombie aggregate after a disconnect and re-activates a
        // device the moment it reconnects.
        reconcileRouting()

        NotificationCenter.default.post(name: Self.devicesChanged, object: self)
    }

    private func sort(_ devices: [AudioDevice]) -> [AudioDevice] {
        devices.sorted {
            if $0.category.sortOrder != $1.category.sortOrder {
                return $0.category.sortOrder < $1.category.sortOrder
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Builds an `AudioDevice` for the given direction, or nil if the device
    /// has no channels on that side.
    private func makeDevice(id: AudioObjectID, direction: AudioDirection) -> AudioDevice? {
        let channels = channelCount(id, direction)
        guard channels > 0 else { return nil }

        // Skip devices macOS marks hidden, and the private per-process aggregates
        // CoreAudio spins up for AVAudioEngine (e.g. "CADefaultDeviceAggregate-…").
        if CA.value(id, CA.address(kAudioDevicePropertyIsHidden), default: UInt32(0)) != 0 {
            return nil
        }
        let uid = CA.string(id, CA.address(kAudioDevicePropertyDeviceUID)) ?? "\(id)"
        let name = CA.string(id, CA.address(kAudioObjectPropertyName)) ?? "Dispositivo \(id)"
        if uid.hasPrefix("CADefaultDeviceAggregate") || name.hasPrefix("CADefaultDeviceAggregate") {
            return nil
        }
        // Our own internal aggregates (combined output, per-app volume) are
        // plumbing, not devices the user should see or pick.
        if uid.hasPrefix("com.pooldeaddy.macspeaker") {
            return nil
        }

        let category = category(for: id)
        let canSet = volumeIsSettable(id, direction)

        return AudioDevice(
            id: id,
            uid: uid,
            name: name,
            direction: direction,
            category: category,
            channelCount: channels,
            canSetVolume: canSet
        )
    }

    // MARK: - Channel counting

    /// Total channels available on a device for a direction, via its stream config.
    private func channelCount(_ id: AudioObjectID, _ direction: AudioDirection) -> Int {
        var addr = CA.address(kAudioDevicePropertyStreamConfiguration, direction.scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }

        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var total = 0
        for buffer in bufferList {
            total += Int(buffer.mNumberChannels)
        }
        return total
    }

    // MARK: - Category detection

    private func category(for id: AudioObjectID) -> DeviceCategory {
        let transport = CA.value(
            id,
            CA.address(kAudioDevicePropertyTransportType),
            default: UInt32(0)
        )
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .display
        case kAudioDeviceTransportTypeAirPlay:
            return .airplay
        case kAudioDeviceTransportTypeAggregate:
            return .aggregate
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .other
        }
    }

    // MARK: - Volume

    /// Reads a normalised 0…1 volume, trying the main element then averaging channels.
    private func readVolume(_ id: AudioObjectID, _ direction: AudioDirection) -> Float {
        let mainAddr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, kAudioObjectPropertyElementMain)
        if CA.has(id, mainAddr) {
            return CA.value(id, mainAddr, default: Float(0))
        }
        // Fall back to per-channel volume (channels 1 & 2).
        var sum: Float = 0
        var counted = 0
        for channel in UInt32(1)...UInt32(2) {
            let addr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, channel)
            if CA.has(id, addr) {
                sum += CA.value(id, addr, default: Float(0))
                counted += 1
            }
        }
        return counted > 0 ? sum / Float(counted) : 0
    }

    private func volumeIsSettable(_ id: AudioObjectID, _ direction: AudioDirection) -> Bool {
        let mainAddr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, kAudioObjectPropertyElementMain)
        if CA.isSettable(id, mainAddr) { return true }
        for channel in UInt32(1)...UInt32(2) {
            let addr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, channel)
            if CA.isSettable(id, addr) { return true }
        }
        return false
    }

    /// Sets 0…1 volume on the main element or, failing that, each channel.
    func setVolume(_ value: Float, for id: AudioObjectID, direction: AudioDirection) {
        let clamped = max(0, min(1, value))
        let mainAddr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, kAudioObjectPropertyElementMain)
        if CA.isSettable(id, mainAddr) {
            CA.set(id, mainAddr, clamped)
        } else {
            for channel in UInt32(1)...UInt32(2) {
                let addr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, channel)
                if CA.isSettable(id, addr) {
                    CA.set(id, addr, clamped)
                }
            }
        }
        volume[DeviceKey(id: id, direction: direction)] = clamped
    }

    // MARK: - Mute

    private func readMute(_ id: AudioObjectID, _ direction: AudioDirection) -> Bool {
        let addr = CA.address(kAudioDevicePropertyMute, direction.scope, kAudioObjectPropertyElementMain)
        guard CA.has(id, addr) else { return false }
        return CA.value(id, addr, default: UInt32(0)) != 0
    }

    func setMute(_ mute: Bool, for id: AudioObjectID, direction: AudioDirection) {
        let addr = CA.address(kAudioDevicePropertyMute, direction.scope, kAudioObjectPropertyElementMain)
        if CA.isSettable(id, addr) {
            CA.set(id, addr, UInt32(mute ? 1 : 0))
            muted[DeviceKey(id: id, direction: direction)] = mute
        }
    }

    func toggleMute(for id: AudioObjectID, direction: AudioDirection) {
        let current = muted[DeviceKey(id: id, direction: direction)] ?? false
        setMute(!current, for: id, direction: direction)
    }

    // MARK: - Default device

    private func readDefaultDevice(_ direction: AudioDirection) -> AudioObjectID {
        let selector = direction == .output
            ? kAudioHardwarePropertyDefaultOutputDevice
            : kAudioHardwarePropertyDefaultInputDevice
        return CA.value(
            AudioObjectID(kAudioObjectSystemObject),
            CA.address(selector),
            default: AudioObjectID(kAudioObjectUnknown)
        )
    }

    func setDefaultDevice(_ id: AudioObjectID, direction: AudioDirection) {
        let selector = direction == .output
            ? kAudioHardwarePropertyDefaultOutputDevice
            : kAudioHardwarePropertyDefaultInputDevice
        CA.set(AudioObjectID(kAudioObjectSystemObject), CA.address(selector), id)
        if direction == .output { defaultOutputID = id } else { defaultInputID = id }
    }

    // MARK: - Multi-device selection

    func isSelected(_ device: AudioDevice) -> Bool {
        selection(for: device.direction).contains(device.uid)
    }

    /// Whether this device is the live system default right now — used to show
    /// "playing here" when a fallback device differs from the selection (e.g.
    /// while your selected AirPods are momentarily disconnected).
    func isSystemDefault(_ device: AudioDevice) -> Bool {
        device.id == (device.direction == .output ? defaultOutputID : defaultInputID)
    }

    private func selection(for direction: AudioDirection) -> Set<String> {
        direction == .output ? selectedOutputUIDs : selectedInputUIDs
    }

    private func setSelection(_ uids: Set<String>, direction: AudioDirection) {
        if direction == .output { selectedOutputUIDs = uids } else { selectedInputUIDs = uids }
    }

    /// Devices that are both selected *and* currently present.
    private func presentSelected(_ direction: AudioDirection) -> [AudioDevice] {
        let sel = selection(for: direction)
        return (direction == .output ? outputs : inputs).filter { sel.contains($0.uid) }
    }

    /// Hot-plug: a device that just appeared becomes the only output, and when
    /// it disappears the selection it replaced comes back. This is what macOS
    /// does on its own with AirPods; without it we'd fight the system and drag
    /// the output back to the speakers the moment the AirPods connect.
    ///
    /// Outputs only — inputs are left to the user (and to macOS).
    private func applyHotPlugPolicy() {
        let present = Set(outputs.map(\.uid))
        defer { knownOutputUIDs = present }
        guard autoSwitchOnConnect, let known = knownOutputUIDs else { return }

        // Gone: if we had switched to it and were still using it, go back.
        for uid in known.subtracting(present) {
            guard let previous = autoSwitchPrevious.removeValue(forKey: uid) else { continue }
            // The user moved on to something else meanwhile: nothing to undo.
            guard selectedOutputUIDs.contains(uid) else { continue }
            let restored = previous.intersection(present)
            if !restored.isEmpty {
                selectedOutputUIDs = restored
            } else if let fallback = outputs.first(where: { $0.id == defaultOutputID }) ?? outputs.first {
                // What it replaced is gone too: take whatever the system fell back to.
                selectedOutputUIDs = [fallback.uid]
            }
        }

        // New: use only this one, remembering what it replaces. Ignore things
        // that "appear" without anyone plugging them in (AirPlay speakers on the
        // network, a display's HDMI audio, our own aggregates).
        for device in outputs where !known.contains(device.uid) && device.category.followsOnConnect {
            // Remember only what is actually playable now: a selection can still
            // carry this same device from before it was unplugged.
            autoSwitchPrevious[device.uid] = selectedOutputUIDs
                .intersection(present)
                .subtracting([device.uid])
            selectedOutputUIDs = [device.uid]
        }
    }

    /// Toggle a device in/out of the active set for its direction, then re-apply
    /// the routing (single default vs. combined aggregate).
    func toggleSelection(_ device: AudioDevice) {
        var set = selection(for: device.direction)
        if set.contains(device.uid) {
            // There must always be at least one active device: refuse to
            // deselect the last present one.
            let remainingPresent = (device.direction == .output ? outputs : inputs)
                .filter { set.contains($0.uid) && $0.uid != device.uid }
            if remainingPresent.isEmpty { return }
            set.remove(device.uid)
        } else {
            // Adding a device is a fresh choice: drop any selected UIDs that are
            // not currently present, so a still-remembered but unplugged device
            // (e.g. AirPods you took off) doesn't silently form a combo.
            let presentUIDs = Set((device.direction == .output ? outputs : inputs).map(\.uid))
            set.formIntersection(presentUIDs)
            set.insert(device.uid)
        }
        setSelection(set, direction: device.direction)
        reconcileRouting()
    }

    /// Make CoreAudio routing match the current selection for both directions.
    /// Idempotent: when the live state already matches, it makes no changes,
    /// which is what keeps it from looping against the property listeners.
    private func reconcileRouting() {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }
        reconcile(direction: .output)
        reconcile(direction: .input)
    }

    private func reconcile(direction: AudioDirection) {
        let chosen = presentSelected(direction)
        let currentDefault = direction == .output ? defaultOutputID : defaultInputID
        let aggID = aggregates.aggregateID(for: direction)

        switch chosen.count {
        case 0:
            // No selected device is present right now (e.g. your only selected
            // device is disconnected). Drop any aggregate but leave the system's
            // own fallback in place, and — crucially — keep the selection intact
            // so the device is restored automatically when it reconnects.
            if aggID != kAudioObjectUnknown {
                aggregates.destroyAggregate(direction: direction)
            }

        case 1:
            if aggID != kAudioObjectUnknown {
                aggregates.destroyAggregate(direction: direction)
            }
            if currentDefault != chosen[0].id {
                setDefaultDevice(chosen[0].id, direction: direction)
            }

        default:
            let desired = Set(chosen.map(\.uid))
            let live = Set(aggregates.subDeviceUIDs(for: direction))
            if aggID == kAudioObjectUnknown || live != desired {
                if let newAgg = aggregates.buildAggregate(direction: direction, subDevices: chosen) {
                    setDefaultDevice(newAgg, direction: direction)
                }
            } else if currentDefault != aggID {
                setDefaultDevice(aggID, direction: direction)
            }
        }
    }

    /// True when the given direction is currently running a combined device
    /// (2+ selected devices actually present).
    func isCombined(_ direction: AudioDirection) -> Bool {
        presentSelected(direction).count >= 2
    }

    // MARK: - System listeners

    private func installSystemListeners() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice
        ]
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        for selector in selectors {
            var addr = CA.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                // Listener fires on the listenerQueue (main); hop to the actor.
                Task { @MainActor in self?.reload() }
            }
            let status = AudioObjectAddPropertyListenerBlock(systemObject, &addr, listenerQueue, block)
            if status == noErr {
                systemListeners.append((addr, block))
            }
        }
    }

    // MARK: - Per-device volume/mute listeners

    /// (Re)registers volume + mute listeners for every current device so the UI
    /// tracks changes made outside the app.
    private func refreshDeviceListeners() {
        removeDeviceListeners()

        let targets: [(AudioObjectID, AudioDirection)] =
            outputs.map { ($0.id, .output) } + inputs.map { ($0.id, .input) }

        for (id, direction) in targets {
            // Volume: watch the main element and the first two channels, since
            // devices expose it in different places.
            for element in [kAudioObjectPropertyElementMain, UInt32(1), UInt32(2)] {
                let addr = CA.address(kAudioDevicePropertyVolumeScalar, direction.scope, element)
                guard CA.has(id, addr) else { continue }
                addDeviceListener(id: id, addr: addr) { [weak self] in
                    self?.refreshVolume(id: id, direction: direction)
                }
            }
            // Mute.
            let muteAddr = CA.address(kAudioDevicePropertyMute, direction.scope, kAudioObjectPropertyElementMain)
            if CA.has(id, muteAddr) {
                addDeviceListener(id: id, addr: muteAddr) { [weak self] in
                    self?.refreshMute(id: id, direction: direction)
                }
            }
        }
    }

    private func addDeviceListener(id: AudioObjectID, addr: AudioObjectPropertyAddress, onChange: @escaping @MainActor () -> Void) {
        var a = addr
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            Task { @MainActor in onChange() }
        }
        if AudioObjectAddPropertyListenerBlock(id, &a, listenerQueue, block) == noErr {
            deviceListeners.append((id, addr, block))
        }
    }

    private func removeDeviceListeners() {
        for (id, addr, block) in deviceListeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(id, &a, listenerQueue, block)
        }
        deviceListeners.removeAll()
    }

    private func refreshVolume(id: AudioObjectID, direction: AudioDirection) {
        volume[DeviceKey(id: id, direction: direction)] = readVolume(id, direction)
    }

    private func refreshMute(id: AudioObjectID, direction: AudioDirection) {
        muted[DeviceKey(id: id, direction: direction)] = readMute(id, direction)
    }

    deinit {
        // Listener blocks are removed by the system when the object is torn down
        // at process exit; explicit removal here would require the address list.
    }
}
