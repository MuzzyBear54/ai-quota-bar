import Foundation

// MARK: - Manual Claude Code launch

/// The Claude Code profiles, independent of app UI state.
public enum ClaudeLaunchProfile: String, CaseIterable, Sendable {
    case primary
    case secondary
    case work

    public var providerID: ProviderID {
        switch self {
        case .primary: return .claudePro
        case .secondary: return .claudeProSecondary
        case .work: return .claudeWork
        }
    }

    public var title: String {
        switch self {
        case .primary: return "Claude 1"
        case .secondary: return "Claude 2"
        case .work: return "Claude Work"
        }
    }

    /// Shell alias the owner uses for this profile (documentation only; the
    /// launcher never depends on aliases).
    public var alias: String {
        switch self {
        case .primary: return "claude1"
        case .secondary: return "claude2"
        case .work: return "claudework"
        }
    }

    public var configDirectory: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .primary:
            // The default profile keeps its account file at ~/.claude.json, so
            // the variable must be unset rather than pointed at ~/.claude.
            return nil
        case .secondary:
            return home.appendingPathComponent(".claude-secondary", isDirectory: true)
        case .work:
            return home.appendingPathComponent(".claude-work", isDirectory: true)
        }
    }

    /// The profile directory shown to the user.
    public var displayDirectory: String {
        switch self {
        case .primary: return "~/.claude"
        case .secondary: return "~/.claude-secondary"
        case .work: return "~/.claude-work"
        }
    }
}

public enum ClaudeLaunchCommand {
    /// Single-quote a value for a POSIX shell, including embedded quotes.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Build a `.command` script that launches the selected profile in a new
    /// terminal. It never submits a prompt and never touches auth files.
    public static func script(
        profile: ClaudeLaunchProfile,
        executable: URL,
        workingDirectory: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        var lines = [
            "#!/bin/zsh",
            "# AI Quota Bar manual launch. No prompt is submitted.",
            "cd -- \(shellQuote(workingDirectory.path)) || exit 1",
        ]
        switch profile {
        case .primary:
            lines.append("exec env -u CLAUDE_CONFIG_DIR \(shellQuote(executable.path))")
        case .secondary, .work:
            let name = profile == .secondary ? ".claude-secondary" : ".claude-work"
            let directory = home.appendingPathComponent(name, isDirectory: true)
            lines.append(
                "exec env CLAUDE_CONFIG_DIR=\(shellQuote(directory.path)) \(shellQuote(executable.path))"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Resolve the same executable the monitoring code uses.
    public static func resolveExecutable() -> URL? {
        ClaudeExecutableResolver.resolve()
    }

    /// A working directory that exists; missing user input falls back to home.
    public static func resolvedWorkingDirectory(
        configured: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return home }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return home
    }
}

// MARK: - Battery-conscious cadence

public enum PowerPolicy {
    /// Multiply the base refresh interval while on battery or in Low Power
    /// Mode. This only slows scheduled background refreshes; manual refresh,
    /// the Claude probe gate and the passive status-line ingestion are
    /// untouched. No polling is introduced.
    public static func effectiveInterval(
        base: TimeInterval,
        batteryConscious: Bool,
        onBattery: Bool,
        lowPowerMode: Bool
    ) -> TimeInterval {
        guard base > 0 else { return 0 }
        guard batteryConscious, onBattery || lowPowerMode else { return base }
        return min(1800, max(300, base * 3))
    }
}
