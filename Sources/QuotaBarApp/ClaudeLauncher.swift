import AppKit
import Foundation
import QuotaCore

/// Opens a new terminal window/tab running the selected Claude Code profile.
/// Only called from explicit user actions; never selects an account by quota.
@MainActor
enum ClaudeLauncher {
    static func launch(profile: ClaudeLaunchProfile, settings: Settings) -> String? {
        guard let executable = ClaudeLaunchCommand.resolveExecutable() else {
            return "Claude CLI was not found. Install it or set AIQUOTA_CLAUDE_PATH."
        }
        let workingDirectory = ClaudeLaunchCommand.resolvedWorkingDirectory(
            configured: settings.prefs.launchWorkingDirectory
        )
        let script = ClaudeLaunchCommand.script(
            profile: profile,
            executable: executable,
            workingDirectory: workingDirectory
        )

        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIQuotaBar/launchers", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: support,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let file = support.appendingPathComponent("claude-\(profile.rawValue).command")
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            openTerminal(file: file, choice: settings.prefs.terminal)
            return nil
        } catch {
            return "Could not prepare the Claude launcher: \(error.localizedDescription)"
        }
    }

    /// Launches the profile and shows an alert when that is not possible.
    static func launchOrExplain(_ profile: ClaudeLaunchProfile, settings: Settings) {
        guard let problem = launch(profile: profile, settings: settings) else { return }
        let alert = NSAlert()
        alert.messageText = "Could not open \(settings.displayName(for: profile.providerID))"
        alert.informativeText = problem
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func openTerminal(file: URL, choice: TerminalChoice) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        if let bundleID = choice.bundleIdentifier,
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open(
                [file],
                withApplicationAt: app,
                configuration: configuration
            ) { _, error in
                if error != nil {
                    // Fall back to the system's .command handler.
                    NSWorkspace.shared.open(file)
                }
            }
        } else {
            NSWorkspace.shared.open(file)
        }
    }
}
