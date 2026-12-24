import Darwin
import Foundation

// MARK: - Change-driven local file reads

/// Reuses the last contents of a small local telemetry file while its identity
/// is unchanged.
///
/// An entry is reused only when the standardized path, modification time
/// (nanoseconds), size and inode all match. Every lookup stats the file, so a
/// deleted, replaced or rewritten file is never served from memory.
public actor FileStampCache {
    public static let shared = FileStampCache()

    private struct Stamp: Equatable {
        let seconds: Int
        let nanoseconds: Int
        let size: Int
        let inode: UInt64
    }

    /// Outcome of parsing one version of a file. The wrapped Foundation objects
    /// come from `JSONSerialization` without mutable options and are never
    /// mutated, so sharing them between providers is safe.
    struct ParsedRoot: @unchecked Sendable {
        /// `nil` when the contents are not a JSON object.
        let object: [String: Any]?
    }

    private struct Entry {
        let stamp: Stamp
        let data: Data
        var parsed: ParsedRoot?
    }

    private let capacity: Int
    private let reader: @Sendable (URL) throws -> Data
    private var entries: [String: Entry] = [:]
    /// Paths in insertion order; the first one is evicted at capacity.
    private var order: [String] = []

    /// `reader` is injectable so tests can count physical reads.
    public init(
        capacity: Int = 16,
        reader: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) {
        self.capacity = max(1, capacity)
        self.reader = reader
    }

    /// Current contents, or `nil` when the file is missing or unreadable.
    public func cachedData(for url: URL) -> Data? {
        try? load(url).data
    }

    /// Current file identity, or `nil` when the file cannot be stat'ed.
    /// `modified` is a `Date` for display; matching uses exact nanoseconds.
    public func stamp(for url: URL) -> (modified: Date, size: Int, inode: UInt64)? {
        guard let stamp = Self.currentStamp(url.standardizedFileURL.path) else { return nil }
        let modified = Date(
            timeIntervalSince1970: TimeInterval(stamp.seconds)
                + TimeInterval(stamp.nanoseconds) / 1_000_000_000
        )
        return (modified, stamp.size, stamp.inode)
    }

    /// Parsed JSON root of the current contents; unchanged files are not parsed
    /// again. Rethrows the original read error so callers keep their diagnostics.
    func jsonRoot(for url: URL) throws -> ParsedRoot {
        let entry = try load(url)
        if let parsed = entry.parsed { return parsed }
        let parsed = ParsedRoot(
            object: (try? JSONSerialization.jsonObject(with: entry.data)) as? [String: Any]
        )
        // Only attach to the entry these bytes came from (an unstable read is
        // returned but not stored).
        let key = url.standardizedFileURL.path
        if entries[key]?.stamp == entry.stamp {
            entries[key]?.parsed = parsed
        }
        return parsed
    }

    // MARK: Storage

    private func load(_ url: URL) throws -> Entry {
        let key = url.standardizedFileURL.path
        let before = Self.currentStamp(key)
        // A permission change leaves mtime untouched, so readability is checked
        // separately; otherwise a now-unreadable file would look healthy.
        if let before, let entry = entries[key], entry.stamp == before,
           access(key, R_OK) == 0 {
            return entry
        }

        remove(key)
        let data = try reader(url)
        guard let before, Self.currentStamp(key) == before else {
            // The file changed while it was being read: use the bytes once,
            // exactly like an uncached read, but do not remember them.
            return Entry(
                stamp: Stamp(seconds: 0, nanoseconds: 0, size: -1, inode: 0),
                data: data,
                parsed: nil
            )
        }

        let entry = Entry(stamp: before, data: data, parsed: nil)
        while order.count >= capacity {
            entries[order.removeFirst()] = nil
        }
        entries[key] = entry
        order.append(key)
        return entry
    }

    private func remove(_ key: String) {
        guard entries.removeValue(forKey: key) != nil else { return }
        order.removeAll { $0 == key }
    }

    private static func currentStamp(_ path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Stamp(
            seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec,
            size: Int(info.st_size),
            inode: UInt64(info.st_ino)
        )
    }
}
