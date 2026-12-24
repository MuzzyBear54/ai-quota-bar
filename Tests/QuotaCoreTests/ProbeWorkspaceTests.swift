import Foundation
import QuotaCore

// v1.2 stream A: stable probe workspace, legacy cleanup, cadence and gate.

func v12ClaudeChecks() -> [(String, () async throws -> Void)] {
    [
        ("v12/claude-workspace", checkProbeWorkspacePrepare),
        ("v12/claude-cli-invocation", checkProbeInvocation),
        ("v12/claude-legacy-cleanup", checkLegacyCleanup),
        ("v12/claude-legacy-cleanup-refusals", checkLegacyCleanupRefusals),
        ("v12/claude-probe-policy", checkProbePolicyDecisions),
        ("v12/claude-gate-force", checkGateForce),
        ("v12/claude-provider-cadence", checkProviderCadence),
        ("v12/claude-explicit-floor", checkExplicitFloor),
        ("v12/claude-request-probe-now", checkRequestProbeNow),
        ("v12/claude-single-flight", checkSingleFlight),
        ("v12/claude-cache-contract", checkCacheContractFitsController),
    ]
}

private let v12Now = TestSupport.epoch
private let legacyUUIDName =
    "-private-var-folders-2c-abc123-T-AIQuotaBarClaudeProbe-0014A64F-0117-4258-89BD-29544B49F555"

private func v12Reading(resetsAt: Date? = nil, capturedAt: Date = v12Now) -> ClaudeLiveReading {
    ClaudeLiveReading(
        capturedAt: capturedAt,
        windows: [
            ClaudeLiveWindow(
                id: "claude.session",
                label: "5-hour",
                kind: .fiveHour,
                remainingFraction: 0.5,
                resetsAt: resetsAt,
                availability: .measured
            ),
        ]
    )
}

private func permissions(_ url: URL) -> Int? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue
}

private func exists(_ url: URL) -> Bool {
    // `attributesOfItem` does not follow a final symlink.
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
}

private func makeDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

private func link(_ url: URL, to target: URL) throws {
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
}

// MARK: - Workspace

private func checkProbeWorkspacePrepare() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }

    expect(
        QuotaPaths.live.claudeProbeWorkspace.path
            .hasSuffix("/Library/Application Support/AIQuotaBar/claude-probe"),
        "live workspace is app-owned and stable"
    )

    let workspace = directory.appendingPathComponent("a/b/claude-probe", isDirectory: true)
    let prepared = try ProbeWorkspace.prepare(at: workspace)
    expectEqual(prepared, workspace, "prepare returns the requested URL")
    expectEqual(permissions(workspace), 0o700, "new workspace is 0700")

    let marker = workspace.appendingPathComponent("keep")
    try TestSupport.writeText("x", to: marker)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
    try ProbeWorkspace.prepare(at: workspace)
    expectEqual(permissions(workspace), 0o700, "existing workspace is tightened to 0700")
    expect(exists(marker), "prepare keeps existing contents")

    let target = directory.appendingPathComponent("target", isDirectory: true)
    try makeDirectory(target)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    let linked = directory.appendingPathComponent("linked", isDirectory: true)
    try link(linked, to: target)
    expectThrows("symlinked workspace is rejected") {
        try ProbeWorkspace.prepare(at: linked)
    }
    expectEqual(permissions(target), 0o755, "symlink target is untouched")

    let dangling = directory.appendingPathComponent("dangling", isDirectory: true)
    try link(dangling, to: directory.appendingPathComponent("nowhere"))
    expectThrows("dangling symlink is rejected") {
        try ProbeWorkspace.prepare(at: dangling)
    }

    let file = directory.appendingPathComponent("file")
    try TestSupport.writeText("x", to: file)
    expectThrows("regular file is rejected") {
        try ProbeWorkspace.prepare(at: file)
    }
}

private func checkProbeInvocation() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let log = directory.appendingPathComponent("invocation.txt")
    let script = directory.appendingPathComponent("fake-claude")
    try TestSupport.writeText(
        "#!/bin/sh\n{ pwd -P; for a in \"$@\"; do printf '<%s>\\n' \"$a\"; done; } > '\(log.path)'\nexit 2\n",
        to: script
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let workspace = directory.appendingPathComponent("claude-probe", isDirectory: true)

    // An AIQUOTA_CLAUDE_PATH override would bypass the fake executable.
    guard ClaudeExecutableResolver.resolve(configured: script) == script else {
        expect(false, "unset AIQUOTA_CLAUDE_PATH to run this check")
        return
    }
    let probe = ClaudeCLIProbe(executableURL: script, timeout: 5, workspaceURL: workspace)
    _ = await probe.probe(now: v12Now)
    var lines = try String(contentsOf: log, encoding: .utf8)
        .split(separator: "\n").map(String.init)
    let workingDirectory = lines.isEmpty ? "" : lines.removeFirst()
    expect(
        workingDirectory.hasSuffix("/\(directory.lastPathComponent)/claude-probe"),
        "probe runs in the injected workspace"
    )
    expectEqual(
        lines,
        [
            "<-p>", "</usage>", "<--output-format>", "<json>",
            "<--no-session-persistence>", "<--setting-sources>", "<>",
            "<--strict-mcp-config>", "<--mcp-config>", "<{\"mcpServers\":{}}>",
        ],
        "exact zero-inference arguments"
    )
    expect(exists(workspace), "workspace survives the probe")

    try FileManager.default.removeItem(at: log)
    let linked = directory.appendingPathComponent("linked", isDirectory: true)
    try link(linked, to: workspace)
    let refused = await ClaudeCLIProbe(executableURL: script, timeout: 5, workspaceURL: linked)
        .probe(now: v12Now)
    if case .failure = refused {
        expect(true, "unusable workspace is a failure")
    } else {
        expect(false, "unusable workspace must be a failure, got \(refused)")
    }
    expect(!exists(log), "CLI is not launched without a workspace")
}

// MARK: - Legacy cleanup

private func checkLegacyCleanup() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let projects = directory.appendingPathComponent("projects", isDirectory: true)
    let temporary = directory.appendingPathComponent("tmp", isDirectory: true)
    let names = [
        legacyUUIDName,
        "-private-var-folders-2c-abc123-T-aiquota-probe-Ab12Cd",
        "-private-var-folders-2c-abc123-T-aiquota-raw-zZ9900",
    ]
    for name in names {
        try makeDirectory(projects.appendingPathComponent("\(name)/memory"))
    }
    let legacyParent = temporary.appendingPathComponent("AIQuotaBarClaudeProbe")
    try makeDirectory(legacyParent)

    let removed = ProbeWorkspace.cleanupLegacy(projectsRoot: projects, temporaryDirectory: temporary)
    expectEqual(removed, 4, "three project dirs and the empty temp parent")
    for name in names {
        expect(!exists(projects.appendingPathComponent(name)), "removed \(name)")
    }
    expect(!exists(legacyParent), "empty temp parent removed")
    expect(exists(projects), "projects root kept")
    expectEqual(
        ProbeWorkspace.cleanupLegacy(projectsRoot: projects, temporaryDirectory: temporary),
        0,
        "cleanup is idempotent"
    )
    expectEqual(
        ProbeWorkspace.cleanupLegacy(
            projectsRoot: directory.appendingPathComponent("absent"),
            temporaryDirectory: temporary
        ),
        0,
        "missing root is harmless"
    )
}

private func checkLegacyCleanupRefusals() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let projects = directory.appendingPathComponent("projects", isDirectory: true)
    let temporary = directory.appendingPathComponent("tmp", isDirectory: true)
    let outside = directory.appendingPathComponent("outside/empty", isDirectory: true)
    try makeDirectory(outside)

    func project(_ name: String) -> URL { projects.appendingPathComponent(name) }
    let prefix = "-private-var-folders-2c-abc123-T-aiquota-probe-"

    let withFile = project(prefix + "file01")
    try TestSupport.writeText("x", to: withFile.appendingPathComponent("memory/note.md"))
    try makeDirectory(withFile.appendingPathComponent("empty"))
    let withHidden = project(prefix + "hide01")
    try TestSupport.writeText("x", to: withHidden.appendingPathComponent(".DS_Store"))
    let withLink = project(prefix + "link01")
    try makeDirectory(withLink.appendingPathComponent("memory"))
    try link(withLink.appendingPathComponent("memory/out"), to: outside)
    let isLink = project(prefix + "link02")
    try link(isLink, to: outside)
    let isFile = project(prefix + "file02")
    try TestSupport.writeText("", to: isFile)

    let untouched = [
        "-Users-someone-Library-Application-Support-AIQuotaBar",
        "-Users-someone-Library-Application-Support-AIQuotaBar-claude-probe",
        "-private-var-folders-2c-abc123-T-AIQuotaBarClaudeProbe-short",
        prefix + "toolong1",
        legacyUUIDName + "-extra",
        "unrelated",
    ].map(project)
    for url in untouched {
        try makeDirectory(url.appendingPathComponent("memory"))
    }
    let occupied = temporary.appendingPathComponent("AIQuotaBarClaudeProbe/child")
    try makeDirectory(occupied)

    expectEqual(
        ProbeWorkspace.cleanupLegacy(projectsRoot: projects, temporaryDirectory: temporary),
        0,
        "nothing qualifies"
    )
    for url in [withFile, withHidden, withLink, isLink, isFile] + untouched {
        expect(exists(url), "kept \(url.lastPathComponent)")
    }
    expect(exists(withFile.appendingPathComponent("empty")), "rejected tree is not partly removed")
    expect(exists(withLink.appendingPathComponent("memory/out")), "inner symlink kept")
    expect(exists(outside), "symlink targets are never followed")
    expect(exists(occupied), "non-empty temp parent kept")

    let linkedRoot = directory.appendingPathComponent("linked-root")
    let realRoot = directory.appendingPathComponent("real-root")
    try makeDirectory(realRoot.appendingPathComponent(legacyUUIDName))
    try link(linkedRoot, to: realRoot)
    expectEqual(
        ProbeWorkspace.cleanupLegacy(projectsRoot: linkedRoot, temporaryDirectory: temporary),
        0,
        "symlinked projects root is not followed"
    )
}

// MARK: - Policy

private func checkProbePolicyDecisions() async throws {
    let success = ClaudeProbeOutcome.success(v12Reading())
    let failure = ClaudeProbeOutcome.failure("nope")

    func decide(
        _ elapsed: TimeInterval,
        attempt: TimeInterval? = 0,
        succeeded: TimeInterval? = 0,
        outcome: ClaudeProbeOutcome?,
        reset: TimeInterval? = nil,
        forced: Bool = false
    ) -> Bool {
        ClaudeProbePolicy.shouldProbe(
            now: v12Now.addingTimeInterval(elapsed),
            lastAttemptAt: attempt.map { v12Now.addingTimeInterval($0) },
            lastSuccessAt: succeeded.map { v12Now.addingTimeInterval($0) },
            lastOutcome: outcome,
            lastReading: succeeded == nil
                ? nil
                : v12Reading(resetsAt: reset.map { v12Now.addingTimeInterval($0) }),
            forced: forced
        )
    }

    expectEqual(ClaudeProbePolicy.probeInterval, 900, "default interval")
    expectEqual(ClaudeProbePolicy.retryInterval, 120, "retry interval")
    expect(decide(0, attempt: nil, succeeded: nil, outcome: nil), "first run probes")
    expect(!decide(894, outcome: success), "fresh success waits")
    expect(decide(900, outcome: success), "elapsed interval probes")
    // A probe that finished 2 s after it started must not push the next
    // attempt past the timer tick at +900 s.
    expect(!decide(894, attempt: 0, succeeded: 2, outcome: success), "interval waits before 900 s")
    expect(decide(900, attempt: 0, succeeded: 2, outcome: success), "interval is measured from attempt start")
    // Timer jitter: the attempt starts just after the tick and the next tick
    // fires a few ms before attempt+900. The grace must still allow it, while
    // refusing anything earlier than interval - probeGrace.
    expect(decide(900.4, attempt: 0.5, succeeded: 2.7, outcome: success), "jittered tick probes")
    expect(!decide(894, attempt: 0.5, succeeded: 2.7, outcome: success), "grace does not probe early")
    expectEqual(ClaudeProbePolicy.probeGrace, 5, "explicit grace")
    expect(decide(1, outcome: success, forced: true), "forced probes")

    expect(!decide(119, succeeded: nil, outcome: failure), "failure waits for retry")
    expect(decide(120, succeeded: nil, outcome: failure), "failure retries")
    expect(!decide(2000, attempt: 1950, outcome: failure), "old success does not defeat retry backoff")
    expect(decide(2070, attempt: 1950, outcome: failure), "old success still retries")

    expect(!decide(299, outcome: success, reset: 300), "before reset waits")
    expect(decide(300, outcome: success, reset: 300), "reset rollover probes")
    expect(!decide(60, outcome: success, reset: -10), "reset before last success is ignored")
    expect(decide(301, attempt: 290, outcome: failure, reset: 300), "rollover overrides retry once")
    expect(!decide(320, attempt: 301, outcome: failure, reset: 300), "failed rollover backs off")
    expect(!decide(5000, outcome: .violation("x")), "violation never schedules a probe")
    expect(!decide(5000, succeeded: nil, outcome: nil), "in-flight attempt is not forced")

    expectEqual(ClaudeProbePolicy.interval(minutes: 0), 900, "unset preference")
    expectEqual(ClaudeProbePolicy.interval(minutes: 1), 300, "clamped low")
    expectEqual(ClaudeProbePolicy.interval(minutes: -3), 300, "negative clamped low")
    expectEqual(ClaudeProbePolicy.interval(minutes: 10), 600, "in range")
    expectEqual(ClaudeProbePolicy.interval(minutes: 90), 1800, "clamped high")
}

// MARK: - Gate and provider

private func checkGateForce() async throws {
    let reading = v12Reading()
    let source = SlowCountingClaudeSource(.success(reading), delay: 0.2)
    let gate = ClaudeLiveProbeGate(source: source, minimumInterval: 900)

    async let first = gate.outcome(now: v12Now, force: true)
    async let second = gate.outcome(now: v12Now, force: true)
    let (a, b) = await (first, second)
    expectEqual(await source.callCount(), 1, "concurrent forced callers share one probe")
    expectEqual(a, b, "shared outcome")

    let later = v12Now.addingTimeInterval(10)
    _ = await gate.outcome(now: later)
    expectEqual(await source.callCount(), 1, "cooldown holds without force")
    _ = await gate.outcome(now: later, force: true)
    expectEqual(await source.callCount(), 2, "force skips the cooldown")
    let history = await gate.history()
    expectEqual(history.lastAttemptAt, later, "attempt time tracked")
    expectEqual(history.lastSuccessAt, later, "success time tracked")
    expectEqual(history.lastReading, reading, "reading tracked")

    let failing = CountingClaudeSource(.failure("nope"))
    let failingGate = ClaudeLiveProbeGate(source: failing)
    _ = await failingGate.outcome(now: v12Now)
    _ = await failingGate.outcome(now: v12Now.addingTimeInterval(89))
    expectEqual(await failing.callCount(), 1, "default 90 s cooldown retained")
    _ = await failingGate.outcome(now: v12Now.addingTimeInterval(90))
    expectEqual(await failing.callCount(), 2, "default cooldown expires")
    expectNil(await failingGate.history().lastSuccessAt, "failure is not a success")

    let violating = CountingClaudeSource(.violation("bad"))
    let violatingGate = ClaudeLiveProbeGate(source: violating, minimumInterval: 900)
    _ = await violatingGate.outcome(now: v12Now)
    _ = await violatingGate.outcome(now: v12Now.addingTimeInterval(1), force: true)
    expectEqual(await violating.callCount(), 1, "force cannot re-probe over a violation")
}

private func v12Provider(
    directory: URL,
    source: any ClaudeLiveSource,
    breaker: ClaudeLiveCircuitBreaker = ClaudeLiveCircuitBreaker(),
    minimum: TimeInterval? = nil
) -> ClaudeLiveProvider {
    ClaudeLiveProvider(
        controllerStateURL: directory.appendingPathComponent("state.json"),
        cacheURL: directory.appendingPathComponent("claude-usage.json"),
        source: source,
        minimumProbeInterval: minimum,
        circuitBreaker: breaker,
        probeInterval: 900
    )
}

private func checkProviderCadence() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    func at(_ seconds: TimeInterval) -> Date { v12Now.addingTimeInterval(seconds) }

    let source = CountingClaudeSource(.success(v12Reading()))
    let provider = v12Provider(directory: directory, source: source)
    expectEqual(provider.probeInterval, 900, "injected interval")
    _ = await provider.snapshot(now: at(0))
    let reused = await provider.snapshot(now: at(894))
    expectEqual(await source.callCount(), 1, "no probe inside the interval")
    expectEqual(reused.provenance, .live, "reused success is still the live reading")
    expectEqual(reused.observedAt, v12Now, "reused reading keeps its observation time")
    _ = await provider.snapshot(now: at(900))
    expectEqual(await source.callCount(), 2, "probe once the interval elapses")

    let failing = CountingClaudeSource(.failure("nope"))
    let retrying = v12Provider(directory: directory, source: failing)
    _ = await retrying.snapshot(now: at(0))
    _ = await retrying.snapshot(now: at(119))
    expectEqual(await failing.callCount(), 1, "failure waits")
    _ = await retrying.snapshot(now: at(120))
    expectEqual(await failing.callCount(), 2, "failure retries after 120 s")

    let rolling = CountingClaudeSource(.success(v12Reading(resetsAt: at(300))))
    let rollover = v12Provider(directory: directory, source: rolling)
    _ = await rollover.snapshot(now: at(0))
    _ = await rollover.snapshot(now: at(299))
    _ = await rollover.snapshot(now: at(301))
    _ = await rollover.snapshot(now: at(310))
    expectEqual(await rolling.callCount(), 2, "reset rollover probes exactly once")
}

private func checkExplicitFloor() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    func at(_ seconds: TimeInterval) -> Date { v12Now.addingTimeInterval(seconds) }

    let floored = CountingClaudeSource(.success(v12Reading()))
    let strict = v12Provider(directory: directory, source: floored, minimum: 900)
    _ = await strict.snapshot(now: at(0))
    _ = await strict.snapshot(now: at(895))
    expectEqual(await floored.callCount(), 1, "explicit floor blocks the grace window")
    _ = await strict.snapshot(now: at(900))
    expectEqual(await floored.callCount(), 2, "explicit floor allows at its boundary")

    let graced = CountingClaudeSource(.success(v12Reading()))
    let relaxed = v12Provider(directory: directory, source: graced)
    _ = await relaxed.snapshot(now: at(0))
    _ = await relaxed.snapshot(now: at(895))
    expectEqual(await graced.callCount(), 2, "default path keeps the grace")

    // The explicit floor must not suppress manual force, retry or rollover.
    let forcedSource = CountingClaudeSource(.success(v12Reading()))
    let forcedProvider = v12Provider(directory: directory, source: forcedSource, minimum: 900)
    _ = await forcedProvider.snapshot(now: at(0))
    forcedProvider.requestProbeNow()
    _ = await forcedProvider.snapshot(now: at(10))
    expectEqual(await forcedSource.callCount(), 2, "explicit floor does not block manual force")

    let retrySource = CountingClaudeSource(.failure("nope"))
    let retryProvider = v12Provider(directory: directory, source: retrySource, minimum: 900)
    _ = await retryProvider.snapshot(now: at(0))
    _ = await retryProvider.snapshot(now: at(120))
    expectEqual(await retrySource.callCount(), 2, "explicit floor does not block retry")

    let rollSource = CountingClaudeSource(.success(v12Reading(resetsAt: at(300))))
    let rollProvider = v12Provider(directory: directory, source: rollSource, minimum: 900)
    _ = await rollProvider.snapshot(now: at(0))
    _ = await rollProvider.snapshot(now: at(301))
    expectEqual(await rollSource.callCount(), 2, "explicit floor does not block reset rollover")
}

private func checkRequestProbeNow() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    func at(_ seconds: TimeInterval) -> Date { v12Now.addingTimeInterval(seconds) }

    let source = CountingClaudeSource(.success(v12Reading()))
    let provider = v12Provider(directory: directory, source: source)
    _ = await provider.snapshot(now: at(0))
    provider.requestProbeNow()
    provider.requestProbeNow()
    _ = await provider.snapshot(now: at(10))
    expectEqual(await source.callCount(), 2, "request forces a probe")
    _ = await provider.snapshot(now: at(20))
    expectEqual(await source.callCount(), 2, "request is consumed once")

    let breaker = ClaudeLiveCircuitBreaker()
    let violating = CountingClaudeSource(.violation("bad"))
    let tripped = v12Provider(directory: directory, source: violating, breaker: breaker)
    _ = await tripped.snapshot(now: at(0))
    tripped.requestProbeNow()
    _ = await tripped.snapshot(now: at(5000))
    expectEqual(breaker.isTripped, true, "violation trips")
    expectEqual(await violating.callCount(), 1, "request cannot bypass the breaker")
}

// MARK: - v12 single-flight (provider level)

/// Local slow counting source kept in this file so the shared helpers are not
/// touched: it counts invocations and suspends ~300 ms before returning.
private actor LocalSlowCountingClaudeSource: ClaudeLiveSource {
    let outcome: ClaudeProbeOutcome
    let delayNanoseconds: UInt64
    private var calls = 0

    init(_ outcome: ClaudeProbeOutcome, delay: TimeInterval) {
        self.outcome = outcome
        self.delayNanoseconds = UInt64(max(0, delay) * 1_000_000_000)
    }

    func probe(now: Date) async -> ClaudeProbeOutcome {
        calls += 1
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return outcome
    }

    func callCount() -> Int { calls }
}

private func checkSingleFlight() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    @Sendable func at(_ seconds: TimeInterval) -> Date { v12Now.addingTimeInterval(seconds) }

    let reading = v12Reading()
    let source = LocalSlowCountingClaudeSource(.success(reading), delay: 0.3)
    let provider = v12Provider(directory: directory, source: source)

    async let first = provider.snapshot(now: at(0))
    async let second = provider.snapshot(now: at(0))
    let (a, b) = await (first, second)

    expectEqual(await source.callCount(), 1, "concurrent snapshots share one in-flight probe")
    expectEqual(a.provenance, .live, "first snapshot is live")
    expectEqual(b.provenance, .live, "second snapshot is live")
    expectEqual(a.observedAt, reading.capturedAt, "observedAt reflects the probe capture")
    expectEqual(b.observedAt, reading.capturedAt, "shared probe keeps a single observedAt")

    let third = await provider.snapshot(now: at(1))
    expectEqual(await source.callCount(), 1, "cooldown holds for a third call")
    expectEqual(third.provenance, .live, "reused success stays live")
}

// MARK: - v12 cache contract

private func checkCacheContractFitsController() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let resetsAt = v12Now.addingTimeInterval(3600)

    let reading = ClaudeLiveReading(
        capturedAt: v12Now,
        windows: [
            ClaudeLiveWindow(
                id: "claude.session",
                label: "5-hour",
                kind: .fiveHour,
                remainingFraction: 0.5,
                resetsAt: resetsAt,
                availability: .measured
            ),
            ClaudeLiveWindow(
                id: "claude.weekly",
                label: "Weekly",
                kind: .weekly,
                remainingFraction: 0.8,
                resetsAt: resetsAt,
                availability: .measured
            ),
        ]
    )

    let cache = ClaudeLiveCache(
        fileURL: directory.appendingPathComponent("claude-usage.json")
    )
    try cache.save(reading)

    guard let data = try? Data(contentsOf: cache.fileURL),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
        expect(false, "cache JSON reads back as an object")
        return
    }

    guard let capturedAt = root["capturedAt"] as? String else {
        expect(false, "top-level capturedAt is a string")
        return
    }
    let iso = ISO8601DateFormatter()
    expect(iso.date(from: capturedAt) != nil, "capturedAt parses as ISO-8601")

    guard let windows = root["windows"] as? [[String: Any]] else {
        expect(false, "windows is an array")
        return
    }
    let measured = windows.filter { ($0["availability"] as? String) == "measured" }
    let sessionWindows = measured.filter { $0["id"] as? String == "claude.session" }
    let weeklyWindows = measured.filter { $0["id"] as? String == "claude.weekly" }
    expectEqual(sessionWindows.count, 1, "exactly one measured claude.session")
    expectEqual(weeklyWindows.count, 1, "exactly one measured claude.weekly")

    if let session = sessionWindows.first {
        expectEqual(session["kind"] as? String, "5h", "session kind is 5h")
        if let fraction = session["remainingFraction"] as? Double {
            expect(fraction >= 0 && fraction <= 1, "session remainingFraction in 0...1")
        } else {
            expect(false, "session remainingFraction is a Double")
        }
        if let reset = session["resetsAt"] as? String {
            expect(iso.date(from: reset) != nil, "session resetsAt parses as ISO-8601")
        } else {
            expect(false, "session resetsAt is present when a reset is set")
        }
    }
    if let weekly = weeklyWindows.first {
        expectEqual(weekly["kind"] as? String, "weekly", "weekly kind is weekly")
        if let fraction = weekly["remainingFraction"] as? Double {
            expect(fraction >= 0 && fraction <= 1, "weekly remainingFraction in 0...1")
        } else {
            expect(false, "weekly remainingFraction is a Double")
        }
        if let reset = weekly["resetsAt"] as? String {
            expect(iso.date(from: reset) != nil, "weekly resetsAt parses as ISO-8601")
        } else {
            expect(false, "weekly resetsAt is present when a reset is set")
        }
    }
}
