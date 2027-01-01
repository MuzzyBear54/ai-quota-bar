import AppKit
import SwiftUI
import QuotaCore

/// Stylized, non-logo provider marks drawn with custom `Shape` vectors.
/// Each mark is a geometric abstraction; none are official trademark assets.
enum ProviderMark {
    /// OpenAI: three interlaced loops.
    struct OpenAI: Shape {
        func path(in rect: CGRect) -> Path {
            let side = min(rect.width, rect.height)
            let loop = CGRect(x: -side * 0.19, y: -side * 0.44, width: side * 0.38, height: side * 0.88)
            var p = Path()
            for turn in 0..<3 {
                p.addPath(
                    Path(roundedRect: loop, cornerRadius: side * 0.19)
                        .strokedPath(StrokeStyle(lineWidth: side * 0.095)),
                    transform: CGAffineTransform(translationX: rect.midX, y: rect.midY)
                        .rotated(by: CGFloat(turn) * .pi / 3)
                )
            }
            return p
        }
    }

    /// Claude: a burst of rays.
    struct Claude: Shape {
        func path(in rect: CGRect) -> Path {
            let side = min(rect.width, rect.height)
            var rays = Path()
            for ray in 0..<11 {
                let angle = CGFloat(ray) * 2 * .pi / 11 - .pi / 2
                // Rays of slightly different length look drawn, not machined.
                let outer = side * (ray.isMultiple(of: 2) ? 0.44 : 0.39)
                rays.move(to: CGPoint(x: rect.midX, y: rect.midY))
                rays.addLine(to: CGPoint(x: rect.midX + cos(angle) * outer, y: rect.midY + sin(angle) * outer))
            }
            return rays.strokedPath(StrokeStyle(lineWidth: side * 0.1, lineCap: .round))
        }
    }

    /// Google AI Pro: 4-point concave spark.
    struct GoogleSpark: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let outer = min(rect.width, rect.height) * 0.44
            let inner = min(rect.width, rect.height) * 0.18
            let pts: [Double] = [0, .pi / 2, .pi, 3 * .pi / 2]
            p.move(to: CGPoint(x: c.x, y: c.y - outer))
            for i in 0..<4 {
                let aMid = pts[i] + .pi / 4
                let aNext = pts[(i + 1) % 4]
                let midX = c.x + CGFloat(cos(aMid)) * inner
                let midY = c.y + CGFloat(sin(aMid)) * inner
                let nx = c.x + CGFloat(cos(aNext)) * outer
                let ny = c.y + CGFloat(sin(aNext)) * outer
                p.addLine(to: CGPoint(x: midX, y: midY))
                p.addLine(to: CGPoint(x: nx, y: ny))
            }
            p.closeSubpath()
            return p
        }
    }

    /// Gemini API: spark inside angle brackets.
    struct Gemini: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let midY = rect.midY
            let left = rect.minX + rect.width * 0.16
            let right = rect.maxX - rect.width * 0.16
            let top = rect.minY + rect.height * 0.18
            let bot = rect.maxY - rect.height * 0.18
            let c0 = rect.minX + rect.width * 0.44
            let c1 = rect.maxX - rect.width * 0.44
            p.move(to: CGPoint(x: left, y: midY))
            p.addLine(to: CGPoint(x: c0, y: top))
            p.move(to: CGPoint(x: left, y: midY))
            p.addLine(to: CGPoint(x: c0, y: bot))
            p.move(to: CGPoint(x: right, y: midY))
            p.addLine(to: CGPoint(x: c1, y: top))
            p.move(to: CGPoint(x: right, y: midY))
            p.addLine(to: CGPoint(x: c1, y: bot))
            // small spark dot
            let spark = CGPoint(x: rect.midX, y: rect.midY)
            p.addEllipse(in: CGRect(
                x: spark.x - rect.width * 0.08,
                y: spark.y - rect.width * 0.08,
                width: rect.width * 0.16,
                height: rect.width * 0.16
            ))
            return p
        }
    }

    /// DeepSeek: wave-fin arc.
    struct DeepSeek: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let midY = rect.midY
            let left = rect.minX + rect.width * 0.12
            let right = rect.maxX - rect.width * 0.12
            let amp = rect.height * 0.30
            p.move(to: CGPoint(x: left, y: midY))
            p.addCurve(
                to: CGPoint(x: right, y: midY),
                control1: CGPoint(x: left + rect.width * 0.3, y: midY - amp),
                control2: CGPoint(x: left + rect.width * 0.55, y: midY + amp)
            )
            return p
        }
    }
}

/// A provider's mark in one colour.
struct ProviderMarkShape: View {
    let provider: ProviderID
    let style: Color

    var body: some View {
        switch provider {
        case .openAI: ProviderMark.OpenAI().fill(style)
        case .claudePro, .claudeProSecondary, .claudeWork: ProviderMark.Claude().fill(style)
        case .antigravityGemini, .antigravityClaude: ProviderMark.GoogleSpark().fill(style)
        case .geminiAPI: ProviderMark.Gemini().stroke(style, lineWidth: 1.4)
        case .deepSeek: ProviderMark.DeepSeek().stroke(style, lineWidth: 1.6)
        }
    }
}

struct ProviderMarkView: View {
    let provider: ProviderID
    var size: CGFloat = 16

    var body: some View {
        ProviderMarkShape(provider: provider, style: DS.tint(provider))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
