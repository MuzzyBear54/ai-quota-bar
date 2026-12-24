import Foundation

// MARK: - Local Observatory usage summary

/// Usage totals reported by the local Observatory. Historical usage only; this
/// is not a provider quota or balance.
public struct ObservatorySummary: Sendable, Equatable {
    public let rangeLabel: String
    public let recordedCostUSD: Decimal?
    public let estimatedCostUSD: Decimal?
    public let modelCalls: Int
    /// Input + cache read + cache write.
    public let promptTokens: Int64
    public let cacheReadTokens: Int64
    /// Cache read / (input + cache read); `nil` when there was no such traffic.
    public let cacheEfficiency: Double?
    public let fetchedAt: Date

    public init(
        rangeLabel: String,
        recordedCostUSD: Decimal?,
        estimatedCostUSD: Decimal?,
        modelCalls: Int,
        promptTokens: Int64,
        cacheReadTokens: Int64,
        cacheEfficiency: Double?,
        fetchedAt: Date
    ) {
        self.rangeLabel = rangeLabel
        self.recordedCostUSD = recordedCostUSD
        self.estimatedCostUSD = estimatedCostUSD
        self.modelCalls = modelCalls
        self.promptTokens = promptTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheEfficiency = cacheEfficiency
        self.fetchedAt = fetchedAt
    }
}

public enum ObservatoryStatus: Sendable, Equatable {
    case available(ObservatorySummary)
    case offline
    case unsupported(String)
}

/// Read-only client for the local Observatory HTTP API.
///
/// Each `fetch` performs one loopback `GET`. There are no retries, no background
/// work, no proxies, no redirects, and no cookies, cache or credentials.
public struct ObservatoryClient: Sendable {
    private let baseURL: URL
    private let timeout: TimeInterval

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8000")!,
        timeout: TimeInterval = 2.5
    ) {
        self.baseURL = baseURL
        self.timeout = timeout
    }

    public func fetch(range: String = "7d", now: Date = Date()) async -> ObservatoryStatus {
        guard Self.isLoopback(baseURL) else {
            return .unsupported("Only a loopback Observatory address is allowed")
        }
        guard let url = overviewURL(range: range) else {
            return .unsupported("Invalid Observatory address")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        // A system proxy must never see a loopback request.
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(
                for: URLRequest(url: url),
                delegate: RedirectRefuser()
            )
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .offline }
            return Self.parse(data, now: now)
        } catch {
            return .offline
        }
    }

    // MARK: Request

    private static func isLoopback(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: false) else { return false }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "127.0.0.1" || bare == "::1"
    }

    private func overviewURL(range: String) -> URL? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("api/overview"),
            resolvingAgainstBaseURL: true
        )
        components?.queryItems = [URLQueryItem(name: "range", value: range)]
        components?.fragment = nil
        return components?.url
    }

    /// Refuses redirects, so a local service cannot send the request elsewhere.
    /// The 3xx response is then delivered as-is and reported as offline.
    private final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    // MARK: Parsing

    /// Costs are optional. Counts are not optional in the summary, so a missing
    /// count makes the response unsupported rather than becoming zero.
    private static func parse(_ data: Data, now: Date) -> ObservatoryStatus {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unsupported("Response is not a JSON object")
        }
        guard let label = JSONCoerce.dictionary(root["range"])?["label"] as? String,
              !label.isEmpty else {
            return .unsupported("Missing range.label")
        }
        guard let totals = JSONCoerce.dictionary(root["totals"]) else {
            return .unsupported("Missing totals")
        }
        guard let modelCalls = count(totals["model_calls"]) else {
            return .unsupported("Missing totals.model_calls")
        }
        guard let tokens = JSONCoerce.dictionary(totals["tokens"]),
              let input = count(tokens["input"]),
              let cacheRead = count(tokens["cache_read"]),
              let cacheWrite = count(tokens["cache_write"]) else {
            return .unsupported("Missing totals.tokens counts")
        }

        let cacheable = input + cacheRead
        return .available(
            ObservatorySummary(
                rangeLabel: label,
                recordedCostUSD: JSONCoerce.decimal(totals["recorded_cost"]),
                estimatedCostUSD: JSONCoerce.decimal(totals["estimated_cost"]),
                modelCalls: Int(modelCalls),
                promptTokens: input + cacheRead + cacheWrite,
                cacheReadTokens: cacheRead,
                cacheEfficiency: cacheable > 0 ? Double(cacheRead) / Double(cacheable) : nil,
                fetchedAt: now
            )
        )
    }

    /// A non-negative whole JSON number. The 2^53 bound keeps the value exact
    /// and the token sums free of overflow.
    private static func count(_ value: Any?) -> Int64? {
        guard let number = JSONCoerce.jsonNumber(value),
              number >= 0, number <= 9_007_199_254_740_992 else { return nil }
        return Int64(exactly: number)
    }
}
