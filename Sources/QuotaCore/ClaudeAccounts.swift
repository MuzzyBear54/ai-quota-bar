import Foundation

// MARK: - Claude Code profile descriptor

/// One isolated Claude Code profile (a config directory and its own login).
///
/// The primary profile uses Claude Code's default layout: config directory
/// `~/.claude`, but its account file is the legacy `~/.claude.json`, so the
/// child process must run with `CLAUDE_CONFIG_DIR` **unset**. The secondary
/// profile passes `CLAUDE_CONFIG_DIR=~/.claude-secondary` explicitly.
///
/// A distinct cache file, probe workspace and status-line file per profile is
/// what keeps two simultaneous sessions correctly attributed.
public struct ClaudeProfile: Sendable, Equatable {
    public enum Key: String, Codable, Sendable {
        case primary
        case secondary
        /// Institutional Enterprise seat (`~/.claude-work`).
        case work
    }

    public let key: Key
    /// Short, stable UI label ("Claude 1"/"Claude 2").
    public let title: String
    /// Subscription tier shown next to the title.
    public let planLabel: String
    /// List price, not an account reading. `nil` when unknown.
    public let listPriceUSDPerMonth: Decimal?
    /// Directory shown to the user; also the profile's home.
    public let profileDirectory: URL
    /// Where Claude Code writes this profile's account file (never read by us).
    public let configFileURL: URL
    /// Value for `CLAUDE_CONFIG_DIR`; `nil` means "unset" (primary).
    public let environmentConfigDirectory: URL?
    /// Whether OpenCode controller telemetry may be used as a last fallback.
    public let usesControllerFallback: Bool
    public let cacheURL: URL
    public let probeWorkspaceURL: URL
    public let statusLineURL: URL
    /// Licence or subscription note shown instead of a list price, e.g. an
    /// institutional licence. Display only; never a billing read.
    public let subscriptionNote: String?
    /// Organisation types this profile must be signed in to (from Claude
    /// Code's own account metadata). `nil` means "no expectation". A mismatch
    /// is shown as a warning, never acted on.
    public let expectedOrganizationTypes: Set<String>?

    public init(
        key: Key,
        title: String,
        planLabel: String,
        listPriceUSDPerMonth: Decimal?,
        profileDirectory: URL,
        configFileURL: URL,
        environmentConfigDirectory: URL?,
        usesControllerFallback: Bool,
        cacheURL: URL,
        probeWorkspaceURL: URL,
        statusLineURL: URL,
        subscriptionNote: String? = nil,
        expectedOrganizationTypes: Set<String>? = nil
    ) {
        self.key = key
        self.subscriptionNote = subscriptionNote
        self.expectedOrganizationTypes = expectedOrganizationTypes
        self.title = title
        self.planLabel = planLabel
        self.listPriceUSDPerMonth = listPriceUSDPerMonth
        self.profileDirectory = profileDirectory
        self.configFileURL = configFileURL
        self.environmentConfigDirectory = environmentConfigDirectory
        self.usesControllerFallback = usesControllerFallback
        self.cacheURL = cacheURL
        self.probeWorkspaceURL = probeWorkspaceURL
        self.statusLineURL = statusLineURL
    }

    /// `~/.claude` displayed compactly, with the account file location.
    public var profileDescription: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = profileDirectory.path
        let display = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        return display
    }

    public static func primary(
        cacheURL: URL,
        probeWorkspaceURL: URL,
        statusLineURL: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ClaudeProfile {
        ClaudeProfile(
            key: .primary,
            title: "Claude 1",
            planLabel: "Pro",
            listPriceUSDPerMonth: 20,
            profileDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            configFileURL: home.appendingPathComponent(".claude.json", isDirectory: false),
            environmentConfigDirectory: nil,
            usesControllerFallback: true,
            cacheURL: cacheURL,
            probeWorkspaceURL: probeWorkspaceURL,
            statusLineURL: statusLineURL
        )
    }

    public static func secondary(
        cacheURL: URL,
        probeWorkspaceURL: URL,
        statusLineURL: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ClaudeProfile {
        let directory = home.appendingPathComponent(".claude-secondary", isDirectory: true)
        return ClaudeProfile(
            key: .secondary,
            title: "Claude 2",
            planLabel: "Pro",
            listPriceUSDPerMonth: 20,
            profileDirectory: directory,
            configFileURL: directory.appendingPathComponent(".claude.json", isDirectory: false),
            environmentConfigDirectory: directory,
            usesControllerFallback: false,
            cacheURL: cacheURL,
            probeWorkspaceURL: probeWorkspaceURL,
            statusLineURL: statusLineURL
        )
    }

    /// An organization's Enterprise seat. Its own config directory, login,
    /// cache, probe workspace and status-line file; never the OpenCode
    /// controller. The plan label is replaced by the live account metadata
    /// (seat tier) when Claude Code has recorded it.
    public static func work(
        cacheURL: URL,
        probeWorkspaceURL: URL,
        statusLineURL: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ClaudeProfile {
        let directory = home.appendingPathComponent(".claude-work", isDirectory: true)
        return ClaudeProfile(
            key: .work,
            title: "Claude Work",
            planLabel: "Enterprise",
            listPriceUSDPerMonth: nil,
            profileDirectory: directory,
            configFileURL: directory.appendingPathComponent(".claude.json", isDirectory: false),
            environmentConfigDirectory: directory,
            usesControllerFallback: false,
            cacheURL: cacheURL,
            probeWorkspaceURL: probeWorkspaceURL,
            statusLineURL: statusLineURL,
            subscriptionNote: "Enterprise seat · billed to the organization",
            expectedOrganizationTypes: ["claude_enterprise"]
        )
    }

    /// Stable, non-secret detail rows shared by every Claude snapshot.
    public var accountDetails: [DetailRow] {
        var rows = [
            DetailRow(id: "claude.profile", label: "Profile", value: profileDescription),
            DetailRow(id: "claude.plan", label: "Plan", value: planLabel),
        ]
        if let price = listPriceUSDPerMonth {
            rows.append(
                DetailRow(
                    id: "claude.subscription",
                    label: "Subscription",
                    value: "\(Self.money(price)) / month · list price"
                )
            )
        } else if let note = subscriptionNote {
            rows.append(DetailRow(id: "claude.subscription", label: "Subscription", value: note))
        }
        rows.append(
            DetailRow(
                id: "claude.attribution",
                label: "Attribution",
                value: "Config dir \(profileDescription) · separate login"
            )
        )
        return rows
    }

    /// "$20.00": the POSIX currency style rendered "$ 20.00" on macOS 26.
    private static func money(_ value: Decimal) -> String {
        ClaudeAccountMetadata.money(value, "USD")
    }
}

// MARK: - Status-line snapshot (sanitized local cache)

/// One rate-limit window from the official status-line JSON.
public struct ClaudeStatusLineWindow: Codable, Sendable, Equatable {
    public let usedPercentage: Double?
    public let resetsAt: Date?

    public init(usedPercentage: Double?, resetsAt: Date?) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }

    private enum CodingKeys: String, CodingKey {
        case usedPercentage = "used_percentage"
        case resetsAt = "resets_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usedPercentage = try container.decodeIfPresent(Double.self, forKey: .usedPercentage)
        // The status line reports Unix epoch seconds.
        resetsAt = try container.decodeIfPresent(Double.self, forKey: .resetsAt)
            .map { Date(timeIntervalSince1970: $0) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(usedPercentage, forKey: .usedPercentage)
        try container.encodeIfPresent(resetsAt?.timeIntervalSince1970, forKey: .resetsAt)
    }
}

/// The sanitized subset of the status-line JSON written by
/// `Scripts/claude-statusline.py`. It intentionally contains no prompts,
/// transcript paths, session identifiers, working directories, account
/// identifiers or credentials.
public struct ClaudeStatusLineReading: Codable, Sendable, Equatable {
    public static let schemaVersion = 1

    public let schema: Int
    public let profile: String
    public let writtenAt: Date
    public let modelName: String?
    public let claudeVersion: String?
    public let fiveHour: ClaudeStatusLineWindow?
    public let sevenDay: ClaudeStatusLineWindow?

    private enum CodingKeys: String, CodingKey {
        case schema
        case profile
        case writtenAt = "written_at"
        case modelName = "model_name"
        case claudeVersion = "claude_version"
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }

    public init(
        schema: Int = ClaudeStatusLineReading.schemaVersion,
        profile: String,
        writtenAt: Date,
        modelName: String? = nil,
        claudeVersion: String? = nil,
        fiveHour: ClaudeStatusLineWindow? = nil,
        sevenDay: ClaudeStatusLineWindow? = nil
    ) {
        self.schema = schema
        self.profile = profile
        self.writtenAt = writtenAt
        self.modelName = modelName
        self.claudeVersion = claudeVersion
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    /// True when at least one rate-limit window was reported. A file can be
    /// fresh but still carry no limits (before the session's first response).
    public var hasRateLimits: Bool {
        fiveHour != nil || sevenDay != nil
    }

    /// Converts the status-line windows to the app's canonical window shape.
    /// Remaining is derived from the reported *used* percentage; no value is
    /// invented when the percentage is absent.
    public func windows() -> [ClaudeLiveWindow] {
        var result: [ClaudeLiveWindow] = []
        if let window = fiveHour, let used = window.usedPercentage {
            let inactive = used <= 0 && window.resetsAt == nil
            result.append(
                ClaudeLiveWindow(
                    id: "claude.session",
                    label: "5-hour",
                    kind: .fiveHour,
                    remainingFraction: inactive ? 1.0 : max(0, min(1, 1 - used / 100)),
                    resetsAt: window.resetsAt,
                    availability: inactive ? .inactive : .measured,
                    resetText: nil
                )
            )
        }
        if let window = sevenDay, let used = window.usedPercentage {
            result.append(
                ClaudeLiveWindow(
                    id: "claude.weekly",
                    label: "Weekly",
                    kind: .weekly,
                    remainingFraction: max(0, min(1, 1 - used / 100)),
                    resetsAt: window.resetsAt,
                    availability: .measured,
                    resetText: nil
                )
            )
        }
        return result
    }
}

// MARK: - Status-line cache reader

/// Reads the profile's status-line snapshot. The file is written by Claude
/// Code's own status-line process, not by this app. A missing, malformed,
/// symlinked, future-dated or misattributed file is treated as absent.
public struct ClaudeStatusLineSource: Sendable {
    /// A reading older than this is no longer presented as live. The provider
    /// keeps using it as a clearly-marked stale fallback.
    public static let freshness: TimeInterval = 15 * 60
    /// Clock-skew tolerance for `written_at`.
    public static let futureTolerance: TimeInterval = 2 * 60

    public let fileURL: URL
    public let expectedProfile: String

    public init(fileURL: URL, expectedProfile: String) {
        self.fileURL = fileURL
        self.expectedProfile = expectedProfile
    }

    public func load(now: Date) -> ClaudeStatusLineReading? {
        // Never follow a symlink: the cache belongs to the app support tree.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              (attributes[.type] as? FileAttributeType) != .typeSymbolicLink,
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let reading = try? decoder.decode(ClaudeStatusLineReading.self, from: data),
              reading.schema == ClaudeStatusLineReading.schemaVersion,
              reading.profile == expectedProfile,
              reading.hasRateLimits,
              reading.writtenAt <= now.addingTimeInterval(Self.futureTolerance) else {
            return nil
        }
        return reading
    }

    public static func isFresh(_ reading: ClaudeStatusLineReading, now: Date) -> Bool {
        let age = now.timeIntervalSince(reading.writtenAt)
        return age >= -futureTolerance && age <= freshness
    }
}
