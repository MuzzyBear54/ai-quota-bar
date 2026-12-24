import AppKit
import SwiftUI
import QuotaCore

/// Stylized, non-logo provider marks drawn with custom `Shape` vectors.
/// Each mark is a geometric abstraction; none are official trademark assets.
enum ProviderMark {
    /// OpenAI: 6-petal hex-knot (petals around a small core).
    struct OpenAI: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let petal = min(rect.width, rect.height) * 0.23
            let orbit = min(rect.width, rect.height) * 0.27
            for i in 0..<6 {
                let angle = Double(i) * .pi / 3
                let cx = c.x + CGFloat(cos(angle)) * orbit
                let cy = c.y + CGFloat(sin(angle)) * orbit
                p.addEllipse(in: CGRect(
                    x: cx - petal, y: cy - petal,
                    width: petal * 2, height: petal * 2
                ))
            }
            let core = petal * 0.8
            p.addEllipse(in: CGRect(
                x: c.x - core, y: c.y - core,
                width: core * 2, height: core * 2
            ))
            return p
        }
    }

    /// Claude: 8-ray starburst.
    struct Claude: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let outer = min(rect.width, rect.height) * 0.44
            let inner = min(rect.width, rect.height) * 0.14
            for i in 0..<8 {
                let a0 = Double(i) * .pi / 4
                let a1 = a0 + .pi / 8
                let x0 = c.x + CGFloat(cos(a0)) * outer
                let y0 = c.y + CGFloat(sin(a0)) * outer
                let x1 = c.x + CGFloat(cos(a1)) * inner
                let y1 = c.y + CGFloat(sin(a1)) * inner
                let x2 = c.x + CGFloat(cos(a0 + .pi / 4)) * outer
                let y2 = c.y + CGFloat(sin(a0 + .pi / 4)) * outer
                p.move(to: CGPoint(x: x0, y: y0))
                p.addLine(to: CGPoint(x: x1, y: y1))
                p.addLine(to: CGPoint(x: x2, y: y2))
                p.closeSubpath()
            }
            return p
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

/// The tinted rounded square + mark, sized 20×20 (16×16 strokes).
struct ProviderMarkView: View {
    let provider: ProviderID

    private var tint: Color { DS.providerTint(provider) }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(tint.opacity(0.12))
                .frame(width: 20, height: 20)
            markContent
                .frame(width: 14, height: 14)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var markContent: some View {
        switch provider {
        case .openAI:
            ProviderMark.OpenAI().fill(tint)
        case .claudePro, .claudeProSecondary, .claudeWork:
            ProviderMark.Claude().fill(tint)
        case .antigravityGemini, .antigravityClaude:
            ProviderMark.GoogleSpark().fill(tint)
        case .geminiAPI:
            ProviderMark.Gemini().stroke(tint, lineWidth: 1.4)
        case .deepSeek:
            ProviderMark.DeepSeek().stroke(tint, lineWidth: 1.6)
        }
    }
}
