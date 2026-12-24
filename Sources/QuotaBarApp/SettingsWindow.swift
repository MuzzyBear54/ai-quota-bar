import AppKit
import SwiftUI

/// Single reusable Settings window. The accessory app can show a normal window
/// without becoming a Dock app.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private override init() { super.init() }

    func show(viewModel: QuotaViewModel) {
        viewModel.syncLaunchAtLogin()
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: SettingsView(viewModel: viewModel))
        let w = NSWindow(contentViewController: hosting)
        w.title = "AI Quota Bar Settings"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 680, height: 700))
        w.minSize = NSSize(width: 620, height: 520)
        w.isReleasedWhenClosed = false
        let autosave = "AIQuotaBarSettingsWindow"
        w.setFrame(NSRect(x: 0, y: 0, width: 680, height: 700), display: false)
        let restored = w.setFrameUsingName(autosave)
        w.setFrameAutosaveName(autosave)
        if !restored || !Self.isOnScreen(w.frame) { w.center() }
        w.delegate = self
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Keep the window instance; reopening restores the saved frame.
    }

    private static func isOnScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains {
            $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40))
        }
    }
}
