import AppKit
import SwiftUI

/// Hosts the first-run panel. Menu-bar-only apps have no Scene for this, so the
/// window is created and focused manually.
@MainActor
final class SetupWindow {
    private var window: NSWindow?

    /// Show it only while the one permission we need is still missing.
    func showIfNeeded() {
        guard !AudioCapturePermission.isGranted else { return }
        show()
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: SetupView { [weak self] in self?.close() })
        let w = NSWindow(contentViewController: hosting)
        w.title = "Configuración de macSpeaker"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() { window?.close() }
}
