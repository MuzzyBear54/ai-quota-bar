import Darwin
import Foundation

// MARK: - Claude usage history (normalized, append-only)

/// Appends one JSON line per *new* live Claude observation to
/// `~/Library/Application Support/AIQuotaBar/history/claude-<profile>.jsonl`.
/// It is the time series behind the capacity comparison
/// (read by a separate script).
///
/// Stored per line (nothing else): observation time, profile key, source
/// summary, each window's used percentage and reset time, and, when Claude
/// Code fetched usage within five minutes of the observation, its one-decimal
/// percentages. No prompt, path, session, account identifier, e-mail or
/// credential is ever written.
///
/// Rules: only `ok` + live snapshots with at least one measured window; an
/// observation time not newer than the last written one is skipped (cached
/// readings are never re-recorded, also not those that another process, such
/// as `--probe`, has written); identical values are written at most once per
/// hour as a heartbeat. The file rotates to `.1.jsonl` at 4 MB.
///
/// Since 2.0 the same recorder keeps `trends/<provider>.jsonl` for the other
/// subscriptions, with another file prefix.
public final class ClaudeUsageHistory: @unchecked Sendable {
    public let directory: URL
    private let filePrefix: String
    private let provenances: Set<DataProvenance>
    private let skipsUnstarted: Bool
    public static let rotateBytes = 4 * 1024 * 1024
    public static let heartbeat: TimeInterval = 3600

    private struct Last { let observedAt: Date; let signature: String }
    private var last: [String: Last] = [:]
    private let lock = NSLock()

    public init(
        directory: URL,
        filePrefix: String = "claude-",
        provenances: Set<DataProvenance> = [.live],
        skipsUnstarted: Bool = false
    ) {
        self.skipsUnstarted = skipsUnstarted
        self.directory = directory
        self.filePrefix = filePrefix
        self.provenances = provenances
    }

    public func fileURL(profileKey: String) -> URL {
        directory.appendingPathComponent("\(filePrefix)\(profileKey).jsonl", isDirectory: false)
    }

    /// Returns true when a line was written.
    @discardableResult
    public func record(
        _ snapshot: ProviderSnapshot,
        profileKey: String,
        metadata: ClaudeAccountMetadata?,
        now: Date
    ) -> Bool {
        guard snapshot.health == .ok, provenances.contains(snapshot.provenance),
              let observedAt = snapshot.observedAt else { return false }
        let windows = snapshot.windows.compactMap { window -> [String: Any]? in
            guard window.availability == .measured, !(skipsUnstarted && UsagePace.isUnstarted(window)),
                  let remaining = window.remainingFraction else { return nil }
            var row: [String: Any] = [
                "id": window.id,
                "used_pct": (max(0, min(1, 1 - remaining)) * 1000).rounded() / 10,
            ]
            if let reset = window.resetsAt { row["resets_at"] = Self.iso(reset) }
            return row
        }
        guard !windows.isEmpty else { return false }
        let signature = windows
            .map { "\($0["id"] ?? "")=\($0["used_pct"] ?? "")|\($0["resets_at"] ?? "")" }
            .sorted().joined(separator: ";")

        lock.lock()
        defer { lock.unlock() }
        guard let folder = lockFolder() else { return false }
        defer { close(folder) }
        if let written = restoreLast(profileKey: profileKey),
           written.observedAt > (last[profileKey]?.observedAt ?? .distantPast) {
            last[profileKey] = written
        }
        if let previous = last[profileKey] {
            if observedAt <= previous.observedAt { return false }
            if previous.signature == signature,
               observedAt.timeIntervalSince(previous.observedAt) < Self.heartbeat { return false }
        }

        var line: [String: Any] = [
            "schema": 1,
            "t": Self.iso(observedAt),
            "recorded_at": Self.iso(now),
            "profile": profileKey,
            "windows": windows,
            "sig": signature,
        ]
        if let summary = snapshot.sourceSummary { line["source"] = summary }
        if let metadata, let fetched = metadata.usageFetchedAt,
           abs(fetched.timeIntervalSince(observedAt)) <= 300, !metadata.preciseLimits.isEmpty {
            line["precise_fetched_at"] = Self.iso(fetched)
            line["precise"] = metadata.preciseLimits.map { limit -> [String: Any] in
                var row: [String: Any] = ["kind": limit.kind, "pct": limit.percent]
                if let scope = limit.scope { row["scope"] = scope }
                if let reset = limit.resetsAt { row["resets_at"] = Self.iso(reset) }
                return row
            }
        }
        guard append(line, profileKey: profileKey) else { return false }
        last[profileKey] = Last(observedAt: observedAt, signature: signature)
        return true
    }

    /// The app and `--probe` may record at the same moment. The lock covers the
    /// comparison with the last line, the rotation and the writing. It is held
    /// on the folder itself, so no further file appears there.
    private func lockFolder() -> Int32? {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX) == 0 else { close(descriptor); return nil }
        return descriptor
    }

    private func append(_ line: [String: Any], profileKey: String) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            return false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let url = fileURL(profileKey: profileKey)
            if let attributes = try? fm.attributesOfItem(atPath: url.path) {
                guard (attributes[.type] as? FileAttributeType) == .typeRegular else { return false }
                if let size = attributes[.size] as? NSNumber, size.intValue >= Self.rotateBytes {
                    let rotated = directory.appendingPathComponent("\(filePrefix)\(profileKey).1.jsonl")
                    try? fm.removeItem(at: rotated)
                    try fm.moveItem(at: url, to: rotated)
                }
            }
            if !fm.fileExists(atPath: url.path) {
                guard fm.createFile(atPath: url.path, contents: nil,
                                    attributes: [.posixPermissions: 0o600]) else { return false }
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data + Data("\n".utf8))
            return true
        } catch {
            return false
        }
    }

    /// The last written line's time and signature, so a restart does not
    /// re-record the cached reading it starts from.
    private func restoreLast(profileKey: String) -> Last? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL(profileKey: profileKey)) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let start = end > 8192 ? end - 8192 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8),
              let lastLine = text.split(separator: "\n").last,
              let object = (try? JSONSerialization.jsonObject(with: Data(lastLine.utf8))) as? [String: Any],
              let t = object["t"] as? String, let date = Self.parse(t)
        else { return nil }
        return Last(observedAt: date, signature: object["sig"] as? String ?? "")
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func parse(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
