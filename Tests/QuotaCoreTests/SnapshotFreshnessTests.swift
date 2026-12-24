import Foundation
import QuotaCore

private func freshnessSnapshot(
    id: ProviderID,
    health: ProviderHealth = .ok,
    observedAt: Date?,
    windows: [QuotaWindow] = [],
    money: MoneyFigure? = nil,
    statusText: String? = nil,
    note: String? = nil
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        health: health,
        statusText: statusText,
        windows: windows,
        money: money,
        observedAt: observedAt,
        note: note
    )
}

private func freshnessWindow(
    id: String,
    resetsAt: Date?,
    remaining: Double?,
    kind: QuotaWindow.Kind = .fiveHour
) -> QuotaWindow {
    QuotaWindow(
        id: id,
        label: kind == .weekly ? "Weekly" : "5-hour",
        kind: kind,
        remainingFraction: remaining,
        resetsAt: resetsAt,
        windowDuration: kind == .weekly ? 604_800 : 18_000
    )
}

func checkFreshnessThresholds() {
    expectEqual(SnapshotFreshness.staleAfter(.claudePro), TimeInterval(25 * 60), "Claude threshold")
    expectEqual(
        ClaudeAvailabilityProvider(fileURL: URL(fileURLWithPath: "/dev/null")).freshness,
        TimeInterval(25 * 60),
        "controller fallback freshness matches the 25-minute threshold"
    )
    expectEqual(SnapshotFreshness.staleAfter(.antigravityGemini), TimeInterval(30 * 60), "Gemini pool threshold")
    expectEqual(SnapshotFreshness.staleAfter(.antigravityClaude), TimeInterval(30 * 60), "Claude pool threshold")
    expectEqual(SnapshotFreshness.staleAfter(.openAI), TimeInterval(30 * 60), "OpenAI threshold")
    expectNil(SnapshotFreshness.staleAfter(.geminiAPI), "ledger has no age threshold")
    expectNil(SnapshotFreshness.staleAfter(.deepSeek), "DeepSeek has no age threshold")
}

func checkFreshnessFreshOK() {
    let now = TestSupport.epoch
    let snapshot = freshnessSnapshot(
        id: .claudePro,
        observedAt: now.addingTimeInterval(-5 * 60),
        windows: [
            freshnessWindow(
                id: "claude.fiveHour",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.5
            ),
        ],
        note: "base note"
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .ok, "fresh snapshot stays ok")
    expectNil(resolved.statusText, "fresh snapshot has no stale status")
    expectEqual(resolved.note, "base note", "fresh note unchanged")
    expectClose(resolved.windows.first?.remainingFraction, 0.5, "fresh value retained")
}

func checkFreshnessAgingStale() {
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-26 * 60)
    let snapshot = freshnessSnapshot(
        id: .claudePro,
        observedAt: observed,
        windows: [
            freshnessWindow(
                id: "claude.fiveHour",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.5
            ),
        ],
        note: "base note"
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .stale, "aging ok snapshot becomes stale")
    expectEqual(resolved.statusText, "Stale · observed 26m ago", "aging status")
    expectEqual(
        resolved.note,
        "base note · Older than the freshness threshold.",
        "freshness note is appended"
    )
    expectClose(resolved.windows.first?.remainingFraction, 0.5, "future window value retained")
}

func checkFreshnessResetCrossingPartial() {
    let now = TestSupport.epoch
    let snapshot = freshnessSnapshot(
        id: .openAI,
        observedAt: now.addingTimeInterval(-60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(-60),
                remaining: 0.4
            ),
            freshnessWindow(
                id: "openai.secondary",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.6,
                kind: .weekly
            ),
        ]
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .ok, "one future window keeps snapshot ok")
    expectNil(
        resolved.windows.first { $0.id == "openai.primary" }?.remainingFraction,
        "reset-passed window is cleared"
    )
    expectClose(
        resolved.windows.first { $0.id == "openai.secondary" }?.remainingFraction,
        0.6,
        "future window keeps its value"
    )
    expectNil(resolved.statusText, "partial reset does not change status")
}

func checkFreshnessResetCrossingAll() {
    let now = TestSupport.epoch
    let snapshot = freshnessSnapshot(
        id: .openAI,
        observedAt: now.addingTimeInterval(-60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(-60),
                remaining: 0.4
            ),
        ]
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .stale, "all-expired ok snapshot becomes stale")
    expectEqual(
        resolved.statusText,
        "Window reset passed · awaiting fresh data",
        "all-expired status"
    )
    expectNil(resolved.windows.first?.remainingFraction, "all-expired window is cleared")
}

func checkFreshnessCachedStillStale() {
    let now = TestSupport.epoch
    let snapshot = freshnessSnapshot(
        id: .openAI,
        health: .stale,
        observedAt: now.addingTimeInterval(-45 * 60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.3
            ),
        ],
        statusText: "Cached local reading · observed 45m ago",
        note: "Last successful live read cached locally; not current."
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .stale, "cached reading stays stale")
    expectEqual(
        resolved.statusText,
        "Cached local reading · observed 45m ago",
        "cached status is preserved"
    )
    expectEqual(
        resolved.note,
        "Last successful live read cached locally; not current.",
        "cached note is preserved"
    )
    expectClose(
        resolved.windows.first?.remainingFraction,
        0.3,
        "cached future window value is preserved"
    )
}

func checkFreshnessCachedExpiredCleared() {
    let now = TestSupport.epoch
    let snapshot = freshnessSnapshot(
        id: .openAI,
        health: .stale,
        observedAt: now.addingTimeInterval(-45 * 60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(-60),
                remaining: 0.3
            ),
        ],
        statusText: "Cached local reading · observed 45m ago",
        note: "Last successful live read cached locally; not current."
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .stale, "cached reading stays stale")
    expectNil(
        resolved.windows.first?.remainingFraction,
        "cached expired window is cleared"
    )
    expectEqual(
        resolved.statusText,
        "Cached local reading · observed 45m ago",
        "cached status is not rewritten"
    )
}

func checkFreshMeasuredWindowHelper() {
    let now = TestSupport.epoch
    let measured = freshnessSnapshot(
        id: .claudePro,
        observedAt: now.addingTimeInterval(-60),
        windows: [
            freshnessWindow(
                id: "claude.fiveHour",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.5
            ),
        ]
    )
    expect(
        SnapshotFreshness.hasFreshMeasuredWindow([measured], now: now),
        "fresh measured window advances the refresh timestamp"
    )

    let unmeasured = freshnessSnapshot(
        id: .openAI,
        observedAt: now.addingTimeInterval(-60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(3600),
                remaining: nil
            ),
        ]
    )
    expect(
        !SnapshotFreshness.hasFreshMeasuredWindow([unmeasured], now: now),
        "an unmeasured window does not count"
    )

    let stale = freshnessSnapshot(
        id: .openAI,
        health: .stale,
        observedAt: now.addingTimeInterval(-45 * 60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(3600),
                remaining: 0.3
            ),
        ]
    )
    expect(
        !SnapshotFreshness.hasFreshMeasuredWindow([stale], now: now),
        "stale data does not advance the refresh timestamp"
    )

    let ledgerOnly = freshnessSnapshot(
        id: .geminiAPI,
        observedAt: nil,
        money: MoneyFigure(
            remaining: 5,
            limit: 10,
            spent: 5,
            provenance: .controllerLedger
        )
    )
    expect(
        !SnapshotFreshness.hasFreshMeasuredWindow([ledgerOnly], now: now),
        "ledger-only money does not advance the refresh timestamp"
    )

    let resetPassed = freshnessSnapshot(
        id: .openAI,
        observedAt: now.addingTimeInterval(-60),
        windows: [
            freshnessWindow(
                id: "openai.primary",
                resetsAt: now.addingTimeInterval(-60),
                remaining: 0.4
            ),
        ]
    )
    expect(
        !SnapshotFreshness.hasFreshMeasuredWindow([resetPassed], now: now),
        "a reset-crossed window is no longer fresh"
    )
}

func checkFreshnessPreservesWindowMetadata() {
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-2 * 60)
    let inactive = QuotaWindow(
        id: "claude.session",
        label: "5-hour",
        kind: .fiveHour,
        remainingFraction: 1.0,
        resetsAt: nil,
        windowDuration: 18_000,
        observedAt: observed,
        availability: .inactive,
        groupLabel: nil
    )
    let resetPassed = QuotaWindow(
        id: "claude.weekly",
        label: "Weekly",
        kind: .weekly,
        remainingFraction: 0.4,
        resetsAt: now.addingTimeInterval(-60),
        windowDuration: 604_800,
        observedAt: observed,
        availability: .measured,
        groupLabel: "all models"
    )
    let snapshot = ProviderSnapshot(
        id: .claudePro,
        health: .ok,
        windows: [inactive, resetPassed],
        observedAt: observed,
        controllerNote: "Controller pause until 05:25 · exhausted/window",
        controllerBadge: "OpenCode paused · 05:25",
        provenance: .live,
        sourceSummary: "Claude Code local /usage · zero inference",
        details: [DetailRow(id: "claude.source", label: "Source", value: "live")]
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    let resolvedInactive = resolved.windows.first { $0.id == "claude.session" }
    expectEqual(resolvedInactive?.observedAt, observed, "inactive window observedAt preserved")
    expectEqual(resolvedInactive?.availability, .inactive, "inactive availability preserved")
    expectNil(resolvedInactive?.groupLabel, "nil group label preserved")
    expectClose(resolvedInactive?.remainingFraction, 1.0, "inactive remaining preserved")

    let resolvedReset = resolved.windows.first { $0.id == "claude.weekly" }
    expectEqual(resolvedReset?.observedAt, observed, "reset-crossed window observedAt preserved")
    expectEqual(resolvedReset?.availability, .unknown, "reset-crossed window becomes unknown")
    expectEqual(resolvedReset?.groupLabel, "all models", "group label preserved on reset")
    expectNil(resolvedReset?.remainingFraction, "reset-crossed value cleared")
    expectEqual(
        resolvedReset?.resetsAt,
        now.addingTimeInterval(-60),
        "reset timestamp preserved"
    )

    expectEqual(resolved.provenance, .live, "provenance preserved through resolution")
    expectEqual(
        resolved.sourceSummary,
        "Claude Code local /usage · zero inference",
        "source summary preserved"
    )
    expectEqual(
        resolved.controllerBadge,
        "OpenCode paused · 05:25",
        "controller badge preserved"
    )
    expectEqual(resolved.details.count, 1, "details preserved")
}

func checkFreshnessLedgerUnaffected() {
    let now = TestSupport.epoch
    let money = MoneyFigure(
        remaining: 5,
        limit: 10,
        spent: 5,
        periodLabel: "December 2026",
        provenance: .controllerLedger,
        note: "Controller ledger — not Cloud Billing"
    )
    let snapshot = freshnessSnapshot(
        id: .geminiAPI,
        observedAt: now.addingTimeInterval(-2 * 60 * 60),
        money: money,
        note: "Controller ledger — not Cloud Billing"
    )

    let resolved = SnapshotFreshness.resolved(snapshot, now: now)

    expectEqual(resolved.health, .ok, "ledger has no freshness threshold")
    expectEqual(resolved.note, "Controller ledger — not Cloud Billing", "ledger note unchanged")
    expectEqual(resolved.money, money, "ledger money unchanged")
}
