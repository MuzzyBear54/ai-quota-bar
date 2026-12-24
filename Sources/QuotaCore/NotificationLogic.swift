import Foundation

// MARK: - Persisted alert state

/// Per-provider notification state. Persisted as JSON so threshold crossings
/// and failures are not re-notified after a restart.
public struct ProviderAlertState: Codable, Equatable, Sendable {
    public var severities: [String: QuotaSeverity]
    public var lastResetAt: [String: Date]
    public var lastObservedAt: [String: Date]
    public var consecutiveFailures: Int
    public var lastHealth: ProviderHealth?
    /// Dedupe keys with the time they were delivered.
    public var notified: [String: Date]

    public init(
        severities: [String: QuotaSeverity] = [:],
        lastResetAt: [String: Date] = [:],
        lastObservedAt: [String: Date] = [:],
        consecutiveFailures: Int = 0,
        lastHealth: ProviderHealth? = nil,
        notified: [String: Date] = [:]
    ) {
        self.severities = severities
        self.lastResetAt = lastResetAt
        self.lastObservedAt = lastObservedAt
        self.consecutiveFailures = consecutiveFailures
        self.lastHealth = lastHealth
        self.notified = notified
    }

    private enum CodingKeys: String, CodingKey {
        case severities, lastResetAt, lastObservedAt, consecutiveFailures, lastHealth, notified
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        severities = try c.decodeIfPresent([String: QuotaSeverity].self, forKey: .severities) ?? [:]
        lastResetAt = try c.decodeIfPresent([String: Date].self, forKey: .lastResetAt) ?? [:]
        lastObservedAt = try c.decodeIfPresent([String: Date].self, forKey: .lastObservedAt) ?? [:]
        consecutiveFailures = try c.decodeIfPresent(Int.self, forKey: .consecutiveFailures) ?? 0
        lastHealth = try c.decodeIfPresent(ProviderHealth.self, forKey: .lastHealth)
        notified = try c.decodeIfPresent([String: Date].self, forKey: .notified) ?? [:]
    }
}

public struct AlertStore: Codable, Equatable, Sendable {
    public var providers: [ProviderID: ProviderAlertState]

    public init(providers: [ProviderID: ProviderAlertState] = [:]) {
        self.providers = providers
    }
}

// MARK: - Decision

public struct NotificationDecision: Equatable, Sendable {
    public let rule: NotificationRule
    public let provider: ProviderID
    public let key: String
    public let title: String
    public let body: String

    public init(
        rule: NotificationRule,
        provider: ProviderID,
        key: String,
        title: String,
        body: String
    ) {
        self.rule = rule
        self.provider = provider
        self.key = key
        self.title = title
        self.body = body
    }
}

// MARK: - Pure notification engine

public enum NotificationEngine {
    /// Evaluate one provider snapshot against persisted state.
    ///
    /// Rules:
    /// - The first observation only establishes a baseline; it never notifies.
    /// - Only `.ok` snapshots with fresh measured windows can produce quota
    ///   notifications. Stale/unavailable/expired data is ignored.
    /// - A window notifies when it crosses *into* low/critical/exhausted, not on
    ///   every refresh.
    /// - A reset is confirmed only when a newer observation shows a later reset
    ///   timestamp after the previous reset passed (or recovery from exhausted
    ///   to nearly full). A countdown reaching zero alone is not evidence.
    /// - Failures notify once after `failureThreshold` consecutive failures.
    /// - Every decision carries a stable dedupe key.
    public static func evaluate(
        snapshot: ProviderSnapshot,
        previous: ProviderAlertState?,
        preferences: NotificationPreferences,
        thresholds: QuotaThresholds,
        billing: BillingInfo,
        providerName: String,
        now: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> (state: ProviderAlertState, decisions: [NotificationDecision]) {
        var state = previous ?? ProviderAlertState()
        state.notified = state.notified.filter {
            now.timeIntervalSince($0.value) < 30 * 86_400
        }

        guard preferences.enabled, preferences.providers.contains(snapshot.id) else {
            return (state, [])
        }

        let firstObservation = previous == nil
        var decisions: [NotificationDecision] = []
        let resolved = SnapshotFreshness.resolved(snapshot, now: now)
        let allowedRules = preferences.rules(for: snapshot.id)

        // A failure is defined as an error/unavailable state, not a stale
        // reading. Stale data is not evidence of a monitoring failure.
        if resolved.health == .error || resolved.health == .unavailable {
            state.consecutiveFailures += 1
            if !firstObservation,
               allowedRules.contains(.failure),
               state.consecutiveFailures >= preferences.failureThreshold {
                let key = "failure.\(snapshot.id.rawValue).\(state.consecutiveFailures >= preferences.failureThreshold ? "sustained" : "start")"
                if shouldDeliver(key, state: &state, now: now) {
                    decisions.append(
                        NotificationDecision(
                            rule: .failure,
                            provider: snapshot.id,
                            key: key,
                            title: "\(providerName) monitoring is failing",
                            body: "\(state.consecutiveFailures) consecutive failures. Last error: \(resolved.diagnostic ?? resolved.statusText ?? "unknown")."
                        )
                    )
                }
            }
            state.lastHealth = resolved.health
            return (state, decisions)
        }

        if resolved.health == .authRequired {
            state.consecutiveFailures = 0
            if !firstObservation, allowedRules.contains(.authRequired) {
                let key = "auth.\(snapshot.id.rawValue).\(dayKey(now))"
                if shouldDeliver(key, state: &state, now: now) {
                    decisions.append(
                        NotificationDecision(
                            rule: .authRequired,
                            provider: snapshot.id,
                            key: key,
                            title: "\(providerName) needs sign-in",
                            body: "Open \(providerName) and sign in to resume quota monitoring."
                        )
                    )
                }
            }
            state.lastHealth = resolved.health
            return (state, decisions)
        }

        state.consecutiveFailures = 0
        // A recovered provider may fail again later and should be able to
        // notify again; do not let the old failure key suppress it.
        state.notified = state.notified.filter { !$0.key.hasPrefix("failure.\(snapshot.id.rawValue).") }

        guard resolved.health == .ok else {
            state.lastHealth = resolved.health
            return (state, decisions)
        }

        for window in resolved.windows {
            guard window.availability == .measured,
                  let remaining = window.remainingFraction else { continue }
            let severity = thresholds.severity(for: window, snapshot: resolved, now: now)
            guard severity != .unknown else { continue }
            let previousSeverity = state.severities[window.id] ?? .normal
            let isFiveHour = window.kind == .fiveHour
            let lowRule: NotificationRule = isFiveHour ? .lowFiveHour : .lowWeekly
            let percent = QuotaFormat.percentRemaining(remaining)
            // Include the window's reset timestamp so a new window after a reset
            // re-arms threshold notifications on the same day.
            let windowKey = window.resetsAt.map {
                String(Int($0.timeIntervalSince1970))
            } ?? dayKey(now)
            let resetText = window.resetsAt.map {
                "Resets in \(QuotaFormat.resetCountdown(to: $0, now: now))."
            } ?? "Reset time unknown."

            // Low / critical crossing (one notification per crossing).
            if !firstObservation,
               severity >= .low, severity < .exhausted,
               previousSeverity < severity,
               allowedRules.contains(lowRule) {
                let level = severity == .critical ? "critical" : "low"
                let key = "\(level).\(snapshot.id.rawValue).\(window.id).\(windowKey)"
                if shouldDeliver(key, state: &state, now: now) {
                    decisions.append(
                        NotificationDecision(
                            rule: lowRule,
                            provider: snapshot.id,
                            key: key,
                            title: "\(providerName) · \(window.label) \(level)",
                            body: "\(percent) remaining. \(resetText)"
                        )
                    )
                }
            }

            // Exhaustion crossing.
            if !firstObservation,
               severity == .exhausted,
               previousSeverity < .exhausted,
               allowedRules.contains(.exhausted) {
                let key = "exhausted.\(snapshot.id.rawValue).\(window.id).\(windowKey)"
                if shouldDeliver(key, state: &state, now: now) {
                    decisions.append(
                        NotificationDecision(
                            rule: .exhausted,
                            provider: snapshot.id,
                            key: key,
                            title: "\(providerName) · \(window.label) exhausted",
                            body: "0% remaining. \(resetText)"
                        )
                    )
                }
            }

            // Confirmed reset: a newer observation, a later reset timestamp,
            // and the previous reset has actually passed. Recovery from
            // exhausted to nearly full with a newer observation also counts.
            if !firstObservation,
               allowedRules.contains(.reset),
               let observed = window.observedAt ?? resolved.observedAt,
               let previousObserved = state.lastObservedAt[window.id],
               observed > previousObserved,
               let newReset = window.resetsAt {
                let oldReset = state.lastResetAt[window.id]
                let resetPassed = oldReset.map { $0 <= now } ?? false
                let laterReset = oldReset.map { newReset > $0 } ?? false
                let recovered = previousSeverity == .exhausted && remaining >= 0.95
                if (resetPassed && laterReset) || recovered {
                    let key = "reset.\(snapshot.id.rawValue).\(window.id).\(Int(newReset.timeIntervalSince1970))"
                    if shouldDeliver(key, state: &state, now: now) {
                        decisions.append(
                            NotificationDecision(
                                rule: .reset,
                                provider: snapshot.id,
                                key: key,
                                title: "\(providerName) · \(window.label) reset",
                                body: "\(percent) remaining. Next reset in \(QuotaFormat.resetCountdown(to: newReset, now: now))."
                            )
                        )
                    }
                }
            }

            state.severities[window.id] = severity
            state.lastResetAt[window.id] = window.resetsAt
            state.lastObservedAt[window.id] = window.observedAt ?? resolved.observedAt
        }

        // Upcoming subscription charge.
        if !firstObservation,
           allowedRules.contains(.billingSoon),
           billing.enabled,
           billing.hasAmount,
           billing.isDueSoon(after: now, leadDays: preferences.billingLeadDays, calendar: calendar),
           let next = billing.nextRenewal(after: now, calendar: calendar) {
            let key = "billing.\(snapshot.id.rawValue).\(Int(next.timeIntervalSince1970))"
            if shouldDeliver(key, state: &state, now: now) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timeZone
                formatter.dateStyle = .medium
                formatter.timeStyle = .none
                decisions.append(
                    NotificationDecision(
                        rule: .billingSoon,
                        provider: snapshot.id,
                        key: key,
                        title: "\(providerName) charge upcoming",
                        body: "\(billing.amountText()) \(billing.cycle.label.lowercased()) renewal on \(formatter.string(from: next)) (estimate)."
                    )
                )
            }
        }

        state.lastHealth = resolved.health
        return (state, decisions)
    }

    private static func shouldDeliver(
        _ key: String,
        state: inout ProviderAlertState,
        now: Date
    ) -> Bool {
        if let last = state.notified[key], now.timeIntervalSince(last) < 7 * 86_400 {
            return false
        }
        state.notified[key] = now
        return true
    }

    private static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
