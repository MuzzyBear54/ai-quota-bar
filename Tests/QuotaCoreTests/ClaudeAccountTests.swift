import Foundation
import QuotaCore

func claudeAccountChecks() -> [(String, () async throws -> Void)] {
    [
        ("accounts/status-line-parse", checkStatusLineParsing),
        ("accounts/status-line-attribution", checkStatusLineAttribution),
        ("accounts/status-line-freshness", checkStatusLineFreshness),
        ("accounts/child-environment", checkClaudeChildEnvironment),
        ("accounts/paths-are-separate", checkProfilePathsAreSeparate),
        ("accounts/provider-prefers-status-line", checkProviderPrefersStatusLine),
        ("accounts/newer-probe-wins", checkNewerProbeWins),
        ("accounts/status-line-when-probe-fails", checkStatusLineWhenProbeFails),
        ("accounts/secondary-never-controller", checkSecondaryNeverUsesController),
        ("accounts/secondary-cache-isolation", checkSecondaryCacheIsolation),
        ("accounts/secondary-stale-status-line", checkSecondaryStaleStatusLine),
        ("accounts/credential-expiry-parsed", checkCredentialExpiryParsed),
        ("accounts/aggregator-registers-both", checkAggregatorRegistersBothClaudeAccounts),
        ("accounts/reset-crossing-clears", checkStatusLineResetCrossing),
    ]
}

private let accountNow = TestSupport.epoch

private func iso(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
}

private func statusLineJSON(
    profile: String = "primary",
    writtenAt: Date,
    fiveUsed: Double? = 10,
    fiveReset: Date? = nil,
    weeklyUsed: Double? = 20,
    weeklyReset: Date? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "schema": 1,
        "profile": profile,
        "written_at": iso(writtenAt),
        "model_id": "claude-opus-5-5",
        "model_name": "Opus 5.5",
        "claude_version": "2.1.330",
    ]
    if let fiveUsed {
        var window: [String: Any] = ["used_percentage": fiveUsed]
        if let fiveReset { window["resets_at"] = fiveReset.timeIntervalSince1970 }
        object["five_hour"] = window
    }
    if let weeklyUsed {
        var window: [String: Any] = ["used_percentage": weeklyUsed]
        if let weeklyReset { window["resets_at"] = weeklyReset.timeIntervalSince1970 }
        object["seven_day"] = window
    }
    return object
}

private func statusLineSource(
    _ directory: URL,
    profile: String = "primary"
) -> (URL, ClaudeStatusLineSource) {
    let url = directory.appendingPathComponent("\(profile).json")
    return (url, ClaudeStatusLineSource(fileURL: url, expectedProfile: profile))
}

// MARK: - Parsing

func checkStatusLineParsing() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reset = accountNow.addingTimeInterval(3600)
    let (url, source) = statusLineSource(directory)
    try TestSupport.writeJSON(
        statusLineJSON(writtenAt: accountNow, fiveUsed: 94, fiveReset: reset, weeklyUsed: 6),
        to: url
    )

    guard let reading = source.load(now: accountNow) else {
        expect(false, "status-line reading loads")
        return
    }
    expectEqual(reading.profile, "primary", "profile is preserved")
    expectEqual(reading.modelName, "Opus 5.5", "model name parsed")
    let windows = reading.windows()
    expectEqual(windows.count, 2, "two windows converted")
    expectEqual(windows.first?.id, "claude.session", "5-hour id")
    expectClose(windows.first?.remainingFraction, 0.06, "remaining = 1 - used")
    expectEqual(windows.first?.resetsAt, reset, "epoch seconds decoded")
    let weekly = windows.first { $0.id == "claude.weekly" }
    expectClose(weekly?.remainingFraction, 0.94, "weekly remaining")
    expectEqual(weekly?.kind, .weekly, "weekly kind")
}

func checkStatusLineAttribution() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }

    // A secondary file must never satisfy the primary source.
    let (primaryURL, primarySource) = statusLineSource(directory, profile: "primary")
    try TestSupport.writeJSON(
        statusLineJSON(profile: "secondary", writtenAt: accountNow),
        to: primaryURL
    )
    expectNil(primarySource.load(now: accountNow), "wrong profile is rejected")

    // Correct profile, wrong file path: still absent.
    let (secondaryURL, _) = statusLineSource(directory, profile: "secondary")
    let wrongSource = ClaudeStatusLineSource(fileURL: secondaryURL, expectedProfile: "primary")
    expectNil(wrongSource.load(now: accountNow), "missing file is rejected")

    // Malformed JSON.
    let malformed = directory.appendingPathComponent("malformed.json")
    try TestSupport.writeText("{not json", to: malformed)
    expectNil(
        ClaudeStatusLineSource(fileURL: malformed, expectedProfile: "primary").load(now: accountNow),
        "malformed JSON is rejected"
    )

    // No rate limits at all.
    let empty = directory.appendingPathComponent("empty.json")
    try TestSupport.writeJSON(
        statusLineJSON(writtenAt: accountNow, fiveUsed: nil, weeklyUsed: nil),
        to: empty
    )
    expectNil(
        ClaudeStatusLineSource(fileURL: empty, expectedProfile: "primary").load(now: accountNow),
        "a snapshot without rate limits is not a reading"
    )

    // Future-dated beyond tolerance.
    let future = directory.appendingPathComponent("future.json")
    try TestSupport.writeJSON(
        statusLineJSON(writtenAt: accountNow.addingTimeInterval(600)),
        to: future
    )
    expectNil(
        ClaudeStatusLineSource(fileURL: future, expectedProfile: "primary").load(now: accountNow),
        "future-dated reading is rejected"
    )

    // Symlinks are never followed.
    let target = directory.appendingPathComponent("target.json")
    try TestSupport.writeJSON(statusLineJSON(writtenAt: accountNow), to: target)
    let link = directory.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    expectNil(
        ClaudeStatusLineSource(fileURL: link, expectedProfile: "primary").load(now: accountNow),
        "symlinked cache is rejected"
    )
}

func checkStatusLineFreshness() async throws {
    let fresh = ClaudeStatusLineReading(
        profile: "primary",
        writtenAt: accountNow.addingTimeInterval(-5 * 60),
        fiveHour: ClaudeStatusLineWindow(usedPercentage: 10, resetsAt: nil)
    )
    expect(ClaudeStatusLineSource.isFresh(fresh, now: accountNow), "5 minutes is fresh")

    let old = ClaudeStatusLineReading(
        profile: "primary",
        writtenAt: accountNow.addingTimeInterval(-16 * 60),
        fiveHour: ClaudeStatusLineWindow(usedPercentage: 10, resetsAt: nil)
    )
    expect(!ClaudeStatusLineSource.isFresh(old, now: accountNow), "16 minutes is stale")

    let slightlyFuture = ClaudeStatusLineReading(
        profile: "primary",
        writtenAt: accountNow.addingTimeInterval(60),
        fiveHour: ClaudeStatusLineWindow(usedPercentage: 10, resetsAt: nil)
    )
    expect(
        ClaudeStatusLineSource.isFresh(slightlyFuture, now: accountNow),
        "small clock skew is tolerated"
    )
}

// MARK: - Process environment

func checkClaudeChildEnvironment() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }

    let primary = ClaudeCLIProbe.childEnvironment(configDirectory: nil)
    expectNil(primary["CLAUDE_CONFIG_DIR"], "primary probe never inherits a config dir")

    let secondary = ClaudeCLIProbe.childEnvironment(configDirectory: directory)
    expectEqual(
        secondary["CLAUDE_CONFIG_DIR"],
        directory.path,
        "secondary probe selects its own config dir"
    )
    expectEqual(secondary["HOME"], ProcessInfo.processInfo.environment["HOME"], "HOME is preserved")
    expectNil(secondary["ANTHROPIC_API_KEY"], "API-key variables are not passed")
}

// MARK: - Paths

func checkProfilePathsAreSeparate() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("state.json"),
        budget: directory.appendingPathComponent("budget.json"),
        policy: directory.appendingPathComponent("policy.json"),
        antigravityState: directory.appendingPathComponent("ag.json"),
        codexSessions: directory.appendingPathComponent("sessions"),
        claudeLiveCache: directory.appendingPathComponent("claude-usage.json"),
        claudeProbeWorkspace: directory.appendingPathComponent("claude-probe")
    )

    expect(
        paths.claudeLiveCache.path != paths.claudeSecondaryCache.path,
        "primary and secondary caches are distinct"
    )
    expect(
        paths.claudeProbeWorkspace.path != paths.claudeSecondaryProbeWorkspace.path,
        "primary and secondary probe workspaces are distinct"
    )
    expect(
        paths.claudeStatusLineDirectory.path.hasSuffix("/statusline"),
        "status-line directory is app-owned"
    )

    let home = directory.appendingPathComponent("home", isDirectory: true)
    let primary = ClaudeProfile.primary(
        cacheURL: paths.claudeLiveCache,
        probeWorkspaceURL: paths.claudeProbeWorkspace,
        statusLineURL: paths.claudeStatusLineDirectory.appendingPathComponent("primary.json"),
        home: home
    )
    let secondary = ClaudeProfile.secondary(
        cacheURL: paths.claudeSecondaryCache,
        probeWorkspaceURL: paths.claudeSecondaryProbeWorkspace,
        statusLineURL: paths.claudeStatusLineDirectory.appendingPathComponent("secondary.json"),
        home: home
    )
    expectEqual(primary.environmentConfigDirectory, nil, "primary leaves the env var unset")
    expectEqual(
        secondary.environmentConfigDirectory?.lastPathComponent,
        ".claude-secondary",
        "secondary sets its own config dir"
    )
    expect(primary.usesControllerFallback, "primary may use controller telemetry")
    expect(!secondary.usesControllerFallback, "secondary never uses controller telemetry")
}

// MARK: - Provider behaviour

private func probeReading(
    fiveUsed: Int = 50,
    weeklyUsed: Int = 20,
    resetsAt: Date,
    capturedAt: Date = accountNow
) -> ClaudeLiveReading {
    ClaudeLiveReading(
        capturedAt: capturedAt,
        windows: [
            ClaudeLiveWindow(
                id: "claude.session",
                label: "5-hour",
                kind: .fiveHour,
                remainingFraction: 1 - Double(fiveUsed) / 100,
                resetsAt: resetsAt,
                availability: .measured
            ),
            ClaudeLiveWindow(
                id: "claude.weekly",
                label: "Weekly",
                kind: .weekly,
                remainingFraction: 1 - Double(weeklyUsed) / 100,
                resetsAt: resetsAt,
                availability: .measured
            ),
            ClaudeLiveWindow(
                id: "claude.weekly.opus",
                label: "Weekly · Opus",
                kind: .weekly,
                remainingFraction: 0.70,
                resetsAt: resetsAt,
                availability: .measured,
                groupLabel: "Opus"
            ),
        ]
    )
}

private func makeProvider(
    profile: ClaudeProfile,
    source: any ClaudeLiveSource,
    controllerURL: URL,
    id: ProviderID = .claudePro
) -> ClaudeLiveProvider {
    ClaudeLiveProvider(
        id: id,
        profile: profile,
        controllerStateURL: controllerURL,
        cacheURL: profile.cacheURL,
        source: source,
        circuitBreaker: ClaudeLiveCircuitBreaker(),
        probeInterval: 0,
        probeWorkspaceURL: profile.probeWorkspaceURL
    )
}

func checkProviderPrefersStatusLine() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reset = accountNow.addingTimeInterval(3600)
    let statusURL = directory.appendingPathComponent("primary.json")
    try TestSupport.writeJSON(
        statusLineJSON(writtenAt: accountNow.addingTimeInterval(-60), fiveUsed: 10, fiveReset: reset, weeklyUsed: 20, weeklyReset: reset),
        to: statusURL
    )
    let profile = ClaudeProfile.primary(
        cacheURL: directory.appendingPathComponent("cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe"),
        statusLineURL: statusURL
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.success(probeReading(resetsAt: reset, capturedAt: accountNow.addingTimeInterval(-300)))),
        controllerURL: directory.appendingPathComponent("state.json")
    )
    let snapshot = await provider.snapshot(now: accountNow)
    expectEqual(snapshot.health, .ok, "fresh status line keeps the card live")
    expectEqual(snapshot.provenance, .live, "status line is live provenance")
    expectEqual(snapshot.subtitle, "Pro · $20/mo", "subscription is labelled")
    expectEqual(snapshot.windows.count, 3, "status line windows plus the model-scoped probe window")
    let five = snapshot.windows.first { $0.id == "claude.session" }
    expectClose(five?.remainingFraction, 0.90, "5-hour comes from the status line")
    let opus = snapshot.windows.first { $0.id == "claude.weekly.opus" }
    expectNotNil(opus, "model-scoped weekly survives the merge")
    expect(
        snapshot.sourceSummary?.contains("status line") == true,
        "source names the status line"
    )
    expect(
        snapshot.details.contains { $0.id == "claude.profile" && $0.value.contains(".claude") },
        "profile attribution is shown"
    )
}

func checkNewerProbeWins() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reset = accountNow.addingTimeInterval(3600)
    let statusURL = directory.appendingPathComponent("primary.json")
    try TestSupport.writeJSON(
        statusLineJSON(
            writtenAt: accountNow.addingTimeInterval(-10 * 60),
            fiveUsed: 90,
            fiveReset: reset,
            weeklyUsed: 90,
            weeklyReset: reset
        ),
        to: statusURL
    )
    let profile = ClaudeProfile.primary(
        cacheURL: directory.appendingPathComponent("cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe"),
        statusLineURL: statusURL
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.success(probeReading(resetsAt: reset, capturedAt: accountNow))),
        controllerURL: directory.appendingPathComponent("state.json")
    )
    let snapshot = await provider.snapshot(now: accountNow)
    let five = snapshot.windows.first { $0.id == "claude.session" }
    expectClose(five?.remainingFraction, 0.50, "a newer /usage probe wins over an older status line")
    expect(
        snapshot.sourceSummary?.contains("status line") == true,
        "both sources are still disclosed"
    )
}

func checkStatusLineWhenProbeFails() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let statusURL = directory.appendingPathComponent("primary.json")
    try TestSupport.writeJSON(
        statusLineJSON(writtenAt: accountNow.addingTimeInterval(-120), fiveUsed: 30, weeklyUsed: 40),
        to: statusURL
    )
    let profile = ClaudeProfile.primary(
        cacheURL: directory.appendingPathComponent("cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe"),
        statusLineURL: statusURL
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.failure("fixture live unavailable")),
        controllerURL: directory.appendingPathComponent("state.json")
    )
    let snapshot = await provider.snapshot(now: accountNow)
    expectEqual(snapshot.health, .ok, "status line still supplies a live reading")
    expectEqual(snapshot.windows.count, 2, "both status-line windows are shown")
    expect(
        snapshot.details.contains { $0.id == "claude.live-fallback" && $0.value.contains("unavailable") },
        "the failed probe is disclosed, not hidden"
    )
}

func checkSecondaryNeverUsesController() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let stateURL = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: accountNow,
            fiveHourResetsAt: accountNow.addingTimeInterval(3600),
            sevenDayResetsAt: accountNow.addingTimeInterval(86400)
        ),
        to: stateURL
    )
    let profile = ClaudeProfile.secondary(
        cacheURL: directory.appendingPathComponent("secondary-cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe-secondary"),
        statusLineURL: directory.appendingPathComponent("secondary.json")
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.failure("fixture unavailable")),
        controllerURL: stateURL,
        id: .claudeProSecondary
    )
    let snapshot = await provider.snapshot(now: accountNow)
    expectEqual(snapshot.id, .claudeProSecondary, "secondary id")
    expectEqual(snapshot.health, .unavailable, "no controller fallback for the secondary account")
    expectEqual(snapshot.windows.count, 0, "no windows are invented")
    expectEqual(snapshot.provenance, .none, "no provenance is claimed")
    expect(
        snapshot.sourceSummary?.contains("controller") == false,
        "controller telemetry is never claimed for the secondary account"
    )
}

func checkSecondaryCacheIsolation() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let primaryCache = directory.appendingPathComponent("claude-usage.json")
    // A valid primary cache must not be visible to the secondary provider.
    try TestSupport.writeJSON(
        [
            "capturedAt": iso(accountNow),
            "windows": [
                [
                    "id": "claude.session",
                    "label": "5-hour",
                    "kind": "5h",
                    "remainingFraction": 0.5,
                    "availability": "measured",
                ],
            ],
        ],
        to: primaryCache
    )
    let profile = ClaudeProfile.secondary(
        cacheURL: directory.appendingPathComponent("secondary-cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe-secondary"),
        statusLineURL: directory.appendingPathComponent("secondary.json")
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.failure("fixture unavailable")),
        controllerURL: directory.appendingPathComponent("state.json"),
        id: .claudeProSecondary
    )
    let snapshot = await provider.snapshot(now: accountNow)
    expectEqual(snapshot.windows.count, 0, "primary cache is not reused for the secondary account")
}

func checkSecondaryStaleStatusLine() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let statusURL = directory.appendingPathComponent("secondary.json")
    try TestSupport.writeJSON(
        statusLineJSON(
            profile: "secondary",
            writtenAt: accountNow.addingTimeInterval(-30 * 60),
            fiveUsed: 60,
            weeklyUsed: 30
        ),
        to: statusURL
    )
    let profile = ClaudeProfile.secondary(
        cacheURL: directory.appendingPathComponent("secondary-cache.json"),
        probeWorkspaceURL: directory.appendingPathComponent("probe-secondary"),
        statusLineURL: statusURL
    )
    let provider = makeProvider(
        profile: profile,
        source: FixedClaudeSource(.failure("fixture unavailable")),
        controllerURL: directory.appendingPathComponent("state.json"),
        id: .claudeProSecondary
    )
    let snapshot = await provider.snapshot(now: accountNow)
    expectEqual(snapshot.health, .stale, "stale status line is labelled stale")
    expectEqual(snapshot.windows.count, 2, "stale windows keep their values")
    expectEqual(snapshot.provenance, .cached, "stale status line is cached provenance")
    expect(
        snapshot.statusText?.contains("Stale") == true,
        "status text says stale"
    )
}

func checkCredentialExpiryParsed() async throws {
    let expiry = accountNow.addingTimeInterval(30 * 86400)
    let envelope: [String: Any] = [
        "is_error": false,
        "local_command": "usage",
        "num_turns": 0,
        "total_cost_usd": 0,
        "credential_expires_at": iso(expiry),
        "usage": [
            "input_tokens": 0,
            "output_tokens": 0,
        ],
        "result": "Current session: 10% used · resets Jan 15 at 9:00am (UTC)\nCurrent week (all models): 20% used · resets Jan 16 at 9:00am (UTC)",
    ]
    let data = try JSONSerialization.data(withJSONObject: envelope)
    let result = ClaudeUsageParser.parse(
        data: data,
        capturedAt: accountNow,
        now: accountNow,
        timeZone: TimeZone(identifier: "UTC")!
    )
    guard case .success(let reading) = result else {
        expect(false, "envelope with credential expiry parses")
        return
    }
    expectEqual(reading.credentialExpiresAt, expiry, "credential expiry is parsed without tokens")
}

// MARK: - Aggregation

func checkAggregatorRegistersBothClaudeAccounts() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("state.json"),
        budget: directory.appendingPathComponent("budget.json"),
        policy: directory.appendingPathComponent("policy.json"),
        antigravityState: directory.appendingPathComponent("ag.json"),
        codexSessions: directory.appendingPathComponent("sessions"),
        claudeLiveCache: directory.appendingPathComponent("claude-usage.json"),
        claudeProbeWorkspace: directory.appendingPathComponent("probe")
    )
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: accountNow,
            fiveHourResetsAt: accountNow.addingTimeInterval(3600),
            sevenDayResetsAt: accountNow.addingTimeInterval(86400)
        ),
        to: paths.availabilityState
    )

    let aggregator = QuotaAggregator(
        paths: paths,
        codex: FixedCodexSource(reading: Fixtures.liveCodexReading()),
        claude: FixedClaudeSource(.failure("fixture unavailable")),
        claudeCircuitBreaker: ClaudeLiveCircuitBreaker()
    )
    expectNotNil(aggregator.claudeProvider, "primary provider reference")
    expectNotNil(aggregator.claudeSecondaryProvider, "secondary provider reference")
    expect(
        aggregator.providers.filter { $0 is ClaudeLiveProvider }.count == 3,
        "three Claude providers are registered (Claude 1, Claude 2, Claude Work)"
    )
    expectNotNil(aggregator.claudeWorkProvider, "Claude Work provider reference")

    let result = await aggregator.refresh(now: accountNow)
    let ids = result.snapshots.map(\.id)
    expect(ids.contains(.claudePro), "primary snapshot present")
    expect(ids.contains(.claudeProSecondary), "secondary snapshot present")
    expectEqual(ids, ProviderID.allCases, "order stays ProviderID.allCases")
    expectEqual(result.snapshots.count, ProviderID.allCases.count, "one snapshot per provider")
}

func checkStatusLineResetCrossing() async throws {
    let reset = accountNow.addingTimeInterval(60)
    let reading = ClaudeStatusLineReading(
        profile: "primary",
        writtenAt: accountNow.addingTimeInterval(-60),
        fiveHour: ClaudeStatusLineWindow(usedPercentage: 100, resetsAt: reset),
        sevenDay: ClaudeStatusLineWindow(usedPercentage: 10, resetsAt: accountNow.addingTimeInterval(86400))
    )
    let profile = ClaudeProfile.primary(
        cacheURL: URL(fileURLWithPath: "/dev/null"),
        probeWorkspaceURL: URL(fileURLWithPath: "/dev/null"),
        statusLineURL: URL(fileURLWithPath: "/dev/null")
    )
    let provider = ClaudeLiveProvider(
        id: .claudePro,
        profile: profile,
        controllerStateURL: URL(fileURLWithPath: "/dev/null"),
        cacheURL: URL(fileURLWithPath: "/dev/null"),
        source: FixedClaudeSource(.failure("fixture")),
        circuitBreaker: ClaudeLiveCircuitBreaker(),
        probeInterval: 0
    )
    // Directly exercise the mapping via a snapshot built from a fake status
    // line is covered above; here verify the display-time reset rule that the
    // UI applies to the resulting window.
    let window = QuotaWindow(
        id: "claude.session",
        label: "5-hour",
        kind: .fiveHour,
        remainingFraction: 0,
        resetsAt: reading.fiveHour?.resetsAt,
        observedAt: reading.writtenAt,
        availability: .measured
    )
    let snapshot = ProviderSnapshot(
        id: .claudePro,
        health: .ok,
        windows: [window],
        observedAt: reading.writtenAt,
        provenance: .live
    )
    let resolved = SnapshotFreshness.resolved(snapshot, now: accountNow.addingTimeInterval(120))
    expectNil(resolved.windows.first?.remainingFraction, "reset-passed window shows no value")
    expectEqual(resolved.health, .stale, "reset-passed card is stale, not live")
    _ = provider
}
