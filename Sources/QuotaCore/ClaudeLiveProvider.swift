import Foundation
import Darwin

// MARK: - Executable resolution

public enum ClaudeExecutableResolver {
    /// `AIQUOTA_CLAUDE_PATH`, then the standard local locations.
    public static func candidates() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            URL(fileURLWithPath: "/usr/bin/claude"),
        ]
    }

    public static func resolve(configured: URL? = nil) -> URL? {
        let fileManager = FileManager.default

        if let environmentPath = ProcessInfo.processInfo.environment["AIQUOTA_CLAUDE_PATH"],
           !environmentPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: (environmentPath as NSString).expandingTildeInPath)
            if fileManager.isExecutableFile(atPath: url.path) { return url }
        }

        if let configured, fileManager.isExecutableFile(atPath: configured.path) {
            return configured
        }

        for candidate in candidates() where fileManager.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }
}

// MARK: - Parsed live reading (cache format)

/// One window parsed from `claude -p "/usage"` text.
public struct ClaudeLiveWindow: Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let kind: QuotaWindow.Kind
    public let remainingFraction: Double?
    public let resetsAt: Date?
    public let availability: WindowAvailability
    /// Raw reset text when present, kept for details even when unparseable.
    public let resetText: String?
    public let groupLabel: String?

    public init(
        id: String,
        label: String,
        kind: QuotaWindow.Kind,
        remainingFraction: Double?,
        resetsAt: Date?,
        availability: WindowAvailability,
        resetText: String? = nil,
        groupLabel: String? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.remainingFraction = remainingFraction
        self.resetsAt = resetsAt
        self.availability = availability
        self.resetText = resetText
        self.groupLabel = groupLabel
    }
}

public struct ClaudeLiveReading: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let windows: [ClaudeLiveWindow]
    /// Expiry reported by the CLI envelope, when present. Informational only;
    /// no credential material is read or stored.
    public let credentialExpiresAt: Date?

    public init(
        capturedAt: Date,
        windows: [ClaudeLiveWindow],
        credentialExpiresAt: Date? = nil
    ) {
        self.capturedAt = capturedAt
        self.windows = windows
        self.credentialExpiresAt = credentialExpiresAt
    }
}

// MARK: - App-owned cache

/// App-owned, quota-only cache of the last successful live Claude `/usage` read.
/// It never contains prompts, transcripts, session identifiers or credentials.
public struct ClaudeLiveCache: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> ClaudeLiveReading? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let reading = try? decoder.decode(ClaudeLiveReading.self, from: data) else {
            return nil
        }
        guard !reading.windows.isEmpty else { return nil }
        return reading
    }

    public func save(_ reading: ClaudeLiveReading) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(reading)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic])
    }
}

// MARK: - Reset text parsing

/// Parses the human reset strings printed by `claude -p "/usage"`.
///
/// Supported shapes:
/// - `Dec 3 at 2am (Asia/Jerusalem)`
/// - `Dec 3 at 1:59am (Asia/Jerusalem)`
/// - `Dec 3 at 02:00 (Asia/Jerusalem)`
/// - `2026-12-03T02:00:00Z`
///
/// Year-less dates resolve to the nearest future occurrence, so `Dec 3` seen on
/// Dec 31 becomes next year's Dec 3. The parsed minute is preserved verbatim;
/// the official dashboard may round, but this app does not.
public enum ClaudeResetParser {
    public static func parse(
        _ raw: String,
        now: Date,
        timeZone: TimeZone = .current
    ) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("at ") {
            text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }

        if let iso = parseISO(text) {
            return iso
        }

        let pattern = #"^([A-Za-z]{3,9})\s+(\d{1,2})(?:,\s*(\d{4}))?\s+at\s+(\d{1,2})(?::(\d{2}))?\s*([AaPp][Mm])?\s*(?:\(([^)]+)\))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: text,
                  range: NSRange(text.startIndex..<text.endIndex, in: text)
              ) else {
            return nil
        }

        func group(_ index: Int) -> String? {
            guard index < match.numberOfRanges else { return nil }
            let range = match.range(at: index)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
                return nil
            }
            return String(text[swiftRange])
        }

        guard let monthText = group(1),
              let dayText = group(2),
              let day = Int(dayText),
              let hourText = group(4),
              let rawHour = Int(hourText) else {
            return nil
        }

        let monthMap = [
            "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
            "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
        ]
        guard let month = monthMap[String(monthText.prefix(3)).lowercased()] else {
            return nil
        }

        let explicitYear = group(3).flatMap(Int.init)
        var hour = rawHour
        let minute = group(5).flatMap(Int.init) ?? 0
        if let meridiem = group(6)?.lowercased() {
            guard rawHour >= 1, rawHour <= 12 else { return nil }
            hour = rawHour % 12
            if meridiem == "pm" { hour += 12 }
        }
        guard hour >= 0, hour <= 23, minute >= 0, minute <= 59, day >= 1, day <= 31 else {
            return nil
        }

        var zone = timeZone
        if let zoneText = group(7)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !zoneText.isEmpty {
            if let parsed = TimeZone(identifier: zoneText) {
                zone = parsed
            } else if let parsed = TimeZone(abbreviation: zoneText) {
                zone = parsed
            } else {
                return nil
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let currentYear = calendar.component(.year, from: now)
        let year = explicitYear ?? currentYear

        func makeDate(year: Int) -> Date? {
            var components = DateComponents()
            components.timeZone = zone
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            components.second = 0
            guard let date = calendar.date(from: components) else { return nil }
            // Reject normalized invalid dates such as Feb 30.
            let check = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            guard check.year == year,
                  check.month == month,
                  check.day == day,
                  check.hour == hour,
                  check.minute == minute else {
                return nil
            }
            return date
        }

        guard var date = makeDate(year: year) else { return nil }
        if explicitYear == nil, date <= now {
            guard let next = makeDate(year: year + 1) else { return nil }
            date = next
        }
        return date
    }

    private static func parseISO(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

// MARK: - CLI output parsing

public enum ClaudeUsageParseResult: Sendable, Equatable {
    case success(ClaudeLiveReading)
    /// The zero-inference contract was broken; the caller must trip the breaker.
    case violation(String)
    /// A transient/unparseable response; the caller may retry later.
    case malformed(String)
}

public enum ClaudeUsageParser {
    public static func parse(
        data: Data,
        capturedAt: Date,
        now: Date,
        timeZone: TimeZone = .current
    ) -> ClaudeUsageParseResult {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .malformed("response was not a JSON object")
        }
        if let violation = validationFailure(in: object) {
            return .violation(violation)
        }
        guard let resultText = JSONCoerce.string(object["result"]) else {
            return .malformed("response did not include result text")
        }
        let windows = parseWindows(resultText, now: now, timeZone: timeZone)
        guard !windows.isEmpty else {
            return .malformed("result did not contain Claude usage lines")
        }
        let expiry = JSONCoerce.string(object["credential_expires_at"])
            .flatMap(parseISO8601)
        return .success(
            ClaudeLiveReading(
                capturedAt: capturedAt,
                windows: windows,
                credentialExpiresAt: expiry
            )
        )
    }

    private static func parseISO8601(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// Returns a safe violation description when the output cannot be proven to
    /// be a zero-inference local `/usage` command.
    static func validationFailure(in object: [String: Any]) -> String? {
        guard let isError = JSONCoerce.jsonBool(object["is_error"]) else {
            return "is_error was not a JSON boolean"
        }
        guard isError == false else { return "is_error was true" }

        guard let command = JSONCoerce.string(object["local_command"]),
              command.lowercased() == "usage" else {
            return "local_command was not \"usage\""
        }
        guard let turns = JSONCoerce.jsonNumber(object["num_turns"]), turns == 0 else {
            return "num_turns was not exactly 0"
        }
        guard let cost = JSONCoerce.jsonNumber(object["total_cost_usd"]), cost == 0 else {
            return "total_cost_usd was not exactly 0"
        }
        guard let usage = JSONCoerce.dictionary(object["usage"]) else {
            return "usage counters were missing"
        }
        guard let inputTokens = JSONCoerce.jsonNumber(usage["input_tokens"]), inputTokens == 0,
              let outputTokens = JSONCoerce.jsonNumber(usage["output_tokens"]),
              outputTokens == 0 else {
            return "input/output token counters were nonzero, missing, or not numeric"
        }
        if let counter = invalidCounter(in: usage) {
            return counter
        }
        if let modelUsage = object["modelUsage"] {
            guard modelUsage is [String: Any] || modelUsage is [Any] else {
                return "modelUsage was not a JSON object or array"
            }
            if let counter = invalidCounter(in: modelUsage, path: "modelUsage") {
                return counter
            }
        }
        return nil
    }

    /// Returns a safe description when a reported counter is not a real JSON
    /// number exactly equal to zero. Scalar counter fields reject every
    /// container; known container fields recurse; wrong container shapes are
    /// violations. Non-counter scalar fields are ignored.
    private static func invalidCounter(in value: Any, path: String = "usage") -> String? {
        // Fields that are containers of counters rather than counters
        // themselves. Their shape is checked before recursing.
        let containerKeys: Set<String> = [
            "output_tokens_details",
            "cache_creation",
            "server_tool_use",
            "modelusage",
        ]

        if let dictionary = value as? [String: Any] {
            for (key, nested) in dictionary.sorted(by: { $0.key < $1.key }) {
                let nestedPath = path + "." + key
                let lower = key.lowercased()
                let isScalarCounter = (lower.contains("token") || lower.contains("request"))
                    && !containerKeys.contains(lower)
                    && lower != "iterations"

                if isScalarCounter {
                    guard let number = JSONCoerce.jsonNumber(nested) else {
                        return "token counter \(nestedPath) was not a JSON number"
                    }
                    if number != 0 {
                        return "token counter \(nestedPath) was nonzero"
                    }
                } else if lower == "iterations" {
                    guard let iteratorArray = nested as? [Any] else {
                        return "counter \(nestedPath) had the wrong container shape"
                    }
                    if let reason = invalidCounter(in: iteratorArray, path: nestedPath) {
                        return reason
                    }
                } else if containerKeys.contains(lower) {
                    guard nested is [String: Any] || nested is [Any] else {
                        return "counter \(nestedPath) had the wrong container shape"
                    }
                    if let reason = invalidCounter(in: nested, path: nestedPath) {
                        return reason
                    }
                } else if nested is [String: Any] || nested is [Any] {
                    // Unknown containers are inspected for counter-like fields
                    // but are not themselves treated as counters.
                    if let reason = invalidCounter(in: nested, path: nestedPath) {
                        return reason
                    }
                }
            }
        } else if let array = value as? [Any] {
            for (index, nested) in array.enumerated() {
                let nestedPath = "\(path)[\(index)]"
                if let nestedDictionary = nested as? [String: Any] {
                    if let reason = invalidCounter(in: nestedDictionary, path: nestedPath) {
                        return reason
                    }
                } else if let nestedArray = nested as? [Any] {
                    if let reason = invalidCounter(in: nestedArray, path: nestedPath) {
                        return reason
                    }
                } else {
                    guard let number = JSONCoerce.jsonNumber(nested) else {
                        return "counter \(nestedPath) was not a JSON number"
                    }
                    if number != 0 {
                        return "counter \(nestedPath) was nonzero"
                    }
                }
            }
        } else {
            guard let number = JSONCoerce.jsonNumber(value) else {
                return "counter \(path) was not a JSON number"
            }
            if number != 0 {
                return "counter \(path) was nonzero"
            }
        }
        return nil
    }

    // MARK: Result-line parsing

    private static func parseWindows(
        _ text: String,
        now: Date,
        timeZone: TimeZone
    ) -> [ClaudeLiveWindow] {
        // Claude Code 2.1.35x inserts progress segments between "used" and "resets", e.g.
        // "21% used · 2h 9m of 5h · resets …" and "4% used · day 7 of 7 · resets …". Any number of
        // "· <text>" segments that are not the reset are skipped; capture groups are unchanged.
        let extra = #"(?:\s*·(?!\s*resets?\s)[^·]+)*"#
        let sessionPattern = #"^Current session:\s*(\d{1,3})%\s*used"# + extra
            + #"(?:\s*·\s*resets?\s+(.+?))?\s*$"#
        let weekPattern = #"^Current week(?:\s*\(([^)]*)\))?:\s*(\d{1,3})%\s*used"# + extra
            + #"(?:\s*·\s*resets?\s+(.+?))?\s*$"#
        let sessionRegex = try? NSRegularExpression(pattern: sessionPattern, options: [.caseInsensitive])
        let weekRegex = try? NSRegularExpression(pattern: weekPattern, options: [.caseInsensitive])

        var windows: [ClaudeLiveWindow] = []
        var weekly: [ClaudeLiveWindow] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if let sessionRegex,
               let match = firstMatch(sessionRegex, in: line) {
                let used = clampPercent(intGroup(match, 1, in: line) ?? 0)
                let resetText = stringGroup(match, 2, in: line)
                let resetsAt = resetText.flatMap {
                    ClaudeResetParser.parse($0, now: now, timeZone: timeZone)
                }
                let inactive = used == 0 && resetText == nil
                windows.append(
                    ClaudeLiveWindow(
                        id: "claude.session",
                        label: "5-hour",
                        kind: .fiveHour,
                        remainingFraction: inactive ? 1.0 : remaining(used),
                        resetsAt: resetsAt,
                        availability: inactive ? .inactive : .measured,
                        resetText: resetText
                    )
                )
                continue
            }

            if let weekRegex,
               let match = firstMatch(weekRegex, in: line) {
                let scope = stringGroup(match, 1, in: line)?.trimmingCharacters(in: .whitespaces)
                let used = clampPercent(intGroup(match, 2, in: line) ?? 0)
                let resetText = stringGroup(match, 3, in: line)
                let resetsAt = resetText.flatMap {
                    ClaudeResetParser.parse($0, now: now, timeZone: timeZone)
                }
                let isAllModels = scope.map { $0.lowercased() == "all models" } ?? true
                let label = isAllModels ? "Weekly" : "Weekly · \(scope ?? "")"
                let id = isAllModels ? "claude.weekly" : "claude.weekly.\(slug(scope ?? "scope"))"
                weekly.append(
                    ClaudeLiveWindow(
                        id: id,
                        label: label,
                        kind: .weekly,
                        remainingFraction: remaining(used),
                        resetsAt: resetsAt,
                        availability: .measured,
                        resetText: resetText
                    )
                )
            }
        }

        if weekly.count > 1 {
            weekly = weekly.map { window in
                // Keep the all-models weekly in the default group so it renders
                // beside the 5-hour session. Only extra model-scoped weeklies
                // get their own group.
                let groupLabel: String? = window.id == "claude.weekly"
                    ? nil
                    : String(window.label.dropFirst("Weekly · ".count))
                return ClaudeLiveWindow(
                    id: window.id,
                    label: window.label,
                    kind: window.kind,
                    remainingFraction: window.remainingFraction,
                    resetsAt: window.resetsAt,
                    availability: window.availability,
                    resetText: window.resetText,
                    groupLabel: groupLabel
                )
            }
        }

        return windows + weekly
    }

    private static func firstMatch(
        _ regex: NSRegularExpression,
        in text: String
    ) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func intGroup(
        _ match: NSTextCheckingResult,
        _ index: Int,
        in text: String
    ) -> Int? {
        stringGroup(match, index, in: text).flatMap(Int.init)
    }

    private static func stringGroup(
        _ match: NSTextCheckingResult,
        _ index: Int,
        in text: String
    ) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private static func clampPercent(_ value: Int) -> Int {
        min(100, max(0, value))
    }

    private static func remaining(_ usedPercent: Int) -> Double {
        min(1, max(0, 1 - Double(usedPercent) / 100))
    }

    private static func slug(_ value: String) -> String {
        let allowed = value.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let collapsed = String(allowed).split(separator: "-", omittingEmptySubsequences: true)
        return collapsed.isEmpty ? "scope" : collapsed.joined(separator: "-")
    }
}

// MARK: - Process-wide circuit breaker

/// Per-process safety latch. Once a run cannot be proven to be a zero-inference
/// local `/usage` command, live Claude polling stops until the process restarts.
public final class ClaudeLiveCircuitBreaker: @unchecked Sendable {
    public static let shared = ClaudeLiveCircuitBreaker()

    private let lock = NSLock()
    private var storedReason: String?

    public init() {}

    public var reason: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedReason
    }

    public var isTripped: Bool {
        reason != nil
    }

    public func trip(_ reason: String) {
        lock.lock()
        if storedReason == nil { storedReason = reason }
        lock.unlock()
    }
}

// MARK: - Probe source and gate

public enum ClaudeProbeOutcome: Sendable, Equatable {
    case success(ClaudeLiveReading)
    case violation(String)
    case failure(String)
}

public protocol ClaudeLiveSource: Sendable {
    func probe(now: Date) async -> ClaudeProbeOutcome
}

/// What the gate remembers about earlier probes; input to `ClaudeProbePolicy`.
public struct ClaudeProbeHistory: Sendable, Equatable {
    public let lastAttemptAt: Date?
    public let lastSuccessAt: Date?
    public let lastOutcome: ClaudeProbeOutcome?
    public let lastReading: ClaudeLiveReading?
}

/// Serializes probes and enforces a minimum interval between them. Actor
/// isolation provides single-flight semantics: overlapping callers queue behind
/// the first probe and then reuse its result while the cooldown is active.
public actor ClaudeLiveProbeGate {
    private let source: any ClaudeLiveSource
    private let minimumInterval: TimeInterval
    private var lastAttemptAt: Date?
    private var lastSuccessAt: Date?
    private var lastOutcome: ClaudeProbeOutcome?
    private var lastReading: ClaudeLiveReading?

    public init(source: any ClaudeLiveSource, minimumInterval: TimeInterval = 90) {
        self.source = source
        self.minimumInterval = minimumInterval
    }

    private var inFlight: Task<ClaudeProbeOutcome, Never>?

    public func history() -> ClaudeProbeHistory {
        ClaudeProbeHistory(
            lastAttemptAt: lastAttemptAt,
            lastSuccessAt: lastSuccessAt,
            lastOutcome: lastOutcome,
            lastReading: lastReading
        )
    }

    /// Takes over a validated reading that another process of this app (such
    /// as `--probe`) has made, or that was made before a restart, so that the
    /// same read does not run twice. Older readings, readings from the future
    /// and a stored violation leave the gate as it is.
    public func adopt(_ reading: ClaudeLiveReading, now: Date) {
        guard inFlight == nil,
              reading.capturedAt > (lastSuccessAt ?? .distantPast),
              reading.capturedAt >= (lastAttemptAt ?? .distantPast),
              reading.capturedAt <= now else { return }
        if case .violation = lastOutcome { return }
        lastAttemptAt = reading.capturedAt
        lastSuccessAt = reading.capturedAt
        lastOutcome = .success(reading)
        lastReading = reading
    }

    /// - Parameters:
    ///   - force: skips the cooldown. It never starts a second concurrent probe
    ///     and never re-probes over a stored violation.
    ///   - cooldown: replaces the constructor interval for this call, so a
    ///     changed cadence preference applies without rebuilding the gate.
    public func outcome(
        now: Date,
        force: Bool = false,
        cooldown: TimeInterval? = nil
    ) async -> ClaudeProbeOutcome {
        // Overlapping callers must share one probe. Actor reentrancy means the
        // first caller suspends at `await`; a second caller would otherwise
        // start another probe before `lastOutcome` is stored.
        if let inFlight {
            return await inFlight.value
        }
        if let lastAttemptAt, let lastOutcome,
           now.timeIntervalSince(lastAttemptAt) < (cooldown ?? minimumInterval) {
            var skipCooldown = force
            if case .violation = lastOutcome { skipCooldown = false }
            if !skipCooldown { return lastOutcome }
        }
        lastAttemptAt = now
        let source = self.source
        let task = Task.detached(priority: .utility) {
            await source.probe(now: now)
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        lastOutcome = result
        if case .success(let reading) = result {
            lastSuccessAt = now
            lastReading = reading
        }
        return result
    }
}

/// Thread-safe, one-shot request for a new probe, shared by copies of a
/// provider. It holds the oldest reading that is still good enough: 0 means
/// "probe now".
private final class ClaudeProbeRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var maximumAge: TimeInterval?

    func set(maximumAge age: TimeInterval) {
        lock.lock()
        maximumAge = min(maximumAge ?? age, age)
        lock.unlock()
    }

    func consume() -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        let value = maximumAge
        maximumAge = nil
        return value
    }
}

// MARK: - CLI probe

/// Runs the provider-owned `claude` CLI in a fixed, app-owned neutral directory
/// with a bounded timeout. The command is a local `/usage` read: no model prompt,
/// no session persistence, no setting sources, no MCP servers.
public struct ClaudeCLIProbe: ClaudeLiveSource {
    public let executableURL: URL?
    public let timeout: TimeInterval
    public let timeZone: TimeZone
    public let workspaceURL: URL
    /// `nil` means the child must run with `CLAUDE_CONFIG_DIR` unset (primary
    /// profile). Non-nil selects the secondary profile explicitly.
    public let configDirectory: URL?

    public init(
        executableURL: URL? = nil,
        timeout: TimeInterval = 12,
        timeZone: TimeZone = .current,
        workspaceURL: URL = QuotaPaths.defaultClaudeProbeWorkspace,
        configDirectory: URL? = nil
    ) {
        self.executableURL = executableURL
        self.timeout = timeout
        self.timeZone = timeZone
        self.workspaceURL = workspaceURL
        self.configDirectory = configDirectory
    }

    public func probe(now: Date) async -> ClaudeProbeOutcome {
        guard let executable = ClaudeExecutableResolver.resolve(configured: executableURL) else {
            return .failure("Claude CLI not found")
        }
        let timeout = self.timeout
        let timeZone = self.timeZone
        let workspaceURL = self.workspaceURL
        let configDirectory = self.configDirectory
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: Self.run(
                        executable: executable,
                        workspaceURL: workspaceURL,
                        timeout: timeout,
                        now: now,
                        timeZone: timeZone,
                        configDirectory: configDirectory
                    )
                )
            }
        }
    }

    /// Minimal environment for the child. It deliberately strips
    /// `CLAUDE_CONFIG_DIR` inherited from whatever shell launched the app, so
    /// the primary probe can never read the secondary account, and it drops
    /// unrelated developer/API-key variables the CLI does not need.
    public static func childEnvironment(configDirectory: URL?) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var environment: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "LC_ALL", "SHELL", "TERM"] {
            if let value = inherited[key], !value.isEmpty {
                environment[key] = value
            }
        }
        if let configDirectory {
            environment["CLAUDE_CONFIG_DIR"] = configDirectory.path
        }
        return environment
    }

    private static func run(
        executable: URL,
        workspaceURL: URL,
        timeout: TimeInterval,
        now: Date,
        timeZone: TimeZone,
        configDirectory: URL?
    ) -> ClaudeProbeOutcome {
        let workingDirectory: URL
        do {
            workingDirectory = try ProbeWorkspace.prepare(at: workspaceURL)
        } catch {
            return .failure("could not prepare the neutral working directory")
        }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = workingDirectory
        process.arguments = [
            "-p", "/usage",
            "--output-format", "json",
            "--no-session-persistence",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--mcp-config", "{\"mcpServers\":{}}",
        ]
        process.environment = Self.childEnvironment(configDirectory: configDirectory)
        process.standardInput = FileHandle.nullDevice

        let result: BoundedProcess.Result
        do {
            result = try BoundedProcess.run(process, timeout: timeout)
        } catch {
            return .failure("could not launch claude")
        }

        return ClaudeProbeOutputClassifier.classify(
            stdout: result.stdout,
            stderr: String(decoding: result.stderr, as: UTF8.self),
            terminationStatus: result.status,
            timedOut: result.timedOut,
            capturedAt: now,
            now: now,
            timeZone: timeZone
        )
    }
}

// MARK: - Fail-closed probe outcome classification

/// Classifies a completed (or timed-out) CLI run without ever accepting an
/// unproven read. `violation` means the process attempted output that cannot be
/// shown to be a zero-inference local `/usage` command; the provider trips the
/// circuit breaker. `failure` is reserved for runs where no read was attempted
/// or the provider explicitly reports an auth/launch problem.
public enum ClaudeProbeOutputClassifier {
    public static func classify(
        stdout: Data,
        stderr: String,
        terminationStatus: Int32,
        timedOut: Bool,
        capturedAt: Date,
        now: Date,
        timeZone: TimeZone = .current
    ) -> ClaudeProbeOutcome {
        if timedOut {
            return .violation("timed out without a validated /usage envelope")
        }

        let hasOutput = !stdout.isEmpty
        if terminationStatus != 0, !hasOutput {
            if indicatesAuthenticationFailure(stderr) {
                return .failure("claude requires authentication")
            }
            return .failure("claude exited with status \(terminationStatus)")
        }

        guard hasOutput else {
            // A completed run with no output is an attempted read that cannot
            // prove zero inference.
            return .violation("claude produced no output without a validated /usage envelope")
        }

        guard (try? JSONSerialization.jsonObject(with: stdout)) is [String: Any] else {
            return .violation("claude output was not a JSON /usage envelope")
        }

        switch ClaudeUsageParser.parse(
            data: stdout,
            capturedAt: capturedAt,
            now: now,
            timeZone: timeZone
        ) {
        case .success(let reading):
            return .success(reading)
        case .violation(let reason):
            return .violation(reason)
        case .malformed(let reason):
            // JSON parsed and the zero-inference validation passed, but the
            // usage text was unusable. This is a transient parse failure, not
            // evidence of paid inference.
            return .failure(reason)
        }
    }

    private static func indicatesAuthenticationFailure(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        let markers = [
            "authentication",
            "not logged in",
            "unauthorized",
            "401",
            "login",
            "sign in",
            "oauth",
        ]
        return markers.contains { lower.contains($0) }
    }
}

// MARK: - Controller scope (badge + note)

public struct ClaudeControllerScope: Sendable, Equatable {
    public let note: String?
    public let badge: String?
    public let status: String?

    public var isExhaustedOrPaused: Bool {
        guard let status else { return false }
        switch status.lowercased() {
        case "exhausted", "paused", "blocked", "backoff":
            return true
        default:
            return false
        }
    }

    public init(note: String?, badge: String?, status: String?) {
        self.note = note
        self.badge = badge
        self.status = status
    }

    public static func read(from url: URL, now: Date) -> ClaudeControllerScope {
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ClaudeControllerScope(note: nil, badge: nil, status: nil)
        }
        return from(scopes: JSONCoerce.dictionary(root["scopes"]), now: now)
    }

    public static func from(scopes: [String: Any]?, now: Date) -> ClaudeControllerScope {
        guard let scope = JSONCoerce.dictionary(scopes?["provider:claude-agent"]) else {
            return ClaudeControllerScope(note: nil, badge: nil, status: nil)
        }
        let status = JSONCoerce.string(scope["status"])
        let reason = JSONCoerce.string(scope["reason"])
        let until = JSONCoerce.dateFromMilliseconds(scope["until"])

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"

        var details: [String] = []
        if let status { details.append(status) }
        if let reason { details.append(reason) }
        let suffix = details.isEmpty ? "" : " · " + details.joined(separator: "/")

        var note: String?
        if let until {
            let verb = until > now ? "until" : "ended"
            note = "Controller pause \(verb) \(formatter.string(from: until))\(suffix)"
        } else if let status {
            note = "Controller scope: \(status)\(suffix)"
        }

        var badge: String?
        if let status {
            switch status.lowercased() {
            case "exhausted", "paused", "blocked", "backoff":
                if let until, until <= now {
                    badge = nil
                } else if let until {
                    badge = "OpenCode paused · \(formatter.string(from: until))"
                } else {
                    badge = "OpenCode paused"
                }
            default:
                badge = nil
            }
        }

        return ClaudeControllerScope(note: note, badge: badge, status: status)
    }
}

// MARK: - Live provider

/// Primary Claude provider.
///
/// Hierarchy: live `claude -p "/usage"` → last-good cached live reading
/// (`Cached`/`Stale`) → OpenCode controller telemetry (`Controller only`).
/// A transient live failure never drops straight to controller telemetry while
/// a cached live reading exists.
public struct ClaudeLiveProvider: QuotaProvider {
    public let id: ProviderID
    /// Account descriptor; `nil` keeps the legacy single-account behaviour.
    public let profile: ClaudeProfile?
    public let controllerStateURL: URL
    public let cache: ClaudeLiveCache
    public let gate: ClaudeLiveProbeGate
    public let circuitBreaker: ClaudeLiveCircuitBreaker
    public let controllerFallback: ClaudeAvailabilityProvider
    /// Official status-line snapshot for this profile, when configured.
    public let statusLineSource: ClaudeStatusLineSource?
    /// Primary may fall back to OpenCode controller telemetry; the secondary
    /// account never does.
    public let usesControllerFallback: Bool
    /// Maximum age of a cached live reading before controller telemetry is
    /// preferred. A stale live reading is useful only while it can still
    /// describe the current window; 6 h is deliberately conservative.
    public let maxCacheAge: TimeInterval
    private let fixedProbeInterval: TimeInterval?
    private let fixedMinimumProbeInterval: TimeInterval?
    private let probeRequest = ClaudeProbeRequest()
    /// Claude Code's own account file for this profile, read for whitelisted
    /// non-secret metadata (seat, usage-credit state). `nil` disables it.
    public let accountMetadataURL: URL?
    /// Normalized usage time series for the capacity comparison. `nil`
    /// disables recording.
    public let usageHistory: ClaudeUsageHistory?
    /// Whether a newer reading in the cache file counts as this process's own.
    /// On in the app; off for `--probe`, which has to read for itself.
    public let adoptsSharedReadings: Bool

    /// Maximum age of a successful read before probing again: the injected
    /// value, otherwise the current user preference.
    public var probeInterval: TimeInterval {
        fixedProbeInterval ?? ClaudeProbePolicy.configuredInterval()
    }

    /// - Parameters:
    ///   - minimumProbeInterval: gate cooldown; `nil` follows `probeInterval`.
    ///   - probeInterval: `nil` follows the user preference.
    ///   - probeWorkspaceURL: working directory for the default CLI source.
    public init(
        id: ProviderID = .claudePro,
        profile: ClaudeProfile? = nil,
        controllerStateURL: URL,
        cacheURL: URL? = nil,
        statusLineURL: URL? = nil,
        source: (any ClaudeLiveSource)? = nil,
        minimumProbeInterval: TimeInterval? = nil,
        circuitBreaker: ClaudeLiveCircuitBreaker = .shared,
        maxCacheAge: TimeInterval = 6 * 60 * 60,
        timeZone: TimeZone = .current,
        probeInterval: TimeInterval? = nil,
        probeWorkspaceURL: URL? = nil,
        accountMetadataURL: URL? = nil,
        usageHistory: ClaudeUsageHistory? = nil,
        adoptsSharedReadings: Bool = false
    ) {
        self.adoptsSharedReadings = adoptsSharedReadings
        self.id = id
        self.profile = profile
        self.accountMetadataURL = accountMetadataURL
        self.usageHistory = usageHistory
        self.controllerStateURL = controllerStateURL
        let resolvedCacheURL = cacheURL ?? profile?.cacheURL ?? QuotaPaths.defaultClaudeLiveCache
        self.cache = ClaudeLiveCache(fileURL: resolvedCacheURL)
        self.usesControllerFallback = profile?.usesControllerFallback ?? true
        let resolvedStatusLine = statusLineURL ?? profile?.statusLineURL
        if let resolvedStatusLine {
            self.statusLineSource = ClaudeStatusLineSource(
                fileURL: resolvedStatusLine,
                expectedProfile: profile?.key.rawValue ?? "primary"
            )
        } else {
            self.statusLineSource = nil
        }
        let probeSource = source ?? ClaudeCLIProbe(
            timeZone: timeZone,
            workspaceURL: probeWorkspaceURL ?? profile?.probeWorkspaceURL
                ?? QuotaPaths.defaultClaudeProbeWorkspace,
            configDirectory: profile?.environmentConfigDirectory
        )
        self.fixedProbeInterval = probeInterval
        self.fixedMinimumProbeInterval = minimumProbeInterval
        self.gate = ClaudeLiveProbeGate(
            source: probeSource,
            minimumInterval: minimumProbeInterval
                ?? probeInterval
                ?? ClaudeProbePolicy.configuredInterval()
        )
        self.circuitBreaker = circuitBreaker
        self.maxCacheAge = maxCacheAge
        self.controllerFallback = ClaudeAvailabilityProvider(fileURL: controllerStateURL)
    }

    public init(paths: QuotaPaths) {
        self.init(
            controllerStateURL: paths.availabilityState,
            cacheURL: paths.claudeLiveCache,
            probeWorkspaceURL: paths.claudeProbeWorkspace
        )
    }

    /// Makes the next `snapshot(now:)` skip the cooldown. A tripped circuit
    /// breaker still prevents any probe.
    public func requestProbeNow() {
        probeRequest.set(maximumAge: 0)
    }

    /// Makes the next `snapshot(now:)` probe if the last attempt is older than
    /// `age`. Used when the owner opens the panel. A failed read keeps its
    /// own retry interval.
    public func requestProbe(ifOlderThan age: TimeInterval) {
        probeRequest.set(maximumAge: age)
    }

    /// The source-precedence snapshot, decorated with the account metadata
    /// rows and recorded in the usage history when both are configured.
    public func snapshot(now: Date) async -> ProviderSnapshot {
        let base = await coreSnapshot(now: now)
        guard let profile else { return base }
        let metadata = accountMetadataURL.flatMap(ClaudeAccountMetadata.read(from:))
        let decorated = ClaudeAccountMetadata.decorate(base, metadata: metadata, profile: profile, now: now)
        usageHistory?.record(decorated, profileKey: profile.key.rawValue, metadata: metadata, now: now)
        return decorated
    }

    private func coreSnapshot(now: Date) async -> ProviderSnapshot {
        let requestedAge = probeRequest.consume()
        let controller: ClaudeControllerScope = usesControllerFallback
            ? ClaudeControllerScope.read(from: controllerStateURL, now: now)
            : ClaudeControllerScope(note: nil, badge: nil, status: nil)

        if let tripped = circuitBreaker.reason {
            let reason = "Live Claude /usage disabled for this process after a contract violation: \(tripped)."
            return await fallbackSnapshot(now: now, reason: reason, controller: controller)
        }

        let interval = probeInterval
        if adoptsSharedReadings, let shared = cache.load() {
            await gate.adopt(shared, now: now)
        }
        let history = await gate.history()
        let requested: Bool = {
            guard let requestedAge else { return false }
            guard requestedAge > 0 else { return true }
            guard let lastAttempt = history.lastAttemptAt, case .success = history.lastOutcome else { return false }
            return now.timeIntervalSince(lastAttempt) >= requestedAge
        }()
        let policyProbe = ClaudeProbePolicy.shouldProbe(
            now: now,
            lastAttemptAt: history.lastAttemptAt,
            lastSuccessAt: history.lastSuccessAt,
            lastOutcome: history.lastOutcome,
            lastReading: history.lastReading,
            forced: requested,
            interval: interval
        )
        // The policy's 5 s jitter grace must not defeat an explicit hard
        // cooldown supplied by the caller. Apply the floor only to the normal
        // cadence probe: manual force, failure retry and reset rollover keep
        // their documented semantics.
        let explicitFloorBlocks: Bool = {
            guard let floor = fixedMinimumProbeInterval,
                  let lastAttempt = history.lastAttemptAt else { return false }
            if requested { return false }
            if case .failure = history.lastOutcome { return false }
            if let success = history.lastSuccessAt, let reading = history.lastReading {
                let rolledOver = reading.windows.contains { window in
                    guard let reset = window.resetsAt else { return false }
                    return reset > success && reset <= now && lastAttempt < reset
                }
                if rolledOver { return false }
            }
            return now.timeIntervalSince(lastAttempt) < floor
        }()
        let force = policyProbe && !explicitFloorBlocks
        let outcome = await gate.outcome(
            now: now,
            force: force,
            // Match the policy's jitter grace so a 900 s timer tick is not
            // refused by a cooldown that starts a few milliseconds late.
            cooldown: fixedMinimumProbeInterval ?? max(0, interval - ClaudeProbePolicy.probeGrace)
        )
        let statusLine = statusLineSource?.load(now: now)
        let freshStatusLine = statusLine.flatMap {
            ClaudeStatusLineSource.isFresh($0, now: now) ? $0 : nil
        }

        switch outcome {
        case .success(let reading):
            try? cache.save(reading)
            if let freshStatusLine {
                return mergedSnapshot(
                    statusLine: freshStatusLine,
                    probe: reading,
                    now: now,
                    controller: controller
                )
            }
            return liveSnapshot(reading, controller: controller)

        case .violation(let reason):
            circuitBreaker.trip(reason)
            let message = "Live Claude /usage contract violation: \(reason). Live polling is disabled until restart."
            if let freshStatusLine {
                return statusLineSnapshot(
                    freshStatusLine,
                    now: now,
                    probeFailure: message,
                    controller: controller
                )
            }
            return await fallbackSnapshot(now: now, reason: message, controller: controller)

        case .failure(let reason):
            let message = "Live Claude /usage unavailable: \(reason)"
            if let freshStatusLine {
                return statusLineSnapshot(
                    freshStatusLine,
                    now: now,
                    probeFailure: message,
                    controller: controller
                )
            }
            return await fallbackSnapshot(now: now, reason: message, controller: controller)
        }
    }

    // MARK: Snapshot builders

    private func liveSnapshot(
        _ reading: ClaudeLiveReading,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        let windows = reading.windows.map { map($0, capturedAt: reading.capturedAt, now: reading.capturedAt) }
        var details = baseDetails(for: reading)
        details.append(
            DetailRow(
                id: "claude.observed",
                label: "Observed",
                value: Self.clock(reading.capturedAt)
            )
        )
        details.append(contentsOf: resetTimeDetails(windows))
        if let note = controller.note {
            details.append(
                DetailRow(id: "claude.controller", label: "OpenCode controller", value: note)
            )
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: .ok,
            windows: windows,
            observedAt: reading.capturedAt,
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            provenance: .live,
            sourceSummary: "Claude Code local /usage · zero inference",
            details: details,
            loginExpiresAt: reading.credentialExpiresAt
        )
    }

    private func cachedSnapshot(
        _ reading: ClaudeLiveReading,
        now: Date,
        reason: String,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        let windows = reading.windows.map { map($0, capturedAt: reading.capturedAt, now: now) }
        let age = QuotaFormat.age(since: reading.capturedAt, now: now)
        var details = baseDetails(for: reading)
        details.append(
            DetailRow(id: "claude.cache-age", label: "Cached live age", value: age)
        )
        details.append(contentsOf: resetTimeDetails(windows))
        details.insert(
            DetailRow(
                id: "claude.live-fallback",
                label: "Live /usage",
                value: reason,
                emphasis: true
            ),
            at: 0
        )
        if let note = controller.note {
            details.append(
                DetailRow(id: "claude.controller", label: "OpenCode controller", value: note)
            )
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: .stale,
            statusText: "Cached live reading · observed \(age)",
            windows: windows,
            observedAt: reading.capturedAt,
            note: "Last successful live Claude /usage cached locally; not current.",
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            diagnostic: reason,
            provenance: .cached,
            sourceSummary: "Claude Code local /usage · cached",
            details: details,
            loginExpiresAt: reading.credentialExpiresAt
        )
    }

    private func fallbackSnapshot(
        now: Date,
        reason: String,
        controller: ClaudeControllerScope
    ) async -> ProviderSnapshot {
        let statusLine = statusLineSource?.load(now: now)

        if let cached = cache.load() {
            let age = now.timeIntervalSince(cached.capturedAt)
            if age <= maxCacheAge {
                return cachedSnapshot(
                    cached,
                    now: now,
                    reason: reason + "; showing cached live reading.",
                    controller: controller
                )
            }
            let hours = Int((maxCacheAge / 3600).rounded())
            let staleReason = reason
                + " Cached live reading is older than \(hours) h (\(QuotaFormat.age(since: cached.capturedAt, now: now)))."
            // The status line may be newer than an old /usage cache. Show the
            // newer of the two rather than an arbitrarily older source.
            if let statusLine, statusLine.writtenAt > cached.capturedAt {
                return staleStatusLineSnapshot(
                    statusLine,
                    now: now,
                    reason: staleReason,
                    controller: controller
                )
            }
            if !usesControllerFallback {
                return accountOnlySnapshot(
                    now: now,
                    reason: staleReason,
                    statusLine: statusLine,
                    controller: controller
                )
            }
            return await controllerSnapshot(
                now: now,
                reason: staleReason + "; showing controller telemetry.",
                controller: controller
            )
        }

        if let statusLine {
            return staleStatusLineSnapshot(
                statusLine,
                now: now,
                reason: reason,
                controller: controller
            )
        }

        if !usesControllerFallback {
            return accountOnlySnapshot(
                now: now,
                reason: reason,
                statusLine: nil,
                controller: controller
            )
        }
        return await controllerSnapshot(
            now: now,
            reason: reason + "; showing controller telemetry.",
            controller: controller
        )
    }

    /// Last-resort snapshot when a profile has no live reading, no cache, no
    /// status line and no controller telemetry. Never invents a quota value.
    private func accountOnlySnapshot(
        now: Date,
        reason: String,
        statusLine: ClaudeStatusLineReading?,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        let lower = reason.lowercased()
        let wantsSignIn = lower.contains("authentication")
            || lower.contains("not logged in")
            || lower.contains("sign in")
            || lower.contains("login")
        var details = profile?.accountDetails ?? []
        details.insert(
            DetailRow(
                id: "claude.live-fallback",
                label: "Live /usage",
                value: reason,
                emphasis: true
            ),
            at: 0
        )
        if let statusLine {
            details.append(
                DetailRow(
                    id: "claude.observed",
                    label: "Status line age",
                    value: QuotaFormat.age(since: statusLine.writtenAt, now: now)
                )
            )
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: wantsSignIn ? .authRequired : .unavailable,
            statusText: wantsSignIn ? "Sign in required" : "No usage data",
            note: wantsSignIn
                ? "This profile has no usage reading. Launch it and sign in if needed."
                : "No live, cached or status-line usage reading for this profile.",
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            diagnostic: reason,
            provenance: .none,
            sourceSummary: "Claude Code local reads · no data",
            details: details
        )
    }

    private func controllerSnapshot(
        now: Date,
        reason: String,
        controller: ClaudeControllerScope
    ) async -> ProviderSnapshot {
        let controllerSnapshot = await controllerFallback.snapshot(now: now)
        var details = controllerSnapshot.details
        details.insert(
            DetailRow(
                id: "claude.live-fallback",
                label: "Live /usage",
                value: reason,
                emphasis: true
            ),
            at: 0
        )
        if let note = controllerSnapshot.controllerNote {
            details.append(
                DetailRow(id: "claude.controller", label: "OpenCode controller", value: note)
            )
        }
        details.append(contentsOf: resetTimeDetails(controllerSnapshot.windows))
        details.append(contentsOf: profile?.accountDetails ?? [])
        return ProviderSnapshot(
            id: controllerSnapshot.id,
            title: controllerSnapshot.title,
            subtitle: accountSubtitle ?? controllerSnapshot.subtitle,
            health: controllerSnapshot.health,
            statusText: controllerSnapshot.statusText,
            windows: controllerSnapshot.windows,
            money: controllerSnapshot.money,
            observedAt: controllerSnapshot.observedAt,
            note: controllerSnapshot.note,
            controllerNote: controllerSnapshot.controllerNote,
            controllerBadge: controllerSnapshot.controllerBadge,
            diagnostic: controllerSnapshot.diagnostic,
            provenance: .controllerTelemetry,
            sourceSummary: "OpenCode controller telemetry · Controller only",
            details: details
        )
    }

    private var accountSubtitle: String? {
        guard let profile else { return nil }
        if let price = profile.listPriceUSDPerMonth {
            return "\(profile.planLabel) · $\(price)/mo"
        }
        return profile.planLabel
    }

    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func resetTimeDetails(_ windows: [QuotaWindow]) -> [DetailRow] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return windows.compactMap { window in
            guard let reset = window.resetsAt else { return nil }
            return DetailRow(
                id: "claude.reset-time.\(window.id)",
                label: "Reset · \(window.label)",
                value: formatter.string(from: reset)
            )
        }
    }

    private func baseDetails(for reading: ClaudeLiveReading) -> [DetailRow] {
        var details: [DetailRow] = [
            DetailRow(
                id: "claude.source",
                label: "Source",
                value: "Claude Code local /usage (zero inference)"
            ),
        ]
        for window in reading.windows {
            if let resetText = window.resetText, window.resetsAt == nil {
                details.append(
                    DetailRow(
                        id: "claude.reset.\(window.id)",
                        label: "Reset text · \(window.label)",
                        value: resetText
                    )
                )
            }
        }
        if let expiry = reading.credentialExpiresAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            details.append(
                DetailRow(
                    id: "claude.credential-expiry",
                    label: "Login expires",
                    value: formatter.string(from: expiry)
                )
            )
        }
        details.append(contentsOf: profile?.accountDetails ?? [])
        return details
    }

    private func accountDetails(_ reading: ClaudeStatusLineReading) -> [DetailRow] {
        var details: [DetailRow] = [
            DetailRow(
                id: "claude.source",
                label: "Source",
                value: "Claude Code status line (official, passive)"
            ),
        ]
        if let model = reading.modelName {
            details.append(DetailRow(id: "claude.model", label: "Session model", value: model))
        }
        if let version = reading.claudeVersion {
            details.append(DetailRow(id: "claude.version", label: "Claude Code", value: version))
        }
        details.append(contentsOf: profile?.accountDetails ?? [])
        return details
    }

    /// Status-line data is the freshest passive reading; the scheduled /usage
    /// probe still supplies any model-scoped weekly limits it reports. Only
    /// windows from a recent probe are appended, and reset-passed windows are
    /// cleared by `map` rather than shown as current.
    private func mergedSnapshot(
        statusLine: ClaudeStatusLineReading,
        probe: ClaudeLiveReading,
        now: Date,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        // Use the newer of the two sources for a window both report, so a
        // status line re-stamped by an idle session cannot mask a fresher probe.
        let statusIsNewer = statusLine.writtenAt >= probe.capturedAt
        let baseReading: [ClaudeLiveWindow] = statusIsNewer ? statusLine.windows() : probe.windows
        let baseCapturedAt = statusIsNewer ? statusLine.writtenAt : probe.capturedAt
        let otherReading: [ClaudeLiveWindow] = statusIsNewer ? probe.windows : statusLine.windows()
        let otherCapturedAt = statusIsNewer ? probe.capturedAt : statusLine.writtenAt
        var windows = baseReading.map { map($0, capturedAt: baseCapturedAt, now: now) }
        let baseIDs = Set(windows.map(\.id))
        var appendedFromOther = false
        if now.timeIntervalSince(otherCapturedAt) <= maxCacheAge {
            for window in otherReading where !baseIDs.contains(window.id) {
                windows.append(map(window, capturedAt: otherCapturedAt, now: now))
                appendedFromOther = true
            }
        }
        let usedProbe = statusIsNewer ? appendedFromOther : !baseReading.isEmpty
        var details = accountDetails(statusLine)
        details.append(contentsOf: resetTimeDetails(windows))
        details.insert(
            DetailRow(
                id: "claude.observed",
                label: "Status line age",
                value: QuotaFormat.age(since: statusLine.writtenAt, now: now)
            ),
            at: 0
        )
        if usedProbe {
            details.append(
                DetailRow(
                    id: "claude.probe",
                    label: "Model limits",
                    value: "From local /usage, observed \(QuotaFormat.age(since: probe.capturedAt, now: now))"
                )
            )
        }
        if let note = controller.note {
            details.append(DetailRow(id: "claude.controller", label: "OpenCode controller", value: note))
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: .ok,
            windows: windows,
            observedAt: max(statusLine.writtenAt, probe.capturedAt),
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            provenance: .live,
            sourceSummary: usedProbe
                ? "Claude Code status line + local /usage"
                : "Claude Code status line · passive",
            details: details,
            loginExpiresAt: probe.credentialExpiresAt
        )
    }

    private func statusLineSnapshot(
        _ reading: ClaudeStatusLineReading,
        now: Date,
        probeFailure: String? = nil,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        let windows = reading.windows().map {
            map($0, capturedAt: reading.writtenAt, now: now)
        }
        let age = QuotaFormat.age(since: reading.writtenAt, now: now)
        var details = accountDetails(reading)
        details.append(contentsOf: resetTimeDetails(windows))
        details.insert(
            DetailRow(id: "claude.observed", label: "Status line age", value: age),
            at: 0
        )
        if let probeFailure {
            details.insert(
                DetailRow(
                    id: "claude.live-fallback",
                    label: "Live /usage",
                    value: probeFailure,
                    emphasis: true
                ),
                at: 0
            )
        }
        if let note = controller.note {
            details.append(DetailRow(id: "claude.controller", label: "OpenCode controller", value: note))
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: .ok,
            statusText: nil,
            windows: windows,
            observedAt: reading.writtenAt,
            note: probeFailure.map { "Status line is authoritative for the windows it reports; \($0)" },
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            provenance: .live,
            sourceSummary: "Claude Code status line · passive",
            details: details
        )
    }

    private func staleStatusLineSnapshot(
        _ reading: ClaudeStatusLineReading,
        now: Date,
        reason: String,
        controller: ClaudeControllerScope
    ) -> ProviderSnapshot {
        let windows = reading.windows().map {
            map($0, capturedAt: reading.writtenAt, now: now)
        }
        let age = QuotaFormat.age(since: reading.writtenAt, now: now)
        var details = accountDetails(reading)
        details.insert(
            DetailRow(
                id: "claude.live-fallback",
                label: "Live /usage",
                value: reason,
                emphasis: true
            ),
            at: 0
        )
        details.append(DetailRow(id: "claude.observed", label: "Status line age", value: age))
        details.append(contentsOf: resetTimeDetails(windows))
        if let note = controller.note {
            details.append(DetailRow(id: "claude.controller", label: "OpenCode controller", value: note))
        }
        return ProviderSnapshot(
            id: id,
            subtitle: accountSubtitle,
            health: .stale,
            statusText: "Stale status line · observed \(age)",
            windows: windows,
            observedAt: reading.writtenAt,
            note: "Last status-line reading only; not current.",
            controllerNote: controller.note,
            controllerBadge: controller.badge,
            diagnostic: reason,
            provenance: .cached,
            sourceSummary: "Claude Code status line · stale",
            details: details
        )
    }

    private func map(
        _ window: ClaudeLiveWindow,
        capturedAt: Date,
        now: Date
    ) -> QuotaWindow {
        var remaining = window.remainingFraction
        var availability = window.availability
        if availability != .inactive,
           let reset = window.resetsAt,
           reset <= now {
            remaining = nil
            availability = .unknown
        }
        let duration: TimeInterval?
        switch window.kind {
        case .fiveHour: duration = 5 * 60 * 60
        case .weekly: duration = 7 * 24 * 60 * 60
        default: duration = nil
        }
        return QuotaWindow(
            id: window.id,
            label: window.label,
            kind: window.kind,
            remainingFraction: remaining,
            resetsAt: window.resetsAt,
            windowDuration: duration,
            observedAt: capturedAt,
            availability: availability,
            groupLabel: window.groupLabel
        )
    }
}
