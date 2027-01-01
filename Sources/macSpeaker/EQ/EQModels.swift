import Foundation

/// Fixed graphic-EQ layout shared by every preset and the audio engine.
enum EQConstants {
    /// Standard 10-band ISO centre frequencies (Hz).
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    static let bandCount = frequencies.count

    /// Allowed per-band and preamp gain range, in decibels.
    static let minGain: Float = -12
    static let maxGain: Float = 12

    static func label(for frequency: Float) -> String {
        frequency >= 1_000
            ? "\(Int(frequency / 1_000))k"
            : "\(Int(frequency))"
    }
}

/// An EQ curve: one gain per band plus an overall preamp, all in dB.
struct EQPreset: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var gains: [Float]
    var preamp: Float
    var isBuiltIn: Bool

    init(id: String = UUID().uuidString,
         name: String,
         gains: [Float],
         preamp: Float = 0,
         isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        // Guarantee the gains array always matches the band count.
        var g = gains
        if g.count < EQConstants.bandCount {
            g.append(contentsOf: Array(repeating: 0, count: EQConstants.bandCount - g.count))
        } else if g.count > EQConstants.bandCount {
            g = Array(g.prefix(EQConstants.bandCount))
        }
        self.gains = g.map { min(EQConstants.maxGain, max(EQConstants.minGain, $0)) }
        self.preamp = min(EQConstants.maxGain, max(EQConstants.minGain, preamp))
        self.isBuiltIn = isBuiltIn
    }

    /// The neutral (no-op) curve.
    static let flat = EQPreset(
        id: "builtin.flat",
        name: "Plano",
        gains: Array(repeating: 0, count: EQConstants.bandCount),
        preamp: 0,
        isBuiltIn: true
    )

    var isFlat: Bool {
        preamp == 0 && gains.allSatisfy { $0 == 0 }
    }
}

/// The EQ configuration attached to a single output device.
struct DeviceEQConfig: Codable, Equatable {
    var enabled: Bool
    var preset: EQPreset

    static let disabled = DeviceEQConfig(enabled: false, preset: .flat)
}
