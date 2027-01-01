import AppKit
import QuotaCore
import SwiftUI

/// Visual vocabulary of the panel. In the two small designs bars are neutral
/// ink, and amber and red appear only where a window runs low. Rings and Large
/// are made to be seen from a distance: there green means that enough is left.
enum DS {
    static let inset: CGFloat = 10
    static let rowInset: CGFloat = 8

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }

    static let ink = Color.primary.opacity(0.82)
    static let quiet = Color.primary.opacity(0.32)
    static let track = Color.primary.opacity(0.11)
    static let hover = Color.primary.opacity(0.075)
    static let tile = Color.primary.opacity(0.04)

    /// Text and marks, at least 4.5:1 on the popover in both appearances.
    static let low = adaptive(light: 0xB45309, dark: 0xFBBF24)
    static let critical = adaptive(light: 0xC81E1E, dark: 0xF87171)
    /// Areas and rings, never text: there a dark amber would look brown.
    static let goodArea = adaptive(light: 0x16A34A, dark: 0x34D06B)
    static let lowArea = adaptive(light: 0xF08C00, dark: 0xFBBF24)
    static let criticalArea = adaptive(light: 0xE03131, dark: 0xF87171)

    static func tint(_ provider: ProviderID) -> Color {
        switch provider {
        case .claudePro, .claudeProSecondary, .claudeWork: return adaptive(light: 0xC05E3A, dark: 0xE08B6A)
        case .openAI: return adaptive(light: 0x0F8A62, dark: 0x4CC9A0)
        case .antigravityGemini, .antigravityClaude: return adaptive(light: 0x2E6DE0, dark: 0x7AA9F7)
        case .geminiAPI: return adaptive(light: 0x4F46E5, dark: 0x9BA2F9)
        case .deepSeek: return adaptive(light: 0x6B7280, dark: 0x9CA3AF)
        }
    }

    static let number = Font.system(size: 14, weight: .semibold).monospacedDigit()
    static let compactNumber = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let title = Font.system(size: 13, weight: .semibold)
    static let small = Font.system(size: 10.5).monospacedDigit()
    static let smallStrong = Font.system(size: 10.5, weight: .medium).monospacedDigit()
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Designs

extension PanelDesign {
    var width: CGFloat {
        switch self {
        case .compact: return 344
        case .table, .rings: return 372
        case .large: return 440
        }
    }

    /// Width of one of the two columns of windows.
    var cell: CGFloat {
        switch self {
        case .compact: return 76
        case .table, .rings: return 88
        case .large: return 197
        }
    }

    var columnGap: CGFloat {
        switch self {
        case .compact: return 12
        case .table, .rings: return 16
        case .large: return 10
        }
    }
}

/// The owner's choices that every part of the panel needs.
struct PanelStyle: Equatable {
    var design: PanelDesign = .table
    var marksEvenUse = true
    var thresholds = QuotaThresholds()

    init() {}

    init(_ preferences: AppPreferences) {
        design = preferences.display.design
        marksEvenUse = preferences.display.marksEvenUse
        thresholds = preferences.thresholds
    }
}

private struct PanelStyleKey: EnvironmentKey {
    static let defaultValue = PanelStyle()
}

extension EnvironmentValues {
    var panelStyle: PanelStyle {
        get { self[PanelStyleKey.self] }
        set { self[PanelStyleKey.self] = newValue }
    }
}

// MARK: - Windows

/// How one window reads.
enum WindowState: Equatable {
    case normal, low, critical, usedUp
    /// Full and not started by a message yet.
    case ready
    /// Measured, but too long ago to rely on.
    case old
    case unknown

    init(_ window: QuotaWindow?, isCurrent: Bool, thresholds: QuotaThresholds) {
        guard let window, window.availability != .unknown, let left = window.remainingFraction else {
            self = .unknown
            return
        }
        guard isCurrent else { self = .old; return }
        if UsagePace.isUnstarted(window) { self = .ready; return }
        switch thresholds.severity(remaining: left) {
        case .exhausted: self = .usedUp
        case .critical: self = .critical
        case .low: self = .low
        default: self = .normal
        }
    }

    var fill: Color {
        switch self {
        case .normal: return DS.ink
        case .low: return DS.low
        case .critical, .usedUp: return DS.critical
        case .ready, .old, .unknown: return DS.quiet
        }
    }

    /// The colour in the designs that show a full window as green.
    var vivid: Color {
        switch self {
        case .normal, .ready: return DS.goodArea
        case .low: return DS.lowArea
        case .critical, .usedUp: return DS.criticalArea
        case .old, .unknown: return DS.quiet
        }
    }

    var text: Color {
        switch self {
        case .critical, .usedUp: return DS.critical
        case .low: return DS.low
        case .old, .unknown: return .secondary
        case .normal, .ready: return .primary
        }
    }
}

/// One window in words, the same in every design.
struct WindowReading {
    let window: QuotaWindow
    let state: WindowState
    /// Where an even use of the window would be now, if the owner wants the mark.
    let even: Double?
    let now: Date

    init(_ window: QuotaWindow, isCurrent: Bool, style: PanelStyle, now: Date) {
        self.window = window
        self.now = now
        state = WindowState(window, isCurrent: isCurrent, thresholds: style.thresholds)
        even = style.marksEvenUse && state != .old ? UsagePace.evenRemaining(window, now: now) : nil
    }

    var left: Double? { state == .unknown ? nil : window.remainingFraction }
    var number: String { state == .ready ? "Ready" : QuotaFormat.percentRemaining(left) }

    var countdown: String? {
        guard state != .ready, let reset = window.resetsAt, reset > now else { return nil }
        return QuotaFormat.resetCountdown(to: reset, now: now)
    }

    var tooltip: String {
        var lines: [String] = []
        if state == .ready {
            lines.append("Not started. The window begins with the next message.")
        } else if let reset = window.resetsAt, reset > now {
            lines.append("Resets \(QuotaFormat.moment(reset, now: now))")
        }
        if let even {
            lines.append("The mark shows even use: \(QuotaFormat.percentRemaining(even)) left by now")
        }
        if let observed = window.observedAt { lines.append("Read \(QuotaFormat.age(since: observed, now: now))") }
        return lines.joined(separator: "\n")
    }
}

/// What is left, with a mark where an even use of the window would be now.
/// The fill ending before the mark means: used faster than the time passes.
struct QuotaBar: View {
    let left: Double?
    let state: WindowState
    var even: Double?

    static let thickness: CGFloat = 4
    static let height: CGFloat = 9

    var body: some View {
        Canvas { context, size in
            let y = (size.height - Self.thickness) / 2
            func bar(_ width: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: 0, y: y, width: width, height: Self.thickness),
                     cornerRadius: Self.thickness / 2)
            }
            context.drawLayer { layer in
                layer.fill(bar(size.width), with: .color(DS.track))
                if let left, left > 0.0001 {
                    layer.fill(bar(max(Self.thickness, size.width * left)), with: .color(state.fill))
                }
                if let even {
                    layer.blendMode = .clear
                    layer.fill(Path(mark(even, in: size).insetBy(dx: -1.5, dy: 0)), with: .color(.black))
                }
            }
            if let even {
                context.fill(Path(roundedRect: mark(even, in: size), cornerRadius: 0.75), with: .color(.primary.opacity(0.5)))
            }
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }

    private func mark(_ even: Double, in size: CGSize) -> CGRect {
        CGRect(x: min(size.width - 1.5, max(0, size.width * even - 0.75)), y: 0, width: 1.5, height: size.height)
    }
}

/// Borderless icon button of the footer and the details.
struct IconButton: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? DS.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
