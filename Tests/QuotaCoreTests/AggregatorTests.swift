import Foundation
import QuotaCore

private func makeAggregatorPaths() throws -> (directory: URL, paths: QuotaPaths) {
    let directory = try TestSupport.makeTempDirectory()
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("availability/state.json"),
        budget: directory.appendingPathComponent("availability/budget.json"),
        policy: directory.appendingPathComponent("config/policy.json"),
        antigravityState: directory.appendingPathComponent("antigravity/state.json"),
        codexSessions: directory.appendingPathComponent("codex-sessions"),
        openAICache: directory.appendingPathComponent("openai-rate-limits.json"),
        claudeLiveCache: directory.appendingPathComponent("claude-usage.json")
    )
    return (directory, paths)
}

private func populateAggregatorFixtures(_ paths: QuotaPaths, now: Date) throws {
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: paths.availabilityState
    )
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: now.addingTimeInterval(-60),
            gemini: Fixtures.antigravityPool(
                observedAt: now.addingTimeInterval(-60),
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.9, resetsAt: now.addingTimeInterval(3600)),
                ]
            ),
            claude: Fixtures.antigravityPool(
                observedAt: now.addingTimeInterval(-60),
                group: "Claude and GPT models",
                buckets: [
                    Fixtures.bucket(window: "weekly", remaining: 0.8, resetsAt: now.addingTimeInterval(86_400)),
                ]
            )
        ),
        to: paths.antigravityState
    )
    try TestSupport.writeJSON(Fixtures.budget(), to: paths.budget)
    try TestSupport.writeJSON(Fixtures.policy(), to: paths.policy)
}

func checkQuotaPathsLive() {
    let paths = QuotaPaths.live
    expect(
        paths.availabilityState.path.hasSuffix("/.local/share/opencode/availability/state.json"),
        "live Claude state path"
    )
    expect(
        paths.budget.path.hasSuffix("/.local/share/opencode/availability/budget.json"),
        "live budget path"
    )
    expect(
        paths.policy.path.hasSuffix("/.config/opencode/availability/policy.json"),
        "live policy path"
    )
    expect(
        paths.antigravityState.path.hasSuffix("/.local/share/opencode/antigravity/state.json"),
        "live Antigravity state path"
    )
    expect(
        paths.codexSessions.path.hasSuffix("/.codex/sessions"),
        "live Codex sessions path"
    )
    expect(
        paths.openAICache.path.hasSuffix(
            "/Library/Application Support/AIQuotaBar/openai-rate-limits.json"
        ),
        "live app-owned OpenAI cache path"
    )
    expect(
        paths.claudeLiveCache.path.hasSuffix(
            "/Library/Application Support/AIQuotaBar/claude-usage.json"
        ),
        "live app-owned Claude cache path"
    )
}

func checkAggregatorOrderAndCompleteness() async throws {
    let (directory, paths) = try makeAggregatorPaths()
    defer { TestSupport.remove(directory) }
    try populateAggregatorFixtures(paths, now: TestSupport.epoch)

    let aggregator = QuotaAggregator(
        paths: paths,
        codex: FixedCodexSource(reading: Fixtures.liveCodexReading()),
        claude: FixedClaudeSource(.failure("fixture live unavailable")),
        claudeCircuitBreaker: ClaudeLiveCircuitBreaker()
    )
    let result = await aggregator.refresh(now: TestSupport.epoch)

    expectEqual(
        result.snapshots.count,
        ProviderID.allCases.count,
        "one snapshot per provider"
    )
    expectEqual(result.snapshots.map(\.id), ProviderID.allCases, "snapshots are in allCases order")
    expect(result.duration >= 0, "duration is non-negative")
    expectEqual(
        result.snapshots.first { $0.id == .claudePro }?.health,
        .ok,
        "Claude ok"
    )
    expectEqual(
        result.snapshots.first { $0.id == .openAI }?.health,
        .ok,
        "OpenAI ok"
    )
    expectEqual(
        result.snapshots.first { $0.id == .antigravityGemini }?.health,
        .ok,
        "Antigravity Gemini ok"
    )
    expectEqual(
        result.snapshots.first { $0.id == .antigravityClaude }?.health,
        .ok,
        "Antigravity Claude ok"
    )
    expectEqual(
        result.snapshots.first { $0.id == .geminiAPI }?.health,
        .ok,
        "Gemini API ok"
    )
    expectEqual(
        result.snapshots.first { $0.id == .deepSeek }?.health,
        .unavailable,
        "DeepSeek unavailable"
    )
}

func checkAggregatorFailureIsolation() async throws {
    let (directory, paths) = try makeAggregatorPaths()
    defer { TestSupport.remove(directory) }
    try populateAggregatorFixtures(paths, now: TestSupport.epoch)
    // Claude is missing; every other provider must still report.
    try FileManager.default.removeItem(at: paths.availabilityState)

    let aggregator = QuotaAggregator(
        paths: paths,
        codex: FixedCodexSource(reading: Fixtures.liveCodexReading()),
        claude: FixedClaudeSource(.failure("fixture live unavailable")),
        claudeCircuitBreaker: ClaudeLiveCircuitBreaker()
    )
    let result = await aggregator.refresh(now: TestSupport.epoch)

    expectEqual(
        result.snapshots.first { $0.id == .claudePro }?.health,
        .unavailable,
        "missing Claude is isolated"
    )
    expectEqual(
        result.snapshots.first { $0.id == .openAI }?.health,
        .ok,
        "OpenAI unaffected"
    )
    expectEqual(
        result.snapshots.first { $0.id == .geminiAPI }?.health,
        .ok,
        "Gemini API unaffected"
    )
    expectEqual(
        result.snapshots.first { $0.id == .antigravityGemini }?.health,
        .ok,
        "Antigravity Gemini unaffected"
    )
    expectEqual(
        result.snapshots.first { $0.id == .antigravityClaude }?.health,
        .ok,
        "Antigravity Claude unaffected"
    )
    expectEqual(
        result.snapshots.first { $0.id == .deepSeek }?.health,
        .unavailable,
        "DeepSeek unaffected"
    )
}

func checkAggregatorCodexFailureIsolation() async throws {
    let (directory, paths) = try makeAggregatorPaths()
    defer { TestSupport.remove(directory) }
    try populateAggregatorFixtures(paths, now: TestSupport.epoch)

    let aggregator = QuotaAggregator(
        paths: paths,
        codex: FixedCodexSource(error: .timedOut("fixture timeout")),
        claude: FixedClaudeSource(.failure("fixture live unavailable")),
        claudeCircuitBreaker: ClaudeLiveCircuitBreaker()
    )
    let result = await aggregator.refresh(now: TestSupport.epoch)

    guard let openAI = expectNotNil(
        result.snapshots.first { $0.id == .openAI },
        "OpenAI snapshot"
    ) else { return }
    expectEqual(openAI.health, .error, "Codex failure is reported as error")
    expectEqual(
        result.snapshots.first { $0.id == .claudePro }?.health,
        .ok,
        "Claude unaffected by Codex failure"
    )
    expectEqual(
        result.snapshots.first { $0.id == .geminiAPI }?.health,
        .ok,
        "Gemini API unaffected by Codex failure"
    )
    expectEqual(
        result.snapshots.count,
        ProviderID.allCases.count,
        "all snapshots still present"
    )
}

// MARK: - Incremental publishing mocks

private struct ImmediateProvider: QuotaProvider {
    let id: ProviderID

    func snapshot(now: Date) async -> ProviderSnapshot {
        ProviderSnapshot(id: id, health: .ok, statusText: "fast")
    }
}

private struct SlowProvider: QuotaProvider {
    let id: ProviderID
    let delayNanoseconds: UInt64

    func snapshot(now: Date) async -> ProviderSnapshot {
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return ProviderSnapshot(id: id, health: .ok, statusText: "slow")
    }
}

/// Deliberately ignores cancellation for 60 s, like a wedged subprocess read.
private struct NonCooperativeProvider: QuotaProvider {
    let id: ProviderID

    func snapshot(now: Date) async -> ProviderSnapshot {
        Thread.sleep(forTimeInterval: 60)
        return ProviderSnapshot(id: id, health: .ok, statusText: "late")
    }
}

private final class SnapshotRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(id: ProviderID, at: Date)] = []

    func record(_ snapshot: ProviderSnapshot) {
        lock.lock()
        entries.append((snapshot.id, Date()))
        lock.unlock()
    }

    func firstTime(for id: ProviderID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return entries.first { $0.id == id }?.at
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

func checkAggregatorPublishesIncrementally() async throws {
    let (directory, paths) = try makeAggregatorPaths()
    defer { TestSupport.remove(directory) }

    let recorder = SnapshotRecorder()
    let aggregator = QuotaAggregator(
        paths: paths,
        providers: [
            ImmediateProvider(id: .openAI),
            SlowProvider(id: .claudePro, delayNanoseconds: 500_000_000),
        ]
    )

    let started = Date()
    let result = await aggregator.refresh(now: TestSupport.epoch) { snapshot in
        recorder.record(snapshot)
    }
    let finished = Date()

    guard let firstAt = recorder.firstTime(for: .openAI) else {
        expect(false, "fast provider snapshot was not published")
        return
    }
    expect(
        firstAt.timeIntervalSince(started) < 0.3,
        "first snapshot is published before the slow provider finishes"
    )
    expect(
        firstAt < result.finishedAt.addingTimeInterval(-0.2),
        "first snapshot arrives well before the refresh result"
    )
    expect(
        finished.timeIntervalSince(started) > 0.3,
        "slow provider actually delayed completion"
    )
    expectEqual(recorder.count, 2, "each completed provider is published once")
    expectEqual(
        result.snapshots.count,
        ProviderID.allCases.count,
        "complete ordered result is still returned"
    )
    expectEqual(result.snapshots.map(\.id), ProviderID.allCases, "result order is stable")
}

func checkAggregatorProviderTimeout() async throws {
    let (directory, paths) = try makeAggregatorPaths()
    defer { TestSupport.remove(directory) }

    let recorder = SnapshotRecorder()
    let aggregator = QuotaAggregator(
        paths: paths,
        providers: [
            ImmediateProvider(id: .openAI),
            NonCooperativeProvider(id: .claudePro),
        ],
        providerTimeout: 0.1
    )

    let started = Date()
    let result = await aggregator.refresh(now: TestSupport.epoch) { snapshot in
        recorder.record(snapshot)
    }
    let elapsed = Date().timeIntervalSince(started)

    expect(
        elapsed < 1.5,
        "a non-cooperative provider cannot hold the refresh (elapsed \(elapsed) s)"
    )
    guard let timedOut = expectNotNil(
        result.snapshots.first { $0.id == .claudePro },
        "timed-out provider still has a snapshot"
    ) else { return }
    expectEqual(timedOut.health, .error, "timeout is an error state")
    expectEqual(timedOut.statusText, "Provider timed out", "timeout status text")
    expect(
        timedOut.diagnostic?.contains("0.1") == true,
        "timeout diagnostic names the injected bound"
    )
    expectEqual(
        result.snapshots.first { $0.id == .openAI }?.health,
        .ok,
        "fast provider result is still delivered"
    )
    _ = expectNotNil(recorder.firstTime(for: .openAI), "fast snapshot is published")
    expectEqual(recorder.count, 2, "fast and timeout snapshots are published")
}
