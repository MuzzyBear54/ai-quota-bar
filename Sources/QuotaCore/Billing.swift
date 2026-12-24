import Foundation

// MARK: - Subscription billing

public enum BillingCycle: String, Codable, CaseIterable, Sendable {
    case monthly
    case annual

    public var label: String {
        switch self {
        case .monthly: return "Monthly"
        case .annual: return "Annual"
        }
    }
}

/// Manually entered subscription billing information.
///
/// `anchor` is the date of a known charge (the next one, or a past one). All
/// later renewals are derived from it while preserving the original billing
/// day: a 31st-of-month subscription bills on the last day of shorter months,
/// and a 29 February annual subscription bills on 28 February in non-leap
/// years. No receipt, e-mail or billing API is read.
public struct BillingInfo: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var amount: Decimal
    public var currencyCode: String
    public var cycle: BillingCycle
    public var anchor: Date?
    /// Free-form note shown in details (for example "annual plan, paid yearly").
    public var note: String?

    public init(
        enabled: Bool = false,
        amount: Decimal = 0,
        currencyCode: String = "USD",
        cycle: BillingCycle = .monthly,
        anchor: Date? = nil,
        note: String? = nil
    ) {
        self.enabled = enabled
        self.amount = amount
        self.currencyCode = currencyCode
        self.cycle = cycle
        self.anchor = anchor
        self.note = note
    }

    /// The charge is always an estimate unless the user confirms it in details.
    /// This app has no authoritative billing source.
    public var isEstimate: Bool { true }

    public func nextRenewal(
        after now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        guard enabled, let anchor else { return nil }
        if anchor > now { return anchor }
        guard let anchorDay = calendar.dateComponents([.day], from: anchor).day,
              let anchorHour = calendar.dateComponents([.hour], from: anchor).hour,
              let anchorMinute = calendar.dateComponents([.minute], from: anchor).minute,
              let anchorSecond = calendar.dateComponents([.second], from: anchor).second,
              let anchorMonth = calendar.dateComponents([.month], from: anchor).month,
              let anchorYear = calendar.dateComponents([.year], from: anchor).year else {
            return nil
        }

        switch cycle {
        case .monthly:
            // Step whole months from the anchor so the original day-of-month
            // convention is preserved, not the previous clamped result.
            for offset in 1...600 {
                let total = (anchorMonth - 1) + offset
                let year = anchorYear + total / 12
                let month = total % 12 + 1
                if let candidate = Self.makeDate(
                    year: year,
                    month: month,
                    day: anchorDay,
                    hour: anchorHour,
                    minute: anchorMinute,
                    second: anchorSecond,
                    calendar: calendar
                ), candidate > now {
                    return candidate
                }
            }
            return nil

        case .annual:
            for offset in 1...200 {
                let year = anchorYear + offset
                if let candidate = Self.makeDate(
                    year: year,
                    month: anchorMonth,
                    day: anchorDay,
                    hour: anchorHour,
                    minute: anchorMinute,
                    second: anchorSecond,
                    calendar: calendar
                ), candidate > now {
                    return candidate
                }
            }
            return nil
        }
    }

    public func renewalCountdown(
        after now: Date,
        calendar: Calendar = .current
    ) -> String? {
        guard let next = nextRenewal(after: now, calendar: calendar) else { return nil }
        return QuotaFormat.resetCountdown(to: next, now: now)
    }

    public func isDueSoon(
        after now: Date,
        leadDays: Int,
        calendar: Calendar = .current
    ) -> Bool {
        guard let next = nextRenewal(after: now, calendar: calendar) else { return false }
        let limit = now.addingTimeInterval(TimeInterval(max(0, leadDays)) * 86_400)
        return next <= limit
    }

    public func amountText() -> String {
        guard amount > 0 else { return "Amount not set" }
        return QuotaFormat.money(amount, code: normalizedCurrency)
    }

    public var hasAmount: Bool { amount > 0 }

    public var normalizedCurrency: String {
        let code = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return code.count == 3 ? code : "USD"
    }

    /// Detail rows. Distinct wording keeps billing dates separate from quota
    /// reset dates.
    public func detailRows(
        providerName: String,
        now: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> [DetailRow] {
        guard enabled else { return [] }
        var rows: [DetailRow] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none

        if let next = nextRenewal(after: now, calendar: calendar) {
            let countdown = QuotaFormat.resetCountdown(to: next, now: now)
            rows.append(
                DetailRow(
                    id: "billing.next",
                    label: "Next charge",
                    value: "\(formatter.string(from: next)) · in \(countdown)"
                )
            )
        } else {
            rows.append(
                DetailRow(id: "billing.next", label: "Next charge", value: "Date not set")
            )
        }
        rows.append(
            DetailRow(
                id: "billing.amount",
                label: "Amount (est.)",
                value: "\(amountText()) · \(cycle.label.lowercased())"
            )
        )
        rows.append(
            DetailRow(
                id: "billing.basis",
                label: "Billing basis",
                value: "Manual estimate · not a provider bill"
            )
        )
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rows.append(DetailRow(id: "billing.note", label: "Billing note", value: note))
        }
        return rows
    }

    public func tooltip(
        providerName: String,
        now: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        guard enabled else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        guard let next = nextRenewal(after: now, calendar: calendar) else {
            return "\(providerName) billing date not set"
        }
        return [
            "\(providerName) · \(cycle.label) subscription",
            "Next charge \(formatter.string(from: next)) · \(amountText()) (estimate)",
        ].joined(separator: "\n")
    }

    private static func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        calendar: Calendar
    ) -> Date? {
        var probe = DateComponents()
        probe.year = year
        probe.month = month
        probe.day = 1
        probe.timeZone = calendar.timeZone
        guard let firstOfMonth = calendar.date(from: probe),
              let range = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = min(day, range.count)
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = calendar.timeZone
        return calendar.date(from: components)
    }
}

// MARK: - Billing preferences

public struct BillingPreferences: Codable, Equatable, Sendable {
    public var byProvider: [ProviderID: BillingInfo]

    public init(byProvider: [ProviderID: BillingInfo] = [:]) {
        self.byProvider = byProvider
    }

    public func info(for id: ProviderID) -> BillingInfo {
        byProvider[id] ?? BillingInfo(enabled: false)
    }

    public mutating func set(_ info: BillingInfo, for id: ProviderID) {
        byProvider[id] = info
    }

    /// Providers that expose a subscription in the UI.
    public static let supportedProviders: [ProviderID] = [
        .claudePro, .claudeProSecondary, .claudeWork, .openAI, .antigravityGemini,
    ]
}

// MARK: - Notification rule types (pure)

public enum NotificationRule: String, Codable, CaseIterable, Sendable {
    case lowFiveHour
    case lowWeekly
    case exhausted
    case reset
    case failure
    case authRequired
    case billingSoon

    public var label: String {
        switch self {
        case .lowFiveHour: return "Five-hour quota low"
        case .lowWeekly: return "Weekly quota low"
        case .exhausted: return "Quota exhausted"
        case .reset: return "Quota reset confirmed"
        case .failure: return "Persistent monitoring failure"
        case .authRequired: return "Sign-in required"
        case .billingSoon: return "Upcoming subscription charge"
        }
    }
}

public struct NotificationPreferences: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var rules: Set<NotificationRule>
    /// Providers eligible for quota-state notifications. Failure/auth/billing
    /// rules use this same set so the UI has one clear per-provider control.
    public var providers: Set<ProviderID>
    /// Default participants: the three Claude accounts and OpenAI.
    public static let defaultProviders: Set<ProviderID> = [
        .claudePro, .claudeProSecondary, .claudeWork, .openAI,
    ]
    /// Optional per-account override. A missing entry uses `rules`.
    public var providerRules: [ProviderID: Set<NotificationRule>]
    public var failureThreshold: Int
    public var billingLeadDays: Int

    public init(
        enabled: Bool = false,
        rules: Set<NotificationRule> = [
            .lowFiveHour, .lowWeekly, .exhausted, .reset, .failure, .authRequired, .billingSoon,
        ],
        providers: Set<ProviderID> = NotificationPreferences.defaultProviders,
        providerRules: [ProviderID: Set<NotificationRule>] = [:],
        failureThreshold: Int = 3,
        billingLeadDays: Int = 3
    ) {
        self.enabled = enabled
        self.rules = rules
        self.providers = providers
        self.providerRules = providerRules
        self.failureThreshold = max(1, failureThreshold)
        self.billingLeadDays = max(0, billingLeadDays)
    }

    /// Rules that apply to one account. A per-account override wins; otherwise
    /// the global rule set applies.
    public func rules(for provider: ProviderID) -> Set<NotificationRule> {
        providerRules[provider] ?? rules
    }

    public mutating func setRules(
        _ newRules: Set<NotificationRule>,
        for provider: ProviderID
    ) {
        providerRules[provider] = newRules
    }

    public mutating func clearOverride(for provider: ProviderID) {
        providerRules.removeValue(forKey: provider)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, rules, providers, providerRules, failureThreshold, billingLeadDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        rules = try c.decodeIfPresent(Set<NotificationRule>.self, forKey: .rules)
            ?? [.lowFiveHour, .lowWeekly, .exhausted, .reset, .failure, .authRequired, .billingSoon]
        providers = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .providers)
            ?? NotificationPreferences.defaultProviders
        providerRules = try c.decodeIfPresent([ProviderID: Set<NotificationRule>].self, forKey: .providerRules)
            ?? [:]
        failureThreshold = max(1, try c.decodeIfPresent(Int.self, forKey: .failureThreshold) ?? 3)
        billingLeadDays = max(0, try c.decodeIfPresent(Int.self, forKey: .billingLeadDays) ?? 3)
    }
}
