import Foundation

// MARK: - Antigravity (OpenCode controller telemetry)

/// Thread-safe, one-shot manual-refresh request shared by copies of a
/// provider struct (the struct itself is copied freely; this reference is not).
private final class AntigravityRefreshRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false

    func set() {
        lock.lock()
        pending = true
        lock.unlock()
    }

    func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = pending
        pending = false
        return value
    }
}

/// Shared holder that makes a manual refresh perform exactly one uncached read
/// of the state file, even though both pool providers ask for it. The lock is
/// held across the small read so a concurrent second caller waits and reuses
/// the result instead of reading again.
final class AntigravityForcedRootReader: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: FileStampCache.ParsedRoot?

    /// Drop the previous forced read; the next request reads the file fresh.
    func invalidate() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    func root(for url: URL) throws -> FileStampCache.ParsedRoot {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let parsed = try AntigravityPoolProvider.readRootDirectly(from: url)
        cached = parsed
        return parsed
    }
}

/// Poll health derived from the OpenCode plugin's `events.jsonl` tail. Values
/// are only populated when they are actually present in the log; nothing is
/// invented.
private struct AntigravityPollDiagnostics {
    var lastPollAttemptAt: Date?
    var lastPollError: String?
    var lastPollFailed = false
    /// Best-known start of the current failure streak (last successful write).
    var failingSince: Date?
}

/// One Antigravity model pool (`ag-gemini` or `ag-claude`).
///
/// `buckets[].remaining` is already a **remaining** fraction (unlike Claude),
/// and `resetAt` is epoch milliseconds.
public struct AntigravityPoolProvider: QuotaProvider {
    public let id: ProviderID
    public let poolKey: String
    public let defaultSubtitle: String
    public let fileURL: URL
    public let freshness: TimeInterval

    /// Change-driven reader shared with every other provider by default. It is
    /// injectable so tests can prove the forced path bypasses it.
    private let cache: FileStampCache
    /// One-shot "read now" flag. A manual refresh sets it; the next snapshot
    /// consumes it exactly once.
    private let refreshRequest = AntigravityRefreshRequest()
    /// Shared forced-read holder; both pools point at the same instance in the
    /// production aggregator so a manual refresh reads the file only once.
    private let forcedRootReader: AntigravityForcedRootReader?

    public init(
        id: ProviderID,
        poolKey: String,
        defaultSubtitle: String,
        fileURL: URL,
        freshness: TimeInterval = 30 * 60,
        cache: FileStampCache = .shared
    ) {
        self.init(
            id: id,
            poolKey: poolKey,
            defaultSubtitle: defaultSubtitle,
            fileURL: fileURL,
            freshness: freshness,
            cache: cache,
            forcedRootReader: nil
        )
    }

    /// Internal initializer used by `QuotaAggregator` to share one forced read
    /// between the two pool providers.
    init(
        id: ProviderID,
        poolKey: String,
        defaultSubtitle: String,
        fileURL: URL,
        freshness: TimeInterval,
        cache: FileStampCache,
        forcedRootReader: AntigravityForcedRootReader?
    ) {
        self.id = id
        self.poolKey = poolKey
        self.defaultSubtitle = defaultSubtitle
        self.fileURL = fileURL
        self.freshness = freshness
        self.cache = cache
        self.forcedRootReader = forcedRootReader
    }

    /// Ask the next `snapshot(now:)` to bypass the stamp cache and re-read the
    /// state file immediately. Read-only: no telemetry file is ever written.
    public func requestRefreshNow() {
        forcedRootReader?.invalidate()
        refreshRequest.set()
    }

    public func snapshot(now: Date) async -> ProviderSnapshot {
        // Consume before any early return so a missing/unreadable file cannot
        // leave a stale force flag armed for a later timer refresh.
        let forced = refreshRequest.consume()

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ProviderSnapshot(
                id: id,
                subtitle: defaultSubtitle,
                health: .unavailable,
                statusText: "No Antigravity telemetry",
                diagnostic: QuotaReadError.missingFile(fileURL.path).errorDescription
            )
        }

        let parsed: FileStampCache.ParsedRoot
        do {
            if forced {
                if let forcedRootReader {
                    parsed = try forcedRootReader.root(for: fileURL)
                } else {
                    parsed = try Self.readRootDirectly(from: fileURL)
                }
            } else {
                parsed = try await cache.jsonRoot(for: fileURL)
            }
        } catch {
            return ProviderSnapshot(
                id: id,
                subtitle: defaultSubtitle,
                health: .unavailable,
                statusText: "Antigravity telemetry unreadable",
                diagnostic: "Could not read \(fileURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        guard let root = parsed.object else {
            return ProviderSnapshot(
                id: id,
                subtitle: defaultSubtitle,
                health: .unavailable,
                statusText: "Antigravity telemetry unreadable",
                diagnostic: "State file is not a JSON object."
            )
        }

        guard let pools = JSONCoerce.dictionary(root["pools"]) else {
            return ProviderSnapshot(
                id: id,
                subtitle: defaultSubtitle,
                health: .unavailable,
                statusText: "No Antigravity pools",
                diagnostic: "State file has no `pools` object."
            )
        }

        guard let pool = JSONCoerce.dictionary(pools[poolKey]) else {
            return ProviderSnapshot(
                id: id,
                subtitle: defaultSubtitle,
                health: .unavailable,
                statusText: "Pool \(poolKey) not reported",
                diagnostic: "Antigravity state does not contain pools[\"\(poolKey)\"]."
            )
        }

        let observedAt = JSONCoerce.dateFromMilliseconds(pool["observedAt"])
        let stale: Bool
        if let observedAt {
            stale = now.timeIntervalSince(observedAt) > freshness
        } else {
            stale = true
        }

        // Account-level freshness is shared by both pools so their detail rows
        // and diagnostic text can be deduplicated by id in the UI.
        let accountObservedAt = Self.accountObservationDate(root: root) ?? observedAt
        let accountStale: Bool
        if let accountObservedAt {
            accountStale = now.timeIntervalSince(accountObservedAt) > freshness
        } else {
            accountStale = true
        }

        let subtitle = JSONCoerce.string(pool["group"]) ?? defaultSubtitle
        var expiredWindow = false
        var windows: [QuotaWindow] = []

        for bucket in JSONCoerce.array(pool["buckets"]) ?? [] {
            guard let bucket = JSONCoerce.dictionary(bucket) else { continue }
            let rawWindow = JSONCoerce.string(bucket["window"]) ?? ""
            let kind: QuotaWindow.Kind
            let label: String
            let duration: TimeInterval
            switch rawWindow.lowercased() {
            case "5h", "fivehour", "five_hour":
                kind = .fiveHour
                label = "5-hour"
                duration = 5 * 60 * 60
            case "weekly", "7d", "week":
                kind = .weekly
                label = "Weekly"
                duration = 7 * 24 * 60 * 60
            default:
                kind = .other
                label = rawWindow.isEmpty ? "Window" : rawWindow
                duration = 0
            }

            // Only measured buckets are surfaced; never invent a fraction.
            guard let raw = JSONCoerce.double(bucket["remaining"]),
                  raw >= 0, raw <= 1 else { continue }

            let resetAt = JSONCoerce.dateFromMilliseconds(bucket["resetAt"])
            var remaining: Double? = raw
            if stale, let resetAt, resetAt <= now {
                remaining = nil
                expiredWindow = true
            }

            windows.append(
                QuotaWindow(
                    id: "\(poolKey).\(rawWindow.isEmpty ? "other" : rawWindow)",
                    label: label,
                    kind: kind,
                    remainingFraction: remaining,
                    resetsAt: resetAt,
                    windowDuration: duration > 0 ? duration : nil,
                    observedAt: observedAt
                )
            )
        }

        // Read the plugin log tail on a forced (manual) refresh, and also while
        // the account is stale so a timer refresh keeps explaining an ongoing
        // failure instead of dropping the diagnostic the manual read found.
        let poll: AntigravityPollDiagnostics
        if forced || accountStale {
            poll = Self.readPollDiagnostics(
                eventsURL: fileURL.deletingLastPathComponent()
                    .appendingPathComponent("events.jsonl", isDirectory: false),
                statePolledAt: JSONCoerce.dateFromMilliseconds(root["polledAt"])
            )
        } else {
            poll = AntigravityPollDiagnostics()
        }

        var diagnostic: String?
        if accountStale, let error = poll.lastPollError {
            let since = poll.failingSince ?? poll.lastPollAttemptAt
            let stamp = since.map(Self.timeOfDay) ?? "recently"
            diagnostic = "OpenCode Antigravity poller failing since \(stamp) — \(error)"
        } else if !windows.contains(where: { $0.remainingFraction != nil }) {
            diagnostic = "No bucket reported a usable remaining fraction."
        }

        let measured = windows.contains { $0.remainingFraction != nil }
        let health: ProviderHealth
        let statusText: String?
        if stale {
            health = .stale
            statusText = expiredWindow
                ? "Window reset passed · awaiting fresh usage"
                : "Stale · observed \(QuotaFormat.age(since: observedAt, now: now))"
        } else if measured {
            health = .ok
            statusText = nil
        } else {
            health = .unavailable
            statusText = "No measured rate-limit buckets"
        }

        return ProviderSnapshot(
            id: id,
            subtitle: subtitle,
            health: health,
            statusText: statusText,
            windows: windows,
            observedAt: observedAt,
            diagnostic: diagnostic,
            provenance: .controllerTelemetry,
            sourceSummary: "Antigravity /usage via OpenCode plugin",
            details: detailRows(from: root, poll: poll)
        )
    }

    // MARK: - Forced read

    /// Direct, uncached read used only by a manual refresh. Never writes.
    fileprivate static func readRootDirectly(from url: URL) throws -> FileStampCache.ParsedRoot {
        let data = try Data(contentsOf: url)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return FileStampCache.ParsedRoot(object: object)
    }

    // MARK: - Poll log tail

    /// Parses only the last ~32 KB of `events.jsonl`. A missing or malformed log
    /// degrades silently to "no poll information".
    private static func readPollDiagnostics(
        eventsURL: URL,
        statePolledAt: Date?
    ) -> AntigravityPollDiagnostics {
        var lastErrorDate: Date?
        var lastErrorMessage: String?
        var lastSkippedDate: Date?
        var earliestErrorDate: Date?

        // A missing or unreadable log is not fatal: `state.polledAt` still
        // tells us when the last successful write happened.
        if let handle = try? FileHandle(forReadingFrom: eventsURL) {
            defer { try? handle.close() }

            let end = (try? handle.seekToEnd()) ?? 0
            let tailBytes: UInt64 = 32 * 1024
            let start = end > tailBytes ? end - tailBytes : 0

            if (try? handle.seek(toOffset: start)) != nil,
               let data = try? handle.readToEnd() {
                let text = String(decoding: data, as: UTF8.self)
                for rawLine in text.split(separator: "\n") {
                    // The first line of a mid-file tail is usually partial;
                    // skipping anything that is not a complete JSON object is
                    // the safe default.
                    guard rawLine.first == "{",
                          let object = (try? JSONSerialization.jsonObject(
                              with: Data(rawLine.utf8)
                          )) as? [String: Any] else {
                        continue
                    }

                    let event = JSONCoerce.string(object["ev"])
                        ?? JSONCoerce.string(object["event"])
                        ?? JSONCoerce.string(object["type"])
                        ?? ""
                    let date = eventDate(object)

                    switch event {
                    case "poll_error":
                        let raw = JSONCoerce.string(object["e"])
                            ?? JSONCoerce.string(object["error"])
                            ?? JSONCoerce.string(object["message"])
                            ?? JSONCoerce.string(object["why"])
                        guard let raw else { continue }
                        if let date {
                            if lastErrorDate == nil || date > lastErrorDate! {
                                lastErrorDate = date
                                lastErrorMessage = raw
                            }
                            if earliestErrorDate == nil || date < earliestErrorDate! {
                                earliestErrorDate = date
                            }
                        } else if lastErrorMessage == nil {
                            lastErrorMessage = raw
                        }
                    case "poll_skipped":
                        if let date, lastSkippedDate == nil || date > lastSkippedDate! {
                            lastSkippedDate = date
                        }
                    default:
                        break
                    }
                }
            }
        }

        let attempts = [lastErrorDate, lastSkippedDate, statePolledAt].compactMap { $0 }
        guard let lastAttempt = attempts.max() else {
            return AntigravityPollDiagnostics()
        }
        let failed = lastErrorDate != nil && lastAttempt == lastErrorDate
        let message = failed ? lastErrorMessage.map(sanitizePollMessage) : nil

        return AntigravityPollDiagnostics(
            lastPollAttemptAt: lastAttempt,
            lastPollError: message,
            lastPollFailed: failed,
            failingSince: statePolledAt ?? earliestErrorDate ?? lastErrorDate
        )
    }

    private static func eventDate(_ object: [String: Any]) -> Date? {
        for key in ["ts", "at", "time", "timestamp"] {
            if let value = object[key], let date = parseTimestamp(value) {
                return date
            }
        }
        return nil
    }

    private static func parseTimestamp(_ value: Any) -> Date? {
        if let number = JSONCoerce.double(value) {
            return dateFromEpoch(number)
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Double(trimmed) {
                return dateFromEpoch(number)
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: trimmed) {
                return date
            }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: trimmed)
        }
        return nil
    }

    private static func dateFromEpoch(_ value: Double) -> Date? {
        // Epoch seconds are ~1e9; milliseconds are ~1e12.
        guard value > 0 else { return nil }
        let seconds = value > 100_000_000_000 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }

    /// The plugin error can embed a long Google sign-in URL. Strip any URL and
    /// bound the text so no credential-bearing link reaches the UI.
    private static func sanitizePollMessage(_ message: String) -> String {
        var text = message.replacingOccurrences(
            of: "https?://\\S+",
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: "  ", with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 220 {
            text = String(text.prefix(219)) + "…"
        }
        return text
    }

    // MARK: - Detail rows

    /// Account-level rows shared by both pools. Their ids and values are stable
    /// so the combined UI can deduplicate them.
    private func detailRows(
        from root: [String: Any],
        poll: AntigravityPollDiagnostics
    ) -> [DetailRow] {
        var rows: [DetailRow] = []

        let credits = JSONCoerce.dictionary(root["credits"])
        let remaining = credits.flatMap { JSONCoerce.string($0["remaining"]) }
        let creditValue: String
        if let remaining {
            creditValue = (remaining == "0" || remaining == "0.0")
                ? "0 (none in use)"
                : remaining
        } else {
            creditValue = "Not reported"
        }
        rows.append(
            DetailRow(
                id: "antigravity.credits.purchased",
                label: "Purchased credits",
                value: creditValue
            )
        )
        rows.append(
            DetailRow(
                id: "antigravity.credits.caption",
                label: "",
                value: "Separate from the included subscription allowance"
            )
        )
        rows.append(
            DetailRow(
                id: "antigravity.included-allowance",
                label: "Included allowance",
                value: "Shown in the pool rows"
            )
        )
        rows.append(
            DetailRow(
                id: "antigravity.consumer-gemini",
                label: "Consumer Gemini app allowance",
                value: "Not monitored — no supported local interface."
            )
        )
        if let attempt = poll.lastPollAttemptAt {
            let value = Self.timeOfDay(attempt) + (poll.lastPollFailed ? " (failed)" : "")
            rows.append(
                DetailRow(
                    id: "antigravity.last-poll",
                    label: "Last provider poll",
                    value: value
                )
            )
        }
        return rows
    }

    /// Account-level observation time: the plugin's last successful write,
    /// falling back to the earliest pool observation. Shared by both pools.
    private static func accountObservationDate(root: [String: Any]) -> Date? {
        if let polledAt = JSONCoerce.dateFromMilliseconds(root["polledAt"]) {
            return polledAt
        }
        guard let pools = JSONCoerce.dictionary(root["pools"]) else { return nil }
        var dates: [Date] = []
        for value in pools.values {
            guard let pool = JSONCoerce.dictionary(value) else { continue }
            if let date = JSONCoerce.dateFromMilliseconds(pool["observedAt"]) {
                dates.append(date)
            }
        }
        return dates.min()
    }

    private static func timeOfDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
