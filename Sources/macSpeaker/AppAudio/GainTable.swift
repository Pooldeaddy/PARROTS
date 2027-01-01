import Foundation
import os

/// Fixed-size, lock-protected gain table read by the real-time IO block and
/// written from the main thread. One entry per tapped app (channel pair). The
/// audio thread snapshots the whole table once per IO cycle (not per sample).
final class GainTable: @unchecked Sendable {
    let capacity: Int
    private var gains: [Float]
    private var lock = os_unfair_lock()

    init(capacity: Int) {
        self.capacity = capacity
        gains = Array(repeating: 1, count: capacity)
    }

    /// Main-thread write.
    func set(_ values: [Float]) {
        os_unfair_lock_lock(&lock)
        for i in 0..<capacity { gains[i] = i < values.count ? values[i] : 0 }
        os_unfair_lock_unlock(&lock)
    }

    /// Audio-thread snapshot into a preallocated buffer, once per cycle.
    @inline(__always)
    func snapshot(into buffer: UnsafeMutablePointer<Float>) {
        os_unfair_lock_lock(&lock)
        for i in 0..<capacity { buffer[i] = gains[i] }
        os_unfair_lock_unlock(&lock)
    }
}
