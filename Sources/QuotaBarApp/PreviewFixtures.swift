import Foundation
import QuotaCore

/// Deterministic fixture snapshots for `--render-preview`. Plausible values
/// only; never real account data.
enum PreviewFixture {
    enum Variant: String {
        case live
        case inactive
        case stale
        case low
        case unavailable
        case paused
    }

    static func snapshots(variant: Variant, now: Date) -> [ProviderSnapshot] {
        let base: [ProviderSnapshot]
        switch variant {
        case .live: base = live(now: now)
        case .inactive: base = inactive(now: now)
        case .stale: base = stale(now: now)
        case .low: base = low(now: now)
        case .unavailable: base = unavailable(now: now)
        case .paused: base = paused(now: now)
        }
        // Every variant shows the institutional seat with its three weekly
        // meters (all models, Fable) right after Claude 2.
        guard !base.contains(where: { $0.id == .claudeWork }) else { return base }
        let work = makeClaudeWork(now: now, low: variant == .low)
        if let index = base.firstIndex(where: { $0.id == .claudeProSecondary }) {
            var result = base
            result.insert(work, at: index + 1)
            return result
        }
        return base + [work]
    }

    /// Invented readings that lead to the fixture's present values: a day is
    /// used, a night is not.
    static func trends(for snapshots: [ProviderSnapshot], now: Date) -> [ProviderID: UsageTrends.Windows] {
        var result: [ProviderID: UsageTrends.Windows] = [:]
        for snapshot in snapshots {
            for window in snapshot.windows {
                guard let left = window.remainingFraction, let reset = window.resetsAt,
                      let duration = window.windowDuration, !UsagePace.isUnstarted(window) else { continue }
                let start = reset.addingTimeInterval(-duration), gone = now.timeIntervalSince(start)
                guard gone > 0 else { continue }
                let steps = 40
                let weights = (0..<steps).map { step -> Double in
                    let hour = Double(step) / Double(steps) * gone / 3600
                    return duration > 86_400 ? max(0, sin(hour / 24 * 2 * .pi)) : 0.4 + abs(sin(Double(step)))
                }
                let total = max(weights.reduce(0, +), 0.001)
                var used = 0.0
                result[snapshot.id, default: [:]][window.id] = weights.enumerated().map { step, weight in
                    used += weight / total * (1 - left)
                    return UsageSample(at: start.addingTimeInterval(gone * Double(step + 1) / Double(steps + 1)),
                                       remaining: 1 - used, resetsAt: reset)
                }
            }
        }
        return result
    }

    private static func makeClaudeWork(now: Date, low: Bool) -> ProviderSnapshot {
        ProviderSnapshot(
            id: .claudeWork,
            subtitle: "Enterprise · Premium seat",
            health: .ok,
            windows: [
                QuotaWindow(id: "claude.session", label: "5-hour", kind: .fiveHour, remainingFraction: low ? 0.12 : 0.81, resetsAt: now.addingTimeInterval(3 * 3600 + 20 * 60), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                QuotaWindow(id: "claude.weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.94, resetsAt: now.addingTimeInterval(5 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                QuotaWindow(id: "claude.weekly.fable", label: "Weekly · Fable", kind: .weekly, remainingFraction: 0.97, resetsAt: now.addingTimeInterval(5 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured, groupLabel: "Fable"),
            ],
            observedAt: now,
            provenance: .live,
            sourceSummary: "Claude Code local /usage · zero inference",
            details: [
                DetailRow(id: "claude.profile", label: "Profile", value: "~/.claude-work"),
                DetailRow(id: "claude.plan", label: "Plan", value: "Enterprise"),
                DetailRow(id: "claude.subscription", label: "Subscription", value: "Enterprise seat · billed to the organization"),
                DetailRow(id: "claude.attribution", label: "Attribution", value: "Config dir ~/.claude-work · separate login"),
                DetailRow(id: "claude.meta.seat", label: "Seat", value: "Enterprise · Premium seat (enterprise_premium)"),
                DetailRow(id: "claude.meta.credits", label: "Usage credits", value: "Enabled for the organisation, your monthly cap is 0 · work stops at the plan limit"),
                DetailRow(id: "claude.meta.share.fable", label: "Fable allowance", value: "Up to 50% of the weekly allowance"),
            ]
        )
    }

    // MARK: - Shared pieces

    /// Dec 3 02:00 Asia/Jerusalem (fits the Claude weekly reset example).
    private static func resetDec3Jerusalem() -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 3
        components.hour = 2
        components.minute = 0
        return calendar.date(from: components)
    }

    private static func makeGemini(now: Date, month: String = "December 2026") -> ProviderSnapshot {
        ProviderSnapshot(
            id: .geminiAPI,
            health: .ok,
            windows: [],
            money: MoneyFigure(
                remaining: Decimal(string: "5.63"),
                limit: Decimal(string: "10.00"),
                spent: Decimal(string: "4.37"),
                currencyCode: "USD",
                periodLabel: month,
                provenance: .controllerLedger,
                note: "Controller ledger — not Cloud Billing",
                spendable: Decimal(string: "4.63"),
                spendableLimit: Decimal(string: "9.00"),
                reserved: Decimal(string: "0.00"),
                reservationCount: 0,
                pools: [
                    MoneyPool(id: "advisor", label: "Advisor", limit: Decimal(string: "4.00"), spent: Decimal(string: "2.10"), reserved: nil, available: Decimal(string: "1.90")),
                    MoneyPool(id: "discretionary", label: "Discretionary", limit: Decimal(string: "5.00"), spent: Decimal(string: "2.27"), reserved: nil, available: Decimal(string: "2.73")),
                    MoneyPool(id: "safety", label: "Safety", limit: Decimal(string: "1.00"), spent: nil, reserved: nil, available: Decimal(string: "0.00"), note: "Non-spendable reserve."),
                ]
            ),
            observedAt: now,
            provenance: .controllerLedger,
            sourceSummary: "OpenCode controller ledger · not Cloud Billing",
            details: [
                DetailRow(id: "total", label: "Total limit", value: "$10.00"),
                DetailRow(id: "safety", label: "Safety reserve", value: "$1.00 (non-spendable)", emphasis: true),
            ]
        )
    }

    private static func makeDeepSeek() -> ProviderSnapshot {
        ProviderSnapshot(
            id: .deepSeek,
            health: .unavailable,
            statusText: "No authorized balance access",
            windows: [],
            observedAt: nil,
            diagnostic: "No authorized balance access: DeepSeek documents no API-key scopes, so account-wide financial inspection is not authorized.",
            provenance: .none,
            sourceSummary: "No authorized balance access"
        )
    }

    private static let antigravityPollerFailure =
        "OpenCode Antigravity poller failing since 17:32 — "
        + "Error: /usage was not handled as a command (got ERROR); treating as unsafe"

    private static func makeAntigravity(
        now: Date,
        observedAt: Date,
        status: ProviderHealth,
        statusText: String?,
        diagnostic: String? = nil,
        lastPoll: String? = nil
    ) -> [ProviderSnapshot] {
        // Keep these ids/labels in sync with
        // `AntigravityPoolProvider.detailRows` so the preview and production
        // cannot silently diverge.
        var details: [DetailRow] = [
            DetailRow(
                id: "antigravity.credits.purchased",
                label: "Purchased credits",
                value: "0 (none in use)"
            ),
            DetailRow(
                id: "antigravity.credits.caption",
                label: "",
                value: "Separate from the included subscription allowance"
            ),
            DetailRow(
                id: "antigravity.included-allowance",
                label: "Included allowance",
                value: "Shown in the pool rows"
            ),
            DetailRow(
                id: "antigravity.consumer-gemini",
                label: "Consumer Gemini app allowance",
                value: "Not monitored — no supported local interface."
            ),
        ]
        if let lastPoll {
            details.append(
                DetailRow(
                    id: "antigravity.last-poll",
                    label: "Last provider poll",
                    value: lastPoll
                )
            )
        }

        return [
            ProviderSnapshot(
                id: .antigravityGemini,
                subtitle: "Gemini Models",
                health: status,
                statusText: statusText,
                windows: [
                    QuotaWindow(id: "ag-gemini-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.973, resetsAt: now.addingTimeInterval(3600), windowDuration: 5 * 3600, observedAt: observedAt, availability: .measured),
                    QuotaWindow(id: "ag-gemini-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.993, resetsAt: now.addingTimeInterval(3 * 86400), windowDuration: 7 * 86400, observedAt: observedAt, availability: .measured),
                ],
                observedAt: observedAt,
                diagnostic: diagnostic,
                provenance: .controllerTelemetry,
                sourceSummary: "Antigravity /usage via OpenCode plugin",
                details: details
            ),
            ProviderSnapshot(
                id: .antigravityClaude,
                subtitle: "Claude & GPT",
                health: status,
                statusText: statusText,
                windows: [
                    QuotaWindow(id: "ag-claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.989, resetsAt: now.addingTimeInterval(5400), windowDuration: 5 * 3600, observedAt: observedAt, availability: .measured),
                    QuotaWindow(id: "ag-claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.994, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: observedAt, availability: .measured),
                ],
                observedAt: observedAt,
                diagnostic: diagnostic,
                provenance: .controllerTelemetry,
                sourceSummary: "Antigravity /usage via OpenCode plugin",
                details: details
            ),
        ]
    }

    // MARK: - Live

    private static func live(now: Date) -> [ProviderSnapshot] {
        [
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .ok,
                windows: [
                    QuotaWindow(id: "openai-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.91, resetsAt: now.addingTimeInterval(4 * 3600 + 41 * 60), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                    QuotaWindow(id: "openai-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.51, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Codex app-server · account/rateLimits/read",
                details: [
                    DetailRow(id: "plan", label: "Plan", value: "ChatGPT Plus"),
                    DetailRow(id: "credits", label: "Credits", value: "4 available"),
                    DetailRow(id: "reset-credits", label: "Reset credits", value: "2 available"),
                ]
            ),
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro · $20/mo",
                health: .ok,
                windows: [
                    QuotaWindow(id: "claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 1.0, resetsAt: nil, windowDuration: 5 * 3600, observedAt: now, availability: .inactive),
                    QuotaWindow(id: "claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.76, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                controllerNote: "OpenCode paused Claude at 08:00 (scope exhausted). The quota shown below is still authoritative.",
                controllerBadge: "OpenCode paused · 08:00",
                provenance: .live,
                sourceSummary: "Claude Code local /usage · zero inference",
                details: [
                    DetailRow(id: "claude.profile", label: "Profile", value: "~/.claude"),
                    DetailRow(id: "claude.plan", label: "Plan", value: "Pro"),
                    DetailRow(id: "claude.subscription", label: "Subscription", value: "$20.00 / month · list price"),
                ]
            ),
            makeClaudeSecondary(now: now),
        ] + makeAntigravity(now: now, observedAt: now, status: .ok, statusText: nil)
            + [makeGemini(now: now), makeDeepSeek()]
    }

    // MARK: - Inactive (fully idle Claude)

    private static func inactive(now: Date) -> [ProviderSnapshot] {
        [
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .ok,
                windows: [
                    QuotaWindow(id: "openai-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.91, resetsAt: now.addingTimeInterval(4 * 3600 + 41 * 60), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                    QuotaWindow(id: "openai-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.51, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Codex app-server · account/rateLimits/read"
            ),
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro",
                health: .ok,
                windows: [
                    QuotaWindow(id: "claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 1.0, resetsAt: nil, windowDuration: 5 * 3600, observedAt: now, availability: .inactive),
                    QuotaWindow(id: "claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.76, resetsAt: resetDec3Jerusalem(), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Claude Code local /usage · zero inference",
                details: [
                    DetailRow(id: "session", label: "Session", value: "No active session — 5-hour window starts with first message.", emphasis: true),
                ]
            ),
        ] + makeAntigravity(now: now, observedAt: now, status: .ok, statusText: nil)
            + [makeGemini(now: now), makeDeepSeek()]
    }

    // MARK: - Paused (controller pause alongside live quota)

    private static func paused(now: Date) -> [ProviderSnapshot] {
        [
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .ok,
                windows: [
                    QuotaWindow(id: "openai-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.91, resetsAt: now.addingTimeInterval(4 * 3600 + 41 * 60), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                    QuotaWindow(id: "openai-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.51, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Codex app-server · account/rateLimits/read"
            ),
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro",
                health: .ok,
                windows: [
                    QuotaWindow(id: "claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 1.0, resetsAt: nil, windowDuration: 5 * 3600, observedAt: now, availability: .inactive),
                    QuotaWindow(id: "claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.76, resetsAt: resetDec3Jerusalem(), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                controllerNote: "OpenCode paused Claude at 10:12 (cooldown). Live quotas remain valid; routing to Claude is disabled until the pause ends.",
                controllerBadge: "OpenCode paused · 10:12",
                provenance: .live,
                sourceSummary: "Claude Code local /usage · zero inference",
                details: [
                    DetailRow(id: "controller-detail", label: "Controller", value: "Paused until 10:42 (cooldown). OpenCode will not route to Claude during this window.", emphasis: true),
                ]
            ),
        ] + makeAntigravity(now: now, observedAt: now, status: .ok, statusText: nil)
            + [makeGemini(now: now), makeDeepSeek()]
    }

    // MARK: - Stale / fallback / partial

    private static func stale(now: Date) -> [ProviderSnapshot] {
        let observed3h = now.addingTimeInterval(-3 * 3600)
        let observed6h = now.addingTimeInterval(-6 * 3600)
        let observed40m = now.addingTimeInterval(-40 * 60)

        return [
            // OpenAI: provider read still live; one window stale → Partial badge.
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .ok,
                windows: [
                    QuotaWindow(id: "openai-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.91, resetsAt: now.addingTimeInterval(3600), windowDuration: 5 * 3600, observedAt: observed3h, availability: .measured),
                    QuotaWindow(id: "openai-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.51, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Codex app-server · account/rateLimits/read",
                details: [
                    DetailRow(id: "note", label: "Note", value: "5-hour window is stale; the provider read is still live.", emphasis: true),
                ]
            ),
            // Claude: cached live fallback → Cached, with one expired/unknown window.
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro",
                health: .stale,
                statusText: "Cached fallback — not current",
                windows: [
                    QuotaWindow(id: "claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.31, resetsAt: now.addingTimeInterval(1800), windowDuration: 5 * 3600, observedAt: observed6h, availability: .measured),
                    QuotaWindow(id: "claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: nil, resetsAt: now.addingTimeInterval(-3600), windowDuration: 7 * 86400, observedAt: observed6h, availability: .unknown),
                ],
                observedAt: observed6h,
                diagnostic: "claude -p /usage returned no clean zero-token read.",
                provenance: .cached,
                sourceSummary: "Cached live /usage → controller fallback",
                details: [
                    DetailRow(id: "fallback", label: "Source", value: "Live Claude /usage unavailable; showing controller telemetry", emphasis: true),
                ]
            ),
        ] + makeAntigravity(
            now: now,
            observedAt: observed40m,
            status: .stale,
            statusText: "Stale · observed 40m ago",
            diagnostic: antigravityPollerFailure,
            lastPoll: "18:24 (failed)"
        )
            + [makeGemini(now: now), makeDeepSeek()]
    }

    // MARK: - Low / critical

    private static func low(now: Date) -> [ProviderSnapshot] {
        [
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .ok,
                windows: [
                    QuotaWindow(id: "openai-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.09, resetsAt: now.addingTimeInterval(5400), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                    QuotaWindow(id: "openai-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.14, resetsAt: now.addingTimeInterval(2 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Codex app-server · account/rateLimits/read",
                details: [
                    DetailRow(id: "plan", label: "Plan", value: "ChatGPT Plus"),
                ]
            ),
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro",
                health: .ok,
                windows: [
                    QuotaWindow(id: "claude-5h", label: "5-hour", kind: .fiveHour, remainingFraction: 0.55, resetsAt: now.addingTimeInterval(5400), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                    QuotaWindow(id: "claude-weekly", label: "Weekly", kind: .weekly, remainingFraction: 0.76, resetsAt: resetDec3Jerusalem(), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
                ],
                observedAt: now,
                provenance: .live,
                sourceSummary: "Claude Code local /usage · zero inference"
            ),
        ] + makeAntigravity(now: now, observedAt: now, status: .ok, statusText: nil)
            + [makeGemini(now: now), makeDeepSeek()]
    }

    // MARK: - Unavailable

    private static func unavailable(now: Date) -> [ProviderSnapshot] {
        [
            ProviderSnapshot(
                id: .openAI,
                subtitle: "ChatGPT Plus",
                health: .error,
                statusText: "Reading rate limits failed",
                windows: [],
                observedAt: now,
                diagnostic: "codex app-server unavailable",
                provenance: .none,
                details: [
                    DetailRow(id: "error", label: "Error", value: "Could not reach the local Codex app-server read.", emphasis: true),
                ]
            ),
            ProviderSnapshot(
                id: .claudePro,
                subtitle: "Pro",
                health: .authRequired,
                statusText: "Sign in required",
                windows: [],
                observedAt: now,
                diagnostic: "Run claude login to refresh",
                provenance: .none,
                sourceSummary: "Not authenticated",
                details: [
                    DetailRow(id: "auth", label: "Auth", value: "Claude CLI requires sign in before a usage read is possible.", emphasis: true),
                ]
            ),
            makeClaudeSecondary(
                now: now,
                health: .stale,
                statusText: "Stale status line · observed 40m ago",
                provenance: .cached,
                source: "Claude Code status line · stale",
                five: 0.42,
                weekly: 0.88
            ),
        ] + makeAntigravity(now: now, observedAt: now, status: .unavailable, statusText: "No pool state recorded")
            + [
                ProviderSnapshot(
                    id: .geminiAPI,
                    health: .error,
                    statusText: "Budget ledger unreadable",
                    windows: [],
                    observedAt: now,
                    diagnostic: "budget.json unreadable",
                    provenance: .controllerLedger,
                    sourceSummary: "OpenCode controller ledger",
                    details: [
                        DetailRow(id: "error", label: "Error", value: "Controller ledger could not be read.", emphasis: true),
                    ]
                ),
                makeDeepSeek(),
            ]
    }

    private static func makeClaudeSecondary(
        now: Date,
        health: ProviderHealth = .ok,
        statusText: String? = nil,
        provenance: DataProvenance = .live,
        source: String = "Claude Code status line · passive",
        five: Double = 0.35,
        weekly: Double = 0.92
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            id: .claudeProSecondary,
            subtitle: "Pro · $20/mo",
            health: health,
            statusText: statusText,
            windows: [
                QuotaWindow(id: "claude.session", label: "5-hour", kind: .fiveHour, remainingFraction: five, resetsAt: now.addingTimeInterval(2 * 3600), windowDuration: 5 * 3600, observedAt: now, availability: .measured),
                QuotaWindow(id: "claude.weekly", label: "Weekly", kind: .weekly, remainingFraction: weekly, resetsAt: now.addingTimeInterval(3 * 86400), windowDuration: 7 * 86400, observedAt: now, availability: .measured),
            ],
            observedAt: now,
            provenance: provenance,
            sourceSummary: source,
            details: [
                DetailRow(id: "claude.profile", label: "Profile", value: "~/.claude-secondary"),
                DetailRow(id: "claude.plan", label: "Plan", value: "Pro"),
                DetailRow(id: "claude.subscription", label: "Subscription", value: "$20.00 / month · list price"),
                DetailRow(id: "claude.attribution", label: "Attribution", value: "Config dir ~/.claude-secondary · separate login"),
            ]
        )
    }
}
