import Foundation

// MARK: - App-owned quota-only cache

public struct CachedCodexReading: Sendable, Equatable {
    public let reading: CodexRateLimitReading
    public let observedAt: Date
    public let sourceURL: URL

    public init(reading: CodexRateLimitReading, observedAt: Date, sourceURL: URL) {
        self.reading = reading
        self.observedAt = observedAt
        self.sourceURL = sourceURL
    }
}

/// App-owned cache containing only the normalized rate-limit reading.
///
/// It is written after a successful live Codex read and read only when the live
/// read fails. It never contains prompts, messages, raw responses, credentials
/// or Codex session content.
public struct CodexQuotaCache: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> CachedCodexReading? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let reading = try? decoder.decode(CodexRateLimitReading.self, from: data) else {
            return nil
        }
        guard reading.primary != nil
            || reading.secondary != nil
            || !reading.limitsByID.isEmpty else { return nil }
        return CachedCodexReading(
            reading: reading,
            observedAt: reading.capturedAt,
            sourceURL: fileURL
        )
    }

    /// Atomically writes only the normalized reading. Callers must treat a
    /// failure as non-fatal: live quota is still valid.
    public func save(_ reading: CodexRateLimitReading) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(reading)

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic])
    }
}

// MARK: - OpenAI snapshot mapping

/// Turns a live Codex read into a snapshot, using only the app-owned
/// quota cache when the live read fails.
public struct CodexSnapshotProvider: QuotaProvider {
    public let id: ProviderID = .openAI
    public let reader: any CodexRateLimitSource
    public let cache: CodexQuotaCache

    public init(reader: any CodexRateLimitSource, cache: CodexQuotaCache) {
        self.reader = reader
        self.cache = cache
    }

    public init(paths: QuotaPaths, codex: (any CodexRateLimitSource)? = nil) {
        self.reader = codex ?? CodexAppServerClient(executableURL: paths.codexExecutable)
        self.cache = CodexQuotaCache(fileURL: paths.openAICache)
    }

    public func snapshot(now: Date) async -> ProviderSnapshot {
        do {
            let reading = try await reader.read(now: now)
            guard reading.primary != nil
                || reading.secondary != nil
                || !reading.limitsByID.isEmpty else {
                if let cached = cache.load() {
                    return cachedSnapshot(
                        cached,
                        now: now,
                        diagnostic: "Live response contained no rate-limit windows."
                    )
                }
                return ProviderSnapshot(
                    id: id,
                    subtitle: "ChatGPT",
                    health: .error,
                    statusText: "No rate-limit windows reported",
                    note: "The Codex app-server response did not contain usable windows.",
                    diagnostic: "rateLimits had neither primary nor secondary data."
                )
            }

            // Privacy: persist only the normalized quota record, never the
            // raw JSON-RPC response or any session content.
            try? cache.save(reading)
            return liveSnapshot(reading, now: now)
        } catch let error as QuotaReadError {
            if case .notAuthenticated = error {
                return ProviderSnapshot(
                    id: id,
                    subtitle: "ChatGPT",
                    health: .authRequired,
                    statusText: "Run `codex login`",
                    note: "OpenAI quota requires an authenticated Codex CLI.",
                    diagnostic: error.errorDescription
                )
            }
            if let cached = cache.load() {
                return cachedSnapshot(cached, now: now, diagnostic: error.errorDescription)
            }
            return failureSnapshot(error)
        } catch {
            if let cached = cache.load() {
                return cachedSnapshot(
                    cached,
                    now: now,
                    diagnostic: error.localizedDescription
                )
            }
            return ProviderSnapshot(
                id: id,
                subtitle: "ChatGPT",
                health: .error,
                statusText: "Codex read failed",
                diagnostic: error.localizedDescription
            )
        }
    }

    // MARK: Mapping

    private func liveSnapshot(_ reading: CodexRateLimitReading, now: Date) -> ProviderSnapshot {
        let mapped = windows(from: reading, now: now)
        return ProviderSnapshot(
            id: id,
            subtitle: planSubtitle(reading.planType),
            health: .ok,
            statusText: mapped.expired ? "Window reset passed · awaiting fresh usage" : nil,
            windows: mapped.windows,
            observedAt: reading.capturedAt,
            note: "Live reading via codex app-server",
            controllerNote: reading.ordinaryUsageAllowed == false
                ? "ChatGPT usage is not currently allowed"
                : nil,
            provenance: .live,
            sourceSummary: "Codex app-server · account/rateLimits/read",
            details: details(for: reading)
        )
    }

    private func cachedSnapshot(
        _ cached: CachedCodexReading,
        now: Date,
        diagnostic: String?
    ) -> ProviderSnapshot {
        let mapped = windows(from: cached.reading, now: now)
        let age = QuotaFormat.age(since: cached.observedAt, now: now)

        return ProviderSnapshot(
            id: id,
            subtitle: planSubtitle(cached.reading.planType),
            health: .stale,
            statusText: "Cached local reading · observed \(age)",
            windows: mapped.windows,
            observedAt: cached.observedAt,
            note: "Last successful live read cached locally; not current.",
            controllerNote: cached.reading.ordinaryUsageAllowed == false
                ? "ChatGPT usage is not currently allowed"
                : nil,
            diagnostic: diagnostic,
            provenance: .cached,
            sourceSummary: "Codex app-server · cached local reading",
            details: details(for: cached.reading)
        )
    }

    private func failureSnapshot(_ error: QuotaReadError) -> ProviderSnapshot {
        let health: ProviderHealth
        let status: String
        switch error {
        case .unsupported:
            health = .unavailable
            status = "Codex CLI not found"
        case .timedOut:
            health = .error
            status = "Codex read timed out"
        case .commandFailed:
            health = .error
            status = "Codex read failed"
        case .malformed:
            health = .error
            status = "Codex response unreadable"
        case .notAuthenticated:
            health = .authRequired
            status = "Run `codex login`"
        case .missingFile:
            health = .unavailable
            status = "Codex data not found"
        }
        return ProviderSnapshot(
            id: id,
            subtitle: "ChatGPT",
            health: health,
            statusText: status,
            note: "No cached local Codex reading available.",
            diagnostic: error.errorDescription
        )
    }

    private func windows(
        from reading: CodexRateLimitReading,
        now: Date
    ) -> (windows: [QuotaWindow], expired: Bool) {
        var expired = false
        var windows: [QuotaWindow] = []

        func makeWindow(
            id: String,
            label: String,
            kind: QuotaWindow.Kind,
            window: CodexUsedWindow,
            duration: TimeInterval,
            groupLabel: String?
        ) -> QuotaWindow {
            var remaining: Double? = window.remainingFraction
            if let reset = window.resetsAt, reset <= now {
                remaining = nil
                expired = true
            }
            return QuotaWindow(
                id: id,
                label: label,
                kind: kind,
                remainingFraction: remaining,
                resetsAt: window.resetsAt,
                windowDuration: duration,
                observedAt: reading.capturedAt,
                availability: remaining == nil ? .unknown : .measured,
                groupLabel: groupLabel
            )
        }

        if !reading.limitsByID.isEmpty {
            let keys = reading.limitsByID.keys.sorted()
            let multiple = keys.count > 1
            for key in keys {
                guard let bucket = reading.limitsByID[key] else { continue }
                // A group label is only meaningful when more than one limit is
                // exposed. A single limit keeps "5-hour"/"Weekly" labels even
                // when the server supplies a display name.
                let groupLabel = multiple ? (bucket.limitName ?? bucket.limitId) : nil

                if let primary = bucket.primary {
                    let descriptor = windowDescriptor(
                        primary,
                        fallbackKind: .fiveHour,
                        fallbackLabel: "5-hour"
                    )
                    windows.append(
                        makeWindow(
                            id: "openai.\(key).primary",
                            label: descriptor.label,
                            kind: descriptor.kind,
                            window: primary,
                            duration: descriptor.duration,
                            groupLabel: groupLabel
                        )
                    )
                }
                if let secondary = bucket.secondary {
                    let descriptor = windowDescriptor(
                        secondary,
                        fallbackKind: .weekly,
                        fallbackLabel: "Weekly"
                    )
                    windows.append(
                        makeWindow(
                            id: "openai.\(key).secondary",
                            label: descriptor.label,
                            kind: descriptor.kind,
                            window: secondary,
                            duration: descriptor.duration,
                            groupLabel: groupLabel
                        )
                    )
                }
            }
            return (windows, expired)
        }

        if let primary = reading.primary {
            windows.append(
                makeWindow(
                    id: "openai.primary",
                    label: "5-hour",
                    kind: .fiveHour,
                    window: primary,
                    duration: 5 * 60 * 60,
                    groupLabel: nil
                )
            )
        }
        if let secondary = reading.secondary {
            windows.append(
                makeWindow(
                    id: "openai.secondary",
                    label: "Weekly",
                    kind: .weekly,
                    window: secondary,
                    duration: 7 * 24 * 60 * 60,
                    groupLabel: nil
                )
            )
        }
        return (windows, expired)
    }

    private func windowDescriptor(
        _ window: CodexUsedWindow,
        fallbackKind: QuotaWindow.Kind,
        fallbackLabel: String
    ) -> (kind: QuotaWindow.Kind, label: String, duration: TimeInterval) {
        switch window.windowDurationMins {
        case 300?:
            return (.fiveHour, "5-hour", 5 * 60 * 60)
        case 10_080?:
            return (.weekly, "Weekly", 7 * 24 * 60 * 60)
        case let minutes?:
            let duration = TimeInterval(minutes) * 60
            let label: String
            if minutes % (24 * 60) == 0 {
                label = "\(minutes / (24 * 60))-day"
            } else if minutes % 60 == 0 {
                label = "\(minutes / 60)-hour"
            } else {
                label = "\(minutes)-minute"
            }
            return (.other, label, duration)
        case nil:
            let duration: TimeInterval
            switch fallbackKind {
            case .fiveHour: duration = 5 * 60 * 60
            case .weekly: duration = 7 * 24 * 60 * 60
            default: duration = 0
            }
            return (fallbackKind, fallbackLabel, duration)
        }
    }

    private func details(for reading: CodexRateLimitReading) -> [DetailRow] {
        var rows: [DetailRow] = []
        if let plan = reading.planType, !plan.isEmpty {
            rows.append(DetailRow(id: "openai.plan", label: "Plan", value: plan))
        }
        if reading.hasCredits == true, let balance = reading.creditsBalance {
            rows.append(DetailRow(id: "openai.credits", label: "Credits", value: balance))
        }
        if let count = reading.resetCreditsAvailable {
            rows.append(
                DetailRow(
                    id: "openai.reset-credits",
                    label: "Reset credits",
                    value: "\(count) available"
                )
            )
        }
        for credit in reading.resetCredits {
            var parts: [String] = []
            if let title = credit.title, !title.isEmpty { parts.append(title) }
            if let expires = credit.expiresAt { parts.append("expires \(Self.shortDate(expires))") }
            if let status = credit.status, !status.isEmpty { parts.append(status) }
            rows.append(
                DetailRow(
                    id: "openai.reset-credit.\(credit.id)",
                    label: "Reset credit",
                    value: parts.isEmpty ? "available" : parts.joined(separator: " · ")
                )
            )
        }
        if let spend = reading.spendControlReached {
            rows.append(
                DetailRow(
                    id: "openai.spend-control",
                    label: "Spend control",
                    value: spend ? "Reached" : "Not reached"
                )
            )
        }
        if let individual = reading.individualLimit, !individual.isEmpty {
            rows.append(
                DetailRow(id: "openai.individual-limit", label: "Individual limit", value: individual)
            )
        }

        for key in reading.limitsByID.keys.sorted() {
            guard let bucket = reading.limitsByID[key] else { continue }
            let label = bucket.limitName ?? bucket.limitId
            if bucket.hasCredits == true, let balance = bucket.creditsBalance {
                rows.append(
                    DetailRow(
                        id: "openai.\(key).credits",
                        label: "Credits · \(label)",
                        value: balance
                    )
                )
            }
            if let spend = bucket.spendControlReached {
                rows.append(
                    DetailRow(
                        id: "openai.\(key).spend-control",
                        label: "Spend control · \(label)",
                        value: spend ? "Reached" : "Not reached"
                    )
                )
            }
            if let individual = bucket.individualLimit, !individual.isEmpty {
                rows.append(
                    DetailRow(
                        id: "openai.\(key).individual-limit",
                        label: "Individual limit · \(label)",
                        value: individual
                    )
                )
            }
        }
        return rows
    }

    private static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func planSubtitle(_ planType: String?) -> String {
        guard let planType else { return "ChatGPT" }
        let plan = planType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plan.isEmpty else { return "ChatGPT" }
        if plan.lowercased().hasPrefix("chatgpt") { return plan }
        switch plan.lowercased() {
        case "plus": return "ChatGPT Plus"
        case "pro": return "ChatGPT Pro"
        case "team": return "ChatGPT Team"
        case "enterprise": return "ChatGPT Enterprise"
        case "free": return "ChatGPT Free"
        default:
            return "ChatGPT " + plan.prefix(1).uppercased() + String(plan.dropFirst())
        }
    }
}
