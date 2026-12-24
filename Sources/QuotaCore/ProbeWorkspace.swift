import Foundation
import Darwin

// MARK: - Stable probe working directory

public enum ProbeWorkspaceError: Error, Equatable {
    case symbolicLink
    case notADirectory
    case creationFailed
    case permissionsFailed
}

/// The fixed, app-owned working directory for the Claude `/usage` probe, plus
/// removal of the empty per-run directories left behind by earlier versions.
public enum ProbeWorkspace {
    /// Creates `url` (with intermediate directories) if needed, enforces POSIX
    /// 0700 and returns it. A symlink or non-directory at `url` is rejected.
    @discardableResult
    public static func prepare(
        at url: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let path = plainPath(url)
        switch kind(of: path) {
        case .symbolicLink:
            throw ProbeWorkspaceError.symbolicLink
        case .other:
            throw ProbeWorkspaceError.notADirectory
        case .directory:
            break
        case .missing:
            do {
                try fileManager.createDirectory(
                    atPath: path,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw ProbeWorkspaceError.creationFailed
            }
        }

        // O_NOFOLLOW + fchmod so a link swapped in after the check above is
        // never followed.
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw kind(of: path) == .symbolicLink
                ? ProbeWorkspaceError.symbolicLink
                : ProbeWorkspaceError.permissionsFailed
        }
        defer { close(descriptor) }
        guard fchmod(descriptor, 0o700) == 0 else {
            throw ProbeWorkspaceError.permissionsFailed
        }
        return url
    }

    // MARK: Legacy cleanup

    private static let legacyNamePatterns = [
        "^-private-var-folders-[A-Za-z0-9]+-[A-Za-z0-9]+-T-AIQuotaBarClaudeProbe-[0-9A-Fa-f-]{36}$",
        "^-private-var-folders-.*-T-aiquota-(probe|raw)-[A-Za-z0-9]{6}$",
    ]

    /// Removes legacy probe project directories under `projectsRoot` that
    /// consist solely of empty directories, and the legacy temporary parent
    /// directory if it is empty. Only `rmdir` is used, so no file or link can be
    /// deleted even if the tree changes during the scan. Idempotent.
    ///
    /// - Returns: the number of top-level directories removed (project
    ///   directories plus the temporary parent).
    @discardableResult
    public static func cleanupLegacy(
        projectsRoot: URL,
        fileManager: FileManager = .default,
        temporaryDirectory: URL? = nil
    ) -> Int {
        var removed = 0
        let root = plainPath(projectsRoot)
        if kind(of: root) == .directory,
           let names = try? fileManager.contentsOfDirectory(atPath: root) {
            for name in names where isLegacyName(name) {
                let path = (root as NSString).appendingPathComponent(name)
                if removeEmptyTree(path, fileManager: fileManager) { removed += 1 }
            }
        }

        let legacyParent = plainPath(
            (temporaryDirectory ?? fileManager.temporaryDirectory)
                .appendingPathComponent("AIQuotaBarClaudeProbe", isDirectory: true)
        )
        // rmdir refuses symlinks, files and non-empty directories.
        if rmdir(legacyParent) == 0 { removed += 1 }
        return removed
    }

    static func isLegacyName(_ name: String) -> Bool {
        let whole = NSRange(name.startIndex..<name.endIndex, in: name)
        return legacyNamePatterns.contains { pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            // Require a whole-string match: `$` alone tolerates a final newline.
            return regex.firstMatch(in: name, range: whole)?.range == whole
        }
    }

    private static func removeEmptyTree(_ path: String, fileManager: FileManager) -> Bool {
        // Verify the whole tree before removing any of it.
        var directories: [String] = []
        var pending = [path]
        while let current = pending.popLast() {
            guard kind(of: current) == .directory,
                  let children = try? fileManager.contentsOfDirectory(atPath: current) else {
                return false
            }
            directories.append(current)
            pending.append(contentsOf: children.map {
                (current as NSString).appendingPathComponent($0)
            })
        }
        // Parents were recorded before their children, so reverse order is
        // bottom-up.
        for directory in directories.reversed() where rmdir(directory) != 0 {
            return false
        }
        return true
    }

    // MARK: File system helpers

    private enum Kind {
        case missing, directory, symbolicLink, other
    }

    /// `lstat`-based classification; never follows a final symlink.
    private static func kind(of path: String) -> Kind {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            return errno == ENOENT ? .missing : .other
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
    }

    /// Path without a trailing slash, which would make `lstat` follow a link.
    private static func plainPath(_ url: URL) -> String {
        var path = url.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
