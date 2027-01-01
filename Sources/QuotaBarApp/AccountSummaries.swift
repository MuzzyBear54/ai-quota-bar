import QuotaCore
import SwiftUI

/// The numbers of one account, drawn in the chosen design.
struct AccountSummary: View {
    let account: PanelAccount
    let now: Date
    @Environment(\.panelStyle) private var style

    var body: some View {
        switch style.design {
        case .compact: CompactSummary(rows: rows)
        case .table: TableSummary(rows: rows)
        case .rings: RingsSummary(rows: rows)
        case .large: LargeSummary(rows: rows)
        }
    }

    private var rows: AccountRows { AccountRows(account: account, style: style, now: now) }
}

/// One account with its windows already read, for the four designs.
struct AccountRows {
    struct Lane: Identifiable {
        let id: String
        let label: String?
        let five: WindowReading?
        let week: WindowReading?
    }

    let account: PanelAccount
    let lanes: [Lane]
    let money: MoneyReading?

    init(account: PanelAccount, style: PanelStyle, now: Date) {
        self.account = account
        lanes = account.lanes.map { lane in
            let isCurrent = account.snapshots.first { $0.id == lane.provider }?.health == .ok
            func read(_ window: QuotaWindow?) -> WindowReading? {
                window.map { WindowReading($0, isCurrent: isCurrent, style: style, now: now) }
            }
            return Lane(id: lane.id, label: lane.label, five: read(lane.five), week: read(lane.week))
        }
        money = account.money.map(MoneyReading.init)
    }
}

/// The Gemini API ledger has an amount instead of windows.
struct MoneyReading {
    let amount: String
    let limit: String?
    let left: Double?
    static let tooltip = "OpenCode's own ledger, not Google's bill"

    init(_ money: MoneyFigure) {
        let available = money.spendable ?? money.remaining
        let whole = money.spendableLimit ?? money.limit
        amount = QuotaFormat.money(available, code: money.currencyCode)
        limit = whole.map { "of \(QuotaFormat.money($0, code: money.currencyCode)) to spend" }
        if let whole, whole > 0, let available {
            left = min(1, max(0, NSDecimalNumber(decimal: available / whole).doubleValue))
        } else {
            left = nil
        }
    }
}

private struct AccountMark: View {
    let account: PanelAccount
    var size: CGFloat = 16

    var body: some View {
        ProviderMarkView(provider: account.id, size: size)
            .opacity(account.isCurrent ? 1 : 0.45)
    }
}

// MARK: - Compact

/// One line per limit: small bars, no times. What needs attention is a symbol.
private struct CompactSummary: View {
    let rows: AccountRows
    @Environment(\.panelStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if rows.lanes.isEmpty {
                HStack(spacing: 6) {
                    name
                    Spacer(minLength: 8)
                    if let money = rows.money {
                        Text(money.amount).font(DS.compactNumber).help(MoneyReading.tooltip)
                    }
                }
                .frame(minHeight: 16)
            }
            ForEach(Array(rows.lanes.enumerated()), id: \.element.id) { index, lane in
                HStack(spacing: style.design.columnGap) {
                    Group {
                        if index == 0 {
                            name
                        } else {
                            Text(lane.label ?? "").font(DS.small).foregroundStyle(.secondary).padding(.leading, 20)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    cell(lane.five)
                    cell(lane.week)
                }
            }
        }
    }

    private var name: some View {
        HStack(spacing: 6) {
            AccountMark(account: rows.account, size: 14)
            Text(rows.account.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if let notice = rows.account.notices.first(where: \.isWarning) ?? rows.account.notices.first {
                Image(systemName: notice.symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(notice.color)
                    .help(rows.account.notices.map(\.text).joined(separator: "\n"))
            }
        }
    }

    @ViewBuilder private func cell(_ reading: WindowReading?) -> some View {
        HStack(spacing: 6) {
            if let reading {
                Text(reading.number)
                    .font(DS.compactNumber)
                    .foregroundStyle(reading.state.text)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                QuotaBar(left: reading.left, state: reading.state, even: reading.even).frame(width: 30)
            }
        }
        .frame(width: style.design.cell)
        .help(reading.map { [$0.countdown.map { "Begins again in \($0)" }, $0.tooltip].compactMap { $0 }.joined(separator: "\n") } ?? "")
    }
}

// MARK: - Table

/// Number, time and bar in fixed columns.
private struct TableSummary: View {
    let rows: AccountRows
    @Environment(\.panelStyle) private var style

    var body: some View {
        if rows.lanes.isEmpty {
            HStack(spacing: 8) {
                AccountMark(account: rows.account)
                Text(rows.account.title).font(DS.title).lineLimit(1)
                Spacer(minLength: 8)
                if let money = rows.money {
                    VStack(spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(money.amount).font(DS.number)
                            Spacer(minLength: 2)
                            if let limit = money.limit { Text(limit).font(DS.small).foregroundStyle(.secondary) }
                        }
                        QuotaBar(left: money.left, state: .normal)
                    }
                    .frame(width: 2 * style.design.cell + style.design.columnGap)
                    .help(MoneyReading.tooltip)
                }
            }
            .frame(minHeight: 26)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(rows.lanes.enumerated()), id: \.element.id) { index, lane in
                    HStack(alignment: .center, spacing: style.design.columnGap) {
                        HStack(alignment: .top, spacing: 8) {
                            if index == 0 { AccountMark(account: rows.account) } else { Color.clear.frame(width: 16, height: 1) }
                            VStack(alignment: .leading, spacing: 1) {
                                if index == 0 {
                                    Text(rows.account.title).font(DS.title).lineLimit(1).truncationMode(.tail)
                                }
                                if let label = lane.label {
                                    Text(label).font(DS.small).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        cell(lane.five)
                        cell(lane.week)
                    }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ reading: WindowReading?) -> some View {
        if let reading {
            VStack(spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reading.number)
                        .font(DS.number)
                        .foregroundStyle(reading.state.text)
                        .contentTransition(.numericText())
                    Spacer(minLength: 2)
                    if let countdown = reading.countdown {
                        Text(countdown).font(DS.small).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                QuotaBar(left: reading.left, state: reading.state, even: reading.even)
            }
            .frame(width: style.design.cell)
            .help(reading.tooltip)
        } else {
            Color.clear.frame(width: style.design.cell, height: 1)
        }
    }
}

// MARK: - Rings

/// A tile with one ring per window. Further limits are small lines below; a
/// tile over the whole width has room for the rings of a second limit.
private struct RingsSummary: View {
    let rows: AccountRows
    @Environment(\.isWideTile) private var isWide

    private var large: [AccountRows.Lane] { Array(rows.lanes.prefix(isWide ? 2 : 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                AccountMark(account: rows.account)
                Text(rows.account.title).font(DS.title).lineLimit(1)
                if large.count == 1, let label = large[0].label {
                    Text(label).font(DS.small).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if !large.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(large) { lane in
                        VStack(alignment: .leading, spacing: 7) {
                            if large.count > 1 {
                                Text(lane.label ?? " ").font(DS.small).foregroundStyle(.secondary).lineLimit(1)
                            }
                            HStack(alignment: .top, spacing: 0) {
                                ring(lane.five, title: "5 hours")
                                ring(lane.week, title: "Week")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else if let money = rows.money {
                VStack(alignment: .leading, spacing: 4) {
                    Text(money.amount).font(.system(size: 20, weight: .semibold).monospacedDigit())
                    QuotaBar(left: money.left, state: .normal)
                    if let limit = money.limit { Text(limit).font(DS.small).foregroundStyle(.secondary) }
                }
                .help(MoneyReading.tooltip)
            }
            ForEach(rows.lanes.dropFirst(large.count)) { lane in
                if lane.five != nil, lane.week != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lane.label ?? "").foregroundStyle(.secondary)
                        HStack(spacing: 0) {
                            small(lane.five).frame(maxWidth: .infinity)
                            small(lane.week).frame(maxWidth: .infinity)
                        }
                    }
                    .font(DS.smallStrong)
                    .lineLimit(1)
                } else {
                    HStack(spacing: 8) {
                        Text(lane.label ?? "").foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        small(lane.five)
                        small(lane.week)
                    }
                    .font(DS.smallStrong)
                    .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private func ring(_ reading: WindowReading?, title: String) -> some View {
        if let reading {
            VStack(spacing: 5) {
                RingGauge(reading: reading, lineWidth: 6.5)
                    .frame(width: 64, height: 64)
                    .overlay {
                        Text(reading.number)
                            .font(.system(size: reading.state == .ready ? 12 : 14.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(reading.state.text)
                            .contentTransition(.numericText())
                    }
                VStack(spacing: 1) {
                    Text(title).font(DS.smallStrong)
                    Text(reading.countdown ?? " ").font(DS.small).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .help(reading.tooltip)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
    }

    @ViewBuilder private func small(_ reading: WindowReading?) -> some View {
        if let reading {
            HStack(spacing: 4) {
                RingGauge(reading: reading, lineWidth: 2.5, showsMark: false).frame(width: 12, height: 12)
                Text(reading.number).foregroundStyle(reading.state.text)
            }
            .help(reading.tooltip)
        }
    }
}

/// What is left, as an arc that begins at the top.
struct RingGauge: View {
    let reading: WindowReading
    let lineWidth: CGFloat
    var showsMark = true

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            // Room for the mark, which is a little longer than the line is wide.
            let radius = min(size.width, size.height) / 2 - lineWidth / 2 - (showsMark ? 1 : 0)
            func arc(_ from: Double, _ to: Double) -> Path {
                Path { path in
                    path.addArc(center: center, radius: radius, startAngle: .degrees(from * 360 - 90),
                                endAngle: .degrees(to * 360 - 90), clockwise: false)
                }
            }
            let round = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            context.drawLayer { layer in
                layer.stroke(arc(0, 1), with: .color(DS.track), lineWidth: lineWidth)
                if let left = reading.left, left > 0.0001 {
                    layer.stroke(arc(0, left), with: .color(reading.state.vivid), style: round)
                }
                if showsMark, let even = reading.even {
                    layer.blendMode = .clear
                    layer.stroke(mark(even, center: center, radius: radius), with: .color(.black), lineWidth: 5)
                }
            }
            if showsMark, let even = reading.even {
                context.stroke(mark(even, center: center, radius: radius), with: .color(.primary.opacity(0.6)),
                               style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }

    /// A short line across the ring.
    private func mark(_ even: Double, center: CGPoint, radius: CGFloat) -> Path {
        let angle = even * 2 * .pi - .pi / 2
        func point(_ distance: CGFloat) -> CGPoint {
            CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
        }
        return Path { path in
            path.move(to: point(radius - lineWidth / 2 - 0.5))
            path.addLine(to: point(radius + lineWidth / 2 + 0.5))
        }
    }
}

private struct WideTileKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether an account has the whole width in Rings.
    var isWideTile: Bool {
        get { self[WideTileKey.self] }
        set { self[WideTileKey.self] = newValue }
    }
}

// MARK: - Large

/// Every window is a wide tile that is itself the gauge: it is filled to what
/// is left, with the number on top.
private struct LargeSummary: View {
    let rows: AccountRows
    @Environment(\.panelStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AccountMark(account: rows.account, size: 20)
                Text(rows.account.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                if let label = rows.lanes.first?.label {
                    Text(label).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let first = rows.lanes.first {
                HStack(spacing: style.design.columnGap) {
                    tile(first.five, isMain: true)
                    tile(first.week, isMain: true)
                }
            } else if let money = rows.money {
                LevelTile(left: money.left, color: DS.goodArea) {
                    Text(money.amount).font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                    Spacer(minLength: 4)
                    if let limit = money.limit { Text(limit).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                .frame(height: 54)
                .help(MoneyReading.tooltip)
            }
            ForEach(rows.lanes.dropFirst()) { lane in
                // A limit with one window has its name in the empty column.
                if lane.five != nil, lane.week != nil, let label = lane.label {
                    Text(label).font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 1)
                }
                HStack(spacing: style.design.columnGap) {
                    if lane.five == nil {
                        name(lane.label)
                        tile(lane.week, isMain: false)
                    } else {
                        tile(lane.five, isMain: false)
                        if lane.week == nil { name(lane.label) } else { tile(lane.week, isMain: false) }
                    }
                }
            }
        }
    }

    private func name(_ label: String?) -> some View {
        Text(label ?? "")
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            .padding(.leading, 28)
            .frame(width: style.design.cell, alignment: .leading)
    }

    @ViewBuilder private func tile(_ reading: WindowReading?, isMain: Bool) -> some View {
        if let reading {
            LevelTile(left: reading.left, color: reading.state.vivid, even: reading.even) {
                Text(reading.number)
                    .font(.system(size: isMain ? 30 : 19, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(reading.state == .old || reading.state == .unknown ? .secondary : .primary)
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if let countdown = reading.countdown {
                    Text(countdown)
                        .font(.system(size: isMain ? 13 : 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.72))
                }
            }
            .lineLimit(1)
            .frame(width: style.design.cell, height: isMain ? 54 : 36)
            .help(reading.tooltip)
        } else {
            Color.clear.frame(width: style.design.cell, height: 1)
        }
    }
}

/// A rounded area filled from the left to what is left.
struct LevelTile<Content: View>: View {
    let left: Double?
    let color: Color
    var even: Double?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) { content }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.13)))
                    if let left, left > 0.0001 {
                        context.fill(Path(CGRect(x: 0, y: 0, width: size.width * left, height: size.height)),
                                     with: .color(color.opacity(0.42)))
                    }
                    if let even {
                        // At the edges only, clear of the number.
                        let x = min(size.width - 2, max(0, size.width * even - 1))
                        for y in [0, size.height - 7] {
                            context.fill(Path(CGRect(x: x, y: y, width: 2, height: 7)), with: .color(.primary.opacity(0.7)))
                        }
                    }
                }
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
