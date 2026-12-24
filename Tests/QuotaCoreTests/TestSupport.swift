import Foundation
import QuotaCore

// MARK: - Tiny check harness (CommandLineTools has no XCTest)

var checkCount = 0
var failureCount = 0

private func location(_ file: String, _ line: Int) -> String {
    "\(URL(fileURLWithPath: file).lastPathComponent):\(line)"
}

func expect(
    _ condition: Bool,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    if !condition {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message)")
    }
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    if actual != expected {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected \(expected), got \(actual)")
    }
}

func expectClose(
    _ actual: Double?,
    _ expected: Double,
    accuracy: Double = 1e-9,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    guard let actual else {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected \(expected), got nil")
        return
    }
    if abs(actual - expected) > accuracy {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected \(expected), got \(actual)")
    }
}

func expectNil<T>(
    _ value: T?,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    checkCount += 1
    if value != nil {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected nil, got \(String(describing: value))")
    }
}

@discardableResult
func expectNotNil<T>(
    _ value: T?,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) -> T? {
    checkCount += 1
    if value == nil {
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected a value, got nil")
    }
    return value
}

@discardableResult
func expectThrows<T>(
    _ message: String,
    file: String = #filePath,
    line: Int = #line,
    _ body: () throws -> T
) -> Error? {
    do {
        _ = try body()
        checkCount += 1
        failureCount += 1
        print("FAIL \(location(file, line)): \(message) — expected an error, but none was thrown")
        return nil
    } catch {
        checkCount += 1
        return error
    }
}

// MARK: - Fixture utilities

enum TestSupport {
    /// Stable instant used by fixture tests: 2027-01-15T08:00:00Z.
    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaCoreChecks", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func writeJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: url)
    }

    static func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func money(_ value: Decimal?) -> Double? {
        value.map { NSDecimalNumber(decimal: $0).doubleValue }
    }

    static func dateFromMilliseconds(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}

// MARK: - Small reusable reader mocks

struct FixedCodexSource: CodexRateLimitSource {
    let reading: CodexRateLimitReading?
    let error: QuotaReadError?

    init(reading: CodexRateLimitReading) {
        self.reading = reading
        self.error = nil
    }

    init(error: QuotaReadError) {
        self.reading = nil
        self.error = error
    }

    func read(now: Date) async throws -> CodexRateLimitReading {
        if let error { throw error }
        guard let reading else {
            throw QuotaReadError.malformed("No fixture reading")
        }
        return reading
    }
}

/// Fixed Claude live source for fixture tests.
struct FixedClaudeSource: ClaudeLiveSource {
    let outcome: ClaudeProbeOutcome

    init(_ outcome: ClaudeProbeOutcome) {
        self.outcome = outcome
    }

    func probe(now: Date) async -> ClaudeProbeOutcome {
        outcome
    }
}

/// Counts probe invocations; used to prove the circuit breaker stops polling.
actor CountingClaudeSource: ClaudeLiveSource {
    let outcome: ClaudeProbeOutcome
    private var calls = 0

    init(_ outcome: ClaudeProbeOutcome) {
        self.outcome = outcome
    }

    func probe(now: Date) async -> ClaudeProbeOutcome {
        calls += 1
        return outcome
    }

    func callCount() -> Int {
        calls
    }
}

/// Counts invocations and suspends, used to prove overlay callers share one
/// in-flight probe.
actor SlowCountingClaudeSource: ClaudeLiveSource {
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

    func callCount() -> Int {
        calls
    }
}

// MARK: - Fixture builders

enum Fixtures {
    static func claudeState(
        updatedAt: Date,
        fiveHourUtilization: Double = 0.64,
        fiveHourResetsAt: Date,
        sevenDayUtilization: Double = 0.19,
        sevenDayResetsAt: Date,
        controllerUntil: Date? = nil
    ) -> [String: Any] {
        var state: [String: Any] = [
            "version": 1,
            "updatedAt": TestSupport.milliseconds(updatedAt),
            "claude": [
                "status": "allowed",
                "updatedAt": TestSupport.milliseconds(updatedAt),
                "fiveHour": [
                    "utilization": fiveHourUtilization,
                    "resetsAt": TestSupport.milliseconds(fiveHourResetsAt),
                    "status": "allowed",
                ],
                "sevenDay": [
                    "utilization": sevenDayUtilization,
                    "resetsAt": TestSupport.milliseconds(sevenDayResetsAt),
                    "status": "allowed",
                ],
            ],
        ]
        if let controllerUntil {
            state["scopes"] = [
                "provider:claude-agent": [
                    "status": "exhausted",
                    "reason": "window",
                    "until": TestSupport.milliseconds(controllerUntil),
                ],
            ]
        }
        return state
    }

    static func antigravityState(
        observedAt: Date,
        gemini: [String: Any]?,
        claude: [String: Any]?
    ) -> [String: Any] {
        var pools: [String: Any] = [:]
        if let gemini { pools["ag-gemini"] = gemini }
        if let claude { pools["ag-claude"] = claude }
        return [
            "version": "1.5.21",
            "pools": pools,
        ]
    }

    static func antigravityPool(
        observedAt: Date,
        group: String,
        buckets: [[String: Any]]
    ) -> [String: Any] {
        [
            "name": group,
            "group": group,
            "observedAt": TestSupport.milliseconds(observedAt),
            "buckets": buckets,
        ]
    }

    static func bucket(window: String, remaining: Double, resetsAt: Date) -> [String: Any] {
        [
            "window": window,
            "remaining": remaining,
            "resetAt": TestSupport.milliseconds(resetsAt),
        ]
    }

    static func budget(
        month: String = "2026-12",
        advisor: Double = 1.25,
        discretionary: Double = 2.5,
        reservations: Any = [String: Any]()
    ) -> [String: Any] {
        [
            "month": month,
            "spent": [
                "advisor": advisor,
                "discretionary": discretionary,
            ],
            "reservations": reservations,
        ]
    }

    static func policy(
        advisor: Double = 4,
        discretionary: Double = 5,
        safety: Double = 1
    ) -> [String: Any] {
        [
            "gemini": [
                "pools": [
                    "advisor": advisor,
                    "discretionary": discretionary,
                    "safety": safety,
                ],
            ],
        ]
    }

    static func liveCodexReading(
        primaryUsedPercent: Double? = 20,
        secondaryUsedPercent: Double? = 40,
        planType: String? = "plus",
        creditsBalance: String? = nil,
        hasCredits: Bool? = nil,
        ordinaryUsageAllowed: Bool? = true,
        primaryResetsAt: Date? = nil,
        secondaryResetsAt: Date? = nil,
        capturedAt: Date = TestSupport.epoch
    ) -> CodexRateLimitReading {
        let primary = primaryUsedPercent.map {
            CodexUsedWindow(
                usedPercent: $0,
                windowDurationMins: 300,
                resetsAt: primaryResetsAt ?? capturedAt.addingTimeInterval(3600)
            )
        }
        let secondary = secondaryUsedPercent.map {
            CodexUsedWindow(
                usedPercent: $0,
                windowDurationMins: 10080,
                resetsAt: secondaryResetsAt ?? capturedAt.addingTimeInterval(86_400)
            )
        }
        return CodexRateLimitReading(
            primary: primary,
            secondary: secondary,
            planType: planType,
            creditsBalance: creditsBalance,
            hasCredits: hasCredits,
            ordinaryUsageAllowed: ordinaryUsageAllowed,
            capturedAt: capturedAt
        )
    }
}
