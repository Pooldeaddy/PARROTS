import Foundation
import ServiceManagement

/// Launch-at-login toggle backed by `SMAppService` (macOS 13+).
enum LoginItem {

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Turns the login item on or off. Returns a user-facing message when it
    /// fails, so the UI can explain the bounce instead of silently reverting.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return nil
        } catch {
            // Registration routinely fails while the app runs from a DMG or
            // from Downloads under App Translocation, which is exactly when a
            // new customer first tries this.
            if enabled && !isInApplicationsFolder {
                return "Mueve macSpeaker a la carpeta Aplicaciones y vuelve a intentarlo."
            }
            return "No se pudo cambiar el arranque al inicio: \(error.localizedDescription)"
        }
    }

    /// Whether the running bundle lives somewhere macOS will happily launch it
    /// from at login.
    static var isInApplicationsFolder: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }
}
