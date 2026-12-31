import AppKit
import QuotaCore
import SwiftUI

/// One account of the panel: its numbers, what else there is to know, and
/// after a click its details.
struct AccountView: View {
    let account: PanelAccount
    @ObservedObject var viewModel: QuotaViewModel
    @State private var hovering = false

    private var isExpanded: Bool { viewModel.expanded == account.id }
    private var thresholds: QuotaThresholds { viewModel.settings.prefs.thresholds }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 7) {
                    summary
                    ForEach(account.notices.prefix(3)) { NoticeLine(notice: $0) }
                }
                .padding(.horizontal, DS.rowInset)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken)
            .accessibilityHint(isExpanded ? "Hides the details" : "Shows the details")

            if isExpanded {
                AccountDetails(account: account, viewModel: viewModel)
                    .padding(.horizontal, DS.rowInset)
                    .padding(.top, 4)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isExpanded || hovering ? DS.hover : .clear)
        )
        .onHover { hovering = $0 }
    }

    private func toggle() {
        withAnimation(.snappy(duration: 0.22)) {
            viewModel.expanded = isExpanded ? nil : account.id
        }
    }

    @ViewBuilder private var summary: some View {
        if account.lanes.isEmpty {
            HStack(spacing: 8) {
                mark
                Text(account.title).font(DS.title).lineLimit(1)
                Spacer(minLength: 8)
                if let money = account.money { MoneySummary(money: money) }
            }
            .frame(minHeight: 26)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(account.lanes.enumerated()), id: \.element.id) { index, lane in
                    HStack(alignment: .center, spacing: DS.columnGap) {
                        HStack(alignment: .top, spacing: 8) {
                            if index == 0 { mark } else { Color.clear.frame(width: 16, height: 1) }
                            VStack(alignment: .leading, spacing: 1) {
                                if index == 0 {
                                    Text(account.title).font(DS.title).lineLimit(1).truncationMode(.tail)
                                }
                                if let label = lane.label {
                                    Text(label).font(DS.small).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        cell(lane.five, of: lane)
                        cell(lane.week, of: lane)
                    }
                }
            }
        }
    }

    private var mark: some View {
        ProviderMarkView(provider: account.id)
            .opacity(account.isCurrent ? 1 : 0.45)
    }

    private func cell(_ window: QuotaWindow?, of lane: PanelLane) -> some View {
        let isCurrent = account.snapshots.first { $0.id == lane.provider }?.health == .ok
        return WindowCell(window: window, isCurrent: isCurrent, thresholds: thresholds, now: viewModel.now)
            .frame(width: DS.cell)
    }

    private var spoken: String {
        let numbers = MenuBarMeter.summary([account])
        return ([numbers.isEmpty ? account.title : numbers] + account.notices.map(\.text)).joined(separator: ". ")
    }
}

/// The share that is left of one window, when it begins again, and its bar.
struct WindowCell: View {
    let window: QuotaWindow?
    let isCurrent: Bool
    let thresholds: QuotaThresholds
    let now: Date

    private var state: WindowState { WindowState(window, isCurrent: isCurrent, thresholds: thresholds) }

    var body: some View {
        if let window {
            VStack(spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(state == .ready ? "Ready" : QuotaFormat.percentRemaining(state == .unknown ? nil : window.remainingFraction))
                        .font(DS.number)
                        .foregroundStyle(state.text)
                        .contentTransition(.numericText())
                    Spacer(minLength: 2)
                    if let countdown {
                        Text(countdown).font(DS.small).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                QuotaBar(
                    left: state == .unknown ? nil : window.remainingFraction,
                    state: state,
                    even: state == .old ? nil : UsagePace.evenRemaining(window, now: now)
                )
            }
            .help(tooltip(window))
        } else {
            Color.clear.frame(height: 1)
        }
    }

    private var countdown: String? {
        guard state != .ready, let reset = window?.resetsAt, reset > now else { return nil }
        return QuotaFormat.resetCountdown(to: reset, now: now)
    }

    private func tooltip(_ window: QuotaWindow) -> String {
        var lines: [String] = []
        if state == .ready {
            lines.append("Not started. The window begins with the next message.")
        } else if let reset = window.resetsAt, reset > now {
            lines.append("Resets \(QuotaFormat.moment(reset, now: now))")
        }
        if state != .old, let even = UsagePace.evenRemaining(window, now: now) {
            lines.append("The mark shows even use: \(QuotaFormat.percentRemaining(even)) left by now")
        }
        if let observed = window.observedAt { lines.append("Read \(QuotaFormat.age(since: observed, now: now))") }
        return lines.joined(separator: "\n")
    }
}

struct NoticeLine: View {
    let notice: PanelNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 16)
            Text(notice.text)
                .font(DS.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(notice.isWarning ? AnyShapeStyle(DS.low) : AnyShapeStyle(.secondary))
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch notice.kind {
        case .signIn, .loginExpires: return "key.fill"
        case .runsOut: return "chart.line.downtrend.xyaxis"
        case .unavailable: return "minus.circle"
        case .oldReading: return "clock"
        case .paused: return "pause.fill"
        }
    }
}

/// The Gemini API ledger has an amount instead of windows.
private struct MoneySummary: View {
    let money: MoneyFigure

    var body: some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(QuotaFormat.money(money.spendable ?? money.remaining, code: money.currencyCode)).font(DS.number)
                Spacer(minLength: 2)
                if let limit = money.spendableLimit ?? money.limit {
                    Text("of \(QuotaFormat.money(limit, code: money.currencyCode)) to spend")
                        .font(DS.small).foregroundStyle(.secondary)
                }
            }
            QuotaBar(left: share, state: .normal)
        }
        .frame(width: 2 * DS.cell + DS.columnGap)
        .help("OpenCode's own ledger, not Google's bill")
    }

    private var share: Double? {
        guard let limit = money.spendableLimit ?? money.limit, limit > 0,
              let left = money.spendable ?? money.remaining else { return nil }
        return min(1, max(0, NSDecimalNumber(decimal: left / limit).doubleValue))
    }
}

// MARK: - Details

struct AccountDetails: View {
    let account: PanelAccount
    @ObservedObject var viewModel: QuotaViewModel

    private var settings: Settings { viewModel.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(account.lanes) { lane in
                VStack(alignment: .leading, spacing: 5) {
                    // A pool with both windows has its name above them; a
                    // single chart carries the name itself.
                    if account.lanes.count > 1, lane.windows.count > 1, let label = lane.label {
                        Text(label).font(DS.smallStrong).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        // Under the columns of the table, also when one is empty.
                        chart(lane.five, title: name("5 hours", lane), lane: lane)
                        chart(lane.week, title: name(weekName(lane), lane), lane: lane)
                    }
                }
            }
            FactList(rows: facts)
            if viewModel.showsAllDetails { FactList(rows: rest) }
            HStack(spacing: 6) {
                if let profile = ClaudeLaunchProfile.allCases.first(where: { $0.providerID == account.id }) {
                    Button("Open in Terminal") { ClaudeLauncher.launchOrExplain(profile, settings: settings) }
                }
                if !rest.isEmpty {
                    Button(viewModel.showsAllDetails ? "Fewer details" : "All details") {
                        withAnimation(.snappy(duration: 0.2)) { viewModel.showsAllDetails.toggle() }
                    }
                }
                Spacer(minLength: 0)
                Button { Task { await viewModel.refresh(account) } } label: {
                    if viewModel.isRefreshing(account) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .help("Read this account again")
                .accessibilityLabel("Refresh \(account.title)")
                .disabled(viewModel.isRefreshing(account))
            }
            .controlSize(.small)
        }
    }

    // MARK: Charts

    @ViewBuilder private func chart(_ window: QuotaWindow?, title: String, lane: PanelLane) -> some View {
        if let window {
            WindowChart(
                title: title,
                window: window,
                samples: viewModel.trends[lane.provider]?[window.id] ?? [],
                state: WindowState(
                    window,
                    isCurrent: account.snapshots.first { $0.id == lane.provider }?.health == .ok,
                    thresholds: settings.prefs.thresholds
                ),
                now: viewModel.now
            )
            .frame(maxWidth: .infinity)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
    }

    private func name(_ window: String, _ lane: PanelLane) -> String {
        guard account.lanes.count > 1, lane.windows.count == 1, let label = lane.label else { return window }
        return "\(label), \(window.lowercased())"
    }

    private func weekName(_ lane: PanelLane) -> String {
        guard let week = lane.week, week.kind != .weekly else { return "Week" }
        return week.label
    }

    // MARK: Facts

    /// Rows that say what the owner may want to know. The others stay behind
    /// "All details".
    private var facts: [DetailRow] {
        var rows: [DetailRow] = []
        func add(_ id: String, _ label: String, _ value: String?, emphasis: Bool = false) {
            if let value, !value.isEmpty { rows.append(DetailRow(id: id, label: label, value: value, emphasis: emphasis)) }
        }
        let details = allDetails
        rows += details.filter { $0.emphasis && !$0.value.isEmpty && $0.id != "claude.meta.credits" }
        for snapshot in account.snapshots where snapshot.health != .ok {
            add("diagnostic", "Reason", snapshot.diagnostic)
        }
        if account.snapshots.count == 1 { add("plan", "Plan", account.snapshots[0].subtitle) }
        if let credits = details.first(where: { $0.id == "claude.meta.credits" }) {
            add(credits.id, "Beyond the limit", credits.value, emphasis: credits.emphasis)
        }
        for (id, label) in Self.featured {
            for row in details where row.id == id || (id.hasSuffix(".") && row.id.hasPrefix(id)) {
                add(row.id, label ?? row.label, row.value, emphasis: row.emphasis)
            }
        }
        if let login = account.snapshots.compactMap(\.loginExpiresAt).min() {
            add("login", "Login until", login.formatted(.dateTime.day().month().year().hour().minute()))
        }
        if let observed = account.snapshots.compactMap(\.observedAt).min() {
            add("read", "Read", QuotaFormat.age(since: observed, now: viewModel.now)
                + (account.snapshots.first?.provenance == .cached ? ", from the cache" : ""))
        }
        rows += settings.prefs.billing.info(for: account.id).detailRows(providerName: account.title, now: viewModel.now)
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    private static let featured: [(id: String, label: String?)] = [
        ("claude.meta.share.", nil),
        ("claude.meta.surface", "This week"),
        ("openai.credits", nil),
        ("openai.reset-credits", nil),
        ("antigravity.credits.purchased", nil),
        ("antigravity.last-poll", "Last poll"),
    ]

    private var allDetails: [DetailRow] {
        var seen = Set<String>()
        return account.snapshots.flatMap(\.details).filter { seen.insert($0.id).inserted }
    }

    private var rest: [DetailRow] {
        let shown = Set(facts.map(\.id)).union(["claude.credential-expiry", "claude.observed", "claude.plan"])
        var rows = allDetails.filter { !shown.contains($0.id) && !$0.value.isEmpty }
        if !rows.contains(where: { $0.id.hasSuffix(".source") }), let source = account.snapshots.first?.sourceSummary {
            rows.insert(DetailRow(id: "source", label: "Source", value: source), at: 0)
        }
        if let note = account.snapshots.first?.note { rows.append(DetailRow(id: "note", label: "Note", value: note)) }
        for pool in account.money?.pools ?? [] {
            let available = QuotaFormat.money(pool.available, code: account.money?.currencyCode ?? "USD")
            rows.append(DetailRow(id: "pool." + pool.id, label: pool.label, value: "\(available) available"))
        }
        return rows
    }
}

struct FactList: View {
    let rows: [DetailRow]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    Text(row.value)
                        .foregroundStyle(isWarning(row) ? AnyShapeStyle(DS.low) : AnyShapeStyle(.primary))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(DS.small)
    }

    /// Emphasis on a Claude row means that something needs attention; in the
    /// Gemini ledger it only marks a heading figure.
    private func isWarning(_ row: DetailRow) -> Bool { row.emphasis && row.id.hasPrefix("claude.") }
}
