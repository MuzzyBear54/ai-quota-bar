import Foundation

// MARK: - Samples

/// One past reading of one quota window.
public struct UsageSample: Equatable, Sendable {
    public let at: Date
    public let remaining: Double
    public let resetsAt: Date?

    public init(at: Date, remaining: Double, resetsAt: Date?) {
        self.at = at
        self.remaining = min(1, max(0, remaining))
        self.resetsAt = resetsAt
    }
}

// MARK: - Pace

/// Where a window is heading. Every field is `nil` when the readings do not
/// support it; nothing is guessed from a single point.
public struct WindowPace: Equatable, Sendable {
    public let startsAt: Date?
    /// What would be left now if the allowance were used evenly.
    public let evenRemaining: Double?
    /// Share of the allowance used per hour, from recent readings.
    public let usedPerHour: Double?
    /// When the allowance ends at that rate, only if that is before the reset.
    public let emptyAt: Date?
    /// What is left at the reset at that rate.
    public let remainingAtReset: Double?

    public static let unknown = WindowPace(
        startsAt: nil, evenRemaining: nil, usedPerHour: nil, emptyAt: nil, remainingAtReset: nil
    )
}

/// Pure pace arithmetic. The look-back and the minimum trend length follow
/// Baton's rules (75 min for a 5-hour window, 30 h for a week), so that both
/// apps say the same about the same account.
public enum UsagePace {
    /// Two readings belong to the same window when their resets agree. Sources
    /// round differently, by minutes; two windows are hours apart.
    static let sameWindow: TimeInterval = 15 * 60

    /// A window that no message has started yet. Claude says so. OpenAI instead
    /// reports 100 % with a reset one full window after the reading, and
    /// Antigravity sometimes 100 % without a reset.
    public static func isUnstarted(_ window: QuotaWindow) -> Bool {
        if window.availability == .inactive { return true }
        guard let remaining = window.remainingFraction, remaining >= 0.9999 else { return false }
        if window.kind == .fiveHour, window.resetsAt == nil { return true }
        guard let duration = window.windowDuration,
              let reset = window.resetsAt,
              let observed = window.observedAt else { return false }
        return reset.timeIntervalSince(observed) >= duration - 90
    }

    /// What an even use of the allowance would have left at `now`.
    public static func evenRemaining(_ window: QuotaWindow, now: Date) -> Double? {
        guard !isUnstarted(window), window.remainingFraction != nil,
              let duration = window.windowDuration, duration > 0,
              let reset = window.resetsAt, reset > now else { return nil }
        return min(1, max(0, reset.timeIntervalSince(now) / duration))
    }

    /// The readings of the current run of this window, oldest first, ending
    /// with the window's own reading. A reset in between starts a new run.
    public static func currentRun(_ window: QuotaWindow, samples: [UsageSample]) -> [UsageSample] {
        runSinceRefill(window, samples: samples).samples
    }

    /// The run for a chart. A window begins full, so its start is the first
    /// point, unless the provider refilled it in between.
    public static func course(_ window: QuotaWindow, samples: [UsageSample]) -> [UsageSample] {
        var (run, refilled) = runSinceRefill(window, samples: samples)
        if !refilled, let first = run.first, let reset = window.resetsAt, let duration = window.windowDuration,
           first.at > reset.addingTimeInterval(-duration) {
            run.insert(UsageSample(at: reset.addingTimeInterval(-duration), remaining: 1, resetsAt: reset), at: 0)
        }
        return run
    }

    private static func runSinceRefill(
        _ window: QuotaWindow,
        samples: [UsageSample]
    ) -> (samples: [UsageSample], refilled: Bool) {
        guard !isUnstarted(window), let reset = window.resetsAt else { return ([], false) }
        var run = samples
            .filter { sample in
                guard let other = sample.resetsAt else { return false }
                return abs(other.timeIntervalSince(reset)) < sameWindow
            }
            .sorted { $0.at < $1.at }
        if let remaining = window.remainingFraction, let observed = window.observedAt {
            run.removeAll { $0.at >= observed }
            run.append(UsageSample(at: observed, remaining: remaining, resetsAt: reset))
        }
        for index in run.indices.dropFirst().reversed()
        where run[index].remaining > run[index - 1].remaining + 0.015 {
            return (Array(run[index...]), true)
        }
        return (run, false)
    }

    public static func pace(_ window: QuotaWindow, samples: [UsageSample], now: Date) -> WindowPace {
        guard let duration = window.windowDuration, duration > 0,
              let reset = window.resetsAt, reset > now,
              let remaining = window.remainingFraction,
              !isUnstarted(window) else { return .unknown }
        let start = reset.addingTimeInterval(-duration)
        let even = evenRemaining(window, now: now)
        let isShort = duration <= 6 * 3600
        let lookBack: TimeInterval = isShort ? duration / 4 : min(30 * 3600, duration / 4)
        let minimumTrend: TimeInterval = isShort ? 9 * 60 : 2 * 3600

        let run = course(window, samples: samples)
        guard let last = run.last else {
            return WindowPace(startsAt: start, evenRemaining: even, usedPerHour: nil, emptyAt: nil, remainingAtReset: nil)
        }
        let recent = run.filter { $0.at >= last.at.addingTimeInterval(-lookBack) }
        guard let first = recent.first, last.at.timeIntervalSince(first.at) >= minimumTrend else {
            return WindowPace(startsAt: start, evenRemaining: even, usedPerHour: nil, emptyAt: nil, remainingAtReset: nil)
        }
        let hours = last.at.timeIntervalSince(first.at) / 3600
        let used = first.remaining - last.remaining
        // Readings are mostly whole percents; less than one is no trend.
        let rate = used < 0.0099 ? 0 : used / hours
        let hoursLeft = reset.timeIntervalSince(last.at) / 3600
        let atReset = max(0, remaining - rate * hoursLeft)
        var emptyAt: Date?
        if rate > 0, remaining > 0.0001 {
            let end = last.at.addingTimeInterval(remaining / rate * 3600)
            // Ending just before the reset is not worth a warning.
            if end < reset.addingTimeInterval(-duration * 0.03) { emptyAt = max(end, now) }
        }
        return WindowPace(
            startsAt: start,
            evenRemaining: even,
            usedPerHour: rate,
            emptyAt: emptyAt,
            remainingAtReset: atReset
        )
    }
}

// MARK: - Reading the recorded history

/// Past readings per provider, from the app's own history files: the Claude
/// history (`history/claude-<profile>.jsonl`) and, for the other providers,
/// `trends/<provider>.jsonl`. Both have the same line format. Read-only.
public final class UsageTrends: @unchecked Sendable {
    public typealias Windows = [String: [UsageSample]]

    private struct Stamp: Equatable { let size: Int; let modified: Date }
    private let claudeDirectory: URL
    private let directory: URL
    private let lock = NSLock()
    private var cache: [ProviderID: (stamp: Stamp, windows: Windows)] = [:]
    static let tailBytes: UInt64 = 1_500_000
    static let keep: TimeInterval = 8 * 86_400

    public init(claudeDirectory: URL, directory: URL) {
        self.claudeDirectory = claudeDirectory
        self.directory = directory
    }

    public convenience init(paths: QuotaPaths) {
        self.init(claudeDirectory: paths.claudeHistoryDirectory, directory: paths.trendsDirectory)
    }

    func fileURL(for id: ProviderID, rotated: Bool = false) -> URL {
        let suffix = rotated ? ".1.jsonl" : ".jsonl"
        switch id {
        case .claudePro: return claudeDirectory.appendingPathComponent("claude-primary" + suffix)
        case .claudeProSecondary: return claudeDirectory.appendingPathComponent("claude-secondary" + suffix)
        case .claudeWork: return claudeDirectory.appendingPathComponent("claude-work" + suffix)
        default: return directory.appendingPathComponent(id.rawValue + suffix)
        }
    }

    /// Samples of the last eight days by window id. An unchanged file is not
    /// parsed again.
    public func windows(for id: ProviderID, now: Date) -> Windows {
        let url = fileURL(for: id)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else { return [:] }
        let stamp = Stamp(size: size, modified: modified)
        lock.lock()
        let cached = cache[id]
        lock.unlock()
        if let cached, cached.stamp == stamp { return cached.windows }

        let since = now.addingTimeInterval(-Self.keep)
        var windows: Windows = [:]
        // After a rotation the older part of the week is in the second file.
        if UInt64(size) < Self.tailBytes {
            Self.parse(Self.tail(fileURL(for: id, rotated: true)), since: since, into: &windows)
        }
        Self.parse(Self.tail(url), since: since, into: &windows)
        lock.lock()
        cache[id] = (stamp, windows)
        lock.unlock()
        return windows
    }

    private static func tail(_ url: URL) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return Data() }
        try? handle.seek(toOffset: end > tailBytes ? end - tailBytes : 0)
        return (try? handle.readToEnd()) ?? Data()
    }

    static func parse(_ data: Data, since: Date, into windows: inout Windows) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        func date(_ value: Any?) -> Date? { (value as? String).flatMap(formatter.date(from:)) }

        for line in data.split(separator: 0x0A) {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let at = date(object["t"]), at >= since,
                  let rows = object["windows"] as? [[String: Any]] else { continue }
            var precise: [String: Double] = [:]
            for row in object["precise"] as? [[String: Any]] ?? [] {
                guard let percent = JSONCoerce.jsonNumber(row["pct"]) else { continue }
                switch row["kind"] as? String {
                case "session": precise["claude.session"] = percent
                case "weekly_all": precise["claude.weekly"] = percent
                case "weekly_scoped":
                    if let scope = row["scope"] as? String {
                        precise["claude.weekly.\(scope.lowercased())"] = percent
                    }
                default: break
                }
            }
            for row in rows {
                guard let id = row["id"] as? String,
                      let rounded = JSONCoerce.jsonNumber(row["used_pct"]) else { continue }
                // The one-decimal value only refines the same reading.
                let used = precise[id].flatMap { abs($0 - rounded) <= 1 ? $0 : nil } ?? rounded
                windows[id, default: []].append(
                    UsageSample(at: at, remaining: 1 - used / 100, resetsAt: date(row["resets_at"]))
                )
            }
        }
    }
}
