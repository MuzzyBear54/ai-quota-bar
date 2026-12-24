import AppKit
import SwiftUI

/// Reused, single-instance window hosting the on-demand usage summary.
/// Compact ~360×240, non-resizable, titled "Usage · last 7 days".
/// Fetching happens only when the window is shown (see `UsageSummaryView`);
/// there is no background polling and no fetch at app launch.
@MainActor
final class UsageSummaryWindow {
    static let shared = UsageSummaryWindow()

    private var panel: NSPanel?

    private init() {}

    /// Show the summary, reusing one instance. Refetches on each open.
    func show() {
        if panel == nil {
            let hosting = NSHostingView(rootView: UsageSummaryView())
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            p.title = "Usage · last 7 days"
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.contentView = hosting
            let autosave = "AIQuotaBarUsageSummaryWindow"
            let restored = p.setFrameUsingName(autosave)
            p.setFrameAutosaveName(autosave)
            let onScreen = NSScreen.screens.contains {
                $0.visibleFrame.intersects(p.frame.insetBy(dx: 30, dy: 30))
            }
            if !restored || !onScreen { p.center() }
            panel = p
        }
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        panel?.close()
    }
}
