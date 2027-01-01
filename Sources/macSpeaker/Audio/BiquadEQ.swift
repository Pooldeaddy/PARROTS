import Foundation
import os

/// A 10-band peaking-EQ (RBJ cookbook biquads) processed in place on interleaved
/// stereo Float audio. Coefficients are updated from the main thread; the audio
/// thread reads them under a brief `os_unfair_lock`. Per-channel filter state is
/// touched only by the audio thread.
final class BiquadEQ: @unchecked Sendable {

    private struct Coeff { var b0: Float = 1; var b1: Float = 0; var b2: Float = 0; var a1: Float = 0; var a2: Float = 0 }
    private struct State { var x1: Float = 0; var x2: Float = 0; var y1: Float = 0; var y2: Float = 0 }

    private let bandCount = EQConstants.bandCount

    /// Coefficients live in raw, preallocated buffers rather than Swift arrays:
    /// copying an array out under the lock would leave the audio thread holding
    /// the last reference, and releasing it inside the render callback means a
    /// `free()` on the real-time thread.
    private let liveCoeffs: UnsafeMutablePointer<Coeff>     // written by main
    private let renderCoeffs: UnsafeMutablePointer<Coeff>   // read by audio
    private var preampGain: Float = 1
    private var renderPreamp: Float = 1
    private var coeffsDirty = true

    private var stateL: [State]
    private var stateR: [State]
    private var lock = os_unfair_lock()

    private let sampleRate: Float
    private let q: Float = 1.41   // ~1 octave, matches a graphic EQ

    init(sampleRate: Double = 48_000) {
        self.sampleRate = Float(sampleRate)
        liveCoeffs = .allocate(capacity: EQConstants.bandCount)
        renderCoeffs = .allocate(capacity: EQConstants.bandCount)
        liveCoeffs.initialize(repeating: Coeff(), count: EQConstants.bandCount)
        renderCoeffs.initialize(repeating: Coeff(), count: EQConstants.bandCount)
        stateL = Array(repeating: State(), count: bandCount)
        stateR = Array(repeating: State(), count: bandCount)
        setFlat()
    }

    deinit {
        liveCoeffs.deallocate()
        renderCoeffs.deallocate()
    }

    private func setFlat() {
        for i in 0..<bandCount {
            liveCoeffs[i] = peaking(freq: EQConstants.frequencies[i], gainDB: 0)
            renderCoeffs[i] = liveCoeffs[i]
        }
    }

    // MARK: - Coefficient design (main thread)

    /// RBJ peaking-EQ biquad, normalised by a0.
    private func peaking(freq: Float, gainDB: Float) -> Coeff {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * freq / sampleRate
        let cosw = cosf(w0)
        let alpha = sinf(w0) / (2 * q)

        let b0 = 1 + alpha * a
        let b1 = -2 * cosw
        let b2 = 1 - alpha * a
        let a0 = 1 + alpha / a
        let a1 = -2 * cosw
        let a2 = 1 - alpha / a
        return Coeff(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    func update(gains: [Float], preamp: Float) {
        // Design off-lock, then publish with a short critical section.
        var designed = [Coeff](repeating: Coeff(), count: bandCount)
        for i in 0..<bandCount {
            let g = i < gains.count ? gains[i] : 0
            designed[i] = peaking(freq: EQConstants.frequencies[i], gainDB: g)
        }
        let newPreamp = powf(10, preamp / 20)

        os_unfair_lock_lock(&lock)
        for i in 0..<bandCount { liveCoeffs[i] = designed[i] }
        preampGain = newPreamp
        coeffsDirty = true
        os_unfair_lock_unlock(&lock)
    }

    // MARK: - Processing (audio thread)

    /// Process `frames` of interleaved stereo in place.
    func process(_ buffer: UnsafeMutablePointer<Float>, frames: Int) {
        // Pull in new coefficients only when they actually changed, copying
        // into our own buffer — no allocation and no release on this thread.
        if os_unfair_lock_trylock(&lock) {
            if coeffsDirty {
                for i in 0..<bandCount { renderCoeffs[i] = liveCoeffs[i] }
                renderPreamp = preampGain
                coeffsDirty = false
            }
            os_unfair_lock_unlock(&lock)
        }

        let c = renderCoeffs
        let pre = renderPreamp
        for f in 0..<frames {
            var l = buffer[f * 2] * pre
            var r = buffer[f * 2 + 1] * pre
            for i in 0..<bandCount {
                l = runSection(c[i], &stateL[i], l)
                r = runSection(c[i], &stateR[i], r)
            }
            buffer[f * 2] = l
            buffer[f * 2 + 1] = r
        }
    }

    @inline(__always)
    private func runSection(_ c: Coeff, _ s: inout State, _ x: Float) -> Float {
        let y = c.b0 * x + c.b1 * s.x1 + c.b2 * s.x2 - c.a1 * s.y1 - c.a2 * s.y2
        s.x2 = s.x1; s.x1 = x
        s.y2 = s.y1; s.y1 = y
        return y
    }

    func reset() {
        for i in 0..<bandCount { stateL[i] = State(); stateR[i] = State() }
    }
}
