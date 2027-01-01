import QuotaCore
import SwiftUI

/// The course of one window from its start to its reset: what was left at each
/// reading, the line of an even use, and where the present rate leads.
struct WindowChart: View {
    let title: String
    let window: QuotaWindow
    let samples: [UsageSample]
    let state: WindowState
    let now: Date
    @State private var pointer: CGFloat?
    @State private var width: CGFloat = 0

    private static let height: CGFloat = 46
    /// Room for the marker at both ends of the time axis.
    private static let margin: CGFloat = 3

    private var pace: WindowPace { UsagePace.pace(window, samples: samples, now: now) }
    private var course: [UsageSample] { UsagePace.course(window, samples: samples) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(heading).foregroundStyle(.secondary).minimumScaleFactor(0.8)
            }
            .font(DS.smallStrong)
            .lineLimit(1)

            Canvas { context, size in draw(in: &context, size: size) }
                .frame(height: Self.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase { pointer = point.x } else { pointer = nil }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }

            Text(verdict)
                .font(DS.small)
                .foregroundStyle(pace.emptyAt != nil && state != .old ? AnyShapeStyle(DS.low) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(QuotaFormat.percentRemaining(window.remainingFraction)) left. \(verdict)")
    }

    // MARK: Words

    /// The reading under the pointer, otherwise when the window ends.
    private var heading: String {
        if let sample = hovered {
            return "\(QuotaFormat.percentRemaining(sample.remaining)) at \(QuotaFormat.moment(sample.at, now: now, brief: true))"
        }
        guard let reset = window.resetsAt, reset > now, !UsagePace.isUnstarted(window) else { return "" }
        return "until \(QuotaFormat.moment(reset, now: now, brief: true))"
    }

    private var verdict: String {
        switch state {
        case .unknown: return "Waiting for a new reading"
        case .ready: return "Starts with the next message"
        case .usedUp: return "Used up"
        case .old: return "Not a current reading"
        default: break
        }
        if let end = pace.emptyAt { return "Runs out \(QuotaFormat.moment(end, now: now))" }
        guard let rate = pace.usedPerHour, let rest = pace.remainingAtReset else { return "Too few readings for a trend" }
        if rate == 0 { return "No recent use" }
        return rest < 0.03 ? "Just lasts until the reset" : "Lasts, about \(QuotaFormat.percentRemaining(rest)) to spare"
    }

    // MARK: Geometry

    private var span: (start: Date, end: Date)? {
        guard !UsagePace.isUnstarted(window), let end = window.resetsAt,
              let duration = window.windowDuration, duration > 0 else { return nil }
        return (end.addingTimeInterval(-duration), end)
    }

    private func x(_ date: Date, _ size: CGSize) -> CGFloat {
        guard let span else { return 0 }
        let share = date.timeIntervalSince(span.start) / span.end.timeIntervalSince(span.start)
        return Self.margin + (size.width - 2 * Self.margin) * min(1, max(0, share))
    }

    private func y(_ left: Double, _ size: CGSize) -> CGFloat {
        Self.margin + (size.height - 2 * Self.margin) * (1 - left)
    }

    private var hovered: UsageSample? {
        guard let pointer, let span, width > 2 * Self.margin else { return nil }
        let share = (pointer - Self.margin) / (width - 2 * Self.margin)
        let date = span.start.addingTimeInterval(span.end.timeIntervalSince(span.start) * share)
        return course.min { abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date)) }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let floor = y(0, size)
        context.stroke(Path { $0.move(to: CGPoint(x: Self.margin, y: floor)); $0.addLine(to: CGPoint(x: size.width - Self.margin, y: floor)) },
                       with: .color(.primary.opacity(0.14)), lineWidth: 1)
        guard let span, !course.isEmpty else { return }

        // An even use of the whole window.
        context.stroke(Path { path in
            path.move(to: CGPoint(x: x(span.start, size), y: y(1, size)))
            path.addLine(to: CGPoint(x: x(span.end, size), y: floor))
        }, with: .color(.primary.opacity(0.18)), lineWidth: 1)

        let points = course.map { CGPoint(x: x($0.at, size), y: y($0.remaining, size)) }
        let end = points[points.count - 1]

        var area = Path()
        area.addLines(points + [CGPoint(x: end.x, y: floor), CGPoint(x: points[0].x, y: floor)])
        context.fill(area, with: .color(state.fill.opacity(0.10)))
        var line = Path()
        line.addLines(points)
        context.stroke(line, with: .color(state.fill), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

        if state != .old, let rate = pace.usedPerHour, rate > 0, let rest = pace.remainingAtReset {
            let goal = pace.emptyAt.map { CGPoint(x: x($0, size), y: floor) }
                ?? CGPoint(x: x(span.end, size), y: y(rest, size))
            context.stroke(Path { $0.move(to: end); $0.addLine(to: goal) },
                           with: .color(pace.emptyAt == nil ? DS.quiet : DS.low),
                           style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [1, 3.5]))
        }
        dot(at: end, color: state.fill, in: &context)

        if let sample = hovered {
            let point = CGPoint(x: x(sample.at, size), y: y(sample.remaining, size))
            context.stroke(Path { $0.move(to: CGPoint(x: point.x, y: 0)); $0.addLine(to: CGPoint(x: point.x, y: size.height)) },
                           with: .color(.primary.opacity(0.25)), lineWidth: 1)
            dot(at: point, color: .primary, in: &context)
        }
    }

    private func dot(at point: CGPoint, color: Color, in context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(color))
    }
}
