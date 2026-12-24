import Darwin
import Foundation
import QuotaCore

/// v1.2 data-stream checks, registered by the harness entry point.
func v12DataChecks() -> [(String, () async throws -> Void)] {
    [
        ("stamp-cache/reuse", checkStampCacheReuse),
        ("stamp-cache/changed-mtime", checkStampCacheChangedModificationTime),
        ("stamp-cache/changed-identity", checkStampCacheChangedSizeOrInode),
        ("stamp-cache/missing-file", checkStampCacheMissingFile),
        ("stamp-cache/unreadable", checkStampCacheUnreadableFile),
        ("stamp-cache/eviction", checkStampCacheEviction),
        ("stamp-cache/providers-follow-changes", checkProvidersFollowFileChanges),
        ("budget/scope-details", checkBudgetScopeDetails),
        ("budget/observed-at-restat", checkBudgetObservedAtIsRestatted),
        ("deepseek/blocker-wording", checkDeepSeekBlockerWording),
        ("observatory/costs-present", checkObservatoryCostsPresent),
        ("observatory/costs-null", checkObservatoryCostsNull),
        ("observatory/zero-denominator", checkObservatoryZeroDenominator),
        ("observatory/non-loopback", checkObservatoryRefusesNonLoopback),
        ("observatory/malformed", checkObservatoryMalformed),
        ("observatory/non-200", checkObservatoryNon200),
        ("observatory/redirect", checkObservatoryRefusesRedirect),
        ("observatory/timeout", checkObservatoryTimeout),
        ("observatory/connection-refused", checkObservatoryConnectionRefused),
    ]
}

// MARK: - Stamp cache

private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func read(_ url: URL) throws -> Data {
        lock.withLock { value += 1 }
        return try Data(contentsOf: url)
    }
}

private func countingCache(capacity: Int = 16) -> (FileStampCache, ReadCounter) {
    let counter = ReadCounter()
    return (FileStampCache(capacity: capacity, reader: { try counter.read($0) }), counter)
}

/// Rewrites the file without replacing its inode.
private func overwriteInPlace(_ text: String, at url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: Data(text.utf8))
}

private func checkStampCacheReuse() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("a.json")
    try TestSupport.writeText("one", to: url)
    try TestSupport.setModificationDate(TestSupport.epoch, for: url)
    let (cache, counter) = countingCache()

    let first = await cache.cachedData(for: url)
    let second = await cache.cachedData(for: url)
    expectEqual(first, Data("one".utf8), "first read returns the contents")
    expectEqual(second, first, "second read returns the same contents")
    expectEqual(counter.count, 1, "unchanged file is read once")

    let alias = directory.appendingPathComponent("x/../a.json")
    _ = await cache.cachedData(for: alias)
    expectEqual(counter.count, 1, "the path is standardized before lookup")

    let stamp = await cache.stamp(for: url)
    expectEqual(stamp?.size, 3, "stamp size")
    expectClose(
        stamp?.modified.timeIntervalSince1970,
        TestSupport.epoch.timeIntervalSince1970,
        accuracy: 0.001,
        "stamp modification time"
    )
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    expectEqual(
        stamp?.inode,
        (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
        "stamp inode"
    )
}

private func checkStampCacheChangedModificationTime() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("a.json")
    try TestSupport.writeText("one", to: url)
    try TestSupport.setModificationDate(TestSupport.epoch, for: url)
    let (cache, counter) = countingCache()
    _ = await cache.cachedData(for: url)

    // Same inode and size; only the modification time differs.
    try overwriteInPlace("two", at: url)
    try TestSupport.setModificationDate(TestSupport.epoch.addingTimeInterval(1), for: url)
    let changed = await cache.cachedData(for: url)
    expectEqual(changed, Data("two".utf8), "changed mtime returns the new contents")
    expectEqual(counter.count, 2, "changed mtime is read again")
}

private func checkStampCacheChangedSizeOrInode() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("a.json")
    try TestSupport.writeText("one", to: url)
    try TestSupport.setModificationDate(TestSupport.epoch, for: url)
    let (cache, counter) = countingCache()
    _ = await cache.cachedData(for: url)

    try overwriteInPlace("longer", at: url)
    try TestSupport.setModificationDate(TestSupport.epoch, for: url)
    let resized = await cache.cachedData(for: url)
    expectEqual(resized, Data("longer".utf8), "changed size is read again")

    // An atomic replacement keeps mtime and size but changes the inode. The
    // original stays linked so its inode number cannot be reused.
    let kept = directory.appendingPathComponent("kept.json")
    try FileManager.default.moveItem(at: url, to: kept)
    try TestSupport.writeText("SHORTR", to: url)
    try TestSupport.setModificationDate(TestSupport.epoch, for: url)
    let replaced = await cache.cachedData(for: url)
    expectEqual(replaced, Data("SHORTR".utf8), "changed inode is read again")
    expectEqual(counter.count, 3, "each identity change costs one read")
}

private func checkStampCacheMissingFile() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("a.json")
    let (cache, _) = countingCache()

    let missing = await cache.cachedData(for: url)
    let missingStamp = await cache.stamp(for: url)
    expectNil(missing, "missing file has no data")
    expect(missingStamp == nil, "missing file has no stamp")

    try TestSupport.writeText("one", to: url)
    let present = await cache.cachedData(for: url)
    expectEqual(present, Data("one".utf8), "a file that appears is read")

    try FileManager.default.removeItem(at: url)
    let deleted = await cache.cachedData(for: url)
    expectNil(deleted, "a deleted file is not served from memory")
}

private func checkStampCacheUnreadableFile() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("a.json")
    try TestSupport.writeText("one", to: url)
    let (cache, _) = countingCache()
    _ = await cache.cachedData(for: url)

    // chmod does not change mtime, size or inode.
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    let unreadable = await cache.cachedData(for: url)
    expectNil(unreadable, "a file that became unreadable is not served from memory")
}

private func checkStampCacheEviction() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let urls = ["a", "b", "c"].map { directory.appendingPathComponent($0) }
    for url in urls { try TestSupport.writeText(url.lastPathComponent, to: url) }
    let (cache, counter) = countingCache(capacity: 2)

    for url in urls { _ = await cache.cachedData(for: url) }
    _ = await cache.cachedData(for: urls[2])
    _ = await cache.cachedData(for: urls[1])
    expectEqual(counter.count, 3, "newest entries stay cached")
    let oldest = await cache.cachedData(for: urls[0])
    expectEqual(oldest, Data("a".utf8), "evicted entry is still readable")
    expectEqual(counter.count, 4, "oldest entry was evicted")
}

private func checkProvidersFollowFileChanges() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let url = directory.appendingPathComponent("state.json")

    func pool(_ group: String, _ remaining: Double) -> [String: Any] {
        Fixtures.antigravityPool(
            observedAt: now,
            group: group,
            buckets: [
                Fixtures.bucket(
                    window: "5h",
                    remaining: remaining,
                    resetsAt: now.addingTimeInterval(3600)
                ),
            ]
        )
    }
    func provider(_ id: ProviderID, _ key: String) -> AntigravityPoolProvider {
        AntigravityPoolProvider(id: id, poolKey: key, defaultSubtitle: key, fileURL: url)
    }
    let gemini = provider(.antigravityGemini, "ag-gemini")
    let claude = provider(.antigravityClaude, "ag-claude")

    try TestSupport.writeJSON(
        Fixtures.antigravityState(observedAt: now, gemini: pool("G", 0.5), claude: pool("C", 0.25)),
        to: url
    )
    let firstGemini = await gemini.snapshot(now: now)
    let firstClaude = await claude.snapshot(now: now)
    let repeated = await gemini.snapshot(now: now)
    expectClose(firstGemini.windows.first?.remainingFraction, 0.5, "Gemini pool from shared file")
    expectClose(firstClaude.windows.first?.remainingFraction, 0.25, "Claude pool from shared file")
    expect(repeated == firstGemini, "unchanged file gives an identical snapshot")

    // Freshness still follows the clock when the file is unchanged.
    let later = await gemini.snapshot(now: now.addingTimeInterval(31 * 60))
    expectEqual(later.health, .stale, "cached contents still go stale")

    try TestSupport.writeJSON(
        Fixtures.antigravityState(observedAt: now, gemini: pool("G", 0.4), claude: pool("C", 0.25)),
        to: url
    )
    let updated = await gemini.snapshot(now: now)
    expectClose(updated.windows.first?.remainingFraction, 0.4, "rewritten file is picked up")

    try TestSupport.writeText("[1]", to: url)
    let malformed = await gemini.snapshot(now: now)
    expectEqual(
        malformed.diagnostic,
        "State file is not a JSON object.",
        "malformed contents keep their diagnostic"
    )

    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    let unreadable = await gemini.snapshot(now: now)
    var readError = ""
    do { _ = try Data(contentsOf: url) } catch { readError = error.localizedDescription }
    expectEqual(
        unreadable.diagnostic,
        "Could not read state.json: \(readError)",
        "unreadable file keeps the original read error"
    )
}

// MARK: - Budget

private func writeBudgetFixture(_ directory: URL) throws -> GeminiBudgetProvider {
    let budget = directory.appendingPathComponent("budget.json")
    let policy = directory.appendingPathComponent("policy.json")
    try TestSupport.writeJSON(Fixtures.budget(), to: budget)
    try TestSupport.writeJSON(Fixtures.policy(), to: policy)
    return GeminiBudgetProvider(budgetURL: budget, policyURL: policy)
}

private func checkBudgetScopeDetails() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let snapshot = try await writeBudgetFixture(directory).snapshot(now: TestSupport.epoch)

    expectEqual(
        snapshot.details.first { $0.label == "Credits" }?.value,
        "Google AI Studio promotional credits are not readable locally",
        "credits detail"
    )
    expectEqual(
        snapshot.details.first { $0.label == "Scope" }?.value,
        "OpenCode local spend cap, not Google Cloud Billing",
        "scope detail"
    )
    expectClose(TestSupport.money(snapshot.money?.remaining), 6.25, "money is unchanged")
}

private func checkBudgetObservedAtIsRestatted() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let provider = try writeBudgetFixture(directory)
    for offset in [-120.0, -60.0] {
        let modified = TestSupport.epoch.addingTimeInterval(offset)
        try TestSupport.setModificationDate(modified, for: provider.budgetURL)
        let snapshot = await provider.snapshot(now: TestSupport.epoch)
        expectClose(
            snapshot.observedAt?.timeIntervalSince1970,
            modified.timeIntervalSince1970,
            accuracy: 0.001,
            "observedAt follows the current mtime"
        )
    }
}

// MARK: - Loopback fixture server

/// Serves one canned response per connection on an ephemeral 127.0.0.1 port.
/// A `nil` response accepts the connection and never answers.
private final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32
    private let lock = NSLock()
    private var received: [String] = []
    private var held: [Int32] = []

    /// Request lines in arrival order.
    var requestLines: [String] { lock.withLock { received } }
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(response: String?) throws {
        (descriptor, port) = try LoopbackServer.bindEphemeral()
        guard listen(descriptor, 8) == 0 else {
            close(descriptor)
            throw POSIXError(.EIO)
        }
        let listener = descriptor
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                serve(client, response: response)
            }
        }
    }

    func stop() {
        shutdown(descriptor, SHUT_RDWR)
        close(descriptor)
        lock.withLock {
            held.forEach { _ = close($0) }
            held = []
        }
    }

    private func serve(_ client: Int32, response: String?) {
        var noSignal: Int32 = 1
        setsockopt(
            client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)
        )
        var buffer = [UInt8](repeating: 0, count: 8192)
        var request = ""
        while !request.contains("\r\n\r\n") {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            request += String(decoding: buffer[0..<count], as: UTF8.self)
        }
        let line = request.components(separatedBy: "\r\n").first ?? ""
        lock.withLock { received.append(line) }

        guard let response else {
            lock.withLock { held.append(client) }
            return
        }
        let bytes = Array(response.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { break }
            sent += count
        }
        close(client)
    }

    private static func bindEphemeral() throws -> (Int32, UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(descriptor, pointer, length) == 0
                    && getsockname(descriptor, pointer, &length) == 0
            }
        }
        guard status else {
            close(descriptor)
            throw POSIXError(.EADDRNOTAVAIL)
        }
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }

    /// Runs `body` with a port that is bound but not listening, so connections
    /// are refused and no other process can claim it meanwhile.
    static func withRefusingPort(_ body: (UInt16) async -> Void) async throws {
        let (descriptor, port) = try bindEphemeral()
        await body(port)
        close(descriptor)
    }
}

private func httpResponse(_ status: String, body: String, headers: String = "") -> String {
    "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n\(headers)"
        + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
}

private func overviewJSON(
    recorded: String = "37.203725",
    estimated: String = "154.034147",
    tokens: String = #"{"input": 100, "output": 7, "cache_read": 300, "cache_write": 25}"#
) -> String {
    """
    {"range": {"spec": "7d", "label": "Last 7 days"},
     "totals": {"model_calls": 42, "recorded_cost": \(recorded),
                "estimated_cost": \(estimated), "tokens": \(tokens)}}
    """
}

private func fetchOverview(_ response: String) async throws -> (ObservatoryStatus, [String]) {
    let server = try LoopbackServer(response: response)
    defer { server.stop() }
    let status = await ObservatoryClient(baseURL: server.baseURL).fetch(now: TestSupport.epoch)
    return (status, server.requestLines)
}

private func isUnsupported(_ status: ObservatoryStatus) -> Bool {
    if case .unsupported(let reason) = status { return !reason.isEmpty }
    return false
}

// MARK: - Observatory

private func checkObservatoryCostsPresent() async throws {
    let (status, requests) = try await fetchOverview(httpResponse("200 OK", body: overviewJSON()))

    expectEqual(
        status,
        .available(
            ObservatorySummary(
                rangeLabel: "Last 7 days",
                recordedCostUSD: Decimal(string: "37.203725"),
                estimatedCostUSD: Decimal(string: "154.034147"),
                modelCalls: 42,
                promptTokens: 425,
                cacheReadTokens: 300,
                cacheEfficiency: 0.75,
                fetchedAt: TestSupport.epoch
            )
        ),
        "overview is parsed"
    )
    expectEqual(requests, ["GET /api/overview?range=7d HTTP/1.1"], "exactly one GET is sent")
}

private func checkObservatoryCostsNull() async throws {
    let body = overviewJSON(recorded: "null", estimated: "null")
    let (status, _) = try await fetchOverview(httpResponse("200 OK", body: body))
    guard case .available(let summary) = status else {
        expect(false, "null costs are still available, got \(status)")
        return
    }
    expectNil(summary.recordedCostUSD, "null recorded cost stays unknown")
    expectNil(summary.estimatedCostUSD, "null estimated cost stays unknown")
    expectEqual(summary.promptTokens, 425, "tokens are independent of cost")

    let missing = body
        .replacingOccurrences(of: #""recorded_cost": null,"#, with: "")
        .replacingOccurrences(of: #""estimated_cost": null,"#, with: "")
    let (missingStatus, _) = try await fetchOverview(httpResponse("200 OK", body: missing))
    expectEqual(missingStatus, status, "missing costs match null costs")
}

private func checkObservatoryZeroDenominator() async throws {
    let body = overviewJSON(tokens: #"{"input": 0, "cache_read": 0, "cache_write": 9}"#)
    let (status, _) = try await fetchOverview(httpResponse("200 OK", body: body))
    guard case .available(let summary) = status else {
        expect(false, "zero tokens are available, got \(status)")
        return
    }
    expectNil(summary.cacheEfficiency, "no efficiency without a denominator")
    expectEqual(summary.promptTokens, 9, "cache writes count as prompt tokens")
}

private func checkObservatoryRefusesNonLoopback() async throws {
    // Refused before any request is built, so none of these hosts is contacted.
    for address in [
        "http://192.0.2.1:8000",
        "http://localhost:8000",
        "http://127.0.0.1.invalid:8000",
        "http://127.0.0.1@host.invalid:8000",
        "file:///api",
    ] {
        guard let url = expectNotNil(URL(string: address), "fixture URL \(address)") else { continue }
        let status = await ObservatoryClient(baseURL: url, timeout: 0.5).fetch()
        expect(isUnsupported(status), "\(address) is refused, got \(status)")
    }

    // IPv6 loopback passes the host check; nothing listens on the port.
    try await LoopbackServer.withRefusingPort { port in
        let url = URL(string: "http://[::1]:\(port)")!
        let status = await ObservatoryClient(baseURL: url, timeout: 0.5).fetch()
        expectEqual(status, .offline, "::1 is an allowed host")
    }
}

private func checkObservatoryMalformed() async throws {
    let noCacheWrite = overviewJSON(tokens: #"{"input": 1, "cache_read": 2}"#)
    let negative = overviewJSON(tokens: #"{"input": -1, "cache_read": 2, "cache_write": 0}"#)
    let huge = overviewJSON(tokens: #"{"input": 1e300, "cache_read": 2, "cache_write": 0}"#)
    let noLabel = overviewJSON().replacingOccurrences(of: #""label""#, with: #""other""#)
    for (name, body) in [
        ("invalid JSON", "{nope"),
        ("array root", "[]"),
        ("empty object", "{}"),
        ("missing cache_write", noCacheWrite),
        ("negative count", negative),
        ("out-of-range count", huge),
        ("missing range label", noLabel),
    ] {
        let (status, _) = try await fetchOverview(httpResponse("200 OK", body: body))
        expect(isUnsupported(status), "\(name) is unsupported, got \(status)")
    }
}

private func checkObservatoryNon200() async throws {
    for code in ["404 Not Found", "500 Internal Server Error"] {
        let (status, requests) = try await fetchOverview(httpResponse(code, body: overviewJSON()))
        expectEqual(status, .offline, "\(code) is offline")
        expectEqual(requests.count, 1, "\(code) is not retried")
    }
}

private func checkObservatoryRefusesRedirect() async throws {
    let target = try LoopbackServer(response: httpResponse("200 OK", body: overviewJSON()))
    defer { target.stop() }
    let (status, _) = try await fetchOverview(
        httpResponse("302 Found", body: "", headers: "Location: \(target.baseURL)/elsewhere\r\n")
    )
    expectEqual(status, .offline, "a redirect is not a usable answer")
    expectEqual(target.requestLines, [], "the redirect target is never contacted")
}

private func checkObservatoryTimeout() async throws {
    let server = try LoopbackServer(response: nil)
    defer { server.stop() }
    let start = Date()
    let status = await ObservatoryClient(baseURL: server.baseURL, timeout: 0.3).fetch()
    expectEqual(status, .offline, "a silent server is offline")
    expect(Date().timeIntervalSince(start) < 3, "the timeout bounds the request")
}

private func checkObservatoryConnectionRefused() async throws {
    try await LoopbackServer.withRefusingPort { port in
        let url = URL(string: "http://127.0.0.1:\(port)")!
        let status = await ObservatoryClient(baseURL: url).fetch()
        expectEqual(status, .offline, "connection refused is offline")
    }
}
