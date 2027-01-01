import CoreAudio
import Foundation

/// The whole audio path, on Core Audio process taps.
///
///   [global tap]  ─┐
///   [per-app taps] ┴→ taps-only aggregate → gains → BiquadEQ → ring
///                                                            → real output device
///
/// Replaces the virtual-driver route used up to 1.0. Taps need only the
/// audio-capture permission, so the app no longer asks for the **microphone**
/// (a bad look for an equaliser) and no longer installs a system driver.
///
/// Crucially it also stops hijacking the default output device: the system keeps
/// playing to the real device, so there is nothing to repair when the app is
/// force-quit, and the volume keys keep working on their own.
@MainActor
final class AudioTapEngine {

    private let maxTaps = 16
    private let gains: GainTable
    private let ring = FloatRing(capacity: 48_000 * 2)
    private let mixScratch: Scratch
    private let outScratch: Scratch
    private let gainSnapshot: Scratch
    private var eq = BiquadEQ(sampleRate: 48_000)
    private var sampleRate: Float64 = 48_000

    private var tapIDs: [AudioObjectID] = []
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var captureProcID: AudioDeviceIOProcID?
    private var outputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var outputProcID: AudioDeviceIOProcID?

    /// What the running graph was built from, so an unchanged request can just
    /// push new gains instead of rebuilding (a rebuild is audible).
    private var builtApps: [String] = []
    private var builtGlobal = false
    private(set) var isRunning = false

    init() {
        gains = GainTable(capacity: maxTaps)
        mixScratch = Scratch(capacity: 32_768 * 2)
        outScratch = Scratch(capacity: 32_768 * 2)
        gainSnapshot = Scratch(capacity: 16)
    }

    // MARK: - Sync

    /// Bring the graph in line with what's wanted.
    /// - `eqPreset`: nil when the current output has no EQ (then we only run if
    ///   some app needs a custom volume).
    /// - `apps`: apps whose volume isn't 100 %.
    func sync(eqPreset: EQPreset?,
              apps: [(bundleID: String, process: AudioObjectID, gain: Float)],
              outputDevice: AudioObjectID) {

        let needsGlobal = eqPreset != nil
        let wanted = Array(apps.prefix(maxTaps))
        let wantedIDs = wanted.map(\.bundleID)

        // Nothing to do at all → make sure we're out of the way.
        guard needsGlobal || !wanted.isEmpty, outputDevice != kAudioObjectUnknown else {
            stop()
            return
        }

        // Same shape → live update, no rebuild.
        if isRunning, builtApps == wantedIDs, builtGlobal == needsGlobal,
           outputDevice == outputDeviceID {
            pushGains(apps: wanted, hasGlobal: needsGlobal)
            if let eqPreset { eq.update(gains: eqPreset.gains, preamp: eqPreset.preamp) }
            return
        }

        teardown()

        // Per-app taps first, then the global one: the mixer maps channel `ch`
        // to tap `ch / 2`, so this order defines the gain indices.
        var tapUUIDs: [String] = []
        var accepted: [(bundleID: String, gain: Float)] = []
        var excluded = Self.ownProcessObjects()

        for app in wanted {
            guard let (id, uuid) = makeTap(processes: [app.process], name: app.bundleID) else { continue }
            tapIDs.append(id); tapUUIDs.append(uuid)
            accepted.append((app.bundleID, app.gain))
            // An app with its own tap must not also arrive through the global
            // one, or it would be mixed twice.
            excluded.append(app.process)
        }

        if needsGlobal {
            guard let (id, uuid) = makeGlobalTap(excluding: excluded) else { teardown(); return }
            tapIDs.append(id); tapUUIDs.append(uuid)
        }
        guard !tapUUIDs.isEmpty else { teardown(); return }

        builtApps = accepted.map(\.bundleID)
        builtGlobal = needsGlobal
        outputDeviceID = outputDevice
        pushGains(apps: wanted.filter { a in accepted.contains { $0.bundleID == a.bundleID } },
                  hasGlobal: needsGlobal)

        // One rate for both ends: there's no resampler in this path.
        let deviceRate = Self.nominalSampleRate(outputDevice)
        sampleRate = (deviceRate == 44_100 || deviceRate == 48_000) ? deviceRate : 48_000
        eq = BiquadEQ(sampleRate: sampleRate)
        eq.update(gains: eqPreset?.gains ?? [], preamp: eqPreset?.preamp ?? 0)
        eq.reset()
        ring.clear()

        guard buildAggregate(tapUUIDs: tapUUIDs),
              startCapture(tapCount: tapUUIDs.count),
              startOutput(device: outputDevice) else {
            teardown(); return
        }
        isRunning = true
    }

    func stop() { teardown() }

    /// Live EQ change while the graph keeps running.
    func apply(preset: EQPreset) {
        eq.update(gains: preset.gains, preamp: preset.preamp)
    }

    private func pushGains(apps: [(bundleID: String, process: AudioObjectID, gain: Float)], hasGlobal: Bool) {
        // Per-app taps carry their own gain; the global tap passes through at
        // unity — its volume is whatever each app is already playing at.
        var values = apps.map(\.gain)
        if hasGlobal { values.append(1.0) }
        gains.set(values)
    }

    // MARK: - Taps

    /// Our own audio objects, so the global tap never captures what we play —
    /// verified: without this the engine feeds back into itself.
    private static func ownProcessObjects() -> [AudioObjectID] {
        let me = ProcessInfo.processInfo.processIdentifier
        return CA.array(AudioObjectID(kAudioObjectSystemObject),
                        CA.address(kAudioHardwarePropertyProcessObjectList),
                        of: AudioObjectID.self)
            .filter { CA.value($0, CA.address(kAudioProcessPropertyPID), default: pid_t(-1)) == me }
    }

    private func makeTap(processes: [AudioObjectID], name: String) -> (AudioObjectID, String)? {
        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.name = "macSpeaker: \(name)"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        var id: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(desc, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return (id, desc.uuid.uuidString)
    }

    private func makeGlobalTap(excluding: [AudioObjectID]) -> (AudioObjectID, String)? {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluding)
        desc.name = "macSpeaker: sistema"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        var id: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(desc, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return (id, desc.uuid.uuidString)
    }

    /// Taps only — adding the output device as a sub-device shifts the input
    /// channel numbering whenever that device also has inputs.
    private func buildAggregate(tapUUIDs: [String]) -> Bool {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "macSpeaker",
            kAudioAggregateDeviceUIDKey as String: "com.pooldeaddy.macspeaker.engine",
            kAudioAggregateDeviceIsPrivateKey as String: 1,
            kAudioAggregateDeviceIsStackedKey as String: 0,
            kAudioAggregateDeviceTapListKey as String: tapUUIDs.map {
                [kAudioSubTapUIDKey as String: $0, kAudioSubTapDriftCompensationKey as String: 1]
            }
        ]
        var id: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr,
              id != kAudioObjectUnknown else { return false }
        aggregateID = id
        return true
    }

    // MARK: - Capture (taps → gains → EQ → ring)

    private nonisolated static func makeCaptureBlock(gains: GainTable, ring: FloatRing, eq: BiquadEQ,
                                                     mix: Scratch, snapshot: Scratch,
                                                     tapCount: Int) -> AudioDeviceIOBlock {
        { _, inInputData, _, _, _ in
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = inList.first else { return }
            let firstCh = Int(first.mNumberChannels)
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / max(1, firstCh)
            guard frames > 0, frames * 2 <= mix.capacity else { return }

            let m = mix.pointer
            for i in 0..<(frames * 2) { m[i] = 0 }
            let g = snapshot.pointer
            gains.snapshot(into: g)

            // Channel `ch` belongs to tap ch/2; even = left, odd = right.
            var globalCh = 0
            for buffer in inList {
                guard let p = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let bCh = Int(buffer.mNumberChannels)
                for f in 0..<frames {
                    for c in 0..<bCh {
                        let ch = globalCh + c
                        let tap = ch / 2
                        guard tap < tapCount else { continue }
                        m[f * 2 + (ch % 2)] += p[f * bCh + c] * g[tap]
                    }
                }
                globalCh += bCh
            }

            eq.process(m, frames: frames)
            ring.write(m, count: frames * 2)
        }
    }

    private func startCapture(tapCount: Int) -> Bool {
        var pid: AudioDeviceIOProcID?
        let block = Self.makeCaptureBlock(gains: gains, ring: ring, eq: eq,
                                          mix: mixScratch, snapshot: gainSnapshot,
                                          tapCount: tapCount)
        guard AudioDeviceCreateIOProcIDWithBlock(&pid, aggregateID, nil, block) == noErr,
              let pid else { return false }
        captureProcID = pid
        return AudioDeviceStart(aggregateID, pid) == noErr
    }

    // MARK: - Output (ring → real device)

    private nonisolated static func makeOutputBlock(ring: FloatRing, scratch: Scratch) -> AudioDeviceIOBlock {
        { _, _, _, outOutputData, _ in
            let outList = UnsafeMutableAudioBufferListPointer(outOutputData)
            guard let first = outList.first else { return }
            let ch = Int(first.mNumberChannels)
            let interleaved = outList.count == 1 && ch >= 2
            let frames = interleaved
                ? Int(first.mDataByteSize) / MemoryLayout<Float>.size / max(1, ch)
                : Int(first.mDataByteSize) / MemoryLayout<Float>.size
            guard frames > 0 else { return }
            guard frames * 2 <= scratch.capacity else {
                for b in outList { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
                return
            }

            let temp = scratch.pointer
            ring.read(into: temp, count: frames * 2)

            if interleaved {
                if let o = first.mData?.assumingMemoryBound(to: Float.self) {
                    for f in 0..<frames {
                        for c in 0..<ch { o[f * ch + c] = temp[f * 2 + min(c, 1)] }
                    }
                }
            } else {
                for (channel, buffer) in outList.enumerated() {
                    guard let o = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let side = min(channel, 1)
                    for f in 0..<frames { o[f] = temp[f * 2 + side] }
                }
            }
        }
    }

    private func startOutput(device: AudioObjectID) -> Bool {
        var pid: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&pid, device, nil,
                Self.makeOutputBlock(ring: ring, scratch: outScratch)) == noErr,
              let pid else { return false }
        outputProcID = pid
        return AudioDeviceStart(device, pid) == noErr
    }

    // MARK: - Teardown

    private func teardown() {
        if let pid = captureProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, pid)
            AudioDeviceDestroyIOProcID(aggregateID, pid)
        }
        captureProcID = nil
        if let pid = outputProcID, outputDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(outputDeviceID, pid)
            AudioDeviceDestroyIOProcID(outputDeviceID, pid)
        }
        outputProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        for tap in tapIDs { AudioHardwareDestroyProcessTap(tap) }
        tapIDs.removeAll()
        builtApps.removeAll()
        builtGlobal = false
        outputDeviceID = kAudioObjectUnknown
        ring.clear()
        isRunning = false
    }

    private nonisolated static func nominalSampleRate(_ device: AudioObjectID) -> Float64 {
        guard device != kAudioObjectUnknown else { return 0 }
        return CA.value(device, CA.address(kAudioDevicePropertyNominalSampleRate), default: Float64(0))
    }
}

/// Preallocated scratch so the real-time blocks never allocate.
final class Scratch: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Float>
    let capacity: Int
    init(capacity: Int) {
        self.capacity = capacity
        pointer = .allocate(capacity: capacity)
        pointer.initialize(repeating: 0, count: capacity)
    }
    deinit { pointer.deallocate() }
}
