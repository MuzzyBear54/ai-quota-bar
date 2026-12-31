import Foundation

// MARK: - Claude probe cadence

/// Pure cadence rules for the live Claude `/usage` probe. The policy only
/// decides *when* to ask; the zero-inference validator, circuit breaker and
/// single-flight gate remain the authority on whether a probe may run and
/// whether its result is accepted.
public enum ClaudeProbePolicy {
    /// Default maximum age of a successful read before probing again.
    public static let probeInterval: TimeInterval = 900
    /// Minimum wait after a failed attempt before retrying.
    public static let retryInterval: TimeInterval = 120
    /// Maximum early allowance when the refresh timer fires slightly before
    /// `lastAttemptAt + interval`. Timer callbacks and the `Task` that records
    /// `startedAt` can straddle the 900 s boundary by a few milliseconds; a
    /// small explicit grace keeps the cadence at 15 min instead of silently
    /// skipping every other tick. It never permits a probe more than 5 s early.
    public static let probeGrace: TimeInterval = 5

    public static let preferenceSuiteName = "io.github.muzzybear54.aiquotabar"
    public static let preferenceKey = "claudeProbeMinutes"
    public static let defaultMinutes = 15
    public static let minimumMinutes = 5
    public static let maximumMinutes = 30

    /// Converts a stored minutes preference to seconds. `0` is what
    /// `UserDefaults.integer(forKey:)` reports for a missing or non-numeric
    /// value, so it means "unset"; every other value is clamped to 5...30.
    public static func interval(minutes: Int) -> TimeInterval {
        let requested = minutes == 0 ? defaultMinutes : minutes
        return TimeInterval(min(maximumMinutes, max(minimumMinutes, requested))) * 60
    }

    /// The user's configured probe interval.
    public static func configuredInterval() -> TimeInterval {
        interval(minutes: preferenceDefaults?.integer(forKey: preferenceKey) ?? 0)
    }

    /// The app's preference domain. Foundation refuses, with a log message, a
    /// suite named after the running app's own bundle identifier; in that
    /// process the same domain is `.standard`.
    public static var preferenceDefaults: UserDefaults? {
        Bundle.main.bundleIdentifier == preferenceSuiteName
            ? .standard
            : UserDefaults(suiteName: preferenceSuiteName)
    }

    /// True when the next snapshot should bypass the gate cooldown.
    ///
    /// While the last outcome is a failure, `retryInterval` takes precedence
    /// over both the age of the last success and an already-attempted reset
    /// rollover; otherwise a persistent failure would probe on every refresh.
    /// A violation never schedules a probe: that is the circuit breaker's domain.
    public static func shouldProbe(
        now: Date,
        lastAttemptAt: Date?,
        lastSuccessAt: Date?,
        lastOutcome: ClaudeProbeOutcome?,
        lastReading: ClaudeLiveReading?,
        forced: Bool,
        interval: TimeInterval = ClaudeProbePolicy.probeInterval
    ) -> Bool {
        if forced { return true }
        guard let lastAttemptAt else { return true }
        if case .violation = lastOutcome { return false }

        // A window reset passed since the last success and nothing has been
        // attempted since that reset.
        if let lastSuccessAt, let lastReading {
            let rolledOver = lastReading.windows.contains { window in
                guard let reset = window.resetsAt else { return false }
                return reset > lastSuccessAt && reset <= now && lastAttemptAt < reset
            }
            if rolledOver { return true }
        }

        if case .failure = lastOutcome {
            return now.timeIntervalSince(lastAttemptAt) >= retryInterval
        }

        // An attempt with neither a success nor a failure is still in flight.
        guard lastSuccessAt != nil else { return false }
        // Measure the interval from when the attempt started, not when it
        // finished. The refresh timer ticks on a fixed grid; using the
        // completion time (probe duration later) makes every other tick fall
        // just short of 900 s and silently stretches the cadence to ~20 min.
        return now.timeIntervalSince(lastAttemptAt) >= interval - probeGrace
    }
}
