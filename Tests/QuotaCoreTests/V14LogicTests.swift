import Foundation
import QuotaCore

func v14LogicChecks() -> [(String, () async throws -> Void)] {
    [
        ("v14/providers-defaults", checkProviderDefaults),
        ("v14/providers-names-order", checkProviderNamesAndOrder),
        ("v14/providers-sanitize", checkProviderSanitize),
        ("v14/thresholds", checkThresholds),
        ("v14/countdowns", checkCountdowns),
        ("v14/menu-bar", checkMenuBarComposer),
        ("v14/reset-summary", checkResetSummary),
        ("v14/billing-monthly", checkBillingMonthly),
        ("v14/billing-annual", checkBillingAnnual),
        ("v14/billing-invalid", checkBillingInvalid),
        ("v14/notifications-baseline-crossing", checkNotificationBaselineAndCrossing),
        ("v14/notifications-reset", checkNotificationReset),
        ("v14/notifications-failure", checkNotificationFailure),
        ("v14/notifications-stale", checkNotificationStaleSuppression),
        ("v14/notifications-billing", checkNotificationBilling),
        ("v14/power", checkPowerPolicy),
        ("v14/launch-script", checkLaunchScripts),
        ("v14/preferences-roundtrip", checkPreferencesRoundTrip),
        ("v14/disabled-not-probed", checkDisabledProvidersAreNotProbed),
        ("v14/per-provider-refresh", checkPerProviderRefresh),
        ("v14/billing-dst", checkBillingAcrossDST),
        ("v14/notification-per-provider", checkNotificationPerProviderRules),
    ]
}

private let v14Now = Date(timeIntervalSince1970: 1_800_000_000)
private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.timeZone = TimeZone(identifier: "UTC")
    return utc.date(from: components)!
}

private func window(
    _ id: String,
    _ label: String,
    _ kind: QuotaWindow.Kind,
    _ remaining: Double?,
    reset: Date? = nil,
    observedAt: Date? = nil
) -> QuotaWindow {
    QuotaWindow(
        id: id,
        label: label,
        kind: kind,
        remainingFraction: remaining,
        resetsAt: reset,
        observedAt: observedAt ?? v14Now,
        availability: remaining == nil ? .unknown : .measured
    )
}

private func snapshot(
    _ id: ProviderID,
    health: ProviderHealth = .ok,
    windows: [QuotaWindow],
    observedAt: Date = v14Now
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        health: health,
        windows: windows,
        observedAt: observedAt,
        provenance: .live
    )
}

// MARK: - Providers

func checkProviderDefaults() async throws {
    let prefs = ProviderPreferences()
    expectEqual(prefs.sanitizedOrder.prefix(4).map(\.rawValue), ["claude-pro", "claude-pro-secondary", "claude-work", "openai"], "default order starts with Claude 1, Claude 2, Claude Work, OpenAI")
    expect(!prefs.isEnabled(.geminiAPI), "Gemini API disabled by default")
    expect(!prefs.isEnabled(.deepSeek), "DeepSeek disabled by default")
    expect(prefs.isEnabled(.claudePro) && prefs.isEnabled(.claudeProSecondary), "both Claude accounts enabled")
    expectEqual(prefs.enabledInOrder.prefix(4).map(\.rawValue), ["claude-pro", "claude-pro-secondary", "claude-work", "openai"], "enabled-in-order keeps defaults")
}

func checkProviderNamesAndOrder() async throws {
    var prefs = ProviderPreferences()
    prefs.customNames[.claudePro] = "  Work Claude  "
    prefs.customNames[.openAI] = "   "
    expectEqual(prefs.displayName(for: .claudePro), "Work Claude", "custom name is trimmed")
    expectEqual(prefs.displayName(for: .openAI), "OpenAI", "blank custom name falls back")
    prefs.resetName(for: .claudePro)
    expectEqual(prefs.displayName(for: .claudePro), "Claude 1", "reset restores default")

    prefs.move(.openAI, before: .claudePro)
    expectEqual(prefs.sanitizedOrder.prefix(2).map(\.rawValue), ["openai", "claude-pro"], "move before")
    prefs.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
    expectEqual(prefs.sanitizedOrder.prefix(2).map(\.rawValue), ["claude-pro", "claude-pro-secondary"], "move offsets")
    prefs.resetOrder()
    expectEqual(prefs.sanitizedOrder, ProviderPreferences.defaultOrder, "reset order")

    let idBefore = ProviderID.claudeProSecondary
    prefs.setEnabled(false, for: idBefore)
    prefs.setEnabled(true, for: idBefore)
    expectEqual(prefs.sanitizedOrder.firstIndex(of: idBefore), 1, "re-enabling preserves order")
    expectEqual(idBefore.rawValue, "claude-pro-secondary", "identifier is unchanged")
}

func checkProviderSanitize() async throws {
    var prefs = ProviderPreferences()
    prefs.order = [.deepSeek, .deepSeek, .openAI]
    let order = prefs.sanitizedOrder
    expectEqual(order.first, .deepSeek, "stored order leads")
    expectEqual(Set(order).count, ProviderID.allCases.count, "no duplicates and every provider present")
    expectEqual(order.count, ProviderID.allCases.count, "complete order")
}

// MARK: - Thresholds and countdowns

func checkThresholds() async throws {
    let thresholds = QuotaThresholds(low: 0.20, critical: 0.05)
    expectEqual(thresholds.severity(remaining: 0.50), .normal, "normal")
    expectEqual(thresholds.severity(remaining: 0.20), .low, "boundary low")
    expectEqual(thresholds.severity(remaining: 0.05), .critical, "boundary critical")
    expectEqual(thresholds.severity(remaining: 0), .exhausted, "exhausted")
    expectEqual(thresholds.severity(remaining: nil), .unknown, "missing is unknown")

    let staleSnapshot = snapshot(
        .claudePro,
        health: .stale,
        windows: [window("w", "Weekly", .weekly, 0.01)]
    )
    expectEqual(
        thresholds.worstSeverity(for: staleSnapshot, now: v14Now),
        .unknown,
        "stale data never becomes an exhaustion warning"
    )
    let freshSnapshot = snapshot(
        .claudePro,
        windows: [window("w", "Weekly", .weekly, 0.01)]
    )
    expectEqual(
        thresholds.worstSeverity(for: freshSnapshot, now: v14Now),
        .critical,
        "fresh measured data produces a warning"
    )
}

func checkCountdowns() async throws {
    expectEqual(QuotaFormat.resetCountdown(to: v14Now.addingTimeInterval(42 * 60), now: v14Now), "42m", "42m")
    expectEqual(QuotaFormat.resetCountdown(to: v14Now.addingTimeInterval(3 * 3600 + 25 * 60), now: v14Now), "3h 25m", "3h 25m")
    expectEqual(QuotaFormat.resetCountdown(to: v14Now.addingTimeInterval(2 * 86400 + 6 * 3600), now: v14Now), "2d 6h", "2d 6h")
    expectEqual(QuotaFormat.resetCountdown(to: v14Now.addingTimeInterval(-60), now: v14Now), "now", "expired is now, never negative")
    expectEqual(QuotaFormat.resetCountdown(to: nil, now: v14Now), "—", "missing is —")

    let tip = QuotaFormat.resetTooltip(
        providerName: "Claude 1",
        window: window("w", "5-hour", .fiveHour, 0.4, reset: v14Now.addingTimeInterval(3600)),
        snapshot: snapshot(.claudePro, windows: []),
        observedAt: v14Now.addingTimeInterval(-120),
        now: v14Now,
        timeZone: TimeZone(identifier: "UTC")!
    )
    expect(tip.contains("Claude 1 · 5-hour"), "tooltip names the account and window")
    expect(tip.contains("Resets"), "tooltip has the exact reset")
    expect(tip.contains("Observed 2m ago"), "tooltip includes freshness")
}

// MARK: - Menu bar and reset summary

func checkMenuBarComposer() async throws {
    var prefs = ProviderPreferences()
    prefs.order = [.claudePro, .claudeProSecondary, .openAI, .antigravityGemini, .antigravityClaude, .geminiAPI, .deepSeek]
    let snapshots = [
        snapshot(.claudePro, windows: [
            window("5h", "5-hour", .fiveHour, 0.10),
            window("7d", "Weekly", .weekly, 0.50),
        ]),
        snapshot(.claudeProSecondary, windows: [
            window("5h", "5-hour", .fiveHour, 0.80),
            window("7d", "Weekly", .weekly, 0.90),
        ]),
        snapshot(.openAI, windows: [
            window("5h", "5-hour", .fiveHour, 0.30),
        ]),
        snapshot(.deepSeek, health: .unavailable, windows: []),
    ]
    let five = MenuBarComposer.segments(
        mode: .fiveHour, snapshots: snapshots, preferences: prefs,
        thresholds: QuotaThresholds(), now: v14Now
    )
    expectEqual(five.map(\.text), ["C1 10%", "C2 80%", "OA 30%"], "five-hour menu bar, disabled provider excluded")

    let both = MenuBarComposer.segments(
        mode: .bothWindows, snapshots: snapshots, preferences: prefs,
        thresholds: QuotaThresholds(), now: v14Now
    )
    expectEqual(both.first?.text, "C1 10%/50%", "both windows")

    prefs.menuBarVisible.remove(.openAI)
    let hidden = MenuBarComposer.segments(
        mode: .fiveHour, snapshots: snapshots, preferences: prefs,
        thresholds: QuotaThresholds(), now: v14Now
    )
    expect(!hidden.contains { $0.provider == .openAI }, "per-provider menu bar visibility")

    let minimal = MenuBarComposer.segments(
        mode: .minimal, snapshots: snapshots, preferences: prefs,
        thresholds: QuotaThresholds(), now: v14Now
    )
    expectEqual(MenuBarComposer.plainTitle(minimal, mode: .minimal), "AI Quotas", "minimal title")
}

func checkResetSummary() async throws {
    let prefs = ProviderPreferences()
    let soon = v14Now.addingTimeInterval(600)
    let later = v14Now.addingTimeInterval(3600)
    let snapshots = [
        snapshot(.claudePro, windows: [window("5h", "5-hour", .fiveHour, 0.4, reset: later)]),
        snapshot(.claudeProSecondary, windows: [window("5h", "5-hour", .fiveHour, 0.6, reset: soon)]),
        snapshot(.openAI, health: .stale, windows: [window("5h", "5-hour", .fiveHour, 0.2, reset: v14Now.addingTimeInterval(60))]),
        snapshot(.antigravityGemini, windows: [window("5h", "5-hour", .fiveHour, 0.2, reset: v14Now.addingTimeInterval(-60))]),
    ]
    let next = ResetSummary.next(snapshots: snapshots, preferences: prefs, now: v14Now)
    expectEqual(next?.provider, .claudeProSecondary, "earliest valid reset")
    expectEqual(next?.resetsAt, soon, "correct timestamp")
    expectEqual(next?.windowLabel, "5-hour", "window label")
}

// MARK: - Billing

func checkBillingMonthly() async throws {
    let anchor = date(2026, 1, 31)
    let billing = BillingInfo(enabled: true, amount: 20, cycle: .monthly, anchor: anchor)
    expectEqual(billing.nextRenewal(after: date(2026, 1, 15), calendar: utc), anchor, "future anchor returned")
    let feb = billing.nextRenewal(after: date(2026, 2, 1), calendar: utc)
    expectEqual(utc.dateComponents([.year, .month, .day], from: feb!), DateComponents(year: 2026, month: 2, day: 28), "31st clamps to Feb 28")
    let mar = billing.nextRenewal(after: date(2026, 2, 28, 10), calendar: utc)
    expectEqual(utc.dateComponents([.year, .month, .day], from: mar!), DateComponents(year: 2026, month: 3, day: 31), "original day restored in March")
    let leapFeb = billing.nextRenewal(after: date(2028, 2, 1), calendar: utc)
    expectEqual(utc.dateComponents([.day], from: leapFeb!), DateComponents(day: 29), "leap February uses 29")
}

func checkBillingAnnual() async throws {
    let anchor = date(2024, 2, 29, 12)
    let billing = BillingInfo(enabled: true, amount: 200, cycle: .annual, anchor: anchor)
    let next = billing.nextRenewal(after: date(2024, 3, 1), calendar: utc)
    expectEqual(utc.dateComponents([.year, .month, .day], from: next!), DateComponents(year: 2025, month: 2, day: 28), "Feb 29 clamps in non-leap year")
    let leap = billing.nextRenewal(after: date(2027, 3, 1), calendar: utc)
    expectEqual(utc.dateComponents([.year, .month, .day], from: leap!), DateComponents(year: 2028, month: 2, day: 29), "leap year restores Feb 29")
    expect(billing.isDueSoon(after: date(2025, 2, 26), leadDays: 3, calendar: utc), "due within lead days")
    expect(!billing.isDueSoon(after: date(2025, 2, 20), leadDays: 3, calendar: utc), "not due yet")
}

func checkBillingInvalid() async throws {
    var billing = BillingInfo(enabled: true)
    expectNil(billing.nextRenewal(after: v14Now, calendar: utc), "no anchor → no invented date")
    expect(billing.detailRows(providerName: "Claude 1", now: v14Now).contains { $0.value == "Date not set" }, "unknown date is shown honestly")
    billing.enabled = false
    expectNil(billing.nextRenewal(after: v14Now, calendar: utc), "disabled billing is nil")
}

// MARK: - Notifications

private func notificationPreferences() -> NotificationPreferences {
    NotificationPreferences(
        enabled: true,
        providers: [.claudePro, .claudeProSecondary, .openAI],
        failureThreshold: 3,
        billingLeadDays: 7
    )
}

func checkNotificationBaselineAndCrossing() async throws {
    let prefs = notificationPreferences()
    let thresholds = QuotaThresholds(low: 0.20, critical: 0.05)
    let first = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.15, reset: v14Now.addingTimeInterval(3600)),
    ])
    var result = NotificationEngine.evaluate(
        snapshot: first, previous: nil, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now, calendar: utc
    )
    expectEqual(result.decisions.count, 0, "first observation only sets a baseline")
    expectEqual(result.state.severities["5h"], .low, "baseline severity stored")

    let second = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.12, reset: v14Now.addingTimeInterval(3300), observedAt: v14Now.addingTimeInterval(60)),
    ], observedAt: v14Now.addingTimeInterval(60))
    result = NotificationEngine.evaluate(
        snapshot: second, previous: result.state, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now.addingTimeInterval(60), calendar: utc
    )
    expectEqual(result.decisions.count, 0, "same low band does not notify again")

    let critical = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.03, reset: v14Now.addingTimeInterval(3000), observedAt: v14Now.addingTimeInterval(120)),
    ], observedAt: v14Now.addingTimeInterval(120))
    result = NotificationEngine.evaluate(
        snapshot: critical, previous: result.state, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now.addingTimeInterval(120), calendar: utc
    )
    expectEqual(result.decisions.first?.rule, .lowFiveHour, "critical crossing uses the five-hour rule")
    expect(result.decisions.first?.body.contains("3%") == true, "body states remaining")

    let repeatResult = NotificationEngine.evaluate(
        snapshot: critical, previous: result.state, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now.addingTimeInterval(180), calendar: utc
    )
    expectEqual(repeatResult.decisions.count, 0, "identical refresh is deduplicated")
}

func checkNotificationReset() async throws {
    let prefs = notificationPreferences()
    let thresholds = QuotaThresholds()
    let oldReset = v14Now.addingTimeInterval(60)
    let exhausted = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0, reset: oldReset, observedAt: v14Now),
    ], observedAt: v14Now)
    var result = NotificationEngine.evaluate(
        snapshot: exhausted, previous: nil, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now, calendar: utc
    )
    expectEqual(result.state.severities["5h"], .exhausted, "baseline exhausted")

    let newReset = v14Now.addingTimeInterval(5 * 3600)
    let reset = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 1.0, reset: newReset, observedAt: v14Now.addingTimeInterval(120)),
    ], observedAt: v14Now.addingTimeInterval(120))
    result = NotificationEngine.evaluate(
        snapshot: reset, previous: result.state, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now.addingTimeInterval(120), calendar: utc
    )
    expectEqual(result.decisions.first?.rule, .reset, "confirmed reset notifies")
    expect(result.decisions.first?.body.contains("100%") == true, "reset body reports recovery")

    // Countdown reaching zero without a new observation is not a reset.
    let countdownOnly = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.5, reset: newReset, observedAt: v14Now.addingTimeInterval(120)),
    ], observedAt: v14Now.addingTimeInterval(120))
    let noEvidence = NotificationEngine.evaluate(
        snapshot: countdownOnly, previous: result.state, preferences: prefs, thresholds: thresholds,
        billing: BillingInfo(), providerName: "Claude 1", now: v14Now.addingTimeInterval(3600), calendar: utc
    )
    expectEqual(noEvidence.decisions.count, 0, "a zero countdown alone does not report a reset")
}

func checkNotificationFailure() async throws {
    let prefs = notificationPreferences()
    var state: ProviderAlertState?
    var decisions: [NotificationDecision] = []
    for index in 0..<3 {
        let failed = snapshot(.claudeProSecondary, health: .error, windows: [], observedAt: v14Now)
        let result = NotificationEngine.evaluate(
            snapshot: failed, previous: state, preferences: prefs,
            thresholds: QuotaThresholds(), billing: BillingInfo(),
            providerName: "Claude 2", now: v14Now.addingTimeInterval(Double(index) * 60), calendar: utc
        )
        state = result.state
        decisions = result.decisions
    }
    expectEqual(decisions.first?.rule, .failure, "third consecutive failure notifies once")
    let fourth = NotificationEngine.evaluate(
        snapshot: snapshot(.claudeProSecondary, health: .error, windows: []),
        previous: state, preferences: prefs, thresholds: QuotaThresholds(),
        billing: BillingInfo(), providerName: "Claude 2",
        now: v14Now.addingTimeInterval(240), calendar: utc
    )
    expectEqual(fourth.decisions.count, 0, "unchanged failure is deduplicated")
    let recovered = NotificationEngine.evaluate(
        snapshot: snapshot(.claudeProSecondary, windows: [window("5h", "5-hour", .fiveHour, 0.9)]),
        previous: fourth.state, preferences: prefs, thresholds: QuotaThresholds(),
        billing: BillingInfo(), providerName: "Claude 2",
        now: v14Now.addingTimeInterval(300), calendar: utc
    )
    expectEqual(recovered.state.consecutiveFailures, 0, "recovery clears the failure streak")
}

func checkNotificationPerProviderRules() async throws {
    var prefs = notificationPreferences()
    prefs.providerRules[.claudePro] = [.exhausted]
    expectEqual(prefs.rules(for: .claudePro), [.exhausted], "per-account override")
    expectEqual(prefs.rules(for: .openAI), prefs.rules, "other accounts use global rules")

    let baseline = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.5, reset: v14Now.addingTimeInterval(3600)),
    ])
    let first = NotificationEngine.evaluate(
        snapshot: baseline, previous: nil, preferences: prefs,
        thresholds: QuotaThresholds(), billing: BillingInfo(),
        providerName: "Claude 1", now: v14Now, calendar: utc
    )
    let critical = snapshot(.claudePro, windows: [
        window("5h", "5-hour", .fiveHour, 0.03, reset: v14Now.addingTimeInterval(3000), observedAt: v14Now.addingTimeInterval(60)),
    ], observedAt: v14Now.addingTimeInterval(60))
    let blocked = NotificationEngine.evaluate(
        snapshot: critical, previous: first.state, preferences: prefs,
        thresholds: QuotaThresholds(), billing: BillingInfo(),
        providerName: "Claude 1", now: v14Now.addingTimeInterval(60), calendar: utc
    )
    expectEqual(blocked.decisions.count, 0, "excluded per-account low rule does not notify")

    prefs.providerRules[.claudePro] = [.lowFiveHour]
    let allowed = NotificationEngine.evaluate(
        snapshot: critical, previous: first.state, preferences: prefs,
        thresholds: QuotaThresholds(), billing: BillingInfo(),
        providerName: "Claude 1", now: v14Now.addingTimeInterval(60), calendar: utc
    )
    expectEqual(allowed.decisions.first?.rule, .lowFiveHour, "included per-account rule notifies")
}

func checkNotificationStaleSuppression() async throws {
    let prefs = notificationPreferences()
    let stale = snapshot(.claudePro, health: .stale, windows: [
        window("5h", "5-hour", .fiveHour, 0, observedAt: v14Now.addingTimeInterval(-3600)),
    ])
    let result = NotificationEngine.evaluate(
        snapshot: stale, previous: ProviderAlertState(severities: ["5h": .normal]),
        preferences: prefs, thresholds: QuotaThresholds(), billing: BillingInfo(),
        providerName: "Claude 1", now: v14Now, calendar: utc
    )
    expectEqual(result.decisions.count, 0, "stale data produces no exhaustion notification")
}

func checkNotificationBilling() async throws {
    let prefs = notificationPreferences()
    let billing = BillingInfo(
        enabled: true, amount: 20, cycle: .monthly,
        anchor: v14Now.addingTimeInterval(2 * 86400)
    )
    let baseline = NotificationEngine.evaluate(
        snapshot: snapshot(.claudePro, windows: []), previous: nil,
        preferences: prefs, thresholds: QuotaThresholds(), billing: BillingInfo(),
        providerName: "Claude 1", now: v14Now, calendar: utc
    )
    let result = NotificationEngine.evaluate(
        snapshot: snapshot(.claudePro, windows: [], observedAt: v14Now.addingTimeInterval(60)),
        previous: baseline.state, preferences: prefs, thresholds: QuotaThresholds(),
        billing: billing, providerName: "Claude 1",
        now: v14Now.addingTimeInterval(60), calendar: utc
    )
    expectEqual(result.decisions.first?.rule, .billingSoon, "upcoming charge notifies")
    expect(result.decisions.first?.body.contains("estimate") == true, "billing is labelled an estimate")
}

// MARK: - Power, launch, preferences

func checkPowerPolicy() async throws {
    expectEqual(PowerPolicy.effectiveInterval(base: 300, batteryConscious: false, onBattery: true, lowPowerMode: false), 300, "disabled keeps base")
    expectEqual(PowerPolicy.effectiveInterval(base: 300, batteryConscious: true, onBattery: true, lowPowerMode: false), 900, "battery triples")
    expectEqual(PowerPolicy.effectiveInterval(base: 300, batteryConscious: true, onBattery: false, lowPowerMode: true), 900, "low power triples")
    expectEqual(PowerPolicy.effectiveInterval(base: 1800, batteryConscious: true, onBattery: true, lowPowerMode: false), 1800, "cap")
    expectEqual(PowerPolicy.effectiveInterval(base: 60, batteryConscious: true, onBattery: true, lowPowerMode: false), 300, "minimum")
    expectEqual(PowerPolicy.effectiveInterval(base: 0, batteryConscious: true, onBattery: true, lowPowerMode: false), 0, "off stays off")
}

func checkLaunchScripts() async throws {
    let executable = URL(fileURLWithPath: "/opt/homebrew/bin/claude")
    let work = URL(fileURLWithPath: "/Users/test/My Project", isDirectory: true)
    let primary = ClaudeLaunchCommand.script(profile: .primary, executable: executable, workingDirectory: work)
    expect(primary.contains("env -u CLAUDE_CONFIG_DIR"), "primary unsets the variable")
    expect(primary.contains("'/Users/test/My Project'"), "working directory is quoted")
    expect(!primary.contains("claude1"), "no alias dependency")

    let secondary = ClaudeLaunchCommand.script(profile: .secondary, executable: executable, workingDirectory: work)
    expect(secondary.contains("CLAUDE_CONFIG_DIR="), "secondary sets the variable")
    expect(secondary.contains(".claude-secondary"), "secondary profile path")
    expect(secondary.contains("exec "), "uses exec")

    expectEqual(ClaudeLaunchCommand.shellQuote("a'b"), "'a'\\''b'", "shell quoting")

    let fallback = ClaudeLaunchCommand.resolvedWorkingDirectory(configured: "/definitely/not/here")
    expectEqual(fallback, FileManager.default.homeDirectoryForCurrentUser, "missing working directory falls back to home")
}

private actor V14CountingProvider: QuotaProvider {
    let id: ProviderID
    private var calls = 0

    init(id: ProviderID) { self.id = id }

    func snapshot(now: Date) async -> ProviderSnapshot {
        calls += 1
        return ProviderSnapshot(
            id: id,
            health: .ok,
            windows: [window("w", "Weekly", .weekly, 0.5)],
            observedAt: now,
            provenance: .live
        )
    }

    func count() -> Int { calls }
}

func checkDisabledProvidersAreNotProbed() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("state.json"),
        budget: directory.appendingPathComponent("budget.json"),
        policy: directory.appendingPathComponent("policy.json"),
        antigravityState: directory.appendingPathComponent("ag.json"),
        codexSessions: directory.appendingPathComponent("sessions"),
        claudeLiveCache: directory.appendingPathComponent("claude.json"),
        claudeProbeWorkspace: directory.appendingPathComponent("probe")
    )
    let claude = V14CountingProvider(id: .claudePro)
    let openAI = V14CountingProvider(id: .openAI)
    let aggregator = QuotaAggregator(paths: paths, providers: [claude, openAI])
    let result = await aggregator.refresh(
        now: v14Now,
        manual: false,
        enabled: [.claudePro]
    ) { _ in }
    expectEqual(result.snapshots.map(\.id), [.claudePro], "only the enabled provider is returned")
    expectEqual(await claude.count(), 1, "enabled provider probed once")
    expectEqual(await openAI.count(), 0, "disabled provider is never probed")
}

func checkPerProviderRefresh() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("state.json"),
        budget: directory.appendingPathComponent("budget.json"),
        policy: directory.appendingPathComponent("policy.json"),
        antigravityState: directory.appendingPathComponent("ag.json"),
        codexSessions: directory.appendingPathComponent("sessions"),
        claudeLiveCache: directory.appendingPathComponent("claude.json"),
        claudeProbeWorkspace: directory.appendingPathComponent("probe")
    )
    let claude = V14CountingProvider(id: .claudePro)
    let secondary = V14CountingProvider(id: .claudeProSecondary)
    let aggregator = QuotaAggregator(paths: paths, providers: [claude, secondary])
    _ = await aggregator.refresh(providerID: .claudeProSecondary, now: v14Now, manual: true)
    expectEqual(await claude.count(), 0, "refreshing one account does not probe the other")
    expectEqual(await secondary.count(), 1, "selected provider refreshed once")
}

func checkBillingAcrossDST() async throws {
    var newYork = Calendar(identifier: .gregorian)
    newYork.timeZone = TimeZone(identifier: "America/New_York")!
    var anchorComponents = DateComponents()
    anchorComponents.year = 2026
    anchorComponents.month = 2
    anchorComponents.day = 15
    anchorComponents.hour = 9
    anchorComponents.timeZone = newYork.timeZone
    let anchor = newYork.date(from: anchorComponents)!

    var afterComponents = DateComponents()
    afterComponents.year = 2026
    afterComponents.month = 3
    afterComponents.day = 1
    afterComponents.timeZone = newYork.timeZone
    let after = newYork.date(from: afterComponents)!

    let billing = BillingInfo(enabled: true, amount: 20, cycle: .monthly, anchor: anchor)
    let next = billing.nextRenewal(after: after, calendar: newYork)
    expectEqual(
        newYork.dateComponents([.year, .month, .day, .hour], from: next!),
        DateComponents(year: 2026, month: 3, day: 15, hour: 9),
        "DST change preserves the local billing time"
    )
}

func checkPreferencesRoundTrip() async throws {
    var prefs = AppPreferences()
    prefs.providers.customNames[.claudePro] = "Work"
    prefs.display.compact = true
    prefs.display.collapsed.insert(.claudeProSecondary)
    prefs.menuBarMode = .bothWindows
    prefs.thresholds = QuotaThresholds(low: 0.25, critical: 0.08)
    prefs.notifications.providers = [.claudePro]
    prefs.billing.set(BillingInfo(enabled: true, amount: 20, anchor: v14Now), for: .claudePro)
    prefs.batteryConscious = true
    prefs.shortcut = ShortcutSetting(enabled: true, keyCode: 12, keyLabel: "K", modifiers: [.control, .option])
    prefs.terminal = .iterm
    prefs.launchWorkingDirectory = "~/work"
    prefs.settingsTab = 3
    prefs.alertStore.providers[.claudePro] = ProviderAlertState(
        severities: ["5h": .low],
        lastResetAt: ["5h": v14Now],
        consecutiveFailures: 2,
        lastHealth: .ok,
        notified: ["low.claude-pro.5h": v14Now]
    )

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = try encoder.encode(prefs)
    let decoded = try decoder.decode(AppPreferences.self, from: data)
    expectEqual(decoded, prefs, "preferences round-trip")
    expectEqual(decoded.shortcut.display, "⌃⌥K", "shortcut display")
}
