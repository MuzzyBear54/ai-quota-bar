import Foundation

// MARK: - Claude (OpenCode controller telemetry)

/// Reads `availability/state.json`, the controller's Claude usage record.
///
/// `utilization` is the **used** fraction, so the canonical remaining fraction
/// is `1 - utilization`. `resetsAt` is epoch milliseconds.
public struct ClaudeAvailabilityProvider: QuotaProvider {
    public let id: ProviderID = .claudePro
    public let fileURL: URL
    public let freshness: TimeInterval

    public init(fileURL: URL, freshness: TimeInterval = 25 * 60) {
        self.fileURL = fileURL
        self.freshness = freshness
    }

    public func snapshot(now: Date) async -> ProviderSnapshot {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ProviderSnapshot(
                id: id,
                health: .unavailable,
                statusText: "No Claude telemetry",
                note: "Controller telemetry file not found.",
                diagnostic: QuotaReadError.missingFile(fileURL.path).errorDescription
            )
        }

        let parsed: FileStampCache.ParsedRoot
        do {
            parsed = try await FileStampCache.shared.jsonRoot(for: fileURL)
        } catch {
            return ProviderSnapshot(
                id: id,
                health: .unavailable,
                statusText: "Claude telemetry unreadable",
                diagnostic: "Could not read \(fileURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        guard let root = parsed.object else {
            return ProviderSnapshot(
                id: id,
                health: .unavailable,
                statusText: "Claude telemetry unreadable",
                diagnostic: "State file is not a JSON object."
            )
        }

        let scope = ClaudeControllerScope.from(
            scopes: JSONCoerce.dictionary(root["scopes"]),
            now: now
        )
        let claude = JSONCoerce.dictionary(root["claude"])
        guard let claude else {
            return ProviderSnapshot(
                id: id,
                health: .unavailable,
                statusText: "No Claude telemetry",
                controllerNote: scope.note,
                controllerBadge: scope.badge,
                diagnostic: "State file has no `claude` object.",
                provenance: .controllerTelemetry,
                sourceSummary: "OpenCode controller telemetry · Controller only"
            )
        }
        // The contract timestamps the Claude record with `claude.updatedAt`;
        // fall back to the file-level timestamp for older controller versions.
        let updatedAt = JSONCoerce.dateFromMilliseconds(claude["updatedAt"])
            ?? JSONCoerce.dateFromMilliseconds(root["updatedAt"])

        let stale: Bool
        if let updatedAt {
            stale = now.timeIntervalSince(updatedAt) > freshness
        } else {
            stale = true
        }

        var expiredWindow = false
        var windows: [QuotaWindow] = []

        if let fiveHour = JSONCoerce.dictionary(claude["fiveHour"]) {
            let window = makeWindow(
                id: "claude.fiveHour",
                label: "5-hour",
                kind: .fiveHour,
                source: fiveHour,
                usesRemainingFraction: false,
                duration: 5 * 60 * 60,
                observedAt: updatedAt,
                stale: stale,
                now: now,
                expired: &expiredWindow
            )
            windows.append(window)
        }

        if let sevenDay = JSONCoerce.dictionary(claude["sevenDay"]) {
            let window = makeWindow(
                id: "claude.sevenDay",
                label: "Weekly",
                kind: .weekly,
                source: sevenDay,
                usesRemainingFraction: false,
                duration: 7 * 24 * 60 * 60,
                observedAt: updatedAt,
                stale: stale,
                now: now,
                expired: &expiredWindow
            )
            windows.append(window)
        }

        let measured = windows.contains { $0.remainingFraction != nil }
        let health: ProviderHealth = (!stale && measured) ? .ok : .stale

        let statusText: String?
        if stale, expiredWindow {
            statusText = "Window reset passed · awaiting fresh usage"
        } else if stale {
            statusText = "Stale · observed \(QuotaFormat.age(since: updatedAt, now: now))"
        } else if !measured {
            statusText = "No measured Claude windows"
        } else {
            statusText = nil
        }

        var note: String?
        if let updatedAt, now.timeIntervalSince(updatedAt) > 6 * 60 * 60 {
            note = "Telemetry older than 6 h; controller treats it as unknown"
        }

        return ProviderSnapshot(
            id: id,
            health: health,
            statusText: statusText,
            windows: windows,
            observedAt: updatedAt,
            note: note,
            controllerNote: scope.note,
            controllerBadge: scope.badge,
            provenance: .controllerTelemetry,
            sourceSummary: "OpenCode controller telemetry · Controller only"
        )
    }

    // MARK: Window mapping

    private func makeWindow(
        id: String,
        label: String,
        kind: QuotaWindow.Kind,
        source: [String: Any],
        usesRemainingFraction: Bool,
        duration: TimeInterval,
        observedAt: Date?,
        stale: Bool,
        now: Date,
        expired: inout Bool
    ) -> QuotaWindow {
        let resetAt = JSONCoerce.dateFromMilliseconds(source["resetsAt"])
        var remaining: Double?
        if let value = JSONCoerce.double(source["utilization"]) {
            remaining = usesRemainingFraction ? value : (1 - value)
        }

        // A stale reading whose reset has already elapsed cannot describe the
        // current window. Keep the window (with "—") and say why.
        if stale, let resetAt, resetAt <= now {
            remaining = nil
            expired = true
        }

        return QuotaWindow(
            id: id,
            label: label,
            kind: kind,
            remainingFraction: remaining,
            resetsAt: resetAt,
            windowDuration: duration,
            observedAt: observedAt
        )
    }
}
