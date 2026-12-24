import AppKit
import SwiftUI
import QuotaCore

/// Shared visual vocabulary for the v1.1 popover: adaptive colors, card
/// surfaces, the thin accent capsule bar, and the per-window tone model.
enum DS {
    /// Build an adaptive color from explicit light/dark NSColors.
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        }))
    }

    // MARK: Semantic status colors (AA 4.5:1 in light and dark)

    /// Healthy (>= 25% remaining): emerald.
    static let healthy = adaptive(light: NSColor(hex: 0x1E8E5A), dark: NSColor(hex: 0x34D399))
    /// Idle/inactive sessions: muted desaturated teal.
    static let healthyMuted = adaptive(light: NSColor(hex: 0x7FAE9C), dark: NSColor(hex: 0x6FA98F))
    /// Low (10–24%): amber.
    static let lowAmber = adaptive(light: NSColor(hex: 0xB45309), dark: NSColor(hex: 0xFBBF24))
    /// Critical (< 10%): red.
    static let criticalRed = adaptive(light: NSColor(hex: 0xC81E1E), dark: NSColor(hex: 0xF87171))
    /// Ledger (Gemini API / controller ledger): indigo.
    static let ledgerIndigo = adaptive(light: NSColor(hex: 0x4F46E5), dark: NSColor(hex: 0x818CF8))

    // MARK: Stylized provider tints

    static let openAITint = adaptive(light: NSColor(hex: 0x0F9D6E), dark: NSColor(hex: 0x34D399))
    static let claudeTint = adaptive(light: NSColor(hex: 0xC05E3A), dark: NSColor(hex: 0xE08B6A))
    /// Second Claude profile: teal, distinct from the Google blue, with the
    /// "Claude 2" text label carrying the identity without relying on colour.
    static let claudeSecondaryTint = adaptive(light: NSColor(hex: 0x0E7490), dark: NSColor(hex: 0x22D3EE))
    static let googleTint = adaptive(light: NSColor(hex: 0x2E6DE0), dark: NSColor(hex: 0x6A9DF0))
    static let geminiTint = adaptive(light: NSColor(hex: 0x4F46E5), dark: NSColor(hex: 0x818CF8))
    static let deepSeekTint = adaptive(light: NSColor(hex: 0x6B7280), dark: NSColor(hex: 0x9CA3AF))

    // MARK: Surfaces

    /// Card background: controlBackground (light) / white 6% (dark).
    static let cardFill = adaptive(
        light: NSColor.controlBackgroundColor,
        dark: NSColor.white.withAlphaComponent(0.06)
    )
    /// Card hairline stroke.
    static let cardStroke = adaptive(
        light: NSColor.labelColor.withAlphaComponent(0.09),
        dark: NSColor.labelColor.withAlphaComponent(0.14)
    )
    /// Tile well fill (primary 3.5% light / 5% dark).
    static let tileFill = adaptive(
        light: NSColor.labelColor.withAlphaComponent(0.035),
        dark: NSColor.labelColor.withAlphaComponent(0.05)
    )
    /// Tile well stroke.
    static let tileStroke = adaptive(
        light: NSColor.labelColor.withAlphaComponent(0.06),
        dark: NSColor.labelColor.withAlphaComponent(0.12)
    )

    // MARK: Helpers

    static func providerTint(_ provider: ProviderID) -> Color {
        switch provider {
        case .openAI: return openAITint
        case .claudePro, .claudeProSecondary, .claudeWork: return claudeTint
        case .antigravityGemini, .antigravityClaude: return googleTint
        case .geminiAPI: return geminiTint
        case .deepSeek: return deepSeekTint
        }
    }
}

extension View {
    /// Apply the card surface (background + hairline stroke + radius).
    func cardSurface() -> some View {
        background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DS.cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(DS.cardStroke, lineWidth: 0.5)
                )
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

/// How one quota tile reads. Both color and symbol/word are used; color is
/// never the only cue.
enum TileTone {
    case healthy
    case low
    case critical
    case exhausted
    case idle       // inactive / unstarted session
    case stale      // measured but older than the freshness threshold
    case unknown     // no measurement
}

extension DS {
    static func toneColor(_ tone: TileTone) -> Color {
        switch tone {
        case .healthy: return healthy
        case .low: return lowAmber
        case .critical, .exhausted: return criticalRed
        case .idle: return healthy
        case .stale: return Color.primary.opacity(0.35)
        case .unknown: return Color.primary.opacity(0.35)
        }
    }
}

/// Thin accent capsule used for quota bars. `overrideColor` lets the Gemini
/// ledger bar use indigo instead of the health-tone palette.
struct CapsuleBar: View {
    let fraction: Double?
    let tone: TileTone
    var overrideColor: Color? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                if let fraction, tone != .unknown {
                    let width = max(4, geo.size.width * CGFloat(min(1, max(0, fraction))))
                    Capsule()
                        .fill(fillColor)
                        .frame(width: width)
                }
            }
        }
        .frame(height: 4)
    }

    private var fillColor: Color {
        if let overrideColor { return overrideColor }
        if tone == .stale { return Color.primary.opacity(0.22) }
        return DS.toneColor(tone)
    }
}
