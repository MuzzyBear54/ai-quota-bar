import Foundation

// MARK: - Identity

/// Stable provider identifiers. Raw values are used in probe JSON and tests.
public enum ProviderID: String, CaseIterable, Codable, Sendable {
    case openAI = "openai"
    case claudePro = "claude-pro"
    case claudeProSecondary = "claude-pro-secondary"
    /// Claude Enterprise seat of an organization, profile
    /// `~/.claude-work`. Declared after Claude 2 so `allCases` keeps the three
    /// Claude accounts together.
    case claudeWork = "claude-work"
    case antigravityGemini = "antigravity-gemini"
    case antigravityClaude = "antigravity-claude"
    case geminiAPI = "gemini-api"
    case deepSeek = "deepseek"

    public var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .claudePro: return "Claude 1"
        case .claudeProSecondary: return "Claude 2"
        case .claudeWork: return "Claude Work"
        case .antigravityGemini: return "Antigravity Gemini"
        case .antigravityClaude: return "Antigravity Claude"
        case .geminiAPI: return "Gemini API"
        case .deepSeek: return "DeepSeek API"
        }
    }
}

// MARK: - Health

/// How much trust the user may place in a snapshot.
/// `ok` is the only state presented as authoritative current quota.
public enum ProviderHealth: String, Codable, Sendable {
    case ok
    case stale
    case authRequired = "auth-required"
    case unavailable
    case error
}

public enum DataProvenance: String, Codable, Sendable {
    /// Read directly from the provider through a supported read-only interface.
    case live
    /// Read from local controller telemetry that the provider integration refreshed.
    case controllerTelemetry = "controller-telemetry"
    /// Controller-side ledger; not an authoritative provider billing figure.
    case controllerLedger = "controller-ledger"
    /// Recovered from a cached local record and therefore not current.
    case cached
    case none
}

// MARK: - Quota windows

/// Whether a window has a current measurement, is fully available but not
/// started, or exists without a usable reading.
public enum WindowAvailability: String, Codable, Sendable {
    case measured
    case inactive
    case unknown
}

public struct QuotaWindow: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case fiveHour = "5h"
        case weekly = "weekly"
        case monthly = "monthly"
        case other
    }

    public let id: String
    public let label: String
    public let kind: Kind
    /// Canonical value: fraction of allowance remaining in `0...1`.
    /// `nil` means the window exists but was not measured. Never fabricate 0 or 1.
    public let remainingFraction: Double?
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?
    /// When this window was observed, when known. Enables per-window freshness.
    public let observedAt: Date?
    /// `.inactive` means the window is fully available but not started; the
    /// remaining fraction is 1.0 and `resetsAt` is nil by construction.
    public let availability: WindowAvailability
    /// Used when one provider exposes multiple limits/resources.
    public let groupLabel: String?

    public init(
        id: String,
        label: String,
        kind: Kind,
        remainingFraction: Double?,
        resetsAt: Date?,
        windowDuration: TimeInterval? = nil,
        observedAt: Date? = nil,
        availability: WindowAvailability? = nil,
        groupLabel: String? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.remainingFraction = QuotaWindow.clamp(remainingFraction)
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
        self.observedAt = observedAt
        self.availability = availability
            ?? (self.remainingFraction == nil ? .unknown : .measured)
        self.groupLabel = groupLabel
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, kind, remainingFraction, resetsAt, windowDuration
        case observedAt, availability, groupLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        kind = try container.decode(Kind.self, forKey: .kind)
        remainingFraction = QuotaWindow.clamp(
            try container.decodeIfPresent(Double.self, forKey: .remainingFraction)
        )
        resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        windowDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .windowDuration)
        observedAt = try container.decodeIfPresent(Date.self, forKey: .observedAt)
        availability = try container.decodeIfPresent(WindowAvailability.self, forKey: .availability)
            ?? (remainingFraction == nil ? .unknown : .measured)
        groupLabel = try container.decodeIfPresent(String.self, forKey: .groupLabel)
    }

    /// Clamp tolerance: fractions slightly outside 0...1 are clamped; wildly invalid values become nil.
    private static func clamp(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        if value < -0.0001 || value > 1.0001 { return nil }
        return min(1, max(0, value))
    }

    public var usedFraction: Double? {
        remainingFraction.map { 1 - $0 }
    }
}

/// A label/value row used only inside expandable provider details.
public struct DetailRow: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let value: String
    public let emphasis: Bool

    public init(id: String, label: String, value: String, emphasis: Bool = false) {
        self.id = id
        self.label = label
        self.value = value
        self.emphasis = emphasis
    }
}

// MARK: - Money

/// One sub-pool of a controller ledger (e.g. Gemini API advisor/discretionary/safety).
public struct MoneyPool: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let limit: Decimal?
    public let spent: Decimal?
    public let reserved: Decimal?
    public let available: Decimal?
    public let note: String?

    public init(
        id: String,
        label: String,
        limit: Decimal?,
        spent: Decimal?,
        reserved: Decimal?,
        available: Decimal?,
        note: String? = nil
    ) {
        self.id = id
        self.label = label
        self.limit = limit
        self.spent = spent
        self.reserved = reserved
        self.available = available
        self.note = note
    }
}

public struct MoneyFigure: Codable, Sendable, Equatable {
    public let remaining: Decimal?
    public let limit: Decimal?
    public let spent: Decimal?
    public let currencyCode: String
    /// Human period, e.g. "December 2026".
    public let periodLabel: String?
    public let provenance: DataProvenance
    /// Short caveat shown next to the figure (e.g. "Controller ledger, not Cloud Billing").
    public let note: String?
    /// Genuinely spendable amount after non-spendable reserves and reservations.
    public let spendable: Decimal?
    /// Cap on genuinely spendable funds (total limit minus non-spendable reserves).
    public let spendableLimit: Decimal?
    /// Total outstanding reservations, when known.
    public let reserved: Decimal?
    /// Number of outstanding reservations, when known.
    public let reservationCount: Int?
    /// Sub-pool breakdown, when the ledger exposes it.
    public let pools: [MoneyPool]

    public init(
        remaining: Decimal?,
        limit: Decimal?,
        spent: Decimal?,
        currencyCode: String = "USD",
        periodLabel: String? = nil,
        provenance: DataProvenance = .controllerLedger,
        note: String? = nil,
        spendable: Decimal? = nil,
        spendableLimit: Decimal? = nil,
        reserved: Decimal? = nil,
        reservationCount: Int? = nil,
        pools: [MoneyPool] = []
    ) {
        self.remaining = remaining
        self.limit = limit
        self.spent = spent
        self.currencyCode = currencyCode
        self.periodLabel = periodLabel
        self.provenance = provenance
        self.note = note
        self.spendable = spendable
        self.spendableLimit = spendableLimit
        self.reserved = reserved
        self.reservationCount = reservationCount
        self.pools = pools
    }

    private enum CodingKeys: String, CodingKey {
        case remaining, limit, spent, currencyCode, periodLabel, provenance, note
        case spendable, spendableLimit, reserved, reservationCount, pools
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        remaining = try container.decodeIfPresent(Decimal.self, forKey: .remaining)
        limit = try container.decodeIfPresent(Decimal.self, forKey: .limit)
        spent = try container.decodeIfPresent(Decimal.self, forKey: .spent)
        currencyCode = try container.decodeIfPresent(String.self, forKey: .currencyCode) ?? "USD"
        periodLabel = try container.decodeIfPresent(String.self, forKey: .periodLabel)
        provenance = try container.decodeIfPresent(DataProvenance.self, forKey: .provenance)
            ?? .controllerLedger
        note = try container.decodeIfPresent(String.self, forKey: .note)
        spendable = try container.decodeIfPresent(Decimal.self, forKey: .spendable)
        spendableLimit = try container.decodeIfPresent(Decimal.self, forKey: .spendableLimit)
        reserved = try container.decodeIfPresent(Decimal.self, forKey: .reserved)
        reservationCount = try container.decodeIfPresent(Int.self, forKey: .reservationCount)
        pools = try container.decodeIfPresent([MoneyPool].self, forKey: .pools) ?? []
    }
}

// MARK: - Snapshot

public struct ProviderSnapshot: Identifiable, Codable, Sendable, Equatable {
    public let id: ProviderID
    public let title: String
    public let subtitle: String?
    public let health: ProviderHealth
    /// Short human state, e.g. "Stale · observed 3 h ago" or "Sign in required".
    public let statusText: String?
    public let windows: [QuotaWindow]
    public let money: MoneyFigure?
    /// When the underlying observation was made, if known.
    public let observedAt: Date?
    /// Provenance/caveat note rendered beneath the rows.
    public let note: String?
    /// Controller-imposed pause or scope state that is *not* the provider quota itself.
    public let controllerNote: String?
    /// Compact non-quota badge for the UI, e.g. "OpenCode paused · 05:25".
    public let controllerBadge: String?
    /// Non-fatal diagnostic detail for the probe output; never secrets.
    public let diagnostic: String?
    /// Explicit provenance; the UI must not infer this from provider identity.
    public let provenance: DataProvenance
    /// One-line source description for expandable details.
    public let sourceSummary: String?
    /// Extra label/value rows for expandable details.
    public let details: [DetailRow]
    /// When the CLI's own login ends, as the CLI reports it. A date only; no
    /// credential is read.
    public let loginExpiresAt: Date?

    public init(
        id: ProviderID,
        title: String? = nil,
        subtitle: String? = nil,
        health: ProviderHealth,
        statusText: String? = nil,
        windows: [QuotaWindow] = [],
        money: MoneyFigure? = nil,
        observedAt: Date? = nil,
        note: String? = nil,
        controllerNote: String? = nil,
        controllerBadge: String? = nil,
        diagnostic: String? = nil,
        provenance: DataProvenance = .none,
        sourceSummary: String? = nil,
        details: [DetailRow] = [],
        loginExpiresAt: Date? = nil
    ) {
        self.id = id
        self.title = title ?? id.displayName
        self.subtitle = subtitle
        self.health = health
        self.statusText = statusText
        self.windows = windows
        self.money = money
        self.observedAt = observedAt
        self.note = note
        self.controllerNote = controllerNote
        self.controllerBadge = controllerBadge
        self.diagnostic = diagnostic
        self.provenance = provenance
        self.sourceSummary = sourceSummary
        self.details = details
        self.loginExpiresAt = loginExpiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, health, statusText, windows, money, observedAt
        case note, controllerNote, controllerBadge, diagnostic, provenance
        case sourceSummary, details, loginExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProviderID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id.displayName
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        health = try container.decode(ProviderHealth.self, forKey: .health)
        statusText = try container.decodeIfPresent(String.self, forKey: .statusText)
        windows = try container.decodeIfPresent([QuotaWindow].self, forKey: .windows) ?? []
        money = try container.decodeIfPresent(MoneyFigure.self, forKey: .money)
        observedAt = try container.decodeIfPresent(Date.self, forKey: .observedAt)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        controllerNote = try container.decodeIfPresent(String.self, forKey: .controllerNote)
        controllerBadge = try container.decodeIfPresent(String.self, forKey: .controllerBadge)
        diagnostic = try container.decodeIfPresent(String.self, forKey: .diagnostic)
        provenance = try container.decodeIfPresent(DataProvenance.self, forKey: .provenance) ?? .none
        sourceSummary = try container.decodeIfPresent(String.self, forKey: .sourceSummary)
        details = try container.decodeIfPresent([DetailRow].self, forKey: .details) ?? []
        loginExpiresAt = try container.decodeIfPresent(Date.self, forKey: .loginExpiresAt)
    }

    public var hasMeasuredQuota: Bool {
        windows.contains { $0.remainingFraction != nil } || money?.remaining != nil
    }
}

// MARK: - Refresh outcome

public struct RefreshResult: Codable, Sendable {
    public let startedAt: Date
    public let finishedAt: Date
    public let snapshots: [ProviderSnapshot]
    public let duration: TimeInterval

    public init(startedAt: Date, finishedAt: Date, snapshots: [ProviderSnapshot]) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.snapshots = snapshots
        self.duration = finishedAt.timeIntervalSince(startedAt)
    }
}

// MARK: - Errors (safe for display; never embed secrets)

public enum QuotaReadError: LocalizedError, Sendable {
    case missingFile(String)
    case malformed(String)
    case commandFailed(String)
    case timedOut(String)
    case notAuthenticated(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let p): return "Not found: \(p)"
        case .malformed(let m): return "Unreadable response: \(m)"
        case .commandFailed(let m): return "Command failed: \(m)"
        case .timedOut(let m): return "Timed out: \(m)"
        case .notAuthenticated(let m): return m
        case .unsupported(let m): return m
        }
    }
}

// MARK: - Codex / OpenAI interface (shared contract)

public struct CodexUsedWindow: Codable, Sendable, Equatable {
    public let usedPercent: Double
    public let windowDurationMins: Int?
    public let resetsAt: Date?

    public init(usedPercent: Double, windowDurationMins: Int?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
    }

    public var remainingFraction: Double {
        min(1, max(0, 1 - usedPercent / 100))
    }
}

public struct CodexLimitBucket: Codable, Sendable, Equatable {
    public let limitId: String
    public let limitName: String?
    public let primary: CodexUsedWindow?
    public let secondary: CodexUsedWindow?
    public let creditsBalance: String?
    public let hasCredits: Bool?
    public let individualLimit: String?
    public let spendControlReached: Bool?
    public let planType: String?
    public let rateLimitReachedType: String?

    public init(
        limitId: String,
        limitName: String? = nil,
        primary: CodexUsedWindow? = nil,
        secondary: CodexUsedWindow? = nil,
        creditsBalance: String? = nil,
        hasCredits: Bool? = nil,
        individualLimit: String? = nil,
        spendControlReached: Bool? = nil,
        planType: String? = nil,
        rateLimitReachedType: String? = nil
    ) {
        self.limitId = limitId
        self.limitName = limitName
        self.primary = primary
        self.secondary = secondary
        self.creditsBalance = creditsBalance
        self.hasCredits = hasCredits
        self.individualLimit = individualLimit
        self.spendControlReached = spendControlReached
        self.planType = planType
        self.rateLimitReachedType = rateLimitReachedType
    }
}

public struct CodexResetCredit: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String?
    public let expiresAt: Date?
    public let status: String?

    public init(id: String, title: String? = nil, expiresAt: Date? = nil, status: String? = nil) {
        self.id = id
        self.title = title
        self.expiresAt = expiresAt
        self.status = status
    }
}

public struct CodexRateLimitReading: Codable, Sendable, Equatable {
    public let primary: CodexUsedWindow?
    public let secondary: CodexUsedWindow?
    public let planType: String?
    public let creditsBalance: String?
    public let hasCredits: Bool?
    public let ordinaryUsageAllowed: Bool?
    public let capturedAt: Date
    /// All entries from `rateLimitsByLimitId`, when the server exposes them.
    public let limitsByID: [String: CodexLimitBucket]
    /// Number of available full reset credits, when exposed.
    public let resetCreditsAvailable: Int?
    public let resetCredits: [CodexResetCredit]
    public let spendControlReached: Bool?
    public let individualLimit: String?

    public init(
        primary: CodexUsedWindow?,
        secondary: CodexUsedWindow?,
        planType: String?,
        creditsBalance: String?,
        hasCredits: Bool?,
        ordinaryUsageAllowed: Bool?,
        capturedAt: Date,
        limitsByID: [String: CodexLimitBucket] = [:],
        resetCreditsAvailable: Int? = nil,
        resetCredits: [CodexResetCredit] = [],
        spendControlReached: Bool? = nil,
        individualLimit: String? = nil
    ) {
        self.primary = primary
        self.secondary = secondary
        self.planType = planType
        self.creditsBalance = creditsBalance
        self.hasCredits = hasCredits
        self.ordinaryUsageAllowed = ordinaryUsageAllowed
        self.capturedAt = capturedAt
        self.limitsByID = limitsByID
        self.resetCreditsAvailable = resetCreditsAvailable
        self.resetCredits = resetCredits
        self.spendControlReached = spendControlReached
        self.individualLimit = individualLimit
    }

    private enum CodingKeys: String, CodingKey {
        case primary, secondary, planType, creditsBalance, hasCredits
        case ordinaryUsageAllowed, capturedAt, limitsByID, resetCreditsAvailable
        case resetCredits, spendControlReached, individualLimit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        primary = try container.decodeIfPresent(CodexUsedWindow.self, forKey: .primary)
        secondary = try container.decodeIfPresent(CodexUsedWindow.self, forKey: .secondary)
        planType = try container.decodeIfPresent(String.self, forKey: .planType)
        creditsBalance = try container.decodeIfPresent(String.self, forKey: .creditsBalance)
        hasCredits = try container.decodeIfPresent(Bool.self, forKey: .hasCredits)
        ordinaryUsageAllowed = try container.decodeIfPresent(Bool.self, forKey: .ordinaryUsageAllowed)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        limitsByID = try container.decodeIfPresent([String: CodexLimitBucket].self, forKey: .limitsByID) ?? [:]
        resetCreditsAvailable = try container.decodeIfPresent(Int.self, forKey: .resetCreditsAvailable)
        resetCredits = try container.decodeIfPresent([CodexResetCredit].self, forKey: .resetCredits) ?? []
        spendControlReached = try container.decodeIfPresent(Bool.self, forKey: .spendControlReached)
        individualLimit = try container.decodeIfPresent(String.self, forKey: .individualLimit)
    }
}

/// Injectable read-only source for OpenAI rate limits.
public protocol CodexRateLimitSource: Sendable {
    func read(now: Date) async throws -> CodexRateLimitReading
}

// MARK: - Provider interface

public protocol QuotaProvider: Sendable {
    var id: ProviderID { get }
    func snapshot(now: Date) async -> ProviderSnapshot
}

// MARK: - Formatting (pure, shared by UI and tests)

public enum QuotaFormat {
    public static func percentRemaining(_ fraction: Double?) -> String {
        guard let fraction else { return "—" }
        let pct = Int((fraction * 100).rounded())
        return "\(pct)%"
    }

    public static func percentUsed(_ fraction: Double?) -> String {
        guard let fraction else { return "—" }
        let pct = Int(((1 - fraction) * 100).rounded())
        return "\(pct)%"
    }

    /// Compact countdown, e.g. "1d 4h", "2h 05m", "12m", "now".
    public static func countdown(to date: Date?, now: Date) -> String {
        guard let date else { return "—" }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "now" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// Relative observation age, e.g. "just now", "14m ago", "3h ago", "2d ago".
    public static func age(since date: Date?, now: Date) -> String {
        guard let date else { return "unknown" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }

    public static func money(_ value: Decimal?, code: String) -> String {
        guard let value else { return "—" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: value as NSDecimalNumber) ?? "\(code) \(value)"
    }
}
