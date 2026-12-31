import Foundation
import QuotaCore

// MARK: - v2.0: pace, trends, panel model, shared readings

func v20Checks() -> [(String, () async throws -> Void)] {
    [
        ("v20/pace-even-use", checkPaceEvenUse),
        ("v20/pace-runs-out", checkPaceRunsOut),
        ("v20/pace-needs-a-trend", checkPaceNeedsATrend),
        ("v20/pace-refill-and-other-window", checkPaceRefillAndOtherWindow),
        ("v20/unstarted-window", checkUnstartedWindow),
        ("v20/trends-read-history", checkTrendsReadHistory),
        ("v20/trends-recorder", checkTrendsRecorder),
        ("v20/history-other-writer", checkHistoryOtherWriter),
        ("v20/panel-accounts", checkPanelAccounts),
        ("v20/panel-notices", checkPanelNotices),
        ("v20/menu-bar-meter", checkMenuBarMeter),
        ("v20/next-boundary", checkNextBoundary),
        ("v20/controller-pause-over", checkControllerPauseOver),
        ("v20/adopts-shared-reading", checkAdoptsSharedReading),
        ("v20/reading-no-older-than", checkReadingNoOlderThan),
        ("v20/large-output", checkLargeOutput),
        ("v20/login-expiry", checkLoginExpiry),
    ]
}

private let now20 = Date(timeIntervalSince1970: 1_800_000_000) // Fri 15 Jan 2027, 08:00 UTC
private let utc = TimeZone(identifier: "UTC")!
private let british = Locale(identifier: "en_GB")
private let hour: TimeInterval = 3600

private func five(_ left: Double, resetIn: TimeInterval?, observed: Date = now20, group: String? = nil) -> QuotaWindow {
    QuotaWindow(id: "claude.session", label: "5-hour", kind: .fiveHour, remainingFraction: left,
                resetsAt: resetIn.map(now20.addingTimeInterval), windowDuration: 5 * hour,
                observedAt: observed, groupLabel: group)
}

private func week(_ left: Double, resetIn: TimeInterval, id: String = "claude.weekly", group: String? = nil) -> QuotaWindow {
    QuotaWindow(id: id, label: "Weekly", kind: .weekly, remainingFraction: left,
                resetsAt: now20.addingTimeInterval(resetIn), windowDuration: 168 * hour,
                observedAt: now20, groupLabel: group)
}

private func sample(_ hoursAgo: Double, _ left: Double, resetIn: TimeInterval) -> UsageSample {
    UsageSample(at: now20.addingTimeInterval(-hoursAgo * hour), remaining: left, resetsAt: now20.addingTimeInterval(resetIn))
}

private func snapshot(
    _ id: ProviderID, _ windows: [QuotaWindow], health: ProviderHealth = .ok,
    status: String? = nil, login: Date? = nil, badge: String? = nil, observed: Date = now20
) -> ProviderSnapshot {
    ProviderSnapshot(id: id, health: health, statusText: status, windows: windows, observedAt: observed,
                     controllerBadge: badge, provenance: .live, loginExpiresAt: login)
}

func checkPaceEvenUse() {
    // Half of the time is gone and half of the allowance: it lasts to the end.
    let window = week(0.5, resetIn: 84 * hour)
    let samples = stride(from: 84.0, through: 1, by: -1).map { sample($0, 0.5 + 0.5 * $0 / 84, resetIn: 84 * hour) }
    let pace = UsagePace.pace(window, samples: samples, now: now20)
    expectClose(pace.evenRemaining, 0.5, "half of the week is left")
    expectClose(pace.usedPerHour, 0.5 / 84, accuracy: 1e-6, "rate of an even use")
    expectNil(pace.emptyAt, "even use ends at the reset, which is no warning")
    expectClose(pace.remainingAtReset, 0, accuracy: 1e-6, "nothing is left at the reset")
}

func checkPaceRunsOut() {
    // 40 % used in the last hour, 40 % left, two hours to go: empty in one hour.
    let window = five(0.4, resetIn: 2 * hour)
    let pace = UsagePace.pace(window, samples: [sample(1, 0.8, resetIn: 2 * hour), sample(0.5, 0.6, resetIn: 2 * hour)], now: now20)
    expectClose(pace.usedPerHour, 0.4, accuracy: 1e-6, "rate per hour")
    expectClose(pace.emptyAt?.timeIntervalSince(now20), hour, accuracy: 1, "empty after one more hour")
    expectClose(pace.remainingAtReset, 0, "nothing left at the reset")

    // Used up already: the number says so, no projection.
    let empty = UsagePace.pace(five(0, resetIn: 2 * hour), samples: [sample(1, 0.5, resetIn: 2 * hour)], now: now20)
    expectNil(empty.emptyAt, "a used-up window has no projected end")

    // No use lately: it lasts, whatever happened days ago.
    let idle = UsagePace.pace(week(0.3, resetIn: 100 * hour),
                              samples: [sample(60, 0.9, resetIn: 100 * hour), sample(29, 0.3, resetIn: 100 * hour)], now: now20)
    expectClose(idle.usedPerHour, 0, "no use in the look-back")
    expectNil(idle.emptyAt, "an idle account does not run out")
    expectClose(idle.remainingAtReset, 0.3, "the rest stays")
}

func checkPaceNeedsATrend() {
    // A window that began long before the look-back, with one reading only.
    let single = UsagePace.pace(week(0.4, resetIn: 24 * hour), samples: [], now: now20)
    expectNil(single.usedPerHour, "one reading is no trend")
    expectNil(single.emptyAt, "no trend, no projection")
    expectClose(single.evenRemaining, 24.0 / 168, "the even-use mark needs no trend")

    // A window that began within the look-back: its full start is a reading.
    let young = UsagePace.pace(five(0.5, resetIn: 4 * hour), samples: [], now: now20)
    expectClose(young.usedPerHour, 0.5, accuracy: 1e-6, "half gone in the first hour")
    expectClose(young.emptyAt?.timeIntervalSince(now20), hour, accuracy: 1, "so one hour is left")

    let minutes = UsagePace.pace(five(0.9, resetIn: 5 * hour - 300), samples: [], now: now20)
    expectNil(minutes.usedPerHour, "five minutes are too short for a trend")

    let unknown = QuotaWindow(id: "x", label: "Weekly", kind: .weekly, remainingFraction: nil,
                              resetsAt: now20.addingTimeInterval(hour), windowDuration: 168 * hour)
    expectEqual(UsagePace.pace(unknown, samples: [], now: now20), .unknown, "an unmeasured window has no pace")
}

func checkPaceRefillAndOtherWindow() {
    let window = five(0.8, resetIn: 3 * hour)
    // Refilled 30 minutes ago: only the time since then counts, and the full
    // start of the window is not a reading of the new run.
    let refilled = UsagePace.currentRun(window, samples: [sample(1, 0.2, resetIn: 3 * hour), sample(0.5, 1, resetIn: 3 * hour)])
    expectEqual(refilled.count, 2, "the run starts at the refill")
    let pace = UsagePace.pace(window, samples: [sample(1, 0.2, resetIn: 3 * hour), sample(0.5, 1, resetIn: 3 * hour)], now: now20)
    expectClose(pace.usedPerHour, 0.4, accuracy: 1e-6, "rate since the refill")

    // Readings of the previous window never mix in; minutes of rounding do.
    let run = UsagePace.currentRun(window, samples: [
        sample(4, 0.1, resetIn: -2 * hour),
        sample(1, 0.9, resetIn: 3 * hour + 300),
        UsageSample(at: now20.addingTimeInterval(-1800), remaining: 0.85, resetsAt: nil),
    ])
    expectEqual(run.map(\.remaining), [0.9, 0.8], "same window only, then the current reading")
}

func checkUnstartedWindow() {
    expect(UsagePace.isUnstarted(QuotaWindow(
        id: "s", label: "5-hour", kind: .fiveHour, remainingFraction: 1, resetsAt: nil, availability: .inactive
    )), "Claude's inactive session")
    expect(UsagePace.isUnstarted(five(1, resetIn: 5 * hour)), "OpenAI: full, reset one window after the reading")
    expect(!UsagePace.isUnstarted(five(1, resetIn: 4 * hour)), "full but running")
    expect(UsagePace.isUnstarted(five(1, resetIn: nil)), "Antigravity: full, no reset")
    expect(!UsagePace.isUnstarted(five(0.4, resetIn: nil)), "used, reset unknown")
    expect(!UsagePace.isUnstarted(five(0.99, resetIn: 5 * hour)), "used")
    expectNil(UsagePace.evenRemaining(five(1, resetIn: 5 * hour), now: now20), "no even-use mark before the start")
}

func checkTrendsReadHistory() throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let trends = UsageTrends(claudeDirectory: directory, directory: directory)
    let file = directory.appendingPathComponent("claude-work.jsonl")
    let good = #"{"t":"2027-01-15T07:00:00Z","precise":[{"kind":"session","pct":5.2},{"kind":"weekly_all","pct":40.0},{"kind":"weekly_scoped","pct":8.9,"scope":"Fable"}],"windows":[{"id":"claude.session","used_pct":6,"resets_at":"2027-01-15T10:00:00Z"},{"id":"claude.weekly","used_pct":13},{"id":"claude.weekly.fable","used_pct":9}]}"#
    let old = #"{"t":"2027-01-01T07:00:00Z","windows":[{"id":"claude.session","used_pct":50}]}"#
    try TestSupport.writeText([old, "not json", good, ""].joined(separator: "\n"), to: file)

    let windows = trends.windows(for: .claudeWork, now: now20)
    expectEqual(windows["claude.session"]?.count, 1, "readings older than eight days and broken lines are left out")
    expectClose(windows["claude.session"]?.first?.remaining, 0.948, accuracy: 1e-9, "the one-decimal value refines the reading")
    expectClose(windows["claude.weekly"]?.first?.remaining, 0.87, accuracy: 1e-9, "a precise value that disagrees is not used")
    expectClose(windows["claude.weekly.fable"]?.first?.remaining, 0.911, accuracy: 1e-9, "scoped value by its name")
    expect(trends.windows(for: .openAI, now: now20).isEmpty, "a missing file is no history")

    // The older half of the week is in the rotated file.
    try TestSupport.writeText(good.replacingOccurrences(of: "T07:00", with: "T06:00") + "\n", to: directory.appendingPathComponent("claude-work.1.jsonl"))
    try TestSupport.writeText(good + "\n" + good.replacingOccurrences(of: "T07:00", with: "T07:30") + "\n", to: file)
    expectEqual(trends.windows(for: .claudeWork, now: now20)["claude.session"]?.count, 3, "changed file is read again, with the rotated one")
}

func checkTrendsRecorder() throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let recorder = ClaudeUsageHistory(directory: directory, filePrefix: "", provenances: [.live, .controllerTelemetry], skipsUnstarted: true)
    let reading = snapshot(.openAI, [five(1, resetIn: 5 * hour), week(0.72, resetIn: 100 * hour, id: "openai.codex.secondary")])
    expect(recorder.record(reading, profileKey: "openai", metadata: nil, now: now20), "first reading is written")
    expect(!recorder.record(reading, profileKey: "openai", metadata: nil, now: now20), "the same reading is not written twice")
    let windows = UsageTrends(claudeDirectory: directory, directory: directory).windows(for: .openAI, now: now20)
    expectEqual(Set(windows.keys), ["openai.codex.secondary"], "a window that has not started is no history")
    expectClose(windows["openai.codex.secondary"]?.first?.remaining, 0.72, accuracy: 1e-9, "round trip")
}

func checkHistoryOtherWriter() throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let app = ClaudeUsageHistory(directory: directory), probe = ClaudeUsageHistory(directory: directory)
    func reading(_ offset: TimeInterval, _ left: Double) -> ProviderSnapshot {
        let at = now20.addingTimeInterval(offset)
        return snapshot(.claudePro, [five(left, resetIn: 3 * hour, observed: at)], observed: at)
    }
    expect(app.record(reading(0, 0.9), profileKey: "primary", metadata: nil, now: now20), "app writes")
    expect(probe.record(reading(60, 0.8), profileKey: "primary", metadata: nil, now: now20), "probe writes")
    expect(!app.record(reading(60, 0.8), profileKey: "primary", metadata: nil, now: now20), "the app does not repeat the probe's reading")

    // Many writers at once: every line whole, none written twice.
    DispatchQueue.concurrentPerform(iterations: 200) { index in
        let writer = index.isMultiple(of: 2) ? app : ClaudeUsageHistory(directory: directory)
        writer.record(reading(100 + Double(index / 2), Double(index / 2) / 100), profileKey: "primary", metadata: nil, now: now20)
    }
    let lines = try String(contentsOf: app.fileURL(profileKey: "primary"), encoding: .utf8).split(separator: "\n")
    let times = lines.compactMap { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any])?["t"] as? String }
    expectEqual(times.count, lines.count, "no line is broken")
    expectEqual(times, times.sorted(), "in the order of the readings")
    expectEqual(Set(times).count, times.count, "no reading twice")
}

func checkPanelAccounts() {
    var preferences = ProviderPreferences()
    preferences.customNames[.openAI] = "ChatGPT"
    let accounts = PanelModel.accounts(
        snapshots: [
            snapshot(.antigravityClaude, [week(0.9, resetIn: 50 * hour, id: "ag-claude.weekly")]),
            snapshot(.antigravityGemini, [five(1, resetIn: 5 * hour), week(0.34, resetIn: 60 * hour, id: "ag-gemini.weekly")]),
            snapshot(.openAI, [five(0.5, resetIn: hour)]),
            snapshot(.claudeWork, [week(0.91, resetIn: 100 * hour, id: "claude.weekly.fable", group: "Fable"), five(0.9, resetIn: hour), week(0.87, resetIn: 100 * hour)]),
            snapshot(.deepSeek, [], health: .unavailable),
        ],
        preferences: preferences, now: now20
    )
    expectEqual(accounts.map(\.id), [.claudeWork, .openAI, .antigravityGemini], "enabled accounts in the owner's order, both pools as one")
    expectEqual(accounts.map(\.title), ["Claude Work", "ChatGPT", "Google AI Pro"], "titles")
    expectEqual(accounts[0].lanes.map(\.label), [nil, "Fable"], "the account's own limits come first")
    expectNil(accounts[0].lanes[1].five, "Fable has no 5-hour window")
    expectEqual(accounts[2].lanes.map(\.label), ["Gemini", "Claude & GPT"], "both pools are named")

    preferences.enabled.remove(.antigravityGemini)
    let one = PanelModel.accounts(snapshots: [snapshot(.antigravityClaude, [week(0.9, resetIn: hour)])], preferences: preferences, now: now20)
    expectEqual(one.first?.lanes.map(\.label), ["Claude & GPT"], "one pool can be shown alone")

    let monthly = QuotaWindow(id: "m", label: "Monthly", kind: .monthly, remainingFraction: 0.4, resetsAt: nil)
    expectEqual(PanelModel.lanes(of: snapshot(.openAI, [monthly]), preferences: preferences).first?.week?.id, "m", "a plan that counts by month is shown too")
}

func checkPanelNotices() {
    func notices(_ value: ProviderSnapshot, _ trends: UsageTrends.Windows = [:]) -> [PanelNotice] {
        PanelModel.accounts(snapshots: [value], preferences: ProviderPreferences(), trends: [value.id: trends],
                            now: now20, locale: british, timeZone: utc).first?.notices ?? []
    }
    expect(notices(snapshot(.claudePro, [five(0.9, resetIn: hour)])).isEmpty, "nothing to say about a quiet account")
    let fast = notices(snapshot(.claudePro, [five(0.4, resetIn: 2 * hour)]), ["claude.session": [sample(1, 0.8, resetIn: 2 * hour)]])
    expectEqual(fast.map(\.text), ["At this pace the 5-hour window runs out today at 09:00"], "projection")
    let both = notices(
        snapshot(.claudePro, [five(0.4, resetIn: 2 * hour), week(0.3, resetIn: 100 * hour)]),
        ["claude.session": [sample(1, 0.8, resetIn: 2 * hour)], "claude.weekly": [sample(24, 0.6, resetIn: 100 * hour)]]
    )
    expectEqual(both.map(\.text), ["Runs out at this pace: 5 hours 09:00, week Sat 08:00"], "both windows in one line")
    let login = notices(snapshot(.claudeProSecondary, [five(0.9, resetIn: hour)], login: now20.addingTimeInterval(4 * 24 * hour)))
    expectEqual(login.map(\.text), ["Login expires Tue at 08:00"], "login end within five days")
    expect(login.allSatisfy(\.isWarning), "a login end is a warning")
    expect(notices(snapshot(.claudePro, [five(0.9, resetIn: hour)], login: now20.addingTimeInterval(6 * 24 * hour))).isEmpty, "a later login end is not mentioned")
    expectEqual(notices(snapshot(.claudePro, [], health: .authRequired)).map(\.kind), [.signIn], "signed out")

    let old = snapshot(.openAI, [week(0.5, resetIn: 50 * hour)], observed: now20.addingTimeInterval(-3 * hour))
    expectEqual(notices(old).map(\.text), ["Last reading 3h ago"], "an old reading says how old it is")
    expectEqual(QuotaFormat.moment(now20.addingTimeInterval(20 * hour), now: now20, locale: british, timeZone: utc), "tomorrow at 04:00", "tomorrow")
    expectEqual(QuotaFormat.moment(now20.addingTimeInterval(240 * hour), now: now20, brief: true, locale: british, timeZone: utc), "25 Jan", "a brief far date has no time")
    expect(notices(old).allSatisfy { !$0.isWarning }, "an old reading is no warning")
}

func checkMenuBarMeter() {
    var preferences = ProviderPreferences()
    preferences.menuBarVisible.remove(.openAI)
    let levels = MenuBarMeter.levels(
        snapshots: [
            snapshot(.claudePro, [five(0.9, resetIn: hour), week(0.15, resetIn: 50 * hour)]),
            snapshot(.claudeWork, [five(0.8, resetIn: hour), week(0, resetIn: 50 * hour, id: "claude.weekly.fable", group: "Fable")]),
            snapshot(.claudeProSecondary, [five(0.5, resetIn: hour)], observed: now20.addingTimeInterval(-2 * hour)),
        ],
        preferences: preferences, thresholds: QuotaThresholds(), now: now20
    )
    expectEqual(levels.map(\.provider), [.claudePro, .claudeProSecondary, .claudeWork, .antigravityGemini, .antigravityClaude], "one bar per visible account")
    expectClose(levels[0].remaining, 0.15, "the tightest window counts")
    expectEqual(levels[0].severity, .low, "its severity")
    expectNil(levels[1].remaining, "an old reading shows no level")
    expectClose(levels[2].remaining, 0.8, "a limit for one model does not empty the account")

    // With several limits OpenAI names every one of them.
    let several = snapshot(.openAI, [
        week(0.6, resetIn: 50 * hour, id: "openai.codex.secondary", group: "codex"),
        week(0.1, resetIn: 50 * hour, id: "openai.codex-mini.secondary", group: "codex-mini"),
    ])
    let named = MenuBarMeter.levels(snapshots: [several], preferences: ProviderPreferences(), thresholds: QuotaThresholds(), now: now20)
    expectClose(named.first { $0.provider == .openAI }?.remaining, 0.6, "the main limit counts")
}

func checkNextBoundary() {
    let snapshots = [
        snapshot(.claudePro, [five(0, resetIn: 2 * hour), week(0.5, resetIn: 50 * hour)]),
        snapshot(.openAI, [five(1, resetIn: 5 * hour)]),
        snapshot(.deepSeek, [five(0.5, resetIn: hour)]),
        snapshot(.claudeWork, [five(0.5, resetIn: -hour)]),
    ]
    let next = ResetSummary.nextBoundary(snapshots: snapshots, preferences: ProviderPreferences(), now: now20)
    expectClose(next?.timeIntervalSince(now20), 2 * hour, "the used-up window counts, disabled, past and unstarted ones do not")
    expectNil(ResetSummary.nextBoundary(snapshots: [snapshots[1]], preferences: ProviderPreferences(), now: now20), "nothing to wait for")
}

func checkControllerPauseOver() {
    func badge(_ until: TimeInterval) -> String? {
        ClaudeControllerScope.from(
            scopes: ["provider:claude-agent": ["status": "exhausted", "until": now20.addingTimeInterval(until).timeIntervalSince1970 * 1000]],
            now: now20
        ).badge
    }
    expectNotNil(badge(hour), "a running pause has a badge")
    expectNil(badge(-hour), "a pause that is over has none")
}

private final class CountingSource: ClaudeLiveSource, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
    private func increment() { lock.lock(); calls += 1; lock.unlock() }
    func probe(now: Date) async -> ClaudeProbeOutcome {
        increment()
        return .success(reading(at: now, left: 0.5))
    }
}

private func reading(at date: Date, left: Double) -> ClaudeLiveReading {
    ClaudeLiveReading(capturedAt: date, windows: [ClaudeLiveWindow(
        id: "claude.weekly", label: "Weekly", kind: .weekly, remainingFraction: left,
        resetsAt: now20.addingTimeInterval(100 * hour), availability: .measured
    )])
}

private func provider(_ directory: URL, _ source: CountingSource, adopts: Bool) -> ClaudeLiveProvider {
    ClaudeLiveProvider(
        controllerStateURL: directory.appendingPathComponent("state.json"),
        cacheURL: directory.appendingPathComponent("claude-usage.json"),
        source: source, circuitBreaker: ClaudeLiveCircuitBreaker(), probeInterval: 900, adoptsSharedReadings: adopts
    )
}

func checkAdoptsSharedReading() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = ClaudeLiveCache(fileURL: directory.appendingPathComponent("claude-usage.json"))
    try cache.save(reading(at: now20.addingTimeInterval(-300), left: 0.7))

    let source = CountingSource()
    let app = provider(directory, source, adopts: true)
    let first = await app.snapshot(now: now20)
    expectEqual(source.count, 0, "a five-minute-old reading of another process is good enough")
    expectEqual(first.health, .ok, "and it is current")
    expectClose(first.windows.first?.remainingFraction, 0.7, "its value")
    _ = await app.snapshot(now: now20.addingTimeInterval(660))
    expectEqual(source.count, 1, "the cadence goes on from that reading")

    let own = CountingSource()
    _ = await provider(directory, own, adopts: false).snapshot(now: now20)
    expectEqual(own.count, 1, "--probe always reads for itself")

    try cache.save(reading(at: now20.addingTimeInterval(-1200), left: 0.7))
    let late = CountingSource()
    _ = await provider(directory, late, adopts: true).snapshot(now: now20)
    expectEqual(late.count, 1, "an older reading does not delay the next probe")
}

func checkReadingNoOlderThan() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let source = CountingSource()
    let claude = provider(directory, source, adopts: false)
    _ = await claude.snapshot(now: now20)
    claude.requestProbe(ifOlderThan: 180)
    _ = await claude.snapshot(now: now20.addingTimeInterval(120))
    expectEqual(source.count, 1, "two minutes old is recent enough")
    claude.requestProbe(ifOlderThan: 180)
    _ = await claude.snapshot(now: now20.addingTimeInterval(200))
    expectEqual(source.count, 2, "older than three minutes is read again")
    _ = await claude.snapshot(now: now20.addingTimeInterval(500))
    expectEqual(source.count, 2, "the request holds for one refresh only")
}

func checkLargeOutput() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "head -c 300000 /dev/zero | tr '\\0' x; echo problem >&2; exit 3"]
    let result = try BoundedProcess.run(process, timeout: 10)
    expect(!result.timedOut, "output beyond the pipe's size does not block the child")
    expectEqual(result.stdout.count, 300_000, "all of it arrives")
    expectEqual(String(decoding: result.stderr, as: UTF8.self), "problem\n", "standard error is kept apart")
    expectEqual(result.status, 3, "exit status")

    // A helper that outlives the command and keeps its output open.
    let parent = Process()
    parent.executableURL = URL(fileURLWithPath: "/bin/sh")
    parent.arguments = ["-c", "echo done; sleep 4 &"]
    let start = Date()
    let early = try BoundedProcess.run(parent, timeout: 10)
    expectEqual(String(decoding: early.stdout, as: UTF8.self), "done\n", "what the command wrote is there")
    expect(Date().timeIntervalSince(start) < 3, "the helper does not hold up the reading")
}

func checkLoginExpiry() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let value = snapshot(.claudePro, [five(0.5, resetIn: hour)], login: now20)
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    let copy = try decoder.decode(ProviderSnapshot.self, from: encoder.encode(value))
    expectEqual(copy.loginExpiresAt, now20, "round trip")
    expectEqual(SnapshotFreshness.resolved(value, now: now20.addingTimeInterval(24 * hour)).loginExpiresAt, now20, "kept when the reading ages")
    expectEqual(value.replacing(subtitle: "Pro", appendingDetails: []).loginExpiresAt, now20, "kept when metadata is added")
}
