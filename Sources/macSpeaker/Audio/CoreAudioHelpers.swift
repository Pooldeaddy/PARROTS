import CoreAudio
import Foundation

/// Thin, type-safe helpers over the CoreAudio HAL property API.
/// These keep the rest of the code free of the verbose
/// `AudioObjectGetPropertyData` boilerplate.
enum CA {

    // MARK: - Address builders

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    // MARK: - Existence

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        return AudioObjectHasProperty(object, &addr)
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(object, &addr, &settable)
        return status == noErr && settable.boolValue
    }

    // MARK: - Scalar getters

    /// Reads a single fixed-size value (Float32, UInt32, AudioObjectID, …).
    static func value<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        default defaultValue: T
    ) -> T {
        var addr = address
        var size = UInt32(MemoryLayout<T>.size)
        var result = defaultValue
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &result)
        guard status == noErr else { return defaultValue }
        return result
    }

    /// Reads a variable-length array of a trivial (POD) type, e.g. the device list.
    static func array<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        of type: T.Type
    ) -> [T] {
        var addr = address
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        let count = Int(dataSize) / MemoryLayout<T>.stride
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<T>.alignment
        )
        defer { raw.deallocate() }
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &dataSize, raw)
        guard status == noErr else { return [] }
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: count))
    }

    // MARK: - String getter

    static func string(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress
    ) -> String? {
        var addr = address
        var size = UInt32(MemoryLayout<CFString?>.size)
        var cfStr: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &cfStr)
        guard status == noErr, let value = cfStr?.takeRetainedValue() else { return nil }
        return value as String
    }

    // MARK: - Setters

    @discardableResult
    static func set<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        _ value: T
    ) -> Bool {
        var addr = address
        var v = value
        let size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectSetPropertyData(object, &addr, 0, nil, size, &v)
        return status == noErr
    }
}
