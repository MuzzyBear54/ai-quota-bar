import Foundation

// MARK: - Paths

/// Read-only locations of the controller telemetry this app consumes.
/// Every field can be injected so tests never touch live files.
public struct QuotaPaths: Sendable {
    /// `~/.local/share/opencode/availability/state.json`
    public var availabilityState: URL
    /// `~/.local/share/opencode/availability/budget.json`
    public var budget: URL
    /// `~/.config/opencode/availability/policy.json`
    public var policy: URL
    /// `~/.local/share/opencode/antigravity/state.json`
    public var antigravityState: URL
    /// `~/.codex/sessions` (retained for source compatibility; no longer read).
    public var codexSessions: URL
    /// `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json`
    /// App-owned, quota-only cache of the last successful live Codex read.
    public var openAICache: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-usage.json`
    /// App-owned, quota-only cache of the last successful live Claude `/usage` read
    /// for the primary profile.
    public var claudeLiveCache: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-usage-secondary.json`
    /// Same cache for the secondary profile. Kept separate so the two accounts
    /// can never overwrite each other's reading.
    public var claudeSecondaryCache: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-usage-work.json`
    /// Same cache for the Claude Work (institutional) profile.
    public var claudeWorkCache: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-probe`
    /// Fixed, app-owned working directory for the primary Claude `/usage` probe.
    public var claudeProbeWorkspace: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-probe-secondary`
    public var claudeSecondaryProbeWorkspace: URL
    /// `~/Library/Application Support/AIQuotaBar/claude-probe-work`
    public var claudeWorkProbeWorkspace: URL
    /// `~/Library/Application Support/AIQuotaBar/history`
    /// Normalized Claude usage time series (one JSONL file per profile).
    public var claudeHistoryDirectory: URL
    /// `~/Library/Application Support/AIQuotaBar/trends`
    /// The same time series for the other subscriptions (one file per provider).
    public var trendsDirectory: URL
    /// `~/Library/Application Support/AIQuotaBar/statusline`
    /// Sanitized snapshots written by each profile's Claude Code status line.
    public var claudeStatusLineDirectory: URL
    /// First executable found by the standard resolution order, if any.
    public var codexExecutable: URL?

    public init(
        availabilityState: URL,
        budget: URL,
        policy: URL,
        antigravityState: URL,
        codexSessions: URL,
        openAICache: URL? = nil,
        claudeLiveCache: URL? = nil,
        claudeSecondaryCache: URL? = nil,
        codexExecutable: URL? = nil,
        claudeProbeWorkspace: URL? = nil,
        claudeSecondaryProbeWorkspace: URL? = nil,
        claudeStatusLineDirectory: URL? = nil
    ) {
        self.availabilityState = availabilityState
        self.budget = budget
        self.policy = policy
        self.antigravityState = antigravityState
        self.codexSessions = codexSessions
        self.openAICache = openAICache ?? QuotaPaths.defaultOpenAICache
        let primaryCache = claudeLiveCache ?? QuotaPaths.defaultClaudeLiveCache
        self.claudeLiveCache = primaryCache
        // Derive the secondary locations from the primary cache so injected
        // test paths stay inside their temporary directory.
        let supportDirectory = primaryCache.deletingLastPathComponent()
        self.claudeSecondaryCache = claudeSecondaryCache
            ?? supportDirectory.appendingPathComponent("claude-usage-secondary.json", isDirectory: false)
        self.codexExecutable = codexExecutable
        let primaryWorkspace = claudeProbeWorkspace ?? QuotaPaths.defaultClaudeProbeWorkspace
        self.claudeProbeWorkspace = primaryWorkspace
        self.claudeSecondaryProbeWorkspace = claudeSecondaryProbeWorkspace
            ?? supportDirectory.appendingPathComponent("claude-probe-secondary", isDirectory: true)
        self.claudeWorkCache = supportDirectory.appendingPathComponent("claude-usage-work.json", isDirectory: false)
        self.claudeWorkProbeWorkspace = supportDirectory
            .appendingPathComponent("claude-probe-work", isDirectory: true)
        self.claudeHistoryDirectory = supportDirectory.appendingPathComponent("history", isDirectory: true)
        self.trendsDirectory = supportDirectory.appendingPathComponent("trends", isDirectory: true)
        self.claudeStatusLineDirectory = claudeStatusLineDirectory
            ?? supportDirectory.appendingPathComponent("statusline", isDirectory: true)
    }

    /// Convenience initializer matching the production layout.
    public init() {
        self = QuotaPaths.live
    }

    /// App-owned cache location for the last successful live Codex read.
    public static var defaultOpenAICache: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AIQuotaBar", isDirectory: true)
            .appendingPathComponent("openai-rate-limits.json", isDirectory: false)
    }

    /// App-owned cache location for the last successful live Claude `/usage` read.
    public static var defaultClaudeLiveCache: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AIQuotaBar", isDirectory: true)
            .appendingPathComponent("claude-usage.json", isDirectory: false)
    }

    /// App-owned working directory for the Claude `/usage` probe.
    public static var defaultClaudeProbeWorkspace: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AIQuotaBar", isDirectory: true)
            .appendingPathComponent("claude-probe", isDirectory: true)
    }

    public static var live: QuotaPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let openCodeData = home
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
        let openCodeConfig = home
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
        return QuotaPaths(
            availabilityState: openCodeData
                .appendingPathComponent("availability", isDirectory: true)
                .appendingPathComponent("state.json", isDirectory: false),
            budget: openCodeData
                .appendingPathComponent("availability", isDirectory: true)
                .appendingPathComponent("budget.json", isDirectory: false),
            policy: openCodeConfig
                .appendingPathComponent("availability", isDirectory: true)
                .appendingPathComponent("policy.json", isDirectory: false),
            antigravityState: openCodeData
                .appendingPathComponent("antigravity", isDirectory: true)
                .appendingPathComponent("state.json", isDirectory: false),
            codexSessions: home
                .appendingPathComponent(".codex", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true),
            openAICache: QuotaPaths.defaultOpenAICache,
            claudeLiveCache: QuotaPaths.defaultClaudeLiveCache,
            codexExecutable: CodexExecutableResolver.resolve(),
            claudeProbeWorkspace: QuotaPaths.defaultClaudeProbeWorkspace
        )
    }
}

// MARK: - Tolerant JSON coercion

/// Small helpers for reading the controller's loosely-typed JSON without
/// depending on `Codable` key exactness. Values are never invented: a failed
/// conversion returns `nil`.
enum JSONCoerce {
    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            // Exclude booleans, which bridge to NSNumber.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let d = number.doubleValue
            return d.isFinite ? d : nil
        case let string as String:
            guard let d = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)),
                  d.isFinite else { return nil }
            return d
        case let d as Double:
            return d.isFinite ? d : nil
        default:
            return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        guard let d = double(value) else { return nil }
        return Int(d)
    }

    /// Strict JSON boolean: accepts only a real JSON boolean, not the strings
    /// "true"/"false" or numeric 0/1. Used by the zero-inference guard.
    static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    /// Strict JSON number: accepts only a real JSON number (not a string,
    /// boolean, null, or non-finite value). Used by the zero-inference guard,
    /// where a string such as "0" or a fractional `num_turns` must not be
    /// silently coerced to zero.
    static func jsonNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let d = number.doubleValue
        return d.isFinite ? d : nil
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.stringValue
        default:
            return nil
        }
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool:
            return bool
        case let number as NSNumber:
            return number.boolValue
        case let string as String:
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    /// Converts an epoch-milliseconds number to a `Date`.
    static func dateFromMilliseconds(_ value: Any?) -> Date? {
        guard let millis = double(value), millis > 0 else { return nil }
        return Date(timeIntervalSince1970: millis / 1000)
    }

    /// Converts an epoch-seconds number to a `Date`.
    static func dateFromSeconds(_ value: Any?) -> Date? {
        guard let seconds = double(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func decimal(_ value: Any?) -> Decimal? {
        guard let d = double(value) else { return nil }
        return Decimal(string: String(d), locale: Locale(identifier: "en_US_POSIX"))
    }

    static func decimal(_ value: Double) -> Decimal {
        Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }
}
