import CoreAudio
import Foundation

/// Which side of the device we care about.
enum AudioDirection: Hashable {
    case input
    case output

    var scope: AudioObjectPropertyScope {
        switch self {
        case .input:  return kAudioObjectPropertyScopeInput
        case .output: return kAudioObjectPropertyScopeOutput
        }
    }
}

/// A friendly grouping used to categorise devices in the menu.
enum DeviceCategory: String {
    case builtIn   = "Integrado"
    case bluetooth = "Bluetooth"
    case usb       = "USB"
    case display   = "Pantalla / HDMI"
    case airplay   = "AirPlay"
    case aggregate = "Combinados"
    case virtual   = "Virtual"
    case other     = "Otros"

    /// Whether a device of this kind showing up means the user just connected
    /// it and wants to hear through it. Displays and AirPlay come and go on
    /// their own; nobody "plugs in" an aggregate.
    var followsOnConnect: Bool {
        switch self {
        case .builtIn, .bluetooth, .usb, .other: return true
        case .display, .airplay, .aggregate, .virtual: return false
        }
    }

    var sortOrder: Int {
        switch self {
        case .builtIn:   return 0
        case .bluetooth: return 1
        case .usb:       return 2
        case .display:   return 3
        case .airplay:   return 4
        case .aggregate: return 5
        case .virtual:   return 6
        case .other:     return 7
        }
    }
}

/// Immutable snapshot of one CoreAudio device for a given direction.
struct AudioDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let direction: AudioDirection
    let category: DeviceCategory
    let channelCount: Int

    /// Whether this device currently exposes a settable volume control.
    let canSetVolume: Bool

    var hasVolume: Bool { canSetVolume }

    static func == (lhs: AudioDevice, rhs: AudioDevice) -> Bool {
        lhs.id == rhs.id && lhs.direction == rhs.direction
    }
}
