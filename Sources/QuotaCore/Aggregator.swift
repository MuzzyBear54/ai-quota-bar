import Foundation

// MARK: - Aggregation

/// Runs every provider concurrently and always returns one snapshot per
/// `ProviderID`, in `ProviderID.allCases` order. A provider failure is isolated
/// and can never escape `refresh(now:)`.
public final class QuotaAggregator: Sendable {
    public let paths: QuotaPaths
    public let providers: [any QuotaProvider]
    /// Typed reference to the Claude provider so a manual refresh can force a
    /// live probe without widening the `QuotaProvider` protocol. `nil` for the
    /// injectable test/preview initializer.
    public let claudeProvider: ClaudeLiveProvider?
    /// Typed reference to the secondary Claude profile's provider.
    public let claudeSecondaryProvider: ClaudeLiveProvider?
    /// Typed reference to the Claude Work profile's provider.
    public let claudeWorkProvider: ClaudeLiveProvider?
    /// Typed references to both Antigravity pools so a manual refresh can force
    /// an immediate, cache-bypassing re-read of the shared state file. `nil` for
    /// the injectable test/preview initializer.
    public let antigravityGeminiProvider: AntigravityPoolProvider?
    public let antigravityClaudeProvider: AntigravityPoolProvider?
    /// Time series of the subscriptions other than Claude; `nil` for tests.
    private let trendRecorder: ClaudeUsageHistory?
    /// Maximum wall-clock time a single provider may consume. A provider that
    /// does not return in time yields a timeout snapshot instead of holding the
    /// whole refresh. Default 12 s: Codex already enforces its own 10 s limit,
    /// so this is a safety net for any provider that never returns.
    public let providerTimeout: TimeInterval

    public init(
        paths: QuotaPaths,
        codex: (any CodexRateLimitSource)? = nil,
        claude: (any ClaudeLiveSource)? = nil,
        claudeCircuitBreaker: ClaudeLiveCircuitBreaker = .shared,
        providerTimeout: TimeInterval = 12,
        adoptsSharedReadings: Bool = false
    ) {
        self.paths = paths
        self.providerTimeout = providerTimeout

        let antigravityForcedReader = AntigravityForcedRootReader()
        let antigravity = AntigravityPoolProvider(
            id: .antigravityGemini,
            poolKey: "ag-gemini",
            defaultSubtitle: "Gemini Models",
            fileURL: paths.antigravityState,
            freshness: 30 * 60,
            cache: .shared,
            forcedRootReader: antigravityForcedReader
        )
        let antigravityClaude = AntigravityPoolProvider(
            id: .antigravityClaude,
            poolKey: "ag-claude",
            defaultSubtitle: "Claude and GPT models",
            fileURL: paths.antigravityState,
            freshness: 30 * 60,
            cache: .shared,
            forcedRootReader: antigravityForcedReader
        )
        self.antigravityGeminiProvider = antigravity
        self.antigravityClaudeProvider = antigravityClaude

        let primaryProfile = ClaudeProfile.primary(
            cacheURL: paths.claudeLiveCache,
            probeWorkspaceURL: paths.claudeProbeWorkspace,
            statusLineURL: paths.claudeStatusLineDirectory
                .appendingPathComponent("primary.json", isDirectory: false)
        )
        let secondaryProfile = ClaudeProfile.secondary(
            cacheURL: paths.claudeSecondaryCache,
            probeWorkspaceURL: paths.claudeSecondaryProbeWorkspace,
            statusLineURL: paths.claudeStatusLineDirectory
                .appendingPathComponent("secondary.json", isDirectory: false)
        )
        let workProfile = ClaudeProfile.work(
            cacheURL: paths.claudeWorkCache,
            probeWorkspaceURL: paths.claudeWorkProbeWorkspace,
            statusLineURL: paths.claudeStatusLineDirectory
                .appendingPathComponent("work.json", isDirectory: false)
        )
        // Account metadata and usage history only for the real profiles: an
        // injected `claude` source is a test double, never a real login.
        let isProduction = claude == nil
        let history = isProduction ? ClaudeUsageHistory(directory: paths.claudeHistoryDirectory) : nil
        self.trendRecorder = isProduction && codex == nil
            ? ClaudeUsageHistory(
                directory: paths.trendsDirectory,
                filePrefix: "",
                provenances: [.live, .controllerTelemetry],
                skipsUnstarted: true
            )
            : nil
        let claudeLive = ClaudeLiveProvider(
            id: .claudePro,
            profile: primaryProfile,
            controllerStateURL: paths.availabilityState,
            cacheURL: paths.claudeLiveCache,
            source: claude,
            circuitBreaker: claudeCircuitBreaker,
            probeWorkspaceURL: paths.claudeProbeWorkspace,
            accountMetadataURL: isProduction ? primaryProfile.configFileURL : nil,
            usageHistory: history,
            adoptsSharedReadings: adoptsSharedReadings
        )
        // A separate gate and breaker: a contract violation or failure in one
        // account must not disable or delay the other.
        let claudeSecondary = ClaudeLiveProvider(
            id: .claudeProSecondary,
            profile: secondaryProfile,
            controllerStateURL: paths.availabilityState,
            cacheURL: paths.claudeSecondaryCache,
            source: claude,
            circuitBreaker: ClaudeLiveCircuitBreaker(),
            probeWorkspaceURL: paths.claudeSecondaryProbeWorkspace,
            accountMetadataURL: isProduction ? secondaryProfile.configFileURL : nil,
            usageHistory: history,
            adoptsSharedReadings: adoptsSharedReadings
        )
        // Claude Work: its own gate, breaker, cache, workspace and status line;
        // never the OpenCode controller.
        let claudeWork = ClaudeLiveProvider(
            id: .claudeWork,
            profile: workProfile,
            controllerStateURL: paths.availabilityState,
            cacheURL: paths.claudeWorkCache,
            source: claude,
            circuitBreaker: ClaudeLiveCircuitBreaker(),
            probeWorkspaceURL: paths.claudeWorkProbeWorkspace,
            accountMetadataURL: isProduction ? workProfile.configFileURL : nil,
            usageHistory: history,
            adoptsSharedReadings: adoptsSharedReadings
        )
        self.claudeProvider = claudeLive
        self.claudeSecondaryProvider = claudeSecondary
        self.claudeWorkProvider = claudeWork
        self.providers = [
            claudeLive,
            claudeSecondary,
            claudeWork,
            CodexSnapshotProvider(paths: paths, codex: codex),
            antigravity,
            antigravityClaude,
            GeminiBudgetProvider(budgetURL: paths.budget, policyURL: paths.policy),
            DeepSeekProvider(),
        ]
    }

    /// Injectable provider list for tests/previews. The production entry point
    /// above stays the default for the app and `--probe`.
    public init(
        paths: QuotaPaths,
        providers: [any QuotaProvider],
        providerTimeout: TimeInterval = 12
    ) {
        self.paths = paths
        self.providers = providers
        self.providerTimeout = providerTimeout
        self.trendRecorder = nil
        self.claudeProvider = nil
        self.claudeSecondaryProvider = nil
        self.claudeWorkProvider = nil
        self.antigravityGeminiProvider = nil
        self.antigravityClaudeProvider = nil
    }

    public func refresh(now: Date) async -> RefreshResult {
        await refresh(now: now, manual: false, onSnapshot: { _ in })
    }

    public func refresh(
        now: Date,
        onSnapshot: @escaping @Sendable (ProviderSnapshot) -> Void
    ) async -> RefreshResult {
        await refresh(now: now, manual: false, onSnapshot: onSnapshot)
    }

    /// Runs providers concurrently and publishes each snapshot as it arrives,
    /// while still returning the complete result in `ProviderID.allCases` order.
    ///
    /// `manual` marks a user-initiated refresh: the Claude provider consumes a
    /// one-shot force flag so a manual click bypasses the expensive-probe
    /// cooldown. Timer, wake and popover-open refreshes never set it, so a
    /// 15-minute cadence cannot be defeated by frequent popover opens.
    public func refresh(
        now: Date,
        manual: Bool,
        onSnapshot: @escaping @Sendable (ProviderSnapshot) -> Void
    ) async -> RefreshResult {
        await refresh(
            now: now,
            manual: manual,
            enabled: Set(ProviderID.allCases),
            onSnapshot: onSnapshot
        )
    }

    /// Refresh only enabled providers. Disabled providers are never asked for
    /// a snapshot, so their probes and file reads do not run.
    public func refresh(
        now: Date,
        manual: Bool,
        enabled: Set<ProviderID>,
        onSnapshot: @escaping @Sendable (ProviderSnapshot) -> Void
    ) async -> RefreshResult {
        if manual { requestForce(for: nil) }
        let startedAt = Date()
        let providers = self.providers.filter { enabled.contains($0.id) }

        var byID: [ProviderID: ProviderSnapshot] = [:]
        await withTaskGroup(of: ProviderSnapshot.self) { group in
            for provider in providers {
                group.addTask {
                    await self.raceSnapshot(provider: provider, now: now)
                }
            }
            for await snapshot in group {
                byID[snapshot.id] = snapshot
                recordTrend(snapshot, now: now)
                onSnapshot(snapshot)
            }
        }

        let ordered = ProviderID.allCases
            .filter { enabled.contains($0) }
            .map { id in
                byID[id] ?? ProviderSnapshot(
                    id: id,
                    health: .error,
                    statusText: "Provider did not report",
                    diagnostic: "No snapshot was produced for \(id.rawValue)."
                )
            }

        return RefreshResult(
            startedAt: startedAt,
            finishedAt: Date(),
            snapshots: ordered
        )
    }

    /// Refresh a single provider without touching the others. `manual` only
    /// bypasses that provider's own cooldown; its output is still subject to
    /// the existing gate, circuit breaker and stale-data rules.
    public func refresh(
        providerID: ProviderID,
        now: Date,
        manual: Bool
    ) async -> ProviderSnapshot? {
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            return nil
        }
        if manual { requestForce(for: providerID) }
        let snapshot = await raceSnapshot(provider: provider, now: now)
        recordTrend(snapshot, now: now)
        return snapshot
    }

    /// Ask for Claude readings that are at most `age` old with the next
    /// refresh. For the moment the owner looks at the numbers.
    public func requestReadings(noOlderThan age: TimeInterval) {
        for provider in [claudeProvider, claudeSecondaryProvider, claudeWorkProvider] {
            provider?.requestProbe(ifOlderThan: age)
        }
    }

    /// Claude providers record their own history.
    private func recordTrend(_ snapshot: ProviderSnapshot, now: Date) {
        guard !snapshot.id.isClaude else { return }
        trendRecorder?.record(snapshot, profileKey: snapshot.id.rawValue, metadata: nil, now: now)
    }

    private func requestForce(for id: ProviderID?) {
        if id == nil || id == .claudePro { claudeProvider?.requestProbeNow() }
        if id == nil || id == .claudeProSecondary { claudeSecondaryProvider?.requestProbeNow() }
        if id == nil || id == .claudeWork { claudeWorkProvider?.requestProbeNow() }
        // Force exactly one uncached re-read for each pool. Both read the same
        // small state file; this is a stat+read, never a write.
        if id == nil || id == .antigravityGemini { antigravityGeminiProvider?.requestRefreshNow() }
        if id == nil || id == .antigravityClaude { antigravityClaudeProvider?.requestRefreshNow() }
    }

    // MARK: - Bounded provider lifetime

    /// Races one provider against `providerTimeout`. The provider runs in a
    /// detached task; a thread-safe once-flag decides whether its result or the
    /// timeout snapshot resumes the continuation. A non-cooperative provider
    /// keeps running in the background but never blocks this refresh.
    private func raceSnapshot(provider: any QuotaProvider, now: Date) async -> ProviderSnapshot {
        let timeout = providerTimeout
        let box = ProviderRaceBox()

        Task.detached(priority: .utility) {
            let snapshot = await provider.snapshot(now: now)
            box.resolve(snapshot)
        }

        let timeoutTask = Task.detached(priority: .utility) {
            if timeout > 0 {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            box.resolve(ProviderSnapshot(
                id: provider.id,
                health: .error,
                statusText: "Provider timed out",
                diagnostic: "No result within \(Self.timeoutLabel(timeout)) s; the provider did not return in time."
            ))
        }

        let snapshot = await withCheckedContinuation { continuation in
            box.install(continuation)
        }
        // Stop a pending timeout; the provider task is intentionally left alone
        // because a non-cooperative provider cannot be cancelled reliably.
        timeoutTask.cancel()
        return snapshot
    }

    private static func timeoutLabel(_ timeout: TimeInterval) -> String {
        let text = String(format: "%.3g", timeout)
        return text
    }
}

/// One-shot handoff between a detached provider task, a timeout task and the
/// awaiting refresh. The lock makes "first result wins" safe without blocking
/// the caller after the timeout.
private final class ProviderRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProviderSnapshot, Never>?
    private var completed: ProviderSnapshot?
    private var finished = false

    func install(_ continuation: CheckedContinuation<ProviderSnapshot, Never>) {
        lock.lock()
        if let completed {
            lock.unlock()
            continuation.resume(returning: completed)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resolve(_ snapshot: ProviderSnapshot) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: snapshot)
        } else {
            completed = snapshot
            lock.unlock()
        }
    }
}
