import Foundation
import Darwin

// MARK: - Executable resolution

public enum CodexExecutableResolver {
    /// `AIQUOTA_CODEX_PATH`, then the standard Homebrew/local locations.
    public static func candidates() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex"),
            URL(fileURLWithPath: "/usr/bin/codex"),
        ]
    }

    public static func resolve(configured: URL? = nil) -> URL? {
        let fileManager = FileManager.default

        if let environmentPath = ProcessInfo.processInfo.environment["AIQUOTA_CODEX_PATH"],
           !environmentPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: (environmentPath as NSString).expandingTildeInPath)
            if fileManager.isExecutableFile(atPath: url.path) { return url }
        }

        if let configured, fileManager.isExecutableFile(atPath: configured.path) {
            return configured
        }

        for candidate in candidates() where fileManager.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }
}

// MARK: - JSON-RPC response parsing

public enum CodexResponseParser {
    /// Recognizes an authentication failure in stderr or in a JSON-RPC error
    /// message. The returned error is safe to display.
    public static func authFailure(in text: String) -> QuotaReadError? {
        let lower = text.lowercased()
        let markers = [
            "authentication required",
            "not logged in",
            "unauthorized",
            "401",
            "login",
        ]
        if markers.contains(where: { lower.contains($0) }) {
            return .notAuthenticated("Run `codex login`")
        }
        return nil
    }

    public static func parseRateLimits(from data: Data, capturedAt: Date) throws -> CodexRateLimitReading {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw QuotaReadError.malformed("Rate-limit response is not JSON.")
        }
        guard let dictionary = object as? [String: Any] else {
            throw QuotaReadError.malformed("Rate-limit response is not a JSON object.")
        }
        return try parseRateLimits(from: dictionary, capturedAt: capturedAt)
    }

    public static func parseRateLimits(
        from response: [String: Any],
        capturedAt: Date
    ) throws -> CodexRateLimitReading {
        if let error = response["error"], !(error is NSNull) {
            let message = errorMessage(from: error)
            if let auth = authFailure(in: message) { throw auth }
            throw QuotaReadError.commandFailed(sanitize(message))
        }

        let topLevel = findRateLimits(in: response)
        let byID = findRateLimitsByLimitId(in: response)
        guard topLevel != nil || byID != nil else {
            throw QuotaReadError.malformed("Response did not include rateLimits.")
        }
        return buildReading(
            topLevel: topLevel ?? [:],
            limitsByID: byID,
            resetCredits: findResetCredits(in: response),
            capturedAt: capturedAt
        )
    }

    /// Parses the `rateLimits` object itself (live response or cached roll-out).
    public static func parseRateLimitsObject(
        _ rateLimits: [String: Any],
        capturedAt: Date
    ) -> CodexRateLimitReading {
        buildReading(
            topLevel: rateLimits,
            limitsByID: nil,
            resetCredits: nil,
            capturedAt: capturedAt
        )
    }

    static func buildReading(
        topLevel: [String: Any],
        limitsByID rawLimits: [String: Any]?,
        resetCredits rawResetCredits: [String: Any]?,
        capturedAt: Date
    ) -> CodexRateLimitReading {
        var primary = parseWindow(topLevel["primary"])
        var secondary = parseWindow(topLevel["secondary"])
        var planType = JSONCoerce.string(topLevel["planType"])
            ?? JSONCoerce.string(topLevel["plan_type"])

        let credits = JSONCoerce.dictionary(topLevel["credits"])
        var balance = JSONCoerce.string(credits?["balance"])
        var hasCredits = JSONCoerce.bool(credits?["hasCredits"])
            ?? JSONCoerce.bool(credits?["has_credits"])
        let ordinaryUsageAllowed = JSONCoerce.bool(topLevel["ordinaryUsageAllowed"])
            ?? JSONCoerce.bool(topLevel["ordinary_usage_allowed"])
        var spendControlReached = JSONCoerce.bool(topLevel["spendControlReached"])
            ?? JSONCoerce.bool(topLevel["spend_control_reached"])
        var individualLimit = JSONCoerce.string(topLevel["individualLimit"])
            ?? JSONCoerce.string(topLevel["individual_limit"])

        var buckets: [String: CodexLimitBucket] = [:]
        if let rawLimits, !rawLimits.isEmpty {
            for (key, value) in rawLimits {
                guard let dictionary = value as? [String: Any] else { continue }
                buckets[key] = parseLimitBucket(
                    dictionary,
                    fallbackID: key,
                    fallbackPlan: planType
                )
            }
        }

        // Older or minimal responses may expose only one entry under
        // `rateLimitsByLimitId`. Derive the top-level view from it so callers
        // that predate dynamic limits still see quota.
        if buckets.count == 1, let only = buckets.first?.value {
            if primary == nil { primary = only.primary }
            if secondary == nil { secondary = only.secondary }
            if planType == nil { planType = only.planType }
            if balance == nil { balance = only.creditsBalance }
            if hasCredits == nil { hasCredits = only.hasCredits }
            if spendControlReached == nil { spendControlReached = only.spendControlReached }
            if individualLimit == nil { individualLimit = only.individualLimit }
        }

        var resetAvailable: Int?
        var resetCredits: [CodexResetCredit] = []
        if let rawResetCredits {
            resetAvailable = JSONCoerce.int(rawResetCredits["availableCount"])
                ?? JSONCoerce.int(rawResetCredits["available_count"])
            if let list = rawResetCredits["credits"] as? [Any] {
                resetCredits = list.enumerated().compactMap { index, value in
                    guard let dictionary = value as? [String: Any] else { return nil }
                    return parseResetCredit(dictionary, index: index)
                }
            }
        }

        return CodexRateLimitReading(
            primary: primary,
            secondary: secondary,
            planType: planType,
            creditsBalance: balance,
            hasCredits: hasCredits,
            ordinaryUsageAllowed: ordinaryUsageAllowed,
            capturedAt: capturedAt,
            limitsByID: buckets,
            resetCreditsAvailable: resetAvailable,
            resetCredits: resetCredits,
            spendControlReached: spendControlReached,
            individualLimit: individualLimit
        )
    }

    static func parseLimitBucket(
        _ object: [String: Any],
        fallbackID: String,
        fallbackPlan: String?
    ) -> CodexLimitBucket {
        let credits = JSONCoerce.dictionary(object["credits"])
        return CodexLimitBucket(
            limitId: JSONCoerce.string(object["limitId"])
                ?? JSONCoerce.string(object["limit_id"])
                ?? fallbackID,
            limitName: JSONCoerce.string(object["limitName"])
                ?? JSONCoerce.string(object["limit_name"]),
            primary: parseWindow(object["primary"]),
            secondary: parseWindow(object["secondary"]),
            creditsBalance: JSONCoerce.string(credits?["balance"]),
            hasCredits: JSONCoerce.bool(credits?["hasCredits"])
                ?? JSONCoerce.bool(credits?["has_credits"]),
            individualLimit: JSONCoerce.string(object["individualLimit"])
                ?? JSONCoerce.string(object["individual_limit"]),
            spendControlReached: JSONCoerce.bool(object["spendControlReached"])
                ?? JSONCoerce.bool(object["spend_control_reached"]),
            planType: JSONCoerce.string(object["planType"])
                ?? JSONCoerce.string(object["plan_type"])
                ?? fallbackPlan,
            rateLimitReachedType: JSONCoerce.string(object["rateLimitReachedType"])
                ?? JSONCoerce.string(object["rate_limit_reached_type"])
        )
    }

    static func parseResetCredit(
        _ object: [String: Any],
        index: Int
    ) -> CodexResetCredit {
        CodexResetCredit(
            id: JSONCoerce.string(object["id"]) ?? "reset-credit-\(index)",
            title: JSONCoerce.string(object["title"])
                ?? JSONCoerce.string(object["description"]),
            expiresAt: JSONCoerce.dateFromSeconds(object["expiresAt"])
                ?? JSONCoerce.dateFromSeconds(object["expires_at"]),
            status: JSONCoerce.string(object["status"])
        )
    }

    // MARK: Internals

    static func findRateLimits(in value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            for key in ["rateLimits", "rate_limits"] {
                if let limits = dictionary[key] as? [String: Any] {
                    return limits
                }
            }
            for nested in dictionary.values {
                if let found = findRateLimits(in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = findRateLimits(in: nested) { return found }
            }
        }
        return nil
    }

    static func findRateLimitsByLimitId(in value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            for key in ["rateLimitsByLimitId", "rate_limits_by_limit_id"] {
                if let limits = dictionary[key] as? [String: Any] {
                    return limits
                }
            }
            for nested in dictionary.values {
                if let found = findRateLimitsByLimitId(in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = findRateLimitsByLimitId(in: nested) { return found }
            }
        }
        return nil
    }

    static func findResetCredits(in value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            for key in ["rateLimitResetCredits", "rate_limit_reset_credits"] {
                if let credits = dictionary[key] as? [String: Any] {
                    return credits
                }
            }
            for nested in dictionary.values {
                if let found = findResetCredits(in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = findResetCredits(in: nested) { return found }
            }
        }
        return nil
    }

    static func parseWindow(_ value: Any?) -> CodexUsedWindow? {
        guard let window = JSONCoerce.dictionary(value) else { return nil }
        guard let usedPercent = JSONCoerce.double(window["usedPercent"])
            ?? JSONCoerce.double(window["used_percent"]) else { return nil }
        let minutes = JSONCoerce.int(window["windowDurationMins"])
            ?? JSONCoerce.int(window["window_minutes"])
        let resetsAt = JSONCoerce.dateFromSeconds(window["resetsAt"])
            ?? JSONCoerce.dateFromSeconds(window["resets_at"])
        return CodexUsedWindow(
            usedPercent: usedPercent,
            windowDurationMins: minutes,
            resetsAt: resetsAt
        )
    }

    static func errorMessage(from error: Any) -> String {
        if let object = error as? [String: Any] {
            if let message = JSONCoerce.string(object["message"]) { return message }
            if let data = object["data"] as? [String: Any],
               let message = JSONCoerce.string(data["message"]) { return message }
        }
        if let message = JSONCoerce.string(error) { return message }
        return "codex app-server returned an error"
    }

    static func sanitize(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? "codex app-server returned an error" : trimmed
        return value.count > 240 ? String(value.prefix(240)) + "…" : value
    }
}

// MARK: - Client

/// Short-lived `codex app-server` JSON-RPC client for rate limits only.
///
/// It performs exactly two requests (`initialize`, then
/// `account/rateLimits/read`), reaps the child on every path, and never sends
/// a model prompt or a thread/turn request.
public final class CodexAppServerClient: CodexRateLimitSource, @unchecked Sendable {
    public let executableURL: URL?
    public let timeout: TimeInterval

    public init(executableURL: URL? = nil, timeout: TimeInterval = 10) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    public func read(now: Date) async throws -> CodexRateLimitReading {
        guard let executable = CodexExecutableResolver.resolve(configured: executableURL) else {
            throw QuotaReadError.unsupported(
                "Codex CLI not found. Install `codex` or set AIQUOTA_CODEX_PATH."
            )
        }
        let timeout = self.timeout
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<CodexRateLimitReading, Error>) in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let reading = try CodexAppServerSession.perform(
                        executable: executable,
                        timeout: timeout,
                        capturedAt: now
                    )
                    continuation.resume(returning: reading)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Session

private enum CodexAppServerSession {
    private static let initializeRequest: [String: Any] = [
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": [
            "clientInfo": [
                "name": "AIQuotaBar",
                "version": "1.0.0",
            ],
        ],
    ]

    private static let rateLimitsRequest: [String: Any] = [
        "jsonrpc": "2.0",
        "id": 2,
        "method": "account/rateLimits/read",
        "params": [:],
    ]

    static func perform(
        executable: URL,
        timeout: TimeInterval,
        capturedAt: Date
    ) throws -> CodexRateLimitReading {
        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = executable
        process.arguments = ["app-server"]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let state = CodexSessionState()

        do {
            try process.run()
        } catch {
            throw QuotaReadError.commandFailed(
                "Could not launch codex app-server: \(error.localizedDescription)"
            )
        }

        let stdinHandle = stdinPipe.fileHandleForWriting
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        defer {
            teardown(
                process: process,
                stdin: stdinHandle,
                stdout: stdoutHandle,
                stderr: stderrHandle
            )
        }

        DispatchQueue.global(qos: .utility).async {
            readLoop(handle: stdoutHandle, state: state, isStdout: true)
        }
        DispatchQueue.global(qos: .utility).async {
            readLoop(handle: stderrHandle, state: state, isStdout: false)
        }

        let deadline = Date().addingTimeInterval(timeout)

        do {
            try send(initializeRequest, to: stdinHandle)
            let initializeResponse = try waitFor(
                id: 1,
                state: state,
                process: process,
                deadline: deadline,
                timeout: timeout
            )
            try throwIfError(initializeResponse)

            try send(rateLimitsRequest, to: stdinHandle)
            let response = try waitFor(
                id: 2,
                state: state,
                process: process,
                deadline: deadline,
                timeout: timeout
            )
            try throwIfError(response)

            return try CodexResponseParser.parseRateLimits(
                from: response,
                capturedAt: capturedAt
            )
        } catch let error as QuotaReadError {
            if case .notAuthenticated = error { throw error }
            if let auth = CodexResponseParser.authFailure(in: state.stderrSnapshot) {
                throw auth
            }
            throw error
        } catch {
            if let auth = CodexResponseParser.authFailure(in: state.stderrSnapshot) {
                throw auth
            }
            throw QuotaReadError.commandFailed(
                "codex app-server failed: \(error.localizedDescription)"
            )
        }
    }

    private static func send(_ object: [String: Any], to handle: FileHandle) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [])
        var line = data
        line.append(0x0A)
        do {
            try handle.write(contentsOf: line)
        } catch {
            throw QuotaReadError.commandFailed("Could not write to codex app-server.")
        }
    }

    private static func waitFor(
        id: Int,
        state: CodexSessionState,
        process: Process,
        deadline: Date,
        timeout: TimeInterval
    ) throws -> [String: Any] {
        state.condition.lock()
        defer { state.condition.unlock() }

        while true {
            if let response = state.responses[id] {
                return response
            }

            if state.stdoutEOF {
                if let auth = CodexResponseParser.authFailure(in: state.stderrText) {
                    throw auth
                }
                throw QuotaReadError.commandFailed(
                    "codex app-server closed the connection before answering request \(id)."
                )
            }

            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw QuotaReadError.timedOut(
                    "codex app-server did not answer request \(id) within \(Int(timeout)) s."
                )
            }

            // A short bounded wait lets the reader threads signal completion
            // without spinning or blocking on the process.
            _ = state.condition.wait(until: Date().addingTimeInterval(min(remaining, 0.1)))
        }
    }

    private static func throwIfError(_ response: [String: Any]) throws {
        guard let error = response["error"], !(error is NSNull) else { return }
        let message = CodexResponseParser.errorMessage(from: error)
        if let auth = CodexResponseParser.authFailure(in: message) { throw auth }
        throw QuotaReadError.commandFailed(CodexResponseParser.sanitize(message))
    }

    private static func readLoop(handle: FileHandle, state: CodexSessionState, isStdout: Bool) {
        // `FileHandle.read(upToCount:)` on a Process pipe can block until the
        // child exits on this platform. A raw `read(2)` returns as soon as
        // bytes are available, which the JSON-RPC handshake requires.
        let descriptor = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)

        while true {
            let count: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(descriptor, rawBuffer.baseAddress, rawBuffer.count)
            }

            if count > 0 {
                let data = Data(buffer[0..<count])
                state.condition.lock()
                if isStdout {
                    state.appendStdout(data)
                } else {
                    state.appendStderr(data)
                }
                state.condition.broadcast()
                state.condition.unlock()
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }

        state.condition.lock()
        if isStdout {
            state.flushRemainingStdout()
            state.stdoutEOF = true
        } else {
            state.stderrEOF = true
        }
        state.condition.broadcast()
        state.condition.unlock()
    }

    private static func teardown(
        process: Process,
        stdin: FileHandle,
        stdout: FileHandle,
        stderr: FileHandle
    ) {
        try? stdin.close()

        if process.isRunning {
            process.terminate()
            let graceDeadline = Date().addingTimeInterval(0.5)
            while process.isRunning, Date() < graceDeadline {
                usleep(20_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }

        process.waitUntilExit()
        try? stdout.close()
        try? stderr.close()
    }
}

// MARK: - Session state

private final class CodexSessionState {
    let condition = NSCondition()
    var responses: [Int: [String: Any]] = [:]
    var stdoutBuffer = Data()
    var stderrText = ""
    var stdoutEOF = false
    var stderrEOF = false

    var stderrSnapshot: String {
        condition.lock()
        defer { condition.unlock() }
        return stderrText
    }

    /// Called with `condition` locked.
    func appendStdout(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer.subdata(in: 0..<newline)
            stdoutBuffer.removeSubrange(0...newline)
            processLine(line)
        }
    }

    /// Called with `condition` locked.
    func flushRemainingStdout() {
        guard !stdoutBuffer.isEmpty else { return }
        let line = stdoutBuffer
        stdoutBuffer.removeAll()
        processLine(line)
    }

    /// Called with `condition` locked.
    func appendStderr(_ data: Data) {
        guard stderrText.count < 65_536 else { return }
        stderrText += String(decoding: data, as: UTF8.self)
    }

    /// Called with `condition` locked.
    private func processLine(_ data: Data) {
        let trimmed = data.drop { $0 == 0x0D || $0 == 0x20 || $0 == 0x09 }
        guard !trimmed.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(trimmed)) else {
            return
        }
        if let dictionary = object as? [String: Any] {
            store(dictionary)
        } else if let batch = object as? [[String: Any]] {
            batch.forEach(store)
        }
    }

    private func store(_ object: [String: Any]) {
        guard let rawID = object["id"], let id = JSONCoerce.int(rawID) else { return }
        responses[id] = object
    }
}
