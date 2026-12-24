import AppKit
import SwiftUI
import QuotaCore

// MARK: - Window grouping

struct WindowGroup: Identifiable {
    let id: String
    let label: String?
    let windows: [QuotaWindow]
}

func groupedRows(_ windows: [QuotaWindow]) -> [WindowGroup] {
    let order: [QuotaWindow.Kind] = [.fiveHour, .weekly, .other]
    var buckets: [String: [QuotaWindow]] = [:]
    for window in windows {
        let key = window.groupLabel ?? ""
        buckets[key, default: []].append(window)
    }
    return buckets.keys.sorted().map { key in
        let sorted = buckets[key]!.sorted { a, b in
            let ai = order.firstIndex(of: a.kind) ?? 99
            let bi = order.firstIndex(of: b.kind) ?? 99
            if ai != bi { return ai < bi }
            return a.id < b.id
        }
        return WindowGroup(
            id: key.isEmpty ? "default" : key,
            label: key.isEmpty ? nil : key,
            windows: sorted
        )
    }
}

func extraWindows(_ windows: [QuotaWindow]) -> [QuotaWindow] {
    groupedRows(windows).flatMap { $0.windows.dropFirst(2) }
}

func windowIsStale(_ window: QuotaWindow, snapshot: ProviderSnapshot, now: Date) -> Bool {
    guard let threshold = SnapshotFreshness.staleAfter(snapshot.id),
          let observed = window.observedAt ?? snapshot.observedAt else { return false }
    return now.timeIntervalSince(observed) > threshold
}

func windowTone(
    _ window: QuotaWindow,
    snapshot: ProviderSnapshot,
    now: Date,
    thresholds: QuotaThresholds = QuotaThresholds()
) -> TileTone {
    switch window.availability {
    case .inactive: return .idle
    case .unknown: return .unknown
    case .measured: break
    }
    guard let remaining = window.remainingFraction else { return .unknown }
    if windowIsStale(window, snapshot: snapshot, now: now) { return .stale }
    if remaining <= 0.0001 { return .exhausted }
    if remaining <= thresholds.critical { return .critical }
    if remaining <= thresholds.low { return .low }
    return .healthy
}

// MARK: - Card groups and dispatch

enum ProviderCardGroup: Identifiable {
    case single(ProviderSnapshot)
    case google(gemini: ProviderSnapshot?, claude: ProviderSnapshot?)

    var id: String {
        switch self {
        case .single(let snapshot): return snapshot.id.rawValue
        case .google: return ProviderID.antigravityGemini.rawValue
        }
    }
}

func cardGroups(
    snapshots: [ProviderSnapshot],
    enabled: Set<ProviderID>,
    order: [ProviderID]
) -> [ProviderCardGroup] {
    let byID = Dictionary(snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var result: [ProviderCardGroup] = []
    var googleEmitted = false
    for id in order where enabled.contains(id) {
        switch id {
        case .antigravityGemini, .antigravityClaude:
            if !googleEmitted {
                let gemini = enabled.contains(.antigravityGemini) ? byID[.antigravityGemini] : nil
                let claude = enabled.contains(.antigravityClaude) ? byID[.antigravityClaude] : nil
                if gemini != nil || claude != nil {
                    result.append(.google(gemini: gemini, claude: claude))
                }
                googleEmitted = true
            }
        default:
            if let snapshot = byID[id] {
                result.append(.single(snapshot))
            }
        }
    }
    return result
}

struct ProviderCardStack: View {
    @ObservedObject var viewModel: QuotaViewModel

    var body: some View {
        let resolved = viewModel.snapshots.map {
            SnapshotFreshness.resolved($0, now: viewModel.now)
        }
        let groups = cardGroups(
            snapshots: resolved,
            enabled: viewModel.settings.prefs.providers.enabled,
            order: viewModel.settings.prefs.providers.sanitizedOrder
        )
        VStack(spacing: viewModel.settings.prefs.display.compact ? 4 : 7) {
            ForEach(groups) { group in
                CardHost(group: group, viewModel: viewModel, now: viewModel.now)
            }
        }
    }
}

struct CardHost: View {
    let group: ProviderCardGroup
    @ObservedObject var viewModel: QuotaViewModel
    let now: Date

    var body: some View {
        switch group {
        case .single(let snapshot):
            switch snapshot.id {
            case .geminiAPI:
                GeminiAPICard(snapshot: snapshot, viewModel: viewModel, now: now)
            case .deepSeek:
                DeepSeekRow(snapshot: snapshot, viewModel: viewModel, now: now)
            default:
                QuotaProviderCard(snapshot: snapshot, viewModel: viewModel, now: now)
            }
        case .google(let gemini, let claude):
            GoogleAIProCard(gemini: gemini, claude: claude, viewModel: viewModel, now: now)
        }
    }
}

// MARK: - Shared card chrome

private func collapsedSummary(_ snapshot: ProviderSnapshot, now: Date) -> String {
    let resolved = SnapshotFreshness.resolved(snapshot, now: now)
    let windows = resolved.windows.filter { $0.remainingFraction != nil }.prefix(2)
    if !windows.isEmpty {
        return windows.map {
            "\($0.label) \(QuotaFormat.percentRemaining($0.remainingFraction))"
        }.joined(separator: " · ")
    }
    if let money = resolved.money, let spendable = money.spendable {
        return "\(QuotaFormat.money(spendable, code: money.currencyCode)) spendable"
    }
    return resolved.statusText ?? (resolved.health == .ok ? "No current reading" : "Unavailable")
}

private func collapsedBinding(
    _ id: ProviderID,
    _ settings: Settings
) -> Binding<Bool> {
    Binding(
        get: { settings.prefs.display.isCollapsed(id) },
        set: { value in
            settings.mutatePreferences { $0.display.setCollapsed(value, for: id) }
        }
    )
}

// MARK: - Generic quota card (Claude 1/2, OpenAI, single Antigravity pool)

struct QuotaProviderCard: View {
    let snapshot: ProviderSnapshot
    @ObservedObject var viewModel: QuotaViewModel
    let now: Date
    @State private var detailsExpanded = false

    private var settings: Settings { viewModel.settings }
    private var compact: Bool { settings.prefs.display.compact }
    private var collapsed: Bool { settings.prefs.display.isCollapsed(snapshot.id) }
    private var title: String { settings.prefs.providers.displayName(for: snapshot.id) }
    private var severity: QuotaSeverity {
        settings.prefs.thresholds.worstSeverity(for: snapshot, now: now)
    }
    private var billing: BillingInfo { settings.prefs.billing.info(for: snapshot.id) }
    private var isRefreshing: Bool { viewModel.refreshingProviders.contains(snapshot.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            CardHeader(
                provider: snapshot.id,
                title: title,
                plan: snapshot.subtitle,
                snapshot: snapshot,
                controllerBadge: snapshot.controllerBadge,
                severity: severity,
                collapsed: collapsed,
                detailsExpanded: detailsExpanded,
                isRefreshing: isRefreshing,
                compact: compact,
                now: now,
                onToggleCollapsed: {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        settings.mutatePreferences {
                            $0.display.setCollapsed(!collapsed, for: snapshot.id)
                        }
                    }
                },
                onToggleDetails: { withAnimation(.easeInOut(duration: 0.16)) { detailsExpanded.toggle() } },
                onRefresh: { Task { await viewModel.refresh(providerID: snapshot.id) } }
            )
            .help(billing.tooltip(providerName: title, now: now) ?? "\(title) · quota card")

            if collapsed {
                CollapsedSummaryLine(text: collapsedSummary(snapshot, now: now))
            } else {
                if detailsExpanded {
                    GroupDetailsDrawer(
                        snapshot: snapshot,
                        money: nil,
                        now: now,
                        extraRows: billingRows
                    )
                }
                ForEach(groupedRows(snapshot.windows)) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        if let label = group.label, !label.isEmpty {
                            Text(label)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        WindowPairRow(
                            windows: group.windows,
                            snapshot: snapshot,
                            now: now,
                            providerName: title,
                            thresholds: settings.prefs.thresholds,
                            compact: compact
                        )
                    }
                }
            }
        }
        .padding(.vertical, compact ? 3 : 5)
        .padding(.horizontal, compact ? 8 : 10)
        .cardSurface()
    }

    private var billingRows: [DetailRow] {
        billing.detailRows(providerName: title, now: now)
    }
}

// MARK: - Google AI Pro (combined pools)

struct GoogleAIProCard: View {
    let gemini: ProviderSnapshot?
    let claude: ProviderSnapshot?
    @ObservedObject var viewModel: QuotaViewModel
    let now: Date
    @State private var detailsExpanded = false

    private var settings: Settings { viewModel.settings }
    private var compact: Bool { settings.prefs.display.compact }
    private var groupID: ProviderID { .antigravityGemini }
    private var collapsed: Bool { settings.prefs.display.isCollapsed(groupID) }
    private var title: String {
        let custom = settings.prefs.providers.customNames[groupID]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? "Google AI Pro" : String(custom.prefix(48))
    }
    private var combined: ProviderSnapshot { combinedHeaderSnapshot }
    private var severity: QuotaSeverity {
        settings.prefs.thresholds.worstSeverity(for: combined, now: now)
    }
    private var billing: BillingInfo { settings.prefs.billing.info(for: groupID) }
    private var isRefreshing: Bool {
        viewModel.refreshingProviders.contains(.antigravityGemini)
            || viewModel.refreshingProviders.contains(.antigravityClaude)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            CardHeader(
                provider: groupID,
                title: title,
                plan: nil,
                snapshot: combined,
                controllerBadge: nil,
                severity: severity,
                collapsed: collapsed,
                detailsExpanded: detailsExpanded,
                isRefreshing: isRefreshing,
                compact: compact,
                now: now,
                onToggleCollapsed: {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        settings.mutatePreferences {
                            $0.display.setCollapsed(!collapsed, for: groupID)
                        }
                    }
                },
                onToggleDetails: { withAnimation(.easeInOut(duration: 0.16)) { detailsExpanded.toggle() } },
                onRefresh: {
                    Task {
                        await viewModel.refresh(providerID: .antigravityGemini)
                        await viewModel.refresh(providerID: .antigravityClaude)
                    }
                }
            )
            .help(billing.tooltip(providerName: title, now: now) ?? "\(title) · quota card")

            if collapsed {
                CollapsedSummaryLine(text: googleCollapsedSummary)
            } else {
                if detailsExpanded {
                    CombinedPoolDetails(
                        gemini: gemini,
                        claude: claude,
                        now: now,
                        extraRows: billing.detailRows(providerName: title, now: now)
                    )
                }
                SubPoolBlock(title: "Gemini Models", snapshot: gemini, now: now, compact: compact, thresholds: settings.prefs.thresholds)
                SubPoolBlock(title: "Claude & GPT", snapshot: claude, now: now, compact: compact, thresholds: settings.prefs.thresholds)
            }
        }
        .padding(.vertical, compact ? 3 : 5)
        .padding(.horizontal, compact ? 8 : 10)
        .cardSurface()
    }

    private var googleCollapsedSummary: String {
        func pair(_ snapshot: ProviderSnapshot?) -> String? {
            guard let snapshot else { return nil }
            let windows = SnapshotFreshness.resolved(snapshot, now: now).windows
            let five = windows.first { $0.kind == .fiveHour && $0.remainingFraction != nil }
            let week = windows.first { $0.kind == .weekly && $0.remainingFraction != nil }
            let values = [five, week]
                .compactMap { $0?.remainingFraction }
                .map(QuotaFormat.percentRemaining)
            return values.isEmpty ? nil : values.joined(separator: "/")
        }
        let parts = [
            pair(gemini).map { "Gem \($0)" },
            pair(claude).map { "Claude \($0)" },
        ].compactMap { $0 }
        return parts.isEmpty ? collapsedSummary(combined, now: now) : parts.joined(separator: " · ")
    }

    private var combinedHeaderSnapshot: ProviderSnapshot {
        let rank: [ProviderHealth: Int] = [
            .ok: 0, .stale: 1, .authRequired: 2, .unavailable: 3, .error: 4,
        ]
        let health = [gemini?.health, claude?.health]
            .compactMap { $0 }
            .max { (rank[$0] ?? 0) < (rank[$1] ?? 0) } ?? .unavailable
        let windows = (gemini?.windows ?? []) + (claude?.windows ?? [])
        let observed = [gemini?.observedAt, claude?.observedAt].compactMap { $0 }.min()
        let statusText: String? = {
            guard health != .ok else { return nil }
            return (health == gemini?.health) ? gemini?.statusText : claude?.statusText
        }()
        let provenance = gemini?.provenance ?? claude?.provenance ?? .controllerTelemetry
        return ProviderSnapshot(
            id: .antigravityGemini,
            title: title,
            subtitle: "Antigravity",
            health: health,
            statusText: statusText,
            windows: windows,
            observedAt: observed,
            provenance: provenance
        )
    }
}

struct SubPoolBlock: View {
    let title: String
    let snapshot: ProviderSnapshot?
    let now: Date
    let compact: Bool
    var thresholds: QuotaThresholds = QuotaThresholds()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if let snapshot {
                ForEach(groupedRows(snapshot.windows)) { group in
                    WindowPairRow(
                        windows: group.windows,
                        snapshot: snapshot,
                        now: now,
                        providerName: snapshot.title,
                        thresholds: thresholds,
                        compact: compact
                    )
                }
            } else {
                Text("No pool state recorded")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Gemini API (controller ledger)

struct GeminiAPICard: View {
    let snapshot: ProviderSnapshot
    @ObservedObject var viewModel: QuotaViewModel
    let now: Date
    @State private var detailsExpanded = false

    private var settings: Settings { viewModel.settings }
    private var compact: Bool { settings.prefs.display.compact }
    private var collapsed: Bool { settings.prefs.display.isCollapsed(snapshot.id) }
    private var title: String { settings.prefs.providers.displayName(for: snapshot.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            CardHeader(
                provider: snapshot.id,
                title: title,
                plan: nil,
                snapshot: snapshot,
                controllerBadge: nil,
                severity: .unknown,
                collapsed: collapsed,
                detailsExpanded: detailsExpanded,
                isRefreshing: viewModel.refreshingProviders.contains(snapshot.id),
                compact: compact,
                now: now,
                onToggleCollapsed: {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        settings.mutatePreferences {
                            $0.display.setCollapsed(!collapsed, for: snapshot.id)
                        }
                    }
                },
                onToggleDetails: { withAnimation(.easeInOut(duration: 0.16)) { detailsExpanded.toggle() } },
                onRefresh: { Task { await viewModel.refresh(providerID: snapshot.id) } }
            )
            .help(settings.prefs.billing.info(for: snapshot.id).tooltip(providerName: title, now: now) ?? "\(title) · ledger")
            if collapsed {
                CollapsedSummaryLine(text: collapsedSummary(snapshot, now: now))
            } else {
                if detailsExpanded {
                    GroupDetailsDrawer(
                        snapshot: snapshot,
                        money: snapshot.money,
                        now: now,
                        extraRows: settings.prefs.billing.info(for: snapshot.id)
                            .detailRows(providerName: title, now: now)
                    )
                }
                if let money = snapshot.money {
                    GeminiSpendableBlock(money: money, now: now)
                }
            }
        }
        .padding(.vertical, compact ? 3 : 5)
        .padding(.horizontal, compact ? 8 : 10)
        .cardSurface()
    }
}

// MARK: - DeepSeek row

struct DeepSeekRow: View {
    let snapshot: ProviderSnapshot
    @ObservedObject var viewModel: QuotaViewModel
    let now: Date
    @State private var expanded = false

    private var title: String { viewModel.settings.prefs.providers.displayName(for: snapshot.id) }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    ProviderMarkView(provider: snapshot.id)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let subtitle = snapshot.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(snapshot.note ?? snapshot.statusText ?? "Unavailable")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button {
                        Task { await viewModel.refresh(providerID: snapshot.id) }
                    } label: {
                        if viewModel.refreshingProviders.contains(snapshot.id) {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh \(title)")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())

            if expanded, let diagnostic = snapshot.diagnostic, !diagnostic.isEmpty {
                Divider().padding(.vertical, 4)
                Text(diagnostic)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .cardSurface()
    }
}

// MARK: - Header

struct CardHeader: View {
    let provider: ProviderID
    let title: String
    let plan: String?
    let snapshot: ProviderSnapshot
    let controllerBadge: String?
    let severity: QuotaSeverity
    let collapsed: Bool
    let detailsExpanded: Bool
    let isRefreshing: Bool
    let compact: Bool
    let now: Date
    let onToggleCollapsed: () -> Void
    let onToggleDetails: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onToggleCollapsed) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Expand card" : "Collapse card")

            Button(action: onToggleDetails) {
                HStack(spacing: 6) {
                    ProviderMarkView(provider: provider)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let plan, !plan.isEmpty, !compact {
                        Text(plan)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if severity.isWarning {
                        SeverityPill(severity: severity)
                    }
                    if let badge = controllerBadge, !badge.isEmpty, !compact {
                        ControllerPausePill(text: badge)
                    }
                    StatusBadge(snapshot: snapshot, now: now)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(detailsExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onRefresh) {
                if isRefreshing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.borderless)
            .help("Refresh \(title)")
            .accessibilityLabel("Refresh \(title)")
            .disabled(isRefreshing)
        }
        .frame(minHeight: 18)
    }
}

struct SeverityPill: View {
    let severity: QuotaSeverity

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: severity.symbol)
                .font(.system(size: 9, weight: .semibold))
            Text(severity.label)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(DS.toneColor(tone))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(Capsule().fill(DS.toneColor(tone).opacity(0.14)))
        .accessibilityElement(children: .combine)
    }

    private var tone: TileTone {
        switch severity {
        case .low: return .low
        case .critical, .exhausted: return .critical
        default: return .healthy
        }
    }
}

struct CollapsedSummaryLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.leading, 19)
    }
}

struct ControllerPausePill: View {
    let text: String

    var body: some View {
        Image(systemName: "pause.circle.fill")
            .font(.system(size: 10, weight: .semibold))
            .help(text)
            .foregroundStyle(DS.lowAmber)
            .padding(2)
            .background(Capsule().fill(DS.lowAmber.opacity(0.14)))
            .accessibilityLabel("OpenCode paused")
            .accessibilityHint(text)
    }
}

// MARK: - Status badge

struct StatusBadge: View {
    let snapshot: ProviderSnapshot
    let now: Date

    private var badgeInfo: (symbol: String, word: String, color: Color) {
        let hasStale = snapshot.windows.contains { windowIsStale($0, snapshot: snapshot, now: now) }
        let allStale = !snapshot.windows.isEmpty
            && snapshot.windows.allSatisfy { windowIsStale($0, snapshot: snapshot, now: now) }

        if snapshot.health == .ok, hasStale, !allStale {
            return ("clock.badge.exclamationmark", "Partial", .secondary)
        }

        switch snapshot.health {
        case .stale: return ("clock", "Stale", .secondary)
        case .authRequired: return ("person.crop.circle.badge.exclamationmark", "Sign in", .primary)
        case .unavailable: return ("minus.circle", "Unavailable", .secondary)
        case .error: return ("exclamationmark.triangle.fill", "Error", .primary)
        case .ok: break
        }

        switch snapshot.provenance {
        case .live: return ("checkmark.circle.fill", "Live", DS.healthy)
        case .controllerTelemetry: return ("checkmark.circle", "Controller", DS.healthy)
        case .controllerLedger: return ("book.closed.fill", "Ledger", DS.ledgerIndigo)
        case .cached: return ("clock.arrow.circlepath", "Cached", .secondary)
        case .none: return ("checkmark.circle", "OK", .secondary)
        }
    }

    var body: some View {
        let info = badgeInfo
        HStack(spacing: 3) {
            Image(systemName: info.symbol).font(.system(size: 9, weight: .semibold))
            Text(info.word).font(.system(size: 9, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(info.color)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tiles

struct WindowPairRow: View {
    let windows: [QuotaWindow]
    let snapshot: ProviderSnapshot
    let now: Date
    var providerName: String = ""
    var thresholds: QuotaThresholds = QuotaThresholds()
    var compact: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 6 : 8) {
            ForEach(windows.prefix(2)) { window in
                QuotaTile(
                    window: window,
                    snapshot: snapshot,
                    now: now,
                    providerName: providerName,
                    thresholds: thresholds,
                    compact: compact
                )
            }
        }
    }
}

struct QuotaTile: View {
    let window: QuotaWindow
    let snapshot: ProviderSnapshot
    let now: Date
    var providerName: String = ""
    var thresholds: QuotaThresholds = QuotaThresholds()
    var compact: Bool = false

    private var tone: TileTone {
        windowTone(window, snapshot: snapshot, now: now, thresholds: thresholds)
    }

    private var percentText: String {
        switch tone {
        case .idle: return "Ready"
        case .unknown: return "—"
        default:
            guard let fraction = window.remainingFraction else { return "—" }
            return "\(Int((fraction * 100).rounded()))%"
        }
    }

    private var barFraction: Double? {
        switch tone {
        case .idle: return 1.0
        case .unknown: return nil
        default: return window.remainingFraction
        }
    }

    private var percentColor: Color {
        switch tone {
        case .idle: return DS.healthy
        case .exhausted: return DS.criticalRed
        case .unknown, .stale: return Color.primary.opacity(0.45)
        default: return Color.primary
        }
    }

    private var warningIcon: String? {
        switch tone {
        case .exhausted: return "xmark.octagon.fill"
        case .critical: return "exclamationmark.octagon.fill"
        case .low: return "exclamationmark.triangle.fill"
        default: return nil
        }
    }

    private var footerText: String {
        switch tone {
        case .idle: return "Starts with first message"
        case .unknown:
            if let resetsAt = window.resetsAt, resetsAt <= now {
                return "Reset passed · awaiting data"
            }
            return "No current reading"
        case .stale:
            return "Stale · \(QuotaFormat.age(since: window.observedAt, now: now))"
        default:
            guard let resetsAt = window.resetsAt else { return " " }
            let countdown = QuotaFormat.resetCountdown(to: resetsAt, now: now)
            return countdown == "now" ? "Resets now" : "Resets \(countdown)"
        }
    }

    private var footerSymbol: String? {
        switch tone {
        case .idle: return "plus.circle"
        case .unknown: return "minus.circle"
        case .stale: return "clock"
        default: return nil
        }
    }

    private var tooltip: String {
        QuotaFormat.resetTooltip(
            providerName: providerName.isEmpty ? snapshot.title : providerName,
            window: window,
            snapshot: snapshot,
            observedAt: window.observedAt ?? snapshot.observedAt,
            now: now
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(window.label)
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let icon = warningIcon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.toneColor(tone))
                }
                Text(percentText)
                    .font(.system(size: compact ? 13 : 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(percentColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            CapsuleBar(fraction: barFraction, tone: tone)
            if compact {
                Text(footerText)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                HStack(spacing: 3) {
                    if let symbol = footerSymbol {
                        Image(systemName: symbol).font(.system(size: 9))
                    }
                    Text(footerText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, compact ? 3 : 5)
        .frame(maxWidth: .infinity, minHeight: compact ? 38 : 48, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(DS.tileFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            strokeColor,
                            style: StrokeStyle(lineWidth: 0.5, dash: tone == .stale ? [3, 2] : [])
                        )
                )
        )
        .help(tooltip)
        .accessibilityElement(children: .combine)
    }

    private var strokeColor: Color {
        tone == .stale ? Color.primary.opacity(0.35) : DS.tileStroke
    }
}

// MARK: - Details drawer

struct GroupDetailsDrawer: View {
    let snapshot: ProviderSnapshot
    let money: MoneyFigure?
    let now: Date
    var extraRows: [DetailRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            DetailRowsList(rows: buildDetails(snapshot: snapshot, money: money, now: now) + extraRows)
        }
        .padding(.top, 2)
    }
}

struct DetailRowsList: View {
    let rows: [DetailRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 8) {
                    Text(row.label)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 88, alignment: .leading)
                    Text(row.value)
                        .font(.system(size: 10))
                        .foregroundStyle(row.emphasis ? Color.primary : Color.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

struct CombinedPoolDetails: View {
    let gemini: ProviderSnapshot?
    let claude: ProviderSnapshot?
    let now: Date
    var extraRows: [DetailRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()

            let accountRows = mergedAccountRows()
            if !accountRows.isEmpty {
                DetailRowsList(rows: accountRows)
                Text("Included subscription allowance is shown in the pool rows; purchased credits are separate.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            poolSection(title: "Gemini Models", snapshot: gemini)
            poolSection(title: "Claude & GPT", snapshot: claude)

            if !extraRows.isEmpty {
                DetailRowsList(rows: extraRows)
            }
        }
        .padding(.top, 2)
    }

    private var accountDiagnostic: String? {
        gemini?.diagnostic ?? claude?.diagnostic
    }

    private func mergedAccountRows() -> [DetailRow] {
        var rows: [DetailRow] = []
        var seen = Set<String>()
        for snapshot in [gemini, claude].compactMap({ $0 }) {
            for row in accountDetailRows(snapshot: snapshot, now: now)
            where !seen.contains(row.id) {
                seen.insert(row.id)
                rows.append(row)
            }
        }
        return rows
    }

    @ViewBuilder
    private func poolSection(title: String, snapshot: ProviderSnapshot?) -> some View {
        if let snapshot {
            let rows = poolDetailRows(
                snapshot: snapshot,
                now: now,
                accountDiagnostic: accountDiagnostic
            )
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    DetailRowsList(rows: rows)
                }
            }
        }
    }
}

func accountDetailRows(snapshot: ProviderSnapshot, now: Date) -> [DetailRow] {
    var rows: [DetailRow] = []
    if let source = snapshot.sourceSummary, !source.isEmpty {
        rows.append(DetailRow(id: "source", label: "Source", value: source))
    }
    if let observed = snapshot.observedAt {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        rows.append(DetailRow(
            id: "observed",
            label: "Observed",
            value: "\(QuotaFormat.age(since: observed, now: now)) (\(formatter.string(from: observed)))"
        ))
    }
    if let note = snapshot.note, !note.isEmpty {
        rows.append(DetailRow(id: "note", label: "Note", value: note))
    }
    if let controller = snapshot.controllerNote, !controller.isEmpty {
        rows.append(DetailRow(id: "controller", label: "Controller", value: controller, emphasis: true))
    }
    if let diagnostic = snapshot.diagnostic, !diagnostic.isEmpty {
        rows.append(DetailRow(id: "diagnostic", label: "Diagnostic", value: diagnostic))
    }
    rows.append(contentsOf: snapshot.details)
    return rows
}

func poolDetailRows(
    snapshot: ProviderSnapshot,
    now: Date,
    accountDiagnostic: String?
) -> [DetailRow] {
    var rows: [DetailRow] = []
    if let status = snapshot.statusText, !status.isEmpty {
        rows.append(DetailRow(id: "status-" + snapshot.id.rawValue, label: "Status", value: status))
    }
    if let diagnostic = snapshot.diagnostic,
       !diagnostic.isEmpty,
       diagnostic != accountDiagnostic {
        rows.append(DetailRow(id: "diagnostic-" + snapshot.id.rawValue, label: "Diagnostic", value: diagnostic))
    }
    rows.append(contentsOf: extraWindowDetailRows(snapshot: snapshot, now: now))
    return rows
}

func extraWindowDetailRows(snapshot: ProviderSnapshot, now: Date) -> [DetailRow] {
    var rows: [DetailRow] = []
    let extras = extraWindows(snapshot.windows)
    guard !extras.isEmpty else { return rows }
    rows.append(DetailRow(id: "extra-hdr", label: "Additional windows", value: "", emphasis: true))
    for window in extras {
        var value = window.remainingFraction.map { QuotaFormat.percentRemaining($0) } ?? "—"
        if let resetsAt = window.resetsAt {
            value += " · resets \(QuotaFormat.resetCountdown(to: resetsAt, now: now))"
        }
        rows.append(DetailRow(id: "extra-" + window.id, label: window.label, value: value))
    }
    return rows
}

func buildDetails(snapshot: ProviderSnapshot, money: MoneyFigure?, now: Date) -> [DetailRow] {
    var rows = accountDetailRows(snapshot: snapshot, now: now)
    rows.append(contentsOf: extraWindowDetailRows(snapshot: snapshot, now: now))

    if let money {
        if !money.pools.isEmpty {
            rows.append(DetailRow(id: "pools-hdr", label: "Pools", value: "", emphasis: true))
            for pool in money.pools {
                var value = ""
                if let limit = pool.limit {
                    value += "limit \(QuotaFormat.money(limit, code: money.currencyCode))"
                }
                if let spent = pool.spent {
                    value += (value.isEmpty ? "" : " · ") + "spent \(QuotaFormat.money(spent, code: money.currencyCode))"
                }
                if let available = pool.available {
                    value += (value.isEmpty ? "" : " · ") + "avail \(QuotaFormat.money(available, code: money.currencyCode))"
                }
                if let note = pool.note {
                    value += (value.isEmpty ? "" : " · ") + note
                }
                rows.append(DetailRow(id: "pool-" + pool.id, label: pool.label, value: value.isEmpty ? "—" : value))
            }
        }
        if let count = money.reservationCount {
            rows.append(DetailRow(id: "reservations", label: "Reservations", value: "\(count)"))
        }
        if let reserved = money.reserved {
            rows.append(DetailRow(id: "reserved", label: "Reserved", value: QuotaFormat.money(reserved, code: money.currencyCode)))
        }
        if let spent = money.spent {
            rows.append(DetailRow(id: "spent", label: "Spent", value: QuotaFormat.money(spent, code: money.currencyCode)))
        }
    }
    return rows
}

// MARK: - Gemini spendable block

struct GeminiSpendableBlock: View {
    let money: MoneyFigure
    let now: Date

    private var spendableFraction: Double? {
        guard let spendable = money.spendable,
              let cap = money.spendableLimit,
              cap > 0 else { return nil }
        return NSDecimalNumber(decimal: spendable / cap).doubleValue
    }

    private var safetyLimit: Decimal? {
        money.pools.first(where: { $0.id == "safety" })?.limit
    }

    private var hasOutstandingReservations: Bool {
        (money.reserved ?? 0) > 0 || (money.reservationCount ?? 0) > 0
    }

    private var secondaryParts: [String] {
        var parts: [String] = []
        if let remaining = money.remaining {
            parts.append("Ledger \(QuotaFormat.money(remaining, code: money.currencyCode))")
        }
        if let safety = safetyLimit {
            parts.append("Safety \(QuotaFormat.money(safety, code: money.currencyCode))")
        }
        if let period = money.periodLabel { parts.append(period) }
        if hasOutstandingReservations {
            var reservation = ""
            if let reserved = money.reserved {
                reservation += QuotaFormat.money(reserved, code: money.currencyCode)
            }
            if let count = money.reservationCount {
                if !reservation.isEmpty { reservation += " · " }
                reservation += "\(count) reservation\(count == 1 ? "" : "s")"
            }
            if !reservation.isEmpty { parts.append("Reserved \(reservation)") }
        }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(QuotaFormat.money(money.spendable, code: money.currencyCode))
                        .font(.system(size: 15, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("Spendable · OpenCode cap")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let cap = money.spendableLimit {
                    Text("of \(QuotaFormat.money(cap, code: money.currencyCode)) cap")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            CapsuleBar(fraction: spendableFraction, tone: .healthy, overrideColor: DS.ledgerIndigo)
            HStack(spacing: 0) {
                ForEach(Array(secondaryParts.enumerated()), id: \.offset) { index, part in
                    if index > 0 {
                        Text(" · ").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Text(part)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Text("Not Google AI Studio credits")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Button("Open AI Studio Billing") {
                    NSWorkspace.shared.open(URL(string: "https://aistudio.google.com/billing")!)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }
}
