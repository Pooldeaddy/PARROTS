import AppKit
import SwiftUI

/// Hosts the preferences window.
@MainActor
final class SettingsWindow {
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: GeneralTab())
        // An explicit size stops the window from resizing itself as rows appear.
        hosting.sizingOptions = []
        hosting.preferredContentSize = NSSize(width: 520, height: 460)

        let w = NSWindow(contentViewController: hosting)
        w.title = "Ajustes de macSpeaker"
        w.styleMask = [.titled, .closable, .resizable]
        w.setContentSize(hosting.preferredContentSize)
        w.isReleasedWhenClosed = false
        w.center()
        window = w

        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
