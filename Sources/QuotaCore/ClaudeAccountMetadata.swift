import Foundation

// MARK: - Claude Code account metadata (read-only, whitelisted)

/// Paid overflow beyond the plan's included limits ("usage credits", called
/// "extra usage" in older builds), as Claude Code last recorded it.
public enum ClaudePaidOverflow: Equatable, Sendable {
    /// Usage credits are off: work stops at the plan limit until it resets.
    case off
    /// Enabled for the organisation, but this member's monthly cap is zero, so
    /// credits cannot pay: work stops at the plan limit.
    case zeroCap
    /// This member's monthly cap is used up: work stops at the plan limit.
    case capReached
    /// Usage beyond the plan limit is billed up to `limit` per month.
    case capped(limit: Decimal, used: Decimal?, currency: String)
    /// Usage beyond the plan limit is billed with no monthly cap.
    case uncapped
    /// Not recorded yet (Claude Code has not fetched usage for this login).
    case unknown

    /// True when exceeding the included allowance can create a charge.
    public var canBill: Bool {
        switch self {
        case .capped, .uncapped: return true
        case .off, .zeroCap, .capReached, .unknown: return false
        }
    }
}

/// A model- or surface-scoped weekly cap expressed as a share of the
/// all-models weekly allowance (e.g. Fable: 50 %).
public struct ClaudeScopedShare: Equatable, Sendable {
    public let scope: String
    public let allowancePercentOfWeekly: Double
    public let usedPercentOfWeekly: Double?
}

/// One server usage row with its precise percentage (one decimal).
public struct ClaudePreciseLimit: Equatable, Sendable {
    public let kind: String
    public let scope: String?
    public let percent: Double
    public let resetsAt: Date?
}

/// The non-secret account and usage metadata that Claude Code itself records
/// in the profile's account file (`~/.claude.json` for the primary profile,
/// `<config dir>/.claude.json` otherwise) whenever it signs in or fetches usage.
///
/// Privacy contract: the file is read locally, only the whitelisted fields
/// below are extracted, and nothing is persisted or transmitted. E-mail
/// addresses, names, account/organisation identifiers, project history and
/// credentials are never extracted (Claude Code keeps credentials in the
/// Keychain, not in this file). No network request is made.
public struct ClaudeAccountMetadata: Equatable, Sendable {
    public let organizationType: String?
    public let seatTier: String?
    public let billingType: String?
    public let userRateLimitTier: String?
    public let organizationRateLimitTier: String?
    public let hasExtraUsageEnabled: Bool?
    /// When Claude Code last fetched the usage endpoint for this login.
    public let usageFetchedAt: Date?
    public let paidOverflow: ClaudePaidOverflow
    public let scopedShares: [ClaudeScopedShare]
    /// Share of this week's usage that came from Claude Code (0–100), when the
    /// server reports a per-surface breakdown.
    public let claudeCodeShareOfWeek: Double?
    public let preciseLimits: [ClaudePreciseLimit]

    /// Larger files are ignored rather than read.
    public static let maximumFileSize = 32 * 1024 * 1024

    public init(
        organizationType: String? = nil,
        seatTier: String? = nil,
        billingType: String? = nil,
        userRateLimitTier: String? = nil,
        organizationRateLimitTier: String? = nil,
        hasExtraUsageEnabled: Bool? = nil,
        usageFetchedAt: Date? = nil,
        paidOverflow: ClaudePaidOverflow = .unknown,
        scopedShares: [ClaudeScopedShare] = [],
        claudeCodeShareOfWeek: Double? = nil,
        preciseLimits: [ClaudePreciseLimit] = []
    ) {
        self.organizationType = organizationType
        self.seatTier = seatTier
        self.billingType = billingType
        self.userRateLimitTier = userRateLimitTier
        self.organizationRateLimitTier = organizationRateLimitTier
        self.hasExtraUsageEnabled = hasExtraUsageEnabled
        self.usageFetchedAt = usageFetchedAt
        self.paidOverflow = paidOverflow
        self.scopedShares = scopedShares
        self.claudeCodeShareOfWeek = claudeCodeShareOfWeek
        self.preciseLimits = preciseLimits
    }

    // MARK: Reading

    /// Reads a regular file (symlinks rejected) of bounded size. Returns `nil`
    /// when the file is absent, unreadable, mid-write or carries no account.
    public static func read(from url: URL) -> ClaudeAccountMetadata? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0, size.intValue <= maximumFileSize,
              let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return parse(root)
    }

    /// Pure extraction from the decoded account file.
    public static func parse(_ root: [String: Any]) -> ClaudeAccountMetadata? {
        guard let account = root["oauthAccount"] as? [String: Any] else { return nil }
        let cached = root["cachedUsageUtilization"] as? [String: Any]
        let usage = cached?["utilization"] as? [String: Any]
        let fetchedAt = (cached?["fetchedAtMs"] as? NSNumber)
            .map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }

        let limits = (usage?["limits"] as? [[String: Any]]) ?? []
        let precise: [ClaudePreciseLimit] = limits.compactMap { row in
            guard let kind = row["kind"] as? String else { return nil }
            let percent = (row["percent_precise"] as? NSNumber) ?? (row["percent"] as? NSNumber)
            guard let percent else { return nil }
            return ClaudePreciseLimit(
                kind: kind,
                scope: scopeName(row["scope"]),
                percent: percent.doubleValue,
                resetsAt: (row["resets_at"] as? String).flatMap(parseDate)
            )
        }
        let shares: [ClaudeScopedShare] = ((usage?["weekly_scoped_shares"] as? [[String: Any]]) ?? [])
            .compactMap { share in
                guard let index = (share["limit_index"] as? NSNumber)?.intValue,
                      limits.indices.contains(index),
                      let allowance = (share["allowance_percent_of_weekly"] as? NSNumber)?.doubleValue
                else { return nil }
                return ClaudeScopedShare(
                    scope: scopeName(limits[index]["scope"]) ?? "Scoped",
                    allowancePercentOfWeekly: allowance,
                    usedPercentOfWeekly: (share["used_percent_of_weekly"] as? NSNumber)?.doubleValue
                )
            }
        var claudeCodeShare: Double?
        if let breakdown = usage?["seven_day_breakdown"] as? [String: Any],
           let rows = breakdown["rows"] as? [[String: Any]],
           let row = rows.first(where: { ($0["key"] as? String) == "claude_code" }) {
            claudeCodeShare = (row["percent"] as? NSNumber)?.doubleValue
        }

        return ClaudeAccountMetadata(
            organizationType: account["organizationType"] as? String,
            seatTier: account["seatTier"] as? String,
            billingType: account["billingType"] as? String,
            userRateLimitTier: account["userRateLimitTier"] as? String,
            organizationRateLimitTier: account["organizationRateLimitTier"] as? String,
            hasExtraUsageEnabled: account["hasExtraUsageEnabled"] as? Bool,
            usageFetchedAt: fetchedAt,
            paidOverflow: overflow(usage?["extra_usage"] as? [String: Any]),
            scopedShares: shares,
            claudeCodeShareOfWeek: claudeCodeShare,
            preciseLimits: precise
        )
    }

    /// Amounts in `extra_usage` are minor units (cents for USD) with
    /// `decimal_places` digits.
    static func overflow(_ extra: [String: Any]?) -> ClaudePaidOverflow {
        guard let extra, let enabled = extra["is_enabled"] as? Bool else { return .unknown }
        guard enabled else { return .off }
        if (extra["spend_limit_reached"] as? Bool) == true { return .capReached }
        let places = (extra["decimal_places"] as? NSNumber)?.intValue ?? 2
        let scale = pow(Decimal(10), max(0, min(6, places)))
        let currency = (extra["currency"] as? String) ?? "USD"
        guard let limitMinor = extra["monthly_limit"] as? NSNumber else { return .uncapped }
        let limit = Decimal(limitMinor.doubleValue) / scale
        if limit <= 0 { return .zeroCap }
        let used = (extra["used_credits"] as? NSNumber).map { Decimal($0.doubleValue) / scale }
        return .capped(limit: limit, used: used, currency: currency)
    }

    private static func scopeName(_ value: Any?) -> String? {
        guard let scope = value as? [String: Any] else { return nil }
        if let model = scope["model"] as? [String: Any], let name = model["display_name"] as? String {
            return name
        }
        if let surface = scope["surface"] as? [String: Any], let name = surface["display_name"] as? String {
            return name
        }
        return nil
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    // MARK: Presentation

    /// Plan label derived from the recorded organisation and seat, e.g.
    /// "Enterprise · Premium seat", "Pro", "Max 5x". `nil` when unknown.
    public var planLabel: String? {
        let seat = (seatTier ?? "").lowercased()
        let seatSuffix: String? = seat.contains("premium") ? "Premium seat"
            : seat.contains("standard") ? "Standard seat" : nil
        switch organizationType {
        case "claude_enterprise":
            return seatSuffix.map { "Enterprise · \($0)" } ?? "Enterprise"
        case "claude_team":
            return seatSuffix.map { "Team · \($0)" } ?? "Team"
        case "claude_pro":
            return "Pro"
        case "claude_max":
            let tier = (userRateLimitTier ?? "").lowercased()
            if tier.contains("20x") { return "Max 20x" }
            if tier.contains("5x") { return "Max 5x" }
            return "Max"
        default:
            return nil
        }
    }

    /// True when the profile expects specific organisation types and the
    /// recorded login belongs to another one.
    public func organizationMismatch(expected: Set<String>?) -> Bool {
        guard let expected, let organizationType else { return false }
        return !expected.contains(organizationType)
    }

    public var paidOverflowText: String {
        switch paidOverflow {
        case .off:
            return "Off · work stops at the plan limit until it resets"
        case .zeroCap:
            return "Enabled for the organisation, your monthly cap is 0 · work stops at the plan limit"
        case .capReached:
            return "Monthly cap reached · work stops at the plan limit"
        case let .capped(limit, used, currency):
            let usedText = used.map { " · used \(Self.money($0, currency))" } ?? ""
            return "ON · usage beyond the plan limit is billed, up to \(Self.money(limit, currency))/month\(usedText)"
        case .uncapped:
            return "ON · no monthly cap: usage beyond the plan limit is billed"
        case .unknown:
            return "Not recorded yet"
        }
    }

    public func detailRows(profile: ClaudeProfile, now: Date) -> [DetailRow] {
        var rows: [DetailRow] = []
        if organizationMismatch(expected: profile.expectedOrganizationTypes) {
            rows.append(DetailRow(
                id: "claude.meta.mismatch",
                label: "Account check",
                value: "Signed in to a \(organizationType ?? "different") organisation; \(profile.title) expects \(profile.expectedOrganizationTypes?.sorted().joined(separator: "/") ?? "another"). Sign in again for this profile.",
                emphasis: true
            ))
        }
        if let label = planLabel {
            let raw = seatTier.map { " (\($0))" } ?? ""
            rows.append(DetailRow(id: "claude.meta.seat", label: "Seat", value: label + raw))
        }
        if let tier = userRateLimitTier {
            rows.append(DetailRow(id: "claude.meta.tier", label: "Rate-limit tier", value: tier))
        }
        rows.append(DetailRow(
            id: "claude.meta.credits",
            label: "Usage credits",
            value: paidOverflowText,
            emphasis: paidOverflow.canBill || paidOverflow == .capReached
        ))
        for share in scopedShares {
            rows.append(DetailRow(
                id: "claude.meta.share.\(share.scope.lowercased())",
                label: "\(share.scope) allowance",
                value: "Up to \(Self.percent(share.allowancePercentOfWeekly)) of the weekly allowance"
            ))
        }
        if let share = claudeCodeShareOfWeek {
            rows.append(DetailRow(
                id: "claude.meta.surface",
                label: "This week by surface",
                value: "Claude Code \(Self.percent(share)) · chat and other apps \(Self.percent(max(0, 100 - share)))"
            ))
        }
        if let fetched = usageFetchedAt {
            let minutes = max(0, Int(now.timeIntervalSince(fetched) / 60))
            rows.append(DetailRow(
                id: "claude.meta.source",
                label: "Account metadata",
                value: "Claude Code's own record · usage fetched \(minutes) min ago"
            ))
        }
        return rows
    }

    private static func percent(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))%" : String(format: "%.1f%%", value)
    }

    /// "$50.00" for USD, "EUR 12.50" otherwise; locale-independent.
    static func money(_ value: Decimal, _ currency: String) -> String {
        let amount = String(format: "%.2f", NSDecimalNumber(decimal: value).doubleValue)
        return currency.uppercased() == "USD" ? "$" + amount : "\(currency.uppercased()) \(amount)"
    }
}

// MARK: - Snapshot decoration

public extension ProviderSnapshot {
    /// A copy with a replacement subtitle and extra detail rows.
    func replacing(subtitle newSubtitle: String?, appendingDetails extra: [DetailRow]) -> ProviderSnapshot {
        ProviderSnapshot(
            id: id,
            title: title,
            subtitle: newSubtitle,
            health: health,
            statusText: statusText,
            windows: windows,
            money: money,
            observedAt: observedAt,
            note: note,
            controllerNote: controllerNote,
            controllerBadge: controllerBadge,
            diagnostic: diagnostic,
            provenance: provenance,
            sourceSummary: sourceSummary,
            details: details + extra,
            loginExpiresAt: loginExpiresAt
        )
    }
}

public extension ClaudeAccountMetadata {
    /// Adds the metadata rows to a Claude snapshot. A profile without a list
    /// price (the institutional seat) takes its plan label from the metadata.
    static func decorate(
        _ snapshot: ProviderSnapshot,
        metadata: ClaudeAccountMetadata?,
        profile: ClaudeProfile,
        now: Date
    ) -> ProviderSnapshot {
        guard let metadata else { return snapshot }
        var subtitle = snapshot.subtitle
        if profile.listPriceUSDPerMonth == nil, let label = metadata.planLabel {
            subtitle = label
        }
        return snapshot.replacing(
            subtitle: subtitle,
            appendingDetails: metadata.detailRows(profile: profile, now: now)
        )
    }
}
