import Foundation
import QuotaCore

private let claudeTestTimeZone = TimeZone(identifier: "Asia/Jerusalem")!
private let claudeISO = ISO8601DateFormatter()

private func claudeDate(_ text: String) -> Date {
    guard let date = claudeISO.date(from: text) else {
        fatalError("bad test date: \(text)")
    }
    return date
}

private func claudeLiveEnvelope(
    result: String,
    isError: Any = false,
    localCommand: String = "usage",
    numTurns: Any = 0,
    totalCost: Any = 0,
    usage: [String: Any]? = nil
) -> [String: Any] {
    [
        "is_error": isError,
        "local_command": localCommand,
        "num_turns": numTurns,
        "total_cost_usd": totalCost,
        "usage": usage ?? [
            "input_tokens": 0,
            "output_tokens": 0,
            "cache_creation_input_tokens": 0,
            "cache_read_input_tokens": 0,
            "cache_creation": [
                "ephemeral_1h_input_tokens": 0,
                "ephemeral_5m_input_tokens": 0,
            ],
            "output_tokens_details": ["thinking_tokens": 0],
            "server_tool_use": [
                "web_search_requests": 0,
                "web_fetch_requests": 0,
            ],
        ],
        "result": result,
    ]
}

private func parseClaudeLive(
    _ result: String,
    now: Date,
    usage: [String: Any]? = nil
) -> ClaudeUsageParseResult {
    let envelope = claudeLiveEnvelope(result: result, usage: usage)
    guard let data = try? JSONSerialization.data(withJSONObject: envelope) else {
        fatalError("could not encode Claude fixture")
    }
    return ClaudeUsageParser.parse(
        data: data,
        capturedAt: now,
        now: now,
        timeZone: claudeTestTimeZone
    )
}

private func parseClaudeEnvelope(
    _ envelope: [String: Any],
    now: Date
) -> ClaudeUsageParseResult {
    guard let data = try? JSONSerialization.data(withJSONObject: envelope) else {
        fatalError("could not encode Claude fixture")
    }
    return ClaudeUsageParser.parse(
        data: data,
        capturedAt: now,
        now: now,
        timeZone: claudeTestTimeZone
    )
}

private func liveReading(_ result: ClaudeUsageParseResult) -> ClaudeLiveReading? {
    if case .success(let reading) = result { return reading }
    return nil
}

private func makeClaudeLiveProvider(
    directory: URL,
    source: any ClaudeLiveSource,
    breaker: ClaudeLiveCircuitBreaker = ClaudeLiveCircuitBreaker(),
    maxCacheAge: TimeInterval = 6 * 60 * 60
) -> ClaudeLiveProvider {
    ClaudeLiveProvider(
        controllerStateURL: directory.appendingPathComponent("state.json"),
        cacheURL: directory.appendingPathComponent("claude-usage.json"),
        source: source,
        minimumProbeInterval: 0,
        circuitBreaker: breaker,
        maxCacheAge: maxCacheAge,
        timeZone: claudeTestTimeZone
    )
}

// MARK: - Parsing

func checkClaudeLiveParsesActiveAndInactive() async throws {
    let now = claudeDate("2026-12-02T00:00:00Z")

    let activeText = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 43% used · resets Dec 3 at 1:59am (Asia/Jerusalem)
    Current week (all models): 24% used · resets Dec 3 at 1:59am (Asia/Jerusalem)
    """
    guard let active = liveReading(parseClaudeLive(activeText, now: now)) else {
        expect(false, "active usage parsed")
        return
    }
    expectEqual(active.windows.count, 2, "active reading has two windows")
    let session = active.windows[0]
    let weekly = active.windows[1]
    expectEqual(session.kind, .fiveHour, "session is the 5-hour window")
    expectClose(session.remainingFraction, 0.57, "session remaining")
    expectEqual(session.availability, .measured, "active session is measured")
    expectNotNil(session.resetsAt, "active session reset parsed")
    expectEqual(weekly.kind, .weekly, "weekly kind")
    expectClose(weekly.remainingFraction, 0.76, "weekly remaining")
    expectNil(weekly.groupLabel, "single all-models weekly has no extra group")
    expectEqual(weekly.label, "Weekly", "all-models weekly label")

    let inactiveText = """
    Current session: 0% used
    Current week (all models): 24% used · resets Dec 3 at 1:59am (Asia/Jerusalem)
    """
    guard let inactive = liveReading(parseClaudeLive(inactiveText, now: now)) else {
        expect(false, "inactive usage parsed")
        return
    }
    let inactiveSession = inactive.windows[0]
    expectEqual(inactiveSession.availability, .inactive, "0% with no reset is inactive")
    expectClose(inactiveSession.remainingFraction, 1.0, "inactive session is fully available")
    expectNil(inactiveSession.resetsAt, "inactive session has no invented reset")

    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let snapshot = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.success(inactive))
    ).snapshot(now: now)
    expectEqual(snapshot.health, .ok, "live parse is healthy")
    expectEqual(snapshot.provenance, .live, "live provenance")
    expectEqual(snapshot.windows.first?.availability, .inactive, "snapshot keeps inactive availability")
}

func checkClaudeLiveMultipleWeeklyGrouping() {
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = """
    Current session: 0% used
    Current week (all models): 24% used
    Current week (Sonnet only): 10% used
    """
    guard let reading = liveReading(parseClaudeLive(text, now: now)) else {
        expect(false, "multi-weekly usage parsed")
        return
    }
    expectEqual(reading.windows.count, 3, "session + two weekly windows")
    let session = reading.windows[0]
    let allModels = reading.windows[1]
    let sonnet = reading.windows[2]
    expectEqual(session.id, "claude.session", "session first")
    expectNil(session.groupLabel, "session belongs to the default group")
    expectEqual(allModels.kind, .weekly, "all-models weekly second")
    expectNil(allModels.groupLabel, "all-models weekly stays in the default group")
    expectEqual(session.kind, .fiveHour, "5h before weekly in the default group")
    expectEqual(sonnet.kind, .weekly, "extra weekly")
    expectEqual(sonnet.groupLabel, "Sonnet only", "extra model-scoped weekly gets a group")
    expectEqual(reading.windows.map(\.kind), [.fiveHour, .weekly, .weekly], "display order")
}

func checkClaudeLiveSessionMeasuredWithoutReset() {
    let now = claudeDate("2026-12-02T00:00:00Z")
    guard let reading = liveReading(
        parseClaudeLive("Current session: 20% used", now: now)
    ) else {
        expect(false, "measured session parsed")
        return
    }
    let session = reading.windows[0]
    expectEqual(session.availability, .measured, "nonzero session is measured")
    expectClose(session.remainingFraction, 0.8, "measured remaining")
    expectNil(session.resetsAt, "no invented reset")
}

// MARK: - Reset parsing

func checkClaudeResetParsingAndRollover() {
    let tz = claudeTestTimeZone
    let now = claudeDate("2026-12-02T00:00:00Z")

    let expected = Calendar(identifier: .gregorian).date(from: DateComponents(
        timeZone: tz, year: 2026, month: 12, day: 3, hour: 1, minute: 59
    ))
    if let expected {
        let parsed = ClaudeResetParser.parse(
            "Dec 3 at 1:59am (Asia/Jerusalem)",
            now: now,
            timeZone: tz
        )
        expectEqual(parsed, expected, "h:mma reset parses without rounding the minute")
    } else {
        expect(false, "could not build expected reset date")
    }

    let twoAM = calendarDate(tz, 2026, 12, 3, 2, 0)
    expectEqual(
        ClaudeResetParser.parse("Dec 3 at 2am (Asia/Jerusalem)", now: now, timeZone: tz),
        twoAM,
        "ham reset parses"
    )
    expectEqual(
        ClaudeResetParser.parse("Dec 3 at 02:00 (Asia/Jerusalem)", now: now, timeZone: tz),
        twoAM,
        "24-hour reset parses"
    )
    expectEqual(
        ClaudeResetParser.parse("2026-12-03T02:00:00Z", now: now, timeZone: tz),
        claudeDate("2026-12-03T02:00:00Z"),
        "ISO reset parses"
    )

    let december31 = claudeDate("2026-12-31T12:00:00Z")
    expectEqual(
        ClaudeResetParser.parse("Jan 2 at 2am (Asia/Jerusalem)", now: december31, timeZone: tz),
        calendarDate(tz, 2027, 1, 2, 2, 0),
        "year-less January resolves to the next year"
    )
    let december4 = claudeDate("2026-12-04T12:00:00Z")
    expectEqual(
        ClaudeResetParser.parse("Dec 3 at 1:59am (Asia/Jerusalem)", now: december4, timeZone: tz),
        calendarDate(tz, 2027, 12, 3, 1, 59),
        "past year-less December resolves to the next year"
    )

    expectNil(
        ClaudeResetParser.parse("sometime soon", now: now, timeZone: tz),
        "unparseable reset text is nil, not fabricated"
    )
}

private func calendarDate(
    _ timeZone: TimeZone,
    _ year: Int,
    _ month: Int,
    _ day: Int,
    _ hour: Int,
    _ minute: Int
) -> Date? {
    Calendar(identifier: .gregorian).date(from: DateComponents(
        timeZone: timeZone, year: year, month: month, day: day, hour: hour, minute: minute
    ))
}

func checkClaudeLiveUnparseableResetFallsBackToRawText() async throws {
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = "Current week (all models): 24% used · resets sometime soon"
    guard let reading = liveReading(parseClaudeLive(text, now: now)) else {
        expect(false, "weekly usage parsed")
        return
    }
    expectNil(reading.windows[0].resetsAt, "unparseable reset leaves resetsAt nil")
    expectEqual(reading.windows[0].resetText, "sometime soon", "raw reset text retained")

    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let snapshot = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.success(reading))
    ).snapshot(now: now)
    expect(
        snapshot.details.contains { $0.value.contains("sometime soon") },
        "raw reset text is shown in details"
    )
}

// MARK: - Circuit breaker

func checkClaudeLiveCircuitBreakerStopsPolling() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: directory.appendingPathComponent("state.json")
    )

    let source = CountingClaudeSource(.violation("num_turns was not 0"))
    let breaker = ClaudeLiveCircuitBreaker()
    let provider = makeClaudeLiveProvider(directory: directory, source: source, breaker: breaker)

    let first = await provider.snapshot(now: now)
    expectEqualToBreaker(breaker, true)
    expect(
        first.details.contains { $0.value.contains("contract violation") },
        "violation is surfaced as a warning detail"
    )
    expectEqual(first.provenance, .controllerTelemetry, "violation falls back to controller")
    expectEqual(await source.callCount(), 1, "first call probed once")

    let second = await provider.snapshot(now: now.addingTimeInterval(30))
    expectEqual(await source.callCount(), 1, "breaker prevents a second live probe")
    expect(
        second.details.contains { $0.value.contains("disabled") },
        "breaker warning is repeated"
    )
}

private func expectEqualToBreaker(
    _ breaker: ClaudeLiveCircuitBreaker,
    _ expected: Bool,
    file: String = #filePath,
    line: Int = #line
) {
    expectEqual(breaker.isTripped, expected, "breaker state", file: file, line: line)
}

func checkClaudeUsageValidationViolations() {
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = "Current session: 0% used"

    let nonzeroTokens: [String: Any] = [
        "input_tokens": 5,
        "output_tokens": 0,
    ]
    expectClaudeViolation(
        parseClaudeEnvelope(
            claudeLiveEnvelope(result: text, usage: nonzeroTokens),
            now: now
        ),
        "nonzero input tokens"
    )
    expectClaudeViolation(
        parseClaudeEnvelope(claudeLiveEnvelope(result: text, numTurns: 1), now: now),
        "num_turns > 0"
    )
    expectClaudeViolation(
        parseClaudeEnvelope(
            claudeLiveEnvelope(result: text, localCommand: "chat"),
            now: now
        ),
        "non-usage local command"
    )
    expectClaudeViolation(
        parseClaudeEnvelope(
            claudeLiveEnvelope(result: text, totalCost: 0.01),
            now: now
        ),
        "nonzero total cost"
    )
    expectClaudeViolation(
        parseClaudeEnvelope(claudeLiveEnvelope(result: text, isError: true), now: now),
        "is_error true"
    )
    expectClaudeViolation(
        parseClaudeEnvelope(claudeLiveEnvelope(result: text, usage: [:]), now: now),
        "missing usage counters"
    )
}

func checkClaudeUsageValidationStrictTypes() {
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = "Current session: 0% used"

    let invalid: [(String, [String: Any])] = [
        ("fractional num_turns", claudeLiveEnvelope(result: text, numTurns: 0.5)),
        ("string num_turns", claudeLiveEnvelope(result: text, numTurns: "0")),
        ("huge num_turns", claudeLiveEnvelope(result: text, numTurns: 1e30)),
        ("string total_cost_usd", claudeLiveEnvelope(result: text, totalCost: "0")),
        ("string input_tokens", claudeLiveEnvelope(
            result: text,
            usage: ["input_tokens": "0", "output_tokens": 0]
        )),
        ("null cache_read_input_tokens", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "cache_read_input_tokens": NSNull(),
            ]
        )),
        ("string request counter", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "server_tool_use": ["web_search_requests": "0"],
            ]
        )),
        ("boolean thinking_tokens", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "output_tokens_details": ["thinking_tokens": false],
            ]
        )),
        ("dictionary cache_read_input_tokens", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "cache_read_input_tokens": [:],
            ]
        )),
        ("array cache_read_input_tokens", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "cache_read_input_tokens": [],
            ]
        )),
        ("scalar server_tool_use", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "server_tool_use": 0,
            ]
        )),
        ("scalar output_tokens_details", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "output_tokens_details": 0,
            ]
        )),
        ("scalar modelUsage", [
            "is_error": false,
            "local_command": "usage",
            "num_turns": 0,
            "total_cost_usd": 0,
            "usage": [
                "input_tokens": 0,
                "output_tokens": 0,
            ],
            "modelUsage": 0,
            "result": text,
        ]),
        ("string iterations", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "iterations": "none",
            ]
        )),
        ("nonzero iteration counter", claudeLiveEnvelope(
            result: text,
            usage: [
                "input_tokens": 0,
                "output_tokens": 0,
                "iterations": [["input_tokens": 1]],
            ]
        )),
        ("string is_error false", claudeLiveEnvelope(result: text, isError: "false")),
        ("numeric is_error zero", claudeLiveEnvelope(result: text, isError: 0)),
        ("numeric is_error one", claudeLiveEnvelope(result: text, isError: 1)),
        ("null is_error", claudeLiveEnvelope(result: text, isError: NSNull())),
    ]

    for (name, envelope) in invalid {
        expectClaudeViolation(parseClaudeEnvelope(envelope, now: now), name)
    }

    var missingIsError = claudeLiveEnvelope(result: text)
    missingIsError.removeValue(forKey: "is_error")
    expectClaudeViolation(parseClaudeEnvelope(missingIsError, now: now), "missing is_error")

    // A strict all-zero envelope is still accepted.
    let valid = claudeLiveEnvelope(result: text, numTurns: 0.0, totalCost: 0.0)
    guard case .success = parseClaudeEnvelope(valid, now: now) else {
        expect(false, "strict all-zero envelope should parse")
        return
    }
    checkCount += 1

    // Valid nested containers and an empty modelUsage are accepted.
    let validNested: [String: Any] = [
        "is_error": false,
        "local_command": "usage",
        "num_turns": 0,
        "total_cost_usd": 0,
        "usage": [
            "input_tokens": 0,
            "output_tokens": 0,
            "cache_read_input_tokens": 0,
            "cache_creation": ["ephemeral_5m_input_tokens": 0],
            "output_tokens_details": ["thinking_tokens": 0],
            "server_tool_use": ["web_search_requests": 0],
            "iterations": [],
        ],
        "modelUsage": [:],
        "result": text,
    ]
    guard case .success = parseClaudeEnvelope(validNested, now: now) else {
        expect(false, "valid nested all-zero envelope should parse")
        return
    }
    checkCount += 1
}

private func expectClaudeViolation(
    _ result: ClaudeUsageParseResult,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    guard case .violation = result else {
        failureCount += 1
        print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message) — expected violation")
        return
    }
}

private func expectClaudeOutcomeViolation(
    _ result: ClaudeProbeOutcome,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    guard case .violation = result else {
        failureCount += 1
        print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message) — expected probe violation")
        return
    }
}

private func expectClaudeOutcomeFailure(
    _ result: ClaudeProbeOutcome,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    guard case .failure = result else {
        failureCount += 1
        print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message) — expected probe failure")
        return
    }
}

private func claudeEnvelopeData(_ envelope: [String: Any]) -> Data {
    guard let data = try? JSONSerialization.data(withJSONObject: envelope) else {
        fatalError("could not encode Claude envelope")
    }
    return data
}

// MARK: - Fail-closed probe classification

func checkClaudeProbeClassifierFailClosed() {
    let now = claudeDate("2026-12-02T00:00:00Z")
    let tz = claudeTestTimeZone

    expectClaudeOutcomeViolation(
        ClaudeProbeOutputClassifier.classify(
            stdout: Data("not json".utf8),
            stderr: "",
            terminationStatus: 0,
            timedOut: false,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "non-JSON stdout is unprovable"
    )

    let nonzeroCounters = claudeEnvelopeData(
        claudeLiveEnvelope(
            result: "Current session: 0% used",
            usage: ["input_tokens": 5, "output_tokens": 0]
        )
    )
    expectClaudeOutcomeViolation(
        ClaudeProbeOutputClassifier.classify(
            stdout: nonzeroCounters,
            stderr: "",
            terminationStatus: 1,
            timedOut: false,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "nonzero-exit JSON with nonzero counters trips"
    )

    expectClaudeOutcomeViolation(
        ClaudeProbeOutputClassifier.classify(
            stdout: Data(),
            stderr: "",
            terminationStatus: 15,
            timedOut: true,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "timeout without an envelope trips"
    )

    expectClaudeOutcomeViolation(
        ClaudeProbeOutputClassifier.classify(
            stdout: Data(),
            stderr: "",
            terminationStatus: 0,
            timedOut: false,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "zero-exit empty output is unprovable"
    )

    expectClaudeOutcomeFailure(
        ClaudeProbeOutputClassifier.classify(
            stdout: Data(),
            stderr: "Please login first",
            terminationStatus: 1,
            timedOut: false,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "auth failure is a transient read failure"
    )

    expectClaudeOutcomeFailure(
        ClaudeProbeOutputClassifier.classify(
            stdout: Data(),
            stderr: "boom",
            terminationStatus: 2,
            timedOut: false,
            capturedAt: now,
            now: now,
            timeZone: tz
        ),
        "empty-stdout nonzero exit is a read failure"
    )
}

func checkClaudeTimeoutTripsAndStopsPolling() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: directory.appendingPathComponent("state.json")
    )

    let source = CountingClaudeSource(
        .violation("timed out without a validated /usage envelope")
    )
    let breaker = ClaudeLiveCircuitBreaker()
    let provider = makeClaudeLiveProvider(directory: directory, source: source, breaker: breaker)

    let first = await provider.snapshot(now: now)
    expectEqual(breaker.isTripped, true, "timeout trips the breaker")
    expect(
        first.details.contains { $0.value.contains("timed out") },
        "timeout warning is surfaced"
    )

    _ = await provider.snapshot(now: now.addingTimeInterval(5))
    expectEqual(await source.callCount(), 1, "breaker prevents a second probe after timeout")
}

func checkClaudeLaunchFailureDoesNotTrip() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: directory.appendingPathComponent("state.json")
    )

    let source = CountingClaudeSource(.failure("could not launch claude"))
    let breaker = ClaudeLiveCircuitBreaker()
    let provider = makeClaudeLiveProvider(directory: directory, source: source, breaker: breaker)

    let snapshot = await provider.snapshot(now: now)
    expectEqual(breaker.isTripped, false, "launch failure does not trip the breaker")
    expectEqual(await source.callCount(), 1, "launch failure is attempted once")
    expectEqual(snapshot.provenance, .controllerTelemetry, "fallback still reports controller data")
}

func checkClaudeCLIProbeProcessClassification() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")

    func executable(_ name: String, _ body: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try TestSupport.writeText(body, to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path
        )
        return url
    }

    let slow = try executable("slow-claude", "#!/bin/sh\nexec /bin/sleep 2\n")
    let timeoutOutcome = await ClaudeCLIProbe(
        executableURL: slow,
        timeout: 0.2,
        timeZone: claudeTestTimeZone
    ).probe(now: now)
    expectClaudeOutcomeViolation(timeoutOutcome, "real CLI timeout trips")
    if case .violation(let reason) = timeoutOutcome {
        expect(reason.contains("timed out"), "timeout reason is explicit")
    }

    let bad = try executable("bad-claude", "#!/bin/sh\nprintf 'not json'\n")
    expectClaudeOutcomeViolation(
        await ClaudeCLIProbe(
            executableURL: bad,
            timeout: 2,
            timeZone: claudeTestTimeZone
        ).probe(now: now),
        "real CLI non-JSON output trips"
    )

    let jsonURL = directory.appendingPathComponent("envelope.json")
    try TestSupport.writeJSON(
        claudeLiveEnvelope(result: "Current session: 0% used"),
        to: jsonURL
    )
    let valid = try executable(
        "valid-claude",
        "#!/bin/sh\ncat '\(jsonURL.path)'\n"
    )
    let validOutcome = await ClaudeCLIProbe(
        executableURL: valid,
        timeout: 2,
        timeZone: claudeTestTimeZone
    ).probe(now: now)
    if case .success(let reading) = validOutcome {
        expectEqual(reading.windows.first?.availability, .inactive, "valid envelope is accepted")
    } else {
        expect(false, "valid envelope fixture did not parse")
    }

    // Launch failure is covered deterministically at the provider level in
    // `checkClaudeLaunchFailureDoesNotTrip`; a missing configured path would
    // otherwise fall back to the installed CLI via the resolver.
}

func checkClaudeGateSingleFlight() async {
    let now = claudeDate("2026-12-02T00:00:00Z")
    guard let reading = liveReading(
        parseClaudeLive("Current session: 0% used", now: now)
    ) else {
        expect(false, "single-flight fixture parsed")
        return
    }
    let source = SlowCountingClaudeSource(.success(reading), delay: 0.2)
    let gate = ClaudeLiveProbeGate(source: source, minimumInterval: 0)

    async let first = gate.outcome(now: now)
    async let second = gate.outcome(now: now)
    let (firstOutcome, secondOutcome) = await (first, second)

    expectEqual(await source.callCount(), 1, "overlapping callers share one probe")
    expectEqual(firstOutcome, secondOutcome, "overlapping callers receive the same outcome")
}

// MARK: - Cache hierarchy

func checkClaudeLiveCacheFallback() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = """
    Current session: 0% used
    Current week (all models): 24% used · resets Dec 3 at 1:59am (Asia/Jerusalem)
    """
    guard let reading = liveReading(parseClaudeLive(text, now: now)) else {
        expect(false, "cache fixture parsed")
        return
    }

    let live = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.success(reading))
    ).snapshot(now: now)
    expectEqual(live.provenance, .live, "first read is live")

    let fallback = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.failure("fixture timeout"))
    ).snapshot(now: now.addingTimeInterval(300))

    expectEqual(fallback.health, .stale, "cached fallback is stale")
    expectEqual(fallback.provenance, .cached, "cached fallback provenance")
    expectEqual(
        fallback.statusText,
        "Cached live reading · observed 5m ago",
        "cached age is labelled"
    )
    expectClose(
        fallback.windows.first { $0.kind == .weekly }?.remainingFraction,
        0.76,
        "cached live values are preserved"
    )
    expect(
        fallback.details.contains { $0.id == "claude.cache-age" },
        "cache age is exposed in details"
    )
}

func checkClaudeLiveStaleCacheFallsBackToController() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    let text = "Current week (all models): 24% used"
    guard let reading = liveReading(parseClaudeLive(text, now: now)) else {
        expect(false, "cache fixture parsed")
        return
    }

    _ = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.success(reading))
    ).snapshot(now: now)

    let later = now.addingTimeInterval(7 * 60 * 60)
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: later.addingTimeInterval(-60),
            fiveHourResetsAt: later.addingTimeInterval(3600),
            sevenDayResetsAt: later.addingTimeInterval(86_400)
        ),
        to: directory.appendingPathComponent("state.json")
    )

    let fallback = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.failure("fixture timeout"))
    ).snapshot(now: later)

    expectEqual(fallback.provenance, .controllerTelemetry, "stale cache falls through to controller")
    expectEqual(fallback.health, .ok, "fresh controller telemetry is healthy")
    expect(
        fallback.details.contains { $0.value.contains("older than 6 h") },
        "stale-cache reason is exposed"
    )
    expectClose(
        fallback.windows.first { $0.kind == .fiveHour }?.remainingFraction,
        0.36,
        "controller telemetry is used, not the old cache"
    )
}

// MARK: - Controller badge

func checkClaudeLiveControllerBadgeDoesNotHideLiveValues() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = claudeDate("2026-12-02T00:00:00Z")
    let until = now.addingTimeInterval(2 * 60 * 60)
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourUtilization: 0.64,
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayUtilization: 0.19,
            sevenDayResetsAt: now.addingTimeInterval(86_400),
            controllerUntil: until
        ),
        to: directory.appendingPathComponent("state.json")
    )

    let text = """
    Current session: 0% used
    Current week (all models): 24% used · resets Dec 3 at 1:59am (Asia/Jerusalem)
    """
    guard let reading = liveReading(parseClaudeLive(text, now: now)) else {
        expect(false, "badge fixture parsed")
        return
    }

    let snapshot = await makeClaudeLiveProvider(
        directory: directory,
        source: FixedClaudeSource(.success(reading))
    ).snapshot(now: now)

    expectEqual(snapshot.health, .ok, "controller pause does not change live health")
    expectEqual(snapshot.provenance, .live, "live provenance is kept")
    guard let badge = expectNotNil(snapshot.controllerBadge, "controller badge") else { return }
    expect(badge.hasPrefix("OpenCode paused · "), "badge names the controller pause")
    expectNotNil(snapshot.controllerNote, "full controller note")
    expect(
        snapshot.details.contains { $0.id == "claude.controller" },
        "full controller note is in details"
    )
    expectClose(
        snapshot.windows.first { $0.kind == .weekly }?.remainingFraction,
        0.76,
        "live weekly value is not replaced by controller telemetry"
    )
}
