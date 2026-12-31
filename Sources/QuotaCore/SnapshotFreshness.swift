import Foundation

/// Pure display-time freshness rules. The UI may call this on every tick
/// without mutating stored telemetry.
public enum SnapshotFreshness {
    public static func staleAfter(_ id: ProviderID) -> TimeInterval? {
        switch id {
        case .claudePro, .claudeProSecondary, .claudeWork:
            // Default probe cadence is 15 min; allow one missed tick plus
            // probe duration before a live reading is labelled stale.
            return 25 * 60
        case .antigravityGemini, .antigravityClaude, .openAI:
            return 30 * 60
        case .geminiAPI, .deepSeek:
            return nil
        }
    }

    /// True when at least one snapshot has a fresh, *measured quota window*
    /// (resolved health `.ok` and a non-nil remaining fraction). Ledger-only
    /// money (e.g. the Gemini API budget) does not count: a successful ledger
    /// read must not make the UI claim quota data was updated.
    public static func hasFreshMeasuredWindow(
        _ snapshots: [ProviderSnapshot],
        now: Date
    ) -> Bool {
        snapshots.contains { snapshot in
            let resolved = resolved(snapshot, now: now)
            return resolved.health == .ok
                && resolved.windows.contains { $0.remainingFraction != nil }
        }
    }

    public static func resolved(_ snapshot: ProviderSnapshot, now: Date) -> ProviderSnapshot {
        var health = snapshot.health
        var statusText = snapshot.statusText
        var note = snapshot.note

        if health == .ok,
           let threshold = staleAfter(snapshot.id),
           let observedAt = snapshot.observedAt,
           now.timeIntervalSince(observedAt) > threshold {
            health = .stale
            statusText = "Stale · observed \(QuotaFormat.age(since: observedAt, now: now))"
            note = appending("Older than the freshness threshold.", to: note)
        }

        var clearedAny = false
        let windows = snapshot.windows.map { window -> QuotaWindow in
            guard let reset = window.resetsAt,
                  reset <= now,
                  window.remainingFraction != nil else {
                return window
            }
            clearedAny = true
            return QuotaWindow(
                id: window.id,
                label: window.label,
                kind: window.kind,
                remainingFraction: nil,
                resetsAt: window.resetsAt,
                windowDuration: window.windowDuration,
                observedAt: window.observedAt,
                availability: .unknown,
                groupLabel: window.groupLabel
            )
        }

        let measured = windows.contains { $0.remainingFraction != nil }
        if clearedAny, !measured, snapshot.health == .ok {
            health = .stale
            statusText = "Window reset passed · awaiting fresh data"
        }

        return ProviderSnapshot(
            id: snapshot.id,
            title: snapshot.title,
            subtitle: snapshot.subtitle,
            health: health,
            statusText: statusText,
            windows: windows,
            money: snapshot.money,
            observedAt: snapshot.observedAt,
            note: note,
            controllerNote: snapshot.controllerNote,
            controllerBadge: snapshot.controllerBadge,
            diagnostic: snapshot.diagnostic,
            provenance: snapshot.provenance,
            sourceSummary: snapshot.sourceSummary,
            details: snapshot.details,
            loginExpiresAt: snapshot.loginExpiresAt
        )
    }

    private static func appending(_ suffix: String, to note: String?) -> String {
        guard let note, !note.isEmpty else { return suffix }
        guard !note.contains(suffix) else { return note }
        return note + " · " + suffix
    }
}
