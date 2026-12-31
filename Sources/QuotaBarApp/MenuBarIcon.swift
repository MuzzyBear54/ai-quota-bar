import AppKit
import QuotaCore
import SwiftUI

/// Images for the menu bar.
@MainActor
enum MenuBarIcon {
    /// One small bar per account, filled to what is left of its tightest
    /// window. A template image as long as nothing runs low; otherwise the low
    /// accounts are amber or red, like the battery.
    static func meter(_ levels: [MeterLevel]) -> NSImage {
        let bar: CGFloat = 3, gap: CGFloat = 2, height: CGFloat = 13
        let size = NSSize(width: CGFloat(levels.count) * (bar + gap) - gap, height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            for (index, level) in levels.enumerated() {
                let color: NSColor
                switch level.severity {
                case .low: color = .systemOrange
                case .critical, .exhausted: color = .systemRed
                default: color = .labelColor
                }
                let frame = NSRect(x: CGFloat(index) * (bar + gap), y: 0, width: bar, height: height)
                let track = NSBezierPath(roundedRect: frame, xRadius: bar / 2, yRadius: bar / 2)
                color.withAlphaComponent(level.severity == .exhausted ? 0.6 : 0.3).setFill()
                track.fill()
                guard let left = level.remaining, left > 0.0001 else { continue }
                NSGraphicsContext.saveGraphicsState()
                track.addClip()
                color.setFill()
                NSRect(x: frame.minX, y: 0, width: bar, height: max(2, height * left)).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        image.isTemplate = !levels.contains { $0.severity.isWarning }
        // The same drawing has other colours in a light and a dark menu bar.
        image.cacheMode = .never
        image.accessibilityDescription = "AI quotas"
        return image
    }

    /// Shown until there is an account to draw.
    static func placeholder() -> NSImage? {
        let image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "AI quotas")
        image?.isTemplate = true
        return image
    }

    private static var marks: [ProviderID: NSImage] = [:]

    /// The provider's mark as a template image, drawn once.
    static func mark(_ provider: ProviderID) -> NSImage? {
        if let known = marks[provider] { return known }
        let renderer = ImageRenderer(
            content: ProviderMarkShape(provider: provider, style: Color.white).frame(width: 13, height: 13).padding(1)
        )
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = true
        marks[provider] = image
        return image
    }
}
