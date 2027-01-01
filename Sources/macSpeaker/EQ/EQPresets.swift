import Foundation

/// The catalogue of built-in EQ curves. Band order matches
/// `EQConstants.frequencies`: 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz.
enum EQPresets {

    static let builtIn: [EQPreset] = [
        .flat,
        EQPreset(id: "builtin.bass",     name: "Refuerzo de graves",
                 gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0], preamp: -3, isBuiltIn: true),
        EQPreset(id: "builtin.basscut",  name: "Menos graves",
                 gains: [-6, -5, -3, -1, 0, 0, 0, 0, 0, 0], isBuiltIn: true),
        EQPreset(id: "builtin.treble",   name: "Refuerzo de agudos",
                 gains: [0, 0, 0, 0, 0, 0, 2, 4, 5, 6], preamp: -3, isBuiltIn: true),
        EQPreset(id: "builtin.loudness", name: "Loudness",
                 gains: [5, 4, 2, 0, -1, -1, 0, 2, 4, 5], preamp: -3, isBuiltIn: true),
        EQPreset(id: "builtin.vocal",    name: "Voz",
                 gains: [-2, -1, 0, 2, 3, 4, 4, 3, 1, 0], isBuiltIn: true),
        EQPreset(id: "builtin.podcast",  name: "Podcast / voz clara",
                 gains: [-4, -3, -1, 1, 3, 4, 3, 2, 0, -2], isBuiltIn: true),
        EQPreset(id: "builtin.rock",     name: "Rock",
                 gains: [4, 3, 1, -1, -1, 1, 2, 3, 3, 3], preamp: -2, isBuiltIn: true),
        EQPreset(id: "builtin.pop",      name: "Pop",
                 gains: [-1, 0, 1, 2, 3, 3, 2, 1, 0, -1], isBuiltIn: true),
        EQPreset(id: "builtin.electro",  name: "Electrónica",
                 gains: [5, 4, 2, 0, -1, 0, 1, 2, 3, 4], preamp: -3, isBuiltIn: true),
        EQPreset(id: "builtin.acoustic", name: "Acústica",
                 gains: [3, 2, 1, 0, 1, 1, 2, 2, 2, 1], isBuiltIn: true),
    ]

    static func builtIn(id: String) -> EQPreset? {
        builtIn.first { $0.id == id }
    }
}
