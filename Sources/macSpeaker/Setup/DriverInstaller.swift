import AppKit
import Foundation
import Observation

/// Removes the virtual audio driver that macSpeaker installed up to 1.0.
///
/// Since 1.1 the audio path runs on Core Audio process taps and no driver is
/// needed, but anyone upgrading still has one sitting in `/Library`. Taking it
/// out needs admin rights, so we ask with the standard macOS prompt.
@MainActor
@Observable
final class DriverInstaller {

    static let installedPath = "/Library/Audio/Plug-Ins/HAL/macSpeakerAudio.driver"
    /// Marker returned by `runPrivileged` when the user dismissed the prompt.
    fileprivate static let cancelledSentinel = "__cancelled__"
    private static let halFolder = "/Library/Audio/Plug-Ins/HAL"

    private(set) var isWorking = false
    private(set) var lastError: String?

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: Self.installedPath)
    }

    /// Removes the legacy driver and restarts CoreAudio.
    @discardableResult
    func uninstall() async -> Bool {
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        let command = "rm -rf \(Self.shellQuoted(Self.installedPath)) && killall coreaudiod"
        if let error = await Self.runPrivileged(command) {
            lastError = error == Self.cancelledSentinel ? "Cancelado." : error
            return false
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        return !isInstalled
    }

    // MARK: - Privileged execution

    /// Wraps a path in single quotes for the shell, escaping any embedded single
    /// quote the POSIX way (`'` → `'\''`). Without this an app living in a
    /// folder like "Jose's Apps" breaks the command — and a crafted name could
    /// inject commands that run as root, since the user has just authenticated.
    private static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs a shell command as admin. Returns nil on success, or an error string.
    private static func runPrivileged(_ command: String) async -> String? {
        await withCheckedContinuation { continuation in
            // NSAppleScript must run on the main thread, and it blocks while the
            // password dialog is up, so hop off and back deliberately.
            DispatchQueue.global(qos: .userInitiated).async {
                let escaped = command
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let source = "do shell script \"\(escaped)\" with administrator privileges"

                // Keep the NSDictionary inside the hop; only a String crosses out.
                let failure: String? = DispatchQueue.main.sync {
                    var errorInfo: NSDictionary?
                    let script = NSAppleScript(source: source)
                    _ = script?.executeAndReturnError(&errorInfo)
                    guard let errorInfo else { return nil }
                    let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
                    let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "error desconocido"
                    // -128 is the user dismissing the password dialog. Tag it
                    // explicitly rather than string-matching the message later.
                    return number == -128 ? Self.cancelledSentinel : "\(message) (\(number))"
                }
                continuation.resume(returning: failure)
            }
        }
    }
}
