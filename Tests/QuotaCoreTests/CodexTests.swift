import Foundation
import QuotaCore

// MARK: - Live JSON-RPC parsing

func checkCodexParsesRateLimits() throws {
    let response: [String: Any] = [
        "jsonrpc": "2.0",
        "id": 2,
        "result": [
            "rateLimits": [
                "primary": [
                    "usedPercent": 25.0,
                    "windowDurationMins": 300,
                    "resetsAt": 1_800_000_000,
                ],
                "secondary": [
                    "usedPercent": 50.0,
                    "windowDurationMins": 10_080,
                    "resetsAt": 1_800_500_000,
                ],
                "planType": "plus",
                "credits": [
                    "balance": "12.5",
                    "hasCredits": true,
                ],
                "ordinaryUsageAllowed": true,
            ],
        ],
    ]

    let reading = try CodexResponseParser.parseRateLimits(
        from: response,
        capturedAt: TestSupport.epoch
    )

    expectEqual(reading.primary?.usedPercent, 25, "primary used percent")
    expect(reading.primary?.windowDurationMins == 300, "primary duration")
    expectEqual(
        reading.primary?.resetsAt,
        Date(timeIntervalSince1970: 1_800_000_000),
        "resetsAt is epoch seconds"
    )
    expectClose(reading.primary?.remainingFraction, 0.75, "remaining = 1 - used")
    expectEqual(reading.secondary?.usedPercent, 50, "secondary used percent")
    expectEqual(
        reading.secondary?.resetsAt,
        Date(timeIntervalSince1970: 1_800_500_000),
        "secondary resetsAt"
    )
    expectEqual(reading.planType, "plus", "plan type")
    expectEqual(reading.creditsBalance, "12.5", "credits balance")
    expectEqual(reading.hasCredits, true, "has credits")
    expectEqual(reading.ordinaryUsageAllowed, true, "ordinary usage allowed")
    expectEqual(reading.capturedAt, TestSupport.epoch, "capturedAt is supplied by caller")
}

func checkCodexMissingSecondary() throws {
    let response: [String: Any] = [
        "id": 2,
        "result": [
            "rateLimits": [
                "primary": [
                    "usedPercent": 10.0,
                    "windowDurationMins": 300,
                    "resetsAt": NSNull(),
                ],
                "planType": "pro",
            ],
        ],
    ]

    let reading = try CodexResponseParser.parseRateLimits(
        from: response,
        capturedAt: TestSupport.epoch
    )

    _ = expectNotNil(reading.primary, "primary is present")
    expectNil(reading.primary?.resetsAt, "null resetsAt becomes nil")
    expectNil(reading.secondary, "missing secondary stays nil")
    expectEqual(reading.planType, "pro", "plan type")
}

func checkCodexSnakeCase() throws {
    let rateLimits: [String: Any] = [
        "limit_id": "codex",
        "primary": [
            "used_percent": 70.0,
            "window_minutes": 300,
            "resets_at": 1_800_003_600,
        ],
        "secondary": [
            "used_percent": 80.0,
            "window_minutes": 10_080,
            "resets_at": 1_800_086_400,
        ],
        "credits": [
            "has_credits": false,
            "balance": "0",
        ],
        "plan_type": "plus",
    ]

    let reading = CodexResponseParser.parseRateLimitsObject(
        rateLimits,
        capturedAt: TestSupport.epoch
    )

    expectEqual(reading.primary?.usedPercent, 70, "snake_case used percent")
    expectEqual(
        reading.primary?.resetsAt,
        Date(timeIntervalSince1970: 1_800_003_600),
        "snake_case resets_at"
    )
    expectEqual(reading.secondary?.usedPercent, 80, "snake_case secondary")
    expectEqual(reading.creditsBalance, "0", "snake_case credits")
    expectEqual(reading.hasCredits, false, "snake_case has credits")
    expectEqual(reading.planType, "plus", "snake_case plan")
}

func checkCodexAuthMarkers() {
    for text in [
        "codex account authentication required to read rate limits",
        "401 Unauthorized",
        "not logged in",
        "please login first",
    ] {
        guard case .notAuthenticated(let message)? = CodexResponseParser.authFailure(in: text) else {
            expect(false, "expected auth failure for: \(text)")
            continue
        }
        expectEqual(message, "Run `codex login`", "login instruction for \(text)")
    }

    expectNil(CodexResponseParser.authFailure(in: "connection reset by peer"), "non-auth text")
}

func checkCodexJSONRPCErrorAuth() {
    let response: [String: Any] = [
        "error": [
            "code": -32_600,
            "message": "codex account authentication required to read rate limits",
        ],
        "id": 2,
    ]

    let error = expectThrows("JSON-RPC auth error maps to notAuthenticated") {
        try CodexResponseParser.parseRateLimits(
            from: response,
            capturedAt: TestSupport.epoch
        )
    }
    guard let error, let quotaError = error as? QuotaReadError,
          case .notAuthenticated(let message) = quotaError else {
        expect(false, "expected notAuthenticated, got \(String(describing: error))")
        return
    }
    expectEqual(message, "Run `codex login`", "auth message")
}

func checkCodexOtherJSONRPCError() {
    let response: [String: Any] = [
        "error": [
            "code": -32_000,
            "message": "rate limit request rejected",
        ],
        "id": 2,
    ]

    let error = expectThrows("non-auth JSON-RPC error maps to commandFailed") {
        try CodexResponseParser.parseRateLimits(
            from: response,
            capturedAt: TestSupport.epoch
        )
    }
    guard let error, let quotaError = error as? QuotaReadError,
          case .commandFailed(let message) = quotaError else {
        expect(false, "expected commandFailed, got \(String(describing: error))")
        return
    }
    expectEqual(message, "rate limit request rejected", "sanitized server message")
}

func checkCodexMissingRateLimits() {
    let error = expectThrows("response without rateLimits is malformed") {
        try CodexResponseParser.parseRateLimits(
            from: ["id": 2, "result": [String: Any]()],
            capturedAt: TestSupport.epoch
        )
    }
    guard let error, let quotaError = error as? QuotaReadError,
          case .malformed = quotaError else {
        expect(false, "expected malformed, got \(String(describing: error))")
        return
    }
}

// MARK: - App-owned quota cache

func checkCodexCacheRoundTrip() throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cacheURL = directory
        .appendingPathComponent("AIQuotaBar", isDirectory: true)
        .appendingPathComponent("openai-rate-limits.json")
    let cache = CodexQuotaCache(fileURL: cacheURL)
    let reading = Fixtures.liveCodexReading(
        primaryUsedPercent: 12.5,
        secondaryUsedPercent: 40,
        creditsBalance: "3",
        hasCredits: true,
        capturedAt: TestSupport.epoch
    )

    try cache.save(reading)

    expect(
        FileManager.default.fileExists(atPath: cacheURL.path),
        "cache file is written"
    )
    guard let loaded = expectNotNil(cache.load(), "cache round-trip") else { return }
    expectEqual(loaded.reading.primary?.usedPercent, 12.5, "cached primary")
    expectEqual(loaded.reading.secondary?.usedPercent, 40, "cached secondary")
    expectEqual(loaded.reading.planType, "plus", "cached plan")
    expectEqual(loaded.reading.creditsBalance, "3", "cached credits")
    expectEqual(loaded.observedAt, TestSupport.epoch, "observedAt is live capture time")
    expectEqual(
        loaded.sourceURL.resolvingSymlinksInPath(),
        cacheURL.resolvingSymlinksInPath(),
        "cache source URL"
    )

    let raw = try String(contentsOf: cacheURL, encoding: .utf8)
    expect(raw.contains("capturedAt"), "cache is normalized JSON")
    expect(!raw.contains("prompt"), "cache contains no prompt field")
    expect(!raw.contains("message"), "cache contains no message field")
}

func checkCodexCacheMissingOrMalformed() throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cacheURL = directory.appendingPathComponent("cache.json")
    let cache = CodexQuotaCache(fileURL: cacheURL)

    expectNil(cache.load(), "missing cache loads nil")

    try TestSupport.writeText("{not-json", to: cacheURL)
    expectNil(cache.load(), "malformed cache loads nil")
}

func checkCodexLiveWritesCacheAndFallback() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(
        fileURL: directory.appendingPathComponent("openai-rate-limits.json")
    )
    let reading = Fixtures.liveCodexReading(
        primaryUsedPercent: 20,
        secondaryUsedPercent: 40,
        capturedAt: TestSupport.epoch
    )

    let live = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: cache
    ).snapshot(now: TestSupport.epoch)
    expectEqual(live.health, .ok, "live read is ok")
    _ = expectNotNil(cache.load(), "successful live read writes the cache")

    let fallback = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch.addingTimeInterval(300))

    expectEqual(fallback.health, .stale, "fallback is stale")
    expectEqual(
        fallback.statusText,
        "Cached local reading · observed 5m ago",
        "cached local status"
    )
    expectEqual(
        fallback.note,
        "Last successful live read cached locally; not current.",
        "cached local note"
    )
    expectEqual(fallback.observedAt, TestSupport.epoch, "cached observedAt")
    expectClose(
        fallback.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.8,
        "cached primary remaining"
    )
}

func checkCodexNoSessionDependency() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }

    // A decoy rollout with rate limits and a prompt-like body. It must never
    // be read by the app.
    let sessions = directory.appendingPathComponent("codex-sessions", isDirectory: true)
    let decoy = sessions
        .appendingPathComponent("2027/01/15", isDirectory: true)
        .appendingPathComponent("rollout-decoy.jsonl")
    try TestSupport.writeText(
        #"{"payload":{"prompt":"SECRET MESSAGE","rate_limits":{"primary":{"used_percent":99,"window_minutes":300,"resets_at":1800003600}}}}"# + "\n",
        to: decoy
    )

    let cacheURL = directory.appendingPathComponent("openai-rate-limits.json")
    let paths = QuotaPaths(
        availabilityState: directory.appendingPathComponent("state.json"),
        budget: directory.appendingPathComponent("budget.json"),
        policy: directory.appendingPathComponent("policy.json"),
        antigravityState: directory.appendingPathComponent("antigravity.json"),
        codexSessions: sessions,
        openAICache: cacheURL
    )
    let provider = CodexSnapshotProvider(
        paths: paths,
        codex: FixedCodexSource(error: .timedOut("timeout"))
    )

    let withoutCache = await provider.snapshot(now: TestSupport.epoch)
    expectEqual(withoutCache.health, .error, "sessions are not used as a cache")
    expect(withoutCache.windows.isEmpty, "no quota is recovered from session files")

    let cache = CodexQuotaCache(fileURL: cacheURL)
    try cache.save(
        Fixtures.liveCodexReading(
            primaryUsedPercent: 12,
            secondaryUsedPercent: 30,
            capturedAt: TestSupport.epoch
        )
    )
    let withCache = await provider.snapshot(now: TestSupport.epoch)
    expectEqual(withCache.health, .stale, "app-owned cache is used")
    expectClose(
        withCache.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.88,
        "app-owned cache values, not session values"
    )
}

func checkCodexOldCache() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(
        fileURL: directory.appendingPathComponent("openai-rate-limits.json")
    )
    try cache.save(
        Fixtures.liveCodexReading(
            primaryUsedPercent: 55,
            capturedAt: TestSupport.epoch.addingTimeInterval(-45 * 60)
        )
    )

    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .commandFailed("boom")),
        cache: cache
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .stale, "old fallback is stale")
    expectEqual(
        snapshot.statusText,
        "Cached local reading · observed 45m ago",
        "old cache age is reported"
    )
}

func checkCodexExpiredCache() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(
        fileURL: directory.appendingPathComponent("openai-rate-limits.json")
    )
    try cache.save(
        Fixtures.liveCodexReading(
            primaryUsedPercent: 83,
            secondaryUsedPercent: 60,
            primaryResetsAt: TestSupport.epoch.addingTimeInterval(-3600),
            secondaryResetsAt: TestSupport.epoch.addingTimeInterval(-7200),
            capturedAt: TestSupport.epoch.addingTimeInterval(-300)
        )
    )

    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .stale, "expired cache is stale")
    expectEqual(
        snapshot.statusText,
        "Cached local reading · observed 5m ago",
        "expired cache keeps its cached status"
    )
    expectEqual(snapshot.windows.count, 2, "expired windows are retained")
    for window in snapshot.windows {
        expectNil(window.remainingFraction, "expired window \(window.id) has no value")
        _ = expectNotNil(window.resetsAt, "expired window \(window.id) keeps its reset time")
    }
}

func checkCodexAuthNoCache() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(
        fileURL: directory.appendingPathComponent("openai-rate-limits.json")
    )
    try cache.save(
        Fixtures.liveCodexReading(
            primaryUsedPercent: 55,
            capturedAt: TestSupport.epoch.addingTimeInterval(-300)
        )
    )

    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .notAuthenticated("Run `codex login`")),
        cache: cache
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .authRequired, "auth failure is authRequired")
    expectEqual(snapshot.statusText, "Run `codex login`", "login instruction")
    expect(snapshot.windows.isEmpty, "auth failure does not show cached quota")
}

// MARK: - Snapshot mapping

func checkCodexLiveSnapshot() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reading = Fixtures.liveCodexReading(
        primaryUsedPercent: 20,
        secondaryUsedPercent: 40,
        planType: "plus",
        capturedAt: TestSupport.epoch
    )
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(
            fileURL: directory.appendingPathComponent("cache.json")
        )
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "live reading is ok")
    expectEqual(snapshot.subtitle, "ChatGPT Plus", "plan subtitle")
    expectEqual(snapshot.observedAt, TestSupport.epoch, "live observedAt")
    expectEqual(snapshot.windows.count, 2, "two live windows")
    guard let primary = expectNotNil(
        snapshot.windows.first { $0.kind == .fiveHour },
        "five-hour window"
    ), let secondary = expectNotNil(
        snapshot.windows.first { $0.kind == .weekly },
        "weekly window"
    ) else { return }
    expectEqual(primary.label, "5-hour", "primary label")
    expectEqual(primary.windowDuration, 18_000, "primary duration 5 h")
    expectClose(primary.remainingFraction, 0.8, "primary remaining")
    expectEqual(secondary.label, "Weekly", "secondary label")
    expectEqual(secondary.windowDuration, 604_800, "secondary duration 7 d")
    expectClose(secondary.remainingFraction, 0.6, "secondary remaining")
    expectNil(snapshot.controllerNote, "no controller note when usage is allowed")
}

func checkCodexWeeklyOnly() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reading = Fixtures.liveCodexReading(
        primaryUsedPercent: nil,
        secondaryUsedPercent: 30,
        planType: "pro"
    )
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(
            fileURL: directory.appendingPathComponent("cache.json")
        )
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "weekly-only reading is ok")
    expectEqual(snapshot.windows.count, 1, "weekly-only has one window")
    expectEqual(snapshot.windows.first?.kind, .weekly, "weekly kind")
    expectEqual(snapshot.subtitle, "ChatGPT Pro", "pro subtitle")
}

func checkCodexControllerNote() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reading = Fixtures.liveCodexReading(ordinaryUsageAllowed: false)
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(
            fileURL: directory.appendingPathComponent("cache.json")
        )
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "usage policy does not change quota health")
    expectEqual(
        snapshot.controllerNote,
        "ChatGPT usage is not currently allowed",
        "disallowed ordinary usage is a controller note"
    )
}

func checkCodexExpiredLive() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reading = Fixtures.liveCodexReading(
        primaryUsedPercent: 10,
        secondaryUsedPercent: 20,
        primaryResetsAt: TestSupport.epoch.addingTimeInterval(-1),
        secondaryResetsAt: TestSupport.epoch.addingTimeInterval(-2)
    )
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(
            fileURL: directory.appendingPathComponent("cache.json")
        )
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "live response health is still ok")
    expectEqual(
        snapshot.statusText,
        "Window reset passed · awaiting fresh usage",
        "expired live window status"
    )
    for window in snapshot.windows {
        expectNil(window.remainingFraction, "expired live window \(window.id) has no value")
    }
}

func checkCodexFailureNoCache() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(
        fileURL: directory.appendingPathComponent("openai-rate-limits.json")
    )

    let unsupported = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .unsupported("no codex")),
        cache: cache
    ).snapshot(now: TestSupport.epoch)
    expectEqual(unsupported.health, .unavailable, "missing CLI is unavailable")

    let failed = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch)
    expectEqual(failed.health, .error, "timeout without cache is an error")
    _ = expectNotNil(failed.diagnostic, "timeout diagnostic")
}
