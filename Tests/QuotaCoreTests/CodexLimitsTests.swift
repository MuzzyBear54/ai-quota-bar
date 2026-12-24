import Foundation
import QuotaCore

private func codexDynamicResponse() -> [String: Any] {
    let primary: [String: Any] = [
        "usedPercent": 9.0,
        "windowDurationMins": 300,
        "resetsAt": 1_800_003_600,
    ]
    let secondary: [String: Any] = [
        "usedPercent": 49.0,
        "windowDurationMins": 10_080,
        "resetsAt": 1_800_086_400,
    ]
    return [
        "id": 2,
        "result": [
            "ordinaryUsageAllowed": true,
            "rateLimits": [
                "limitId": "codex",
                "limitName": NSNull(),
                "primary": primary,
                "secondary": secondary,
                "credits": ["hasCredits": false, "balance": "0"],
                "individualLimit": "10",
                "spendControlReached": false,
                "planType": "plus",
                "rateLimitReachedType": NSNull(),
            ],
            "rateLimitsByLimitId": [
                "codex": [
                    "limitId": "codex",
                    "limitName": NSNull(),
                    "primary": primary,
                    "secondary": secondary,
                    "credits": ["hasCredits": false, "balance": "0"],
                    "individualLimit": "10",
                    "spendControlReached": false,
                    "planType": "plus",
                    "rateLimitReachedType": NSNull(),
                ],
                "codex-mini": [
                    "limitId": "codex-mini",
                    "limitName": "Codex Mini",
                    "primary": [
                        "usedPercent": 5.0,
                        "windowDurationMins": 300,
                        "resetsAt": 1_800_004_000,
                    ],
                    "secondary": [
                        "usedPercent": 15.0,
                        "windowDurationMins": 10_080,
                        "resetsAt": 1_800_090_000,
                    ],
                    "credits": ["hasCredits": true, "balance": "7"],
                    "individualLimit": NSNull(),
                    "spendControlReached": false,
                    "planType": "plus",
                    "rateLimitReachedType": NSNull(),
                ],
            ],
            "rateLimitResetCredits": [
                "availableCount": 2,
                "credits": [
                    [
                        "id": "credit-1",
                        "title": "Full reset (Weekly + 5 hr)",
                        "status": "available",
                        "expiresAt": 1_797_109_322,
                    ],
                    [
                        "id": "credit-2",
                        "title": "Full reset (Weekly + 5 hr)",
                        "status": "available",
                        "expiresAt": 1_798_267_135,
                    ],
                ],
            ],
        ],
    ]
}

private func codexLimitsOnlyResponse() -> [String: Any] {
    [
        "id": 2,
        "result": [
            "rateLimitsByLimitId": [
                "codex": [
                    "limitId": "codex",
                    "limitName": NSNull(),
                    "primary": [
                        "usedPercent": 25.0,
                        "windowDurationMins": 300,
                        "resetsAt": 1_800_003_600,
                    ],
                    "secondary": [
                        "usedPercent": 60.0,
                        "windowDurationMins": 10_080,
                        "resetsAt": 1_800_086_400,
                    ],
                    "planType": "plus",
                ],
            ],
        ],
    ]
}

func checkCodexDynamicLimitsAndResetCredits() throws {
    let reading = try CodexResponseParser.parseRateLimits(
        from: codexDynamicResponse(),
        capturedAt: TestSupport.epoch
    )

    expectEqual(reading.limitsByID.count, 2, "both limits parsed")
    expectEqual(reading.primary?.usedPercent, 9, "top-level primary preserved")
    expectEqual(reading.secondary?.usedPercent, 49, "top-level secondary preserved")
    expectEqual(reading.resetCreditsAvailable, 2, "reset credit count")
    expectEqual(reading.resetCredits.count, 2, "reset credit list")
    expectEqual(
        reading.resetCredits.first?.expiresAt,
        Date(timeIntervalSince1970: 1_797_109_322),
        "reset credit expiry is epoch seconds"
    )
    expectEqual(reading.spendControlReached, false, "spend control")
    expectEqual(reading.individualLimit, "10", "individual limit")

    guard let codex = reading.limitsByID["codex"],
          let mini = reading.limitsByID["codex-mini"] else {
        expect(false, "both limit buckets present")
        return
    }
    expectEqual(codex.limitId, "codex", "codex limit id")
    expectNil(codex.limitName, "codex has no limit name")
    expectEqual(codex.primary?.usedPercent, 9, "codex primary")
    expectEqual(mini.limitName, "Codex Mini", "mini limit name")
    expectEqual(mini.hasCredits, true, "mini has credits")
    expectEqual(mini.creditsBalance, "7", "mini credits balance")
}

func checkCodexDynamicLimitWindows() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let reading = try CodexResponseParser.parseRateLimits(
        from: codexDynamicResponse(),
        capturedAt: TestSupport.epoch
    )
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(fileURL: directory.appendingPathComponent("cache.json"))
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "dynamic limits read is ok")
    expectEqual(snapshot.windows.count, 4, "two windows per limit")
    expectEqual(snapshot.provenance, .live, "live provenance")
    expectEqual(
        snapshot.sourceSummary,
        "Codex app-server · account/rateLimits/read",
        "source summary"
    )

    let codexWindows = snapshot.windows.filter { $0.id.hasPrefix("openai.codex.") }
    let miniWindows = snapshot.windows.filter { $0.id.hasPrefix("openai.codex-mini.") }
    expectEqual(codexWindows.count, 2, "codex windows")
    expectEqual(miniWindows.count, 2, "mini windows")
    expectEqual(codexWindows.map(\.groupLabel), ["codex", "codex"], "codex group label")
    expectEqual(miniWindows.map(\.groupLabel), ["Codex Mini", "Codex Mini"], "mini group label")
    expectEqual(codexWindows.map(\.kind), [.fiveHour, .weekly], "5h then weekly")
    for window in snapshot.windows {
        expectEqual(window.observedAt, TestSupport.epoch, "window observedAt is capturedAt")
    }

    let resetRow = snapshot.details.first { $0.id == "openai.reset-credits" }
    expectEqual(resetRow?.value, "2 available", "reset credits detail")
    expect(
        snapshot.details.filter { $0.id.hasPrefix("openai.reset-credit.") }.count == 2,
        "each reset credit is listed"
    )
    expect(
        snapshot.details.contains { $0.id == "openai.plan" && $0.value == "plus" },
        "plan detail"
    )
}

func checkCodexLimitsOnlyResponseAccepted() async throws {
    let reading = try CodexResponseParser.parseRateLimits(
        from: codexLimitsOnlyResponse(),
        capturedAt: TestSupport.epoch
    )
    expectEqual(reading.limitsByID.count, 1, "limits-only response parsed")
    expectEqual(reading.primary?.usedPercent, 25, "top-level view derived from single limit")
    expectEqual(reading.secondary?.usedPercent, 60, "secondary derived from single limit")

    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(fileURL: directory.appendingPathComponent("cache.json"))
    let provider = CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: cache
    )
    let snapshot = await provider.snapshot(now: TestSupport.epoch)
    expectEqual(snapshot.health, .ok, "limits-only read is ok")
    expectEqual(snapshot.windows.count, 2, "single limit still produces 5h + weekly")
    for window in snapshot.windows {
        expectNil(window.groupLabel, "single unnamed limit has no group label")
    }

    let fallback = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch.addingTimeInterval(60))
    expectEqual(fallback.health, .stale, "limits-only reading is cached")
    expectEqual(fallback.windows.count, 2, "cached limits-only windows")
}

func checkCodexOldCacheDecodesWithoutNewFields() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cacheURL = directory.appendingPathComponent("old-cache.json")
    try TestSupport.writeJSON(
        [
            "primary": [
                "usedPercent": 25.0,
                "windowDurationMins": 300,
                "resetsAt": "2027-01-15T09:00:00Z",
            ],
            "secondary": [
                "usedPercent": 50.0,
                "windowDurationMins": 10_080,
                "resetsAt": "2027-01-16T08:00:00Z",
            ],
            "planType": "plus",
            "creditsBalance": "3",
            "hasCredits": true,
            "ordinaryUsageAllowed": true,
            "capturedAt": "2027-01-15T08:00:00Z",
        ],
        to: cacheURL
    )

    let cache = CodexQuotaCache(fileURL: cacheURL)
    guard let loaded = expectNotNil(cache.load(), "old cache decodes") else { return }
    expectEqual(loaded.reading.primary?.usedPercent, 25, "old primary")
    expectEqual(loaded.reading.secondary?.usedPercent, 50, "old secondary")
    expect(loaded.reading.limitsByID.isEmpty, "old cache has no dynamic limits")
    expectNil(loaded.reading.resetCreditsAvailable, "old cache reset count is nil")
    expect(loaded.reading.resetCredits.isEmpty, "old cache reset list is empty")
    expectNil(loaded.reading.spendControlReached, "old cache spend control is nil")
    expectNil(loaded.reading.individualLimit, "old cache individual limit is nil")

    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch.addingTimeInterval(60))
    expectEqual(snapshot.health, .stale, "old cache still backs a stale snapshot")
    expectEqual(snapshot.windows.count, 2, "old cache windows")
    expectEqual(snapshot.provenance, .cached, "old cache provenance")
}

func checkCodexSingleNamedLimitKeepsNoGroup() async throws {
    let response: [String: Any] = [
        "id": 2,
        "result": [
            "rateLimitsByLimitId": [
                "codex-mini": [
                    "limitId": "codex-mini",
                    "limitName": "Codex Mini",
                    "primary": [
                        "usedPercent": 25.0,
                        "windowDurationMins": 300,
                        "resetsAt": 1_800_003_600,
                    ],
                    "secondary": [
                        "usedPercent": 60.0,
                        "windowDurationMins": 10_080,
                        "resetsAt": 1_800_086_400,
                    ],
                    "planType": "plus",
                ],
            ],
        ],
    ]
    let reading = try CodexResponseParser.parseRateLimits(
        from: response,
        capturedAt: TestSupport.epoch
    )
    expectEqual(reading.limitsByID.count, 1, "one named limit")

    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(reading: reading),
        cache: CodexQuotaCache(fileURL: directory.appendingPathComponent("cache.json"))
    ).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.windows.count, 2, "single limit still has two windows")
    for window in snapshot.windows {
        expectNil(window.groupLabel, "single named limit has no group label")
    }
    expectEqual(snapshot.windows.map(\.label), ["5-hour", "Weekly"], "default labels stay")
}

func checkCodexMultiLimitCacheRoundTrip() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let cache = CodexQuotaCache(fileURL: directory.appendingPathComponent("cache.json"))
    let reading = try CodexResponseParser.parseRateLimits(
        from: codexDynamicResponse(),
        capturedAt: TestSupport.epoch
    )
    try cache.save(reading)

    guard let loaded = expectNotNil(cache.load(), "dynamic cache round-trip") else { return }
    expectEqual(loaded.reading.limitsByID.count, 2, "dynamic limits survive caching")
    expectEqual(loaded.reading.resetCredits.count, 2, "reset credits survive caching")

    let snapshot = await CodexSnapshotProvider(
        reader: FixedCodexSource(error: .timedOut("timeout")),
        cache: cache
    ).snapshot(now: TestSupport.epoch.addingTimeInterval(60))
    expectEqual(snapshot.windows.count, 4, "cached dynamic limits produce four windows")
    expectEqual(snapshot.provenance, .cached, "dynamic cache provenance")
}
