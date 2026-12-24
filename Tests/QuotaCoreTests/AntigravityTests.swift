import Foundation
import Darwin
import QuotaCore

private func antigravityGeminiProvider(_ url: URL) -> AntigravityPoolProvider {
    AntigravityPoolProvider(
        id: .antigravityGemini,
        poolKey: "ag-gemini",
        defaultSubtitle: "Gemini Models",
        fileURL: url
    )
}

private func antigravityClaudeProvider(_ url: URL) -> AntigravityPoolProvider {
    AntigravityPoolProvider(
        id: .antigravityClaude,
        poolKey: "ag-claude",
        defaultSubtitle: "Claude and GPT models",
        fileURL: url
    )
}

func checkAntigravityBothPools() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-5 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.97, resetsAt: now.addingTimeInterval(3600)),
                    Fixtures.bucket(window: "weekly", remaining: 0.99, resetsAt: now.addingTimeInterval(86_400)),
                ]
            ),
            claude: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Claude and GPT models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.98, resetsAt: now.addingTimeInterval(3600)),
                    Fixtures.bucket(window: "weekly", remaining: 0.95, resetsAt: now.addingTimeInterval(86_400)),
                ]
            )
        ),
        to: url
    )

    let gemini = await antigravityGeminiProvider(url).snapshot(now: now)
    let claude = await antigravityClaudeProvider(url).snapshot(now: now)

    expectEqual(gemini.health, .ok, "Gemini pool is fresh")
    expectEqual(gemini.subtitle, "Gemini Models", "Gemini group subtitle")
    expect(gemini.observedAt == observed, "Gemini observedAt")
    expectEqual(gemini.windows.count, 2, "Gemini has two buckets")
    expectClose(
        gemini.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.97,
        "Antigravity remaining is already a remaining fraction"
    )
    expectClose(gemini.windows.first { $0.kind == .weekly }?.remainingFraction, 0.99, "Gemini weekly")

    expectEqual(claude.health, .ok, "Claude pool is fresh")
    expectEqual(claude.subtitle, "Claude and GPT models", "Claude group subtitle")
    expectClose(claude.windows.first { $0.kind == .fiveHour }?.remainingFraction, 0.98, "Claude five-hour")
    expectClose(claude.windows.first { $0.kind == .weekly }?.remainingFraction, 0.95, "Claude weekly")
}

func checkAntigravityMissingPool() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.8, resetsAt: now.addingTimeInterval(3600)),
                ]
            ),
            claude: nil
        ),
        to: url
    )

    let gemini = await antigravityGeminiProvider(url).snapshot(now: now)
    let claude = await antigravityClaudeProvider(url).snapshot(now: now)

    expectEqual(gemini.health, .ok, "present pool still works")
    expectEqual(claude.health, .unavailable, "missing pool is unavailable")
    expect(claude.statusText?.contains("ag-claude") == true, "missing pool is named")
    _ = expectNotNil(claude.diagnostic, "missing pool diagnostic")
}

func checkAntigravityStale() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-45 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.75, resetsAt: now.addingTimeInterval(3600)),
                    Fixtures.bucket(window: "weekly", remaining: 0.9, resetsAt: now.addingTimeInterval(86_400)),
                ]
            ),
            claude: nil
        ),
        to: url
    )

    let snapshot = await antigravityGeminiProvider(url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "45 minutes old is stale")
    expect(snapshot.statusText?.contains("Stale") == true, "stale status is labelled")
    expectEqual(snapshot.windows.count, 2, "stale values are retained")
    expectClose(
        snapshot.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.75,
        "stale five-hour value retained"
    )
}

func checkAntigravityStaleResetPassed() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-45 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.75, resetsAt: now.addingTimeInterval(-60)),
                    Fixtures.bucket(window: "weekly", remaining: 0.9, resetsAt: now.addingTimeInterval(86_400)),
                ]
            ),
            claude: nil
        ),
        to: url
    )

    let snapshot = await antigravityGeminiProvider(url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "stale telemetry stays stale")
    expectNil(
        snapshot.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        "reset-passed five-hour value is meaningless"
    )
    expectClose(
        snapshot.windows.first { $0.kind == .weekly }?.remainingFraction,
        0.9,
        "still-valid weekly value retained"
    )
    expectEqual(
        snapshot.statusText,
        "Window reset passed · awaiting fresh usage",
        "reset-passed status"
    )
}

func checkAntigravityPartialBuckets() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(window: "5h", remaining: 0.6, resetsAt: now.addingTimeInterval(3600)),
                ]
            ),
            claude: nil
        ),
        to: url
    )

    let snapshot = await antigravityGeminiProvider(url).snapshot(now: now)

    expectEqual(snapshot.health, .ok, "partial pool with one measured bucket is ok")
    expectEqual(snapshot.windows.count, 1, "unmeasured buckets are not invented")
    expectEqual(snapshot.windows.first?.kind, .fiveHour, "the measured bucket is five-hour")
}

func checkAntigravityMissingFile() async {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("missing-\(UUID().uuidString)/state.json")
    let now = TestSupport.epoch

    let gemini = await antigravityGeminiProvider(url).snapshot(now: now)
    let claude = await antigravityClaudeProvider(url).snapshot(now: now)

    expectEqual(gemini.health, .unavailable, "missing file makes Gemini unavailable")
    expectEqual(claude.health, .unavailable, "missing file makes Claude unavailable")
}

// MARK: - Manual force / poll diagnostics / account-row dedupe

/// Same-byte-length JSON so an in-place rewrite keeps the file size (and thus
/// the stamp) unchanged.
private func antigravitySameLengthJSON(
    remaining: String,
    observedAt: Date,
    resetAt: Date
) -> String {
    let observed = TestSupport.milliseconds(observedAt)
    let reset = TestSupport.milliseconds(resetAt)
    return "{\"pools\":{\"ag-gemini\":{\"group\":\"Gemini\",\"observedAt\":\(observed),"
        + "\"buckets\":[{\"window\":\"5h\",\"remaining\":\(remaining),\"resetAt\":\(reset)}]}}}"
}

private func antigravityStat(_ url: URL) throws -> stat {
    var info = stat()
    guard stat(url.path, &info) == 0 else {
        throw NSError(domain: "AntigravityTests", code: 1)
    }
    return info
}

/// Overwrite in place so the inode is preserved (unlike an atomic replace).
private func antigravityOverwriteInPlace(_ text: String, at url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: Data(text.utf8))
}

private func antigravityRestoreModificationTime(_ ts: timespec, to url: URL) throws {
    let times = [ts, ts]
    let result = times.withUnsafeBufferPointer {
        utimensat(AT_FDCWD, url.path, $0.baseAddress, 0)
    }
    guard result == 0 else {
        throw NSError(domain: "AntigravityTests", code: 2)
    }
}

func checkAntigravityManualForceBypassesCache() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-60)
    let url = directory.appendingPathComponent("state.json")

    let first = antigravitySameLengthJSON(
        remaining: "0.10",
        observedAt: observed,
        resetAt: now.addingTimeInterval(3600)
    )
    let second = antigravitySameLengthJSON(
        remaining: "0.90",
        observedAt: observed,
        resetAt: now.addingTimeInterval(3600)
    )
    expectEqual(
        first.utf8.count,
        second.utf8.count,
        "fixture variants have equal byte length"
    )

    try Data(first.utf8).write(to: url)
    let original = try antigravityStat(url)

    let cache = FileStampCache()
    let provider = AntigravityPoolProvider(
        id: .antigravityGemini,
        poolKey: "ag-gemini",
        defaultSubtitle: "Gemini Models",
        fileURL: url,
        cache: cache
    )

    let primed = await provider.snapshot(now: now)
    expectClose(
        primed.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.10,
        "cache primed with the first version"
    )

    // Rewrite the contents but restore mtime so mtime+size+inode are unchanged.
    try antigravityOverwriteInPlace(second, at: url)
    try antigravityRestoreModificationTime(original.st_mtimespec, to: url)
    let rewritten = try antigravityStat(url)
    expectEqual(Int(rewritten.st_size), Int(original.st_size), "rewrite preserves size")
    expectEqual(rewritten.st_ino, original.st_ino, "rewrite preserves inode")

    let cached = await provider.snapshot(now: now)
    expectClose(
        cached.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.10,
        "normal read keeps the cached bytes"
    )

    provider.requestRefreshNow()
    let forced = await provider.snapshot(now: now)
    expectClose(
        forced.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.90,
        "forced read bypasses the stamp cache"
    )

    // The one-shot flag is consumed: the next ordinary read uses the cache.
    let after = await provider.snapshot(now: now)
    expectClose(
        after.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.10,
        "force flag is consumed exactly once"
    )
}

func checkAntigravityPollErrorDiagnostic() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-45 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.antigravityState(
            observedAt: observed,
            gemini: Fixtures.antigravityPool(
                observedAt: observed,
                group: "Gemini Models",
                buckets: [
                    Fixtures.bucket(
                        window: "5h",
                        remaining: 0.8,
                        resetsAt: now.addingTimeInterval(3600)
                    ),
                ]
            ),
            claude: nil
        ),
        to: url
    )

    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    let errorLine = "{\"ev\":\"poll_error\","
        + "\"ts\":\"\(iso.string(from: now.addingTimeInterval(-5 * 60)))\","
        + "\"e\":\"Eligibility check failed: Your current account is not eligible for "
        + "Antigravity. Verify at https://accounts.google.com/o/oauth2/auth?client_id=abc "
        + "to continue.\"}\n"
    try TestSupport.writeText(
        errorLine,
        to: directory.appendingPathComponent("events.jsonl")
    )

    let snapshot = await antigravityGeminiProvider(url).snapshot(now: now)
    let diagnostic = snapshot.diagnostic ?? ""

    expect(diagnostic.contains("poller failing"), "diagnostic explains the failing poller")
    expect(!diagnostic.contains("https://"), "diagnostic strips the sign-in URL")
    expect(diagnostic.contains("Eligibility check failed"), "diagnostic keeps the error text")
    expectEqual(snapshot.health, .stale, "stale telemetry is still labelled stale")
}

func checkAntigravityAccountDetailsDedupe() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let observed = now.addingTimeInterval(-5 * 60)
    let url = directory.appendingPathComponent("state.json")

    var state = Fixtures.antigravityState(
        observedAt: observed,
        gemini: Fixtures.antigravityPool(
            observedAt: observed,
            group: "Gemini Models",
            buckets: [
                Fixtures.bucket(
                    window: "5h",
                    remaining: 0.9,
                    resetsAt: now.addingTimeInterval(3600)
                ),
            ]
        ),
        claude: Fixtures.antigravityPool(
            observedAt: observed,
            group: "Claude and GPT models",
            buckets: [
                Fixtures.bucket(
                    window: "weekly",
                    remaining: 0.8,
                    resetsAt: now.addingTimeInterval(86_400)
                ),
            ]
        )
    )
    state["polledAt"] = TestSupport.milliseconds(observed)
    state["credits"] = [
        "remaining": 0,
        "at": TestSupport.milliseconds(observed),
    ]
    try TestSupport.writeJSON(state, to: url)

    let gemini = await antigravityGeminiProvider(url).snapshot(now: now)
    let claude = await antigravityClaudeProvider(url).snapshot(now: now)

    let geminiIDs = gemini.details.map(\.id)
    let claudeIDs = claude.details.map(\.id)
    expectEqual(
        geminiIDs,
        claudeIDs,
        "both pools expose identical account-level detail ids"
    )
    expectEqual(
        Set(geminiIDs).count,
        geminiIDs.count,
        "no duplicate detail ids within the Gemini snapshot"
    )
    expectEqual(
        Set(claudeIDs).count,
        claudeIDs.count,
        "no duplicate detail ids within the Claude snapshot"
    )

    let labels = Set(gemini.details.map(\.label))
    expect(labels.contains("Purchased credits"), "Purchased credits row exists")
    expect(labels.contains("Included allowance"), "Included allowance row exists")
    expect(
        labels.contains("Consumer Gemini app allowance"),
        "Consumer Gemini app allowance row exists"
    )
    expect(
        gemini.details.contains {
            $0.label == "Purchased credits" && $0.value == "0 (none in use)"
        },
        "zero purchased credits are labelled honestly"
    )
}
