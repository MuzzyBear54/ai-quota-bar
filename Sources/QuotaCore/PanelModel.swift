import Foundation

// MARK: - What the panel shows

/// One line of numbers: the 5-hour window and the week of one pool.
public struct PanelLane: Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: ProviderID
    /// Names the pool when an account has several, e.g. "Fable".
    public let label: String?
    public let five: QuotaWindow?
    public let week: QuotaWindow?

    public var windows: [QuotaWindow] { [five, week].compactMap { $0 } }
}

/// Something about an account that the numbers do not say.
public struct PanelNotice: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case signIn, runsOut, loginExpires, unavailable, oldReading, paused
    }

    public let kind: Kind
    public let text: String

    public var id: String { kind.rawValue + text }
    /// Whether the owner may want to act on it.
    public var isWarning: Bool { kind == .signIn || kind == .runsOut || kind == .loginExpires }
}

/// One account: everything its row and its details need.
public struct PanelAccount: Identifiable, Equatable, Sendable {
    public let id: ProviderID
    public let title: String
    public let lanes: [PanelLane]
    public let notices: [PanelNotice]
    /// Two for Google AI Pro, whose pools are read separately.
    public let snapshots: [ProviderSnapshot]
    public let money: MoneyFigure?

    public var providers: [ProviderID] { snapshots.map(\.id) }
    public var isCurrent: Bool { snapshots.contains { $0.health == .ok } }
}

public enum PanelModel {
    public static let googleTitle = "Google AI Pro"
    /// How early the end of a Claude login is worth a line.
    public static let loginNotice: TimeInterval = 5 * 86_400

    /// Enabled accounts in the user's order. Both Antigravity pools are one
    /// account.
    public static func accounts(
        snapshots: [ProviderSnapshot],
        preferences: ProviderPreferences,
        trends: [ProviderID: UsageTrends.Windows] = [:],
        warnsAboutPace: Bool = true,
        now: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [PanelAccount] {
        let byID = Dictionary(
            snapshots.map { ($0.id, SnapshotFreshness.resolved($0, now: now)) },
            uniquingKeysWith: { first, _ in first }
        )
        let google: [ProviderID] = [.antigravityGemini, .antigravityClaude]
        var result: [PanelAccount] = []
        var googleDone = false
        for id in preferences.enabledInOrder {
            let members: [ProviderSnapshot]
            if google.contains(id) {
                guard !googleDone else { continue }
                googleDone = true
                members = google.filter(preferences.isEnabled).compactMap { byID[$0] }
            } else {
                members = [byID[id]].compactMap { $0 }
            }
            guard let first = members.first else { continue }
            let isGoogle = google.contains(id)
            result.append(PanelAccount(
                id: isGoogle ? .antigravityGemini : id,
                title: isGoogle ? groupTitle(preferences) : preferences.displayName(for: id),
                lanes: members.flatMap { lanes(of: $0, preferences: preferences) },
                notices: notices(for: members, trends: trends, warnsAboutPace: warnsAboutPace,
                                 now: now, locale: locale, timeZone: timeZone),
                snapshots: members,
                money: first.money
            ))
        }
        return result
    }

    static func groupTitle(_ preferences: ProviderPreferences) -> String {
        let custom = preferences.customNames[.antigravityGemini]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? googleTitle : String(custom.prefix(48))
    }

    // MARK: Lanes

    public static func lanes(of snapshot: ProviderSnapshot, preferences: ProviderPreferences) -> [PanelLane] {
        var order: [String] = []
        var groups: [String: [QuotaWindow]] = [:]
        for window in snapshot.windows {
            let key = window.groupLabel ?? ""
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(window)
        }
        // The account's own limits first, limits for single models after them.
        order.sort { $0.isEmpty && !$1.isEmpty }
        return order.map { key in
            let windows = groups[key] ?? []
            let five = windows.first { $0.kind == .fiveHour }
            // A plan may count by month instead of by week.
            let week = windows.first { $0.kind == .weekly }
                ?? windows.first { $0.kind != .fiveHour }
            let pool: String?
            switch snapshot.id {
            case .antigravityGemini: pool = "Gemini"
            case .antigravityClaude:
                let custom = preferences.customNames[.antigravityClaude] ?? ""
                pool = custom.isEmpty ? "Claude & GPT" : custom
            default: pool = nil
            }
            return PanelLane(
                id: snapshot.id.rawValue + "/" + key,
                provider: snapshot.id,
                label: key.isEmpty ? pool : key,
                five: five,
                week: week
            )
        }
    }

    // MARK: Notices

    static func notices(
        for snapshots: [ProviderSnapshot],
        trends: [ProviderID: UsageTrends.Windows],
        warnsAboutPace: Bool,
        now: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> [PanelNotice] {
        var result: [PanelNotice] = []
        func add(_ kind: PanelNotice.Kind, _ text: String) {
            if !result.contains(where: { $0.kind == kind }) { result.append(PanelNotice(kind: kind, text: text)) }
        }
        for snapshot in snapshots {
            let measured = snapshot.hasMeasuredQuota
            switch snapshot.health {
            case .authRequired:
                add(.signIn, "Sign in again to read this account")
            case .error, .unavailable:
                add(.unavailable, snapshot.statusText ?? "No reading")
            case .stale:
                let age = snapshot.observedAt.map { QuotaFormat.age(since: $0, now: now) }
                if !measured {
                    add(.oldReading, "Waiting for a new reading")
                } else if snapshot.provenance == .cached {
                    add(.oldReading, "Could not read again, last reading \(age ?? "of unknown age")")
                } else {
                    add(.oldReading, "Last reading \(age ?? "of unknown age")")
                }
            case .ok:
                let ends = warnsAboutPace ? runningOut(snapshot, trends: trends[snapshot.id] ?? [:], now: now) : []
                func time(_ date: Date, brief: Bool) -> String {
                    QuotaFormat.moment(date, now: now, brief: brief, locale: locale, timeZone: timeZone)
                }
                if ends.count == 1 {
                    add(.runsOut, "At this pace \(ends[0].long) runs out \(time(ends[0].at, brief: false))")
                } else if ends.count > 1 {
                    let list = ends.map { "\($0.short) \(time($0.at, brief: true))" }.joined(separator: ", ")
                    add(.runsOut, "Runs out at this pace: \(list)")
                }
            }
            if let expiry = snapshot.loginExpiresAt, snapshot.health != .authRequired,
               expiry.timeIntervalSince(now) < loginNotice {
                add(.loginExpires, expiry <= now
                    ? "Login has expired"
                    : "Login expires \(QuotaFormat.moment(expiry, now: now, locale: locale, timeZone: timeZone))")
            }
            if let badge = snapshot.controllerBadge {
                add(.paused, badge.replacingOccurrences(of: " · ", with: " until "))
            }
        }
        return result
    }

    /// The windows that end before their reset at the present rate, the first
    /// one first.
    private static func runningOut(
        _ snapshot: ProviderSnapshot,
        trends: UsageTrends.Windows,
        now: Date
    ) -> [(long: String, short: String, at: Date)] {
        snapshot.windows.compactMap { window -> (long: String, short: String, at: Date)? in
            guard let end = UsagePace.pace(window, samples: trends[window.id] ?? [], now: now).emptyAt else {
                return nil
            }
            var long = window.label, short = window.label
            if window.kind == .fiveHour { long = "the 5-hour window"; short = "5 hours" }
            if window.kind == .weekly { long = "the week"; short = "week" }
            if let model = window.groupLabel { long += " for \(model)"; short = model }
            return (long, short, end)
        }
        .sorted { $0.at < $1.at }
    }
}

// MARK: - Menu-bar meter

/// One bar of the menu-bar icon: the share that is left of the tightest window
/// of an account.
public struct MeterLevel: Equatable, Sendable {
    public let provider: ProviderID
    /// `nil` when there is no current reading.
    public let remaining: Double?
    public let severity: QuotaSeverity
}

public enum MenuBarMeter {
    public static func levels(
        snapshots: [ProviderSnapshot],
        preferences: ProviderPreferences,
        thresholds: QuotaThresholds,
        now: Date
    ) -> [MeterLevel] {
        let byID = Dictionary(snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return preferences.sanitizedOrder
            .filter { preferences.isVisibleInMenuBar($0) && $0.hasFiveHourAndWeekly }
            .map { id in
                guard let snapshot = byID[id].map({ SnapshotFreshness.resolved($0, now: now) }),
                      snapshot.health == .ok else {
                    return MeterLevel(provider: id, remaining: nil, severity: .unknown)
                }
                let left = ownWindows(snapshot).compactMap(\.remainingFraction).min()
                return MeterLevel(provider: id, remaining: left, severity: thresholds.severity(remaining: left))
            }
    }

    /// The windows that stop the whole account. A limit for one model does not.
    /// With several limits OpenAI names all of them, the main one "codex".
    static func ownWindows(_ snapshot: ProviderSnapshot) -> [QuotaWindow] {
        let unnamed = snapshot.windows.filter { $0.groupLabel == nil }
        if !unnamed.isEmpty { return unnamed }
        let main = snapshot.windows.filter { $0.id.hasPrefix("openai.codex.") }
        return main.isEmpty ? snapshot.windows : main
    }

    /// One line per account for the tooltip and for VoiceOver.
    public static func summary(_ accounts: [PanelAccount]) -> String {
        accounts.compactMap { account -> String? in
            let lanes = account.lanes.filter { $0.windows.contains { $0.remainingFraction != nil } }
            guard !lanes.isEmpty else { return nil }
            let numbers = lanes.map { lane in
                let values = [lane.five.map { "5 h " + QuotaFormat.percentRemaining($0.remainingFraction) },
                              lane.week.map { "week " + QuotaFormat.percentRemaining($0.remainingFraction) }]
                    .compactMap { $0 }.joined(separator: ", ")
                return (lane.label.map { $0 + " " } ?? "") + values
            }
            return "\(account.title): \(numbers.joined(separator: " · "))"
        }
        .joined(separator: "\n")
    }
}

// MARK: - Times

public extension ResetSummary {
    /// The next moment at which some window of an enabled provider begins
    /// again, used-up windows included. The app refreshes then.
    static func nextBoundary(
        snapshots: [ProviderSnapshot],
        preferences: ProviderPreferences,
        now: Date
    ) -> Date? {
        snapshots
            .filter { preferences.isEnabled($0.id) }
            .flatMap(\.windows)
            .filter { !UsagePace.isUnstarted($0) }
            .compactMap(\.resetsAt)
            .filter { $0 > now }
            .min()
    }
}

public extension QuotaFormat {
    /// "today at 14:30", "tomorrow at 1:20", "Sat at 14:30" within six days,
    /// otherwise "4 Jan at 20:06". Brief: "14:30", "Sat 14:30", "4 Jan".
    static func moment(
        _ date: Date,
        now: Date,
        brief: Bool = false,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        let time = formatter.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return brief ? time : "today at \(time)" }
        if !brief, let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(time)" }
        let isNear = abs(date.timeIntervalSince(now)) < 6 * 86_400
        formatter.setLocalizedDateFormatFromTemplate(isNear ? "EEE" : "dMMM")
        if brief, !isNear { return formatter.string(from: date) }
        return "\(formatter.string(from: date))\(brief ? "" : " at") \(time)"
    }
}
