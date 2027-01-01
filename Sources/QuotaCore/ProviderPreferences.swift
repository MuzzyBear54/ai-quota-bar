import Foundation

// MARK: - Provider identity helpers

public extension ProviderID {
    /// Two-to-three character label for compact menu-bar and card layouts.
    var shortLabel: String {
        switch self {
        case .openAI: return "OA"
        case .claudePro: return "C1"
        case .claudeProSecondary: return "C2"
        case .claudeWork: return "CW"
        case .antigravityGemini: return "AG"
        case .antigravityClaude: return "AC"
        case .geminiAPI: return "G"
        case .deepSeek: return "DS"
        }
    }

    var isClaude: Bool {
        self == .claudePro || self == .claudeProSecondary || self == .claudeWork
    }

    /// Providers whose quota windows are the standard five-hour / weekly pair.
    var hasFiveHourAndWeekly: Bool {
        switch self {
        case .claudePro, .claudeProSecondary, .claudeWork, .openAI,
             .antigravityGemini, .antigravityClaude:
            return true
        case .geminiAPI, .deepSeek:
            return false
        }
    }
}

// MARK: - Provider preferences

/// User-controlled provider organization. Pure and Codable so it can be stored
/// in one preferences blob and tested without UI or defaults.
public struct ProviderPreferences: Codable, Equatable, Sendable {
    /// Default presentation order: Claude 1, Claude 2, Claude Work (v1.5),
    /// OpenAI, then the remaining providers in their historical relative order.
    public static let defaultOrder: [ProviderID] = [
        .claudePro,
        .claudeProSecondary,
        .claudeWork,
        .openAI,
        .antigravityGemini,
        .antigravityClaude,
        .geminiAPI,
        .deepSeek,
    ]

    /// Gemini API and DeepSeek have non-working monitoring integrations and
    /// are disabled by default; their implementations remain in the app.
    public static let defaultDisabled: Set<ProviderID> = [.geminiAPI, .deepSeek]

    /// Providers that existed before `knownProviders` was persisted (v1.4).
    /// A stored blob without the key was written by one of these builds.
    public static let legacyKnownProviders: Set<ProviderID> = [
        .openAI, .claudePro, .claudeProSecondary, .antigravityGemini,
        .antigravityClaude, .geminiAPI, .deepSeek,
    ]

    public var enabled: Set<ProviderID>
    public var order: [ProviderID]
    public var customNames: [ProviderID: String]
    public var menuBarVisible: Set<ProviderID>
    /// Every provider this preference blob has already been offered. A
    /// provider added in a later release is absent here, which is how
    /// `adoptNewProviders()` tells "new" apart from "deliberately disabled".
    public var knownProviders: Set<ProviderID>

    public init(
        enabled: Set<ProviderID> = Set(ProviderID.allCases).subtracting(defaultDisabled),
        order: [ProviderID] = ProviderPreferences.defaultOrder,
        customNames: [ProviderID: String] = [:],
        menuBarVisible: Set<ProviderID> = Set(ProviderID.allCases),
        knownProviders: Set<ProviderID> = Set(ProviderID.allCases)
    ) {
        self.enabled = enabled
        self.order = order
        self.customNames = customNames
        self.menuBarVisible = menuBarVisible
        self.knownProviders = knownProviders
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, order, customNames, menuBarVisible, knownProviders
    }

    /// Tolerant decoding: unknown provider ids (for example from a newer
    /// build after a downgrade) are skipped instead of discarding the whole
    /// blob. A blob without `knownProviders` is a v1.4 blob; providers added
    /// since then are adopted by `adoptNewProviders()`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func ids(_ key: CodingKeys) -> [ProviderID]? {
            guard let raw = try? c.decodeIfPresent([String].self, forKey: key) else { return nil }
            return raw.compactMap(ProviderID.init(rawValue:))
        }
        let defaults = ProviderPreferences()
        enabled = ids(.enabled).map(Set.init) ?? defaults.enabled
        order = ids(.order) ?? defaults.order
        menuBarVisible = ids(.menuBarVisible).map(Set.init) ?? defaults.menuBarVisible
        // Swift encodes a dictionary with enum keys as a flat [key, value, …]
        // array; decode it pairwise so one unknown key drops only its pair.
        var names: [ProviderID: String] = [:]
        if let flat = try? c.decodeIfPresent([String].self, forKey: .customNames) {
            var index = 0
            while index + 1 < flat.count {
                if let id = ProviderID(rawValue: flat[index]) { names[id] = flat[index + 1] }
                index += 2
            }
        }
        customNames = names
        knownProviders = ids(.knownProviders).map(Set.init) ?? Self.legacyKnownProviders
        // `AppPreferences` calls `adoptNewProviders()` after decoding so it can
        // extend dependent preferences (notification participants) as well.
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(order, forKey: .order)
        try c.encode(customNames, forKey: .customNames)
        try c.encode(menuBarVisible, forKey: .menuBarVisible)
        try c.encode(knownProviders, forKey: .knownProviders)
    }

    /// Offer providers added since this blob was saved: enable them unless
    /// they are disabled by default, show them in the menu bar, and insert
    /// them into the stored order right after their nearest default-order
    /// predecessor (Claude Work lands after Claude 2, before OpenAI). Existing
    /// choices for already-known providers are never changed. Returns the
    /// newly adopted providers so dependent preferences can follow.
    @discardableResult
    public mutating func adoptNewProviders() -> Set<ProviderID> {
        let added = Set(ProviderID.allCases).subtracting(knownProviders)
        guard !added.isEmpty else { return [] }
        var current = order.filter { !added.contains($0) }
        for id in Self.defaultOrder where added.contains(id) {
            if !Self.defaultDisabled.contains(id) { enabled.insert(id) }
            menuBarVisible.insert(id)
            guard let position = Self.defaultOrder.firstIndex(of: id) else { continue }
            let predecessors = Self.defaultOrder[..<position]
            if let anchor = predecessors.last(where: { current.contains($0) }),
               let anchorIndex = current.firstIndex(of: anchor) {
                current.insert(id, at: anchorIndex + 1)
            } else {
                current.insert(id, at: 0)
            }
        }
        order = current
        knownProviders.formUnion(added)
        return added
    }

    /// A complete order: the stored order with any unknown/missing providers
    /// appended in default order. Never drops or duplicates a provider.
    public var sanitizedOrder: [ProviderID] {
        var seen = Set<ProviderID>()
        var result: [ProviderID] = []
        for id in order where !seen.contains(id) {
            seen.insert(id)
            result.append(id)
        }
        for id in Self.defaultOrder where !seen.contains(id) {
            seen.insert(id)
            result.append(id)
        }
        return result
    }

    public func displayName(for id: ProviderID) -> String {
        let custom = customNames[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? id.displayName : String(custom.prefix(48))
    }

    public func isEnabled(_ id: ProviderID) -> Bool { enabled.contains(id) }

    public func isVisibleInMenuBar(_ id: ProviderID) -> Bool {
        enabled.contains(id) && menuBarVisible.contains(id)
    }

    /// Enabled providers, in the user's order.
    public var enabledInOrder: [ProviderID] {
        sanitizedOrder.filter { enabled.contains($0) }
    }

    /// Move a provider in the presentation order. Unknown ids are ignored.
    public mutating func move(_ id: ProviderID, before target: ProviderID) {
        var current = sanitizedOrder
        guard let from = current.firstIndex(of: id),
              let to = current.firstIndex(of: target),
              from != to else { return }
        current.remove(at: from)
        let insertion = from < to ? to - 1 : to
        current.insert(id, at: insertion)
        order = current
    }

    public mutating func move(fromOffsets: IndexSet, toOffset: Int) {
        let current = sanitizedOrder
        let moving = fromOffsets.compactMap { current.indices.contains($0) ? current[$0] : nil }
        var remaining = current.enumerated()
            .filter { !fromOffsets.contains($0.offset) }
            .map(\.element)
        let insertion = max(
            0,
            min(remaining.count, toOffset - fromOffsets.filter { $0 < toOffset }.count)
        )
        remaining.insert(contentsOf: moving, at: insertion)
        order = remaining
    }

    public mutating func resetOrder() {
        order = Self.defaultOrder
    }

    public mutating func resetName(for id: ProviderID) {
        customNames.removeValue(forKey: id)
    }

    public mutating func resetNames() {
        customNames.removeAll()
    }

    /// Re-enabling a provider never changes its data source or attribution; it
    /// simply participates in refresh and display again.
    public mutating func setEnabled(_ enabled: Bool, for id: ProviderID) {
        if enabled {
            self.enabled.insert(id)
        } else {
            self.enabled.remove(id)
        }
    }
}

// MARK: - Display preferences

/// How the panel draws the accounts, from the smallest to the largest.
public enum PanelDesign: String, Codable, CaseIterable, Sendable {
    case compact, table, rings, large

    public var label: String {
        switch self {
        case .compact: return "Compact"
        case .table: return "Table"
        case .rings: return "Rings"
        case .large: return "Large"
        }
    }
}

public struct DisplayPreferences: Codable, Equatable, Sendable {
    public var design: PanelDesign
    /// Lines such as "At this pace the week runs out Sat at 17:00".
    public var warnsAboutPace: Bool
    /// The mark on a bar where an even use of the window would be now.
    public var marksEvenUse: Bool
    /// Of version 1.4, kept so that an older version still finds them.
    public var compact: Bool
    public var collapsed: Set<ProviderID>

    public init(
        design: PanelDesign = .table,
        warnsAboutPace: Bool = true,
        marksEvenUse: Bool = true,
        compact: Bool = false,
        collapsed: Set<ProviderID> = []
    ) {
        self.design = design
        self.warnsAboutPace = warnsAboutPace
        self.marksEvenUse = marksEvenUse
        self.compact = compact
        self.collapsed = collapsed
    }

    /// Missing and unknown values fall back to the defaults: a design of a
    /// later version must not cost the owner all other preferences.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        design = (try? c.decodeIfPresent(String.self, forKey: .design)).flatMap { $0 }.flatMap(PanelDesign.init) ?? .table
        warnsAboutPace = try c.decodeIfPresent(Bool.self, forKey: .warnsAboutPace) ?? true
        marksEvenUse = try c.decodeIfPresent(Bool.self, forKey: .marksEvenUse) ?? true
        compact = try c.decodeIfPresent(Bool.self, forKey: .compact) ?? false
        collapsed = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .collapsed) ?? []
    }
}

// MARK: - Thresholds and severity

public enum QuotaSeverity: Int, Codable, Comparable, Sendable, CaseIterable {
    case unknown = 0
    case normal = 1
    case low = 2
    case critical = 3
    case exhausted = 4

    public static func < (lhs: QuotaSeverity, rhs: QuotaSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .unknown: return "Unknown"
        case .normal: return "OK"
        case .low: return "Low"
        case .critical: return "Critical"
        case .exhausted: return "Empty"
        }
    }

    public var symbol: String {
        switch self {
        case .unknown: return "questionmark.circle"
        case .normal: return "checkmark.circle"
        case .low: return "exclamationmark.triangle.fill"
        case .critical: return "exclamationmark.octagon.fill"
        case .exhausted: return "xmark.octagon.fill"
        }
    }

    /// True for states that should never be presented as a confirmed quota
    /// warning when the underlying reading is stale or unavailable.
    public var isWarning: Bool { self == .low || self == .critical || self == .exhausted }
}

public struct QuotaThresholds: Codable, Equatable, Sendable {
    /// Remaining fraction at or below which a window is "low".
    public var low: Double
    /// Remaining fraction at or below which a window is "critical".
    public var critical: Double

    public init(low: Double = 0.20, critical: Double = 0.05) {
        self.low = min(1, max(0, low))
        self.critical = min(self.low, max(0, critical))
    }

    public func severity(remaining: Double?) -> QuotaSeverity {
        guard let remaining else { return .unknown }
        if remaining <= 0.0001 { return .exhausted }
        if remaining <= critical { return .critical }
        if remaining <= low { return .low }
        return .normal
    }

    /// Severity for display. A stale/unavailable reading is `.unknown`, never
    /// a fabricated exhaustion warning.
    public func severity(
        for window: QuotaWindow,
        snapshot: ProviderSnapshot,
        now: Date
    ) -> QuotaSeverity {
        guard snapshot.health == .ok,
              window.availability == .measured,
              let remaining = window.remainingFraction else {
            return .unknown
        }
        if let threshold = SnapshotFreshness.staleAfter(snapshot.id),
           let observed = window.observedAt ?? snapshot.observedAt,
           now.timeIntervalSince(observed) > threshold {
            return .unknown
        }
        return severity(remaining: remaining)
    }

    /// Worst severity across the snapshot's measured windows.
    public func worstSeverity(for snapshot: ProviderSnapshot, now: Date) -> QuotaSeverity {
        snapshot.windows
            .map { severity(for: $0, snapshot: snapshot, now: now) }
            .max() ?? .unknown
    }
}

// MARK: - Menu bar display

public enum MenuBarMode: String, Codable, CaseIterable, Sendable {
    case icons
    case iconsAndLabels
    case fiveHour
    case weekly
    case bothWindows
    case nextReset
    case minimal

    public var label: String {
        switch self {
        case .icons: return "Provider icons"
        case .iconsAndLabels: return "Icons + account labels"
        case .fiveHour: return "Five-hour remaining"
        case .weekly: return "Weekly remaining"
        case .bothWindows: return "Both quota windows"
        case .nextReset: return "Next reset countdown"
        case .minimal: return "Minimal"
        }
    }
}

public struct MenuBarSegment: Equatable, Sendable {
    public let provider: ProviderID?
    public let text: String
    public let severity: QuotaSeverity
    /// True when the UI should place the provider glyph before the text.
    public let showsIcon: Bool

    public init(
        provider: ProviderID?,
        text: String,
        severity: QuotaSeverity = .unknown,
        showsIcon: Bool = false
    ) {
        self.provider = provider
        self.text = text
        self.severity = severity
        self.showsIcon = showsIcon
    }
}

public enum MenuBarComposer {
    /// Build the menu-bar segments for a mode. Only enabled, menu-bar-visible
    /// providers contribute. Missing windows are skipped rather than invented.
    public static func segments(
        mode: MenuBarMode,
        snapshots: [ProviderSnapshot],
        preferences: ProviderPreferences,
        thresholds: QuotaThresholds,
        now: Date,
        maxSegments: Int = 5
    ) -> [MenuBarSegment] {
        let ordered = preferences.sanitizedOrder
        let byID = Dictionary(snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visibleIDs = ordered.filter {
            preferences.isEnabled($0) && preferences.isVisibleInMenuBar($0)
        }

        switch mode {
        case .minimal:
            return [MenuBarSegment(provider: nil, text: "AI Quotas")]

        case .icons:
            return visibleIDs.prefix(maxSegments).map { id in
                MenuBarSegment(provider: id, text: "", severity: .unknown, showsIcon: true)
            }

        case .iconsAndLabels:
            return visibleIDs.prefix(maxSegments).map { id in
                let name = preferences.displayName(for: id)
                let compact = name.count > 14 ? String(name.prefix(13)) + "…" : name
                return MenuBarSegment(provider: id, text: compact, showsIcon: true)
            }

        case .nextReset:
            // A single summary of the earliest upcoming reset is more useful
            // than repeating one countdown per provider.
            var candidates: [(ProviderID, Date, QuotaSeverity)] = []
            for id in visibleIDs {
                guard let snapshot = byID[id] else { continue }
                let resolved = SnapshotFreshness.resolved(snapshot, now: now)
                guard resolved.health == .ok else { continue }
                let severity = thresholds.worstSeverity(for: resolved, now: now)
                for window in resolved.windows {
                    guard window.availability == .measured,
                          (window.remainingFraction ?? 0) > 0,
                          let reset = window.resetsAt, reset > now else { continue }
                    candidates.append((id, reset, severity))
                }
            }
            guard let earliest = candidates.min(by: { $0.1 < $1.1 }) else { return [] }
            let label = earliest.0.shortLabel
            return [
                MenuBarSegment(
                    provider: earliest.0,
                    text: "Next \(label) \(QuotaFormat.resetCountdown(to: earliest.1, now: now))",
                    severity: .normal
                ),
            ]

        case .fiveHour, .weekly, .bothWindows:
            var result: [MenuBarSegment] = []
            for id in visibleIDs {
                guard let snapshot = byID[id],
                      let segment = segment(
                        for: snapshot,
                        mode: mode,
                        name: preferences.displayName(for: id),
                        thresholds: thresholds,
                        now: now
                      ) else { continue }
                result.append(segment)
                if result.count >= maxSegments { break }
            }
            return result
        }
    }

    private static func segment(
        for snapshot: ProviderSnapshot,
        mode: MenuBarMode,
        name: String,
        thresholds: QuotaThresholds,
        now: Date
    ) -> MenuBarSegment? {
        let resolved = SnapshotFreshness.resolved(snapshot, now: now)
        let worst = thresholds.worstSeverity(for: resolved, now: now)
        let label = snapshot.id.shortLabel

        func severity(_ window: QuotaWindow?) -> QuotaSeverity {
            guard let window else { return .unknown }
            return thresholds.severity(for: window, snapshot: resolved, now: now)
        }

        func windowText(_ window: QuotaWindow?) -> String? {
            guard let window, let remaining = window.remainingFraction else { return nil }
            return QuotaFormat.percentRemaining(remaining)
        }

        func firstWindow(_ kind: QuotaWindow.Kind) -> QuotaWindow? {
            resolved.windows.first { $0.kind == kind && $0.remainingFraction != nil }
        }

        switch mode {
        case .fiveHour:
            let fiveWindow = firstWindow(.fiveHour)
            guard let text = windowText(fiveWindow) else { return nil }
            return MenuBarSegment(
                provider: snapshot.id,
                text: "\(label) \(text)",
                severity: severity(fiveWindow)
            )

        case .weekly:
            let weekWindow = firstWindow(.weekly)
            guard let text = windowText(weekWindow) else { return nil }
            return MenuBarSegment(
                provider: snapshot.id,
                text: "\(label) \(text)",
                severity: severity(weekWindow)
            )

        case .bothWindows:
            let fiveWindow = firstWindow(.fiveHour)
            let weekWindow = firstWindow(.weekly)
            let five = windowText(fiveWindow)
            let week = windowText(weekWindow)
            let combined = max(severity(fiveWindow), severity(weekWindow))
            switch (five, week) {
            case let (five?, week?):
                return MenuBarSegment(
                    provider: snapshot.id,
                    text: "\(label) \(five)/\(week)",
                    severity: combined
                )
            case let (five?, nil):
                return MenuBarSegment(provider: snapshot.id, text: "\(label) \(five)", severity: severity(fiveWindow))
            case let (nil, week?):
                return MenuBarSegment(provider: snapshot.id, text: "\(label) \(week)", severity: severity(weekWindow))
            case (nil, nil):
                return nil
            }

        case .nextReset:
            guard resolved.health == .ok,
                  let next = resolved.windows
                    .compactMap(\.resetsAt)
                    .filter({ $0 > now })
                    .min() else { return nil }
            return MenuBarSegment(
                provider: snapshot.id,
                text: "\(label) \(QuotaFormat.resetCountdown(to: next, now: now))",
                severity: .normal
            )

        case .icons, .iconsAndLabels, .minimal:
            return nil
        }
    }

    /// Plain-string form used by tests, tooltips and accessibility.
    public static func plainTitle(_ segments: [MenuBarSegment], mode: MenuBarMode) -> String {
        if mode == .minimal { return "AI Quotas" }
        let text = segments.map(\.text).filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? "AI Quotas" : text
    }
}

// MARK: - Next reset summary

public struct NextResetSummary: Equatable, Sendable {
    public let provider: ProviderID
    public let windowID: String
    public let windowLabel: String
    public let resetsAt: Date

    public init(provider: ProviderID, windowID: String, windowLabel: String, resetsAt: Date) {
        self.provider = provider
        self.windowID = windowID
        self.windowLabel = windowLabel
        self.resetsAt = resetsAt
    }
}

public enum ResetSummary {
    /// Earliest still-future reset across fresh measured windows. Excludes
    /// stale, unavailable, unmeasured and already-expired windows.
    public static func next(
        snapshots: [ProviderSnapshot],
        preferences: ProviderPreferences,
        now: Date
    ) -> NextResetSummary? {
        var candidates: [NextResetSummary] = []
        for snapshot in snapshots {
            guard preferences.isEnabled(snapshot.id) else { continue }
            let resolved = SnapshotFreshness.resolved(snapshot, now: now)
            guard resolved.health == .ok else { continue }
            for window in resolved.windows {
                guard window.availability == .measured,
                      let remaining = window.remainingFraction,
                      remaining > 0,
                      let reset = window.resetsAt,
                      reset > now else { continue }
                candidates.append(
                    NextResetSummary(
                        provider: snapshot.id,
                        windowID: window.id,
                        windowLabel: window.label,
                        resetsAt: reset
                    )
                )
            }
        }
        return candidates.min { $0.resetsAt < $1.resetsAt }
    }
}

// MARK: - Countdown helpers

public extension QuotaFormat {
    /// Standard v1.4 countdown: "42m", "3h 25m", "2d 6h".
    /// Never returns a negative value; an expired timestamp is "now".
    static func resetCountdown(to date: Date?, now: Date) -> String {
        guard let date else { return "—" }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "now" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// Absolute reset description for tooltips: exact local date, time, window
    /// and freshness. `zone` is injectable for deterministic tests.
    static func resetTooltip(
        providerName: String,
        window: QuotaWindow,
        snapshot: ProviderSnapshot,
        observedAt: Date?,
        now: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        var lines = ["\(providerName) · \(window.label)"]
        if let reset = window.resetsAt {
            lines.append("Resets \(formatter.string(from: reset))")
        } else {
            lines.append("Reset time unknown")
        }
        if let observedAt {
            lines.append("Observed \(age(since: observedAt, now: now))")
        }
        if snapshot.health != .ok {
            lines.append("State: \(snapshot.health.rawValue)")
        }
        return lines.joined(separator: "\n")
    }
}
