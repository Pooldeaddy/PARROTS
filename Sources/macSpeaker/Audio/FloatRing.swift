import Foundation

/// A single-producer / single-consumer lock-free ring buffer of interleaved
/// Float samples. Safe for real-time audio: the capture IOProc is the only
/// writer and the playback render block is the only reader. On arm64/x86_64,
/// aligned Int loads/stores are atomic, and each side only mutates its own
/// index, so no locks are needed.
///
/// One slot is always left empty so `read == write` unambiguously means empty
/// (otherwise a producer that wrapped all the way round would look identical to
/// an empty buffer and play a cycle of silence).
///
/// Latency is bounded by the consumer: the capture and playback devices run off
/// different clocks, so without trimming, drift slowly fills the buffer until
/// the user hears audio a second behind the picture.
final class FloatRing: @unchecked Sendable {
    private let buffer: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var writeIndex = 0   // mutated only by the producer
    private var readIndex = 0    // mutated only by the consumer

    /// Steady-state backlog we aim to keep, in samples. Enough to absorb jitter
    /// between the two devices without adding audible delay (~43 ms stereo).
    private let targetFill: Int
    /// Trim only once the backlog is clearly beyond target, so normal jitter
    /// doesn't cause constant skipping.
    private let maxFill: Int

    init(capacity: Int) {
        self.capacity = capacity
        targetFill = min(capacity / 4, 4096)
        maxFill = min(capacity / 2, 12288)
        buffer = .allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
    }

    deinit { buffer.deallocate() }

    /// Samples currently queued.
    private func fill(_ w: Int, _ r: Int) -> Int {
        ((w - r) + capacity) % capacity
    }

    /// Producer side: append `count` interleaved floats, dropping any that
    /// don't fit rather than overwriting samples the consumer may be reading.
    func write(_ src: UnsafePointer<Float>, count: Int) {
        var w = writeIndex
        let r = readIndex
        let free = capacity - 1 - fill(w, r)
        let toWrite = min(count, free)
        guard toWrite > 0 else { return }
        for i in 0..<toWrite {
            buffer[w] = src[i]
            w += 1
            if w == capacity { w = 0 }
        }
        writeIndex = w
    }

    /// Consumer side: fill `count` floats, zero-padding on underrun. Returns how
    /// many real samples were served.
    @discardableResult
    func read(into dst: UnsafeMutablePointer<Float>, count: Int) -> Int {
        var r = readIndex
        let w = writeIndex

        // Drift correction: if we've drifted well past the target backlog, skip
        // forward so latency can't creep up over a long listening session.
        let queued = fill(w, r)
        if queued > maxFill {
            let drop = queued - targetFill
            r = (r + drop) % capacity
        }

        var served = 0
        for i in 0..<count {
            if r == w {
                dst[i] = 0
            } else {
                dst[i] = buffer[r]
                r += 1
                if r == capacity { r = 0 }
                served += 1
            }
        }
        readIndex = r
        return served
    }

    /// Approximate number of queued samples.
    var availableSamples: Int { fill(writeIndex, readIndex) }

    func clear() {
        readIndex = writeIndex
    }
}
