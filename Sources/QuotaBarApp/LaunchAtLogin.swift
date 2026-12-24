import Foundation

/// Manages the optional LaunchAgent that starts the app at login.
///
/// The only filesystem side effect is writing/removing the plist at
/// `~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist`. If the app is not
/// installed at `~/Applications/AIQuotaBar.app`, the toggle reports unavailable
/// and never crashes.
///
/// `isEnabled()` reflects the *actual* state: both the plist must exist and the
/// agent must be loaded (`launchctl print` exit 0). `setEnabled` only reports
/// success when the resulting state really matches the request.
enum LaunchAtLogin {
    static let label = "io.github.muzzybear54.aiquotabar"
    static let appName = "AIQuotaBar.app"

    static var installedAppPath: String {
        NSString(string: "~/Applications").expandingTildeInPath + "/\(appName)"
    }

    /// Whether the app is present at the installed location.
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: installedAppPath)
    }

    static var plistURL: URL {
        let dir = NSString(string: "~/Library/LaunchAgents").expandingTildeInPath
        return URL(fileURLWithPath: dir)
            .appendingPathComponent(label)
            .appendingPathExtension("plist")
    }

    private static var domain: String {
        "gui/\(getuid())"
    }

    /// `launchctl print`/`bootout` take a single service target
    /// (`gui/<uid>/<label>`), unlike `bootstrap`, which takes the domain plus a
    /// plist path.
    private static var serviceTarget: String {
        "\(domain)/\(label)"
    }

    /// True only when the plist exists **and** the agent is loaded.
    static func isEnabled() -> Bool {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return false }
        return launchCtlStatus() == 0
    }

    /// Enable or disable launch-at-login.
    /// - Returns false when the app is not installed, the operation failed, or
    ///   the resulting state does not match the request. Never throws.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        guard isInstalled else { return false }
        return enabled ? enable() : disable()
    }

    // MARK: - Implementation

    private static func enable() -> Bool {
        guard let data = plistData() else { return false }
        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: plistURL, options: .atomic)
        } catch {
            return false
        }

        if runLaunchCtl(["bootstrap", domain, plistURL.path]) != 0 {
            // "Already loaded" is success: the requested state is enabled.
            if launchCtlStatus() == 0 { return true }
            // A real bootstrap failure → roll back the plist and report it.
            try? FileManager.default.removeItem(at: plistURL)
            return false
        }
        return isEnabled()
    }

    private static func disable() -> Bool {
        _ = runLaunchCtl(["bootout", serviceTarget])
        try? FileManager.default.removeItem(at: plistURL)
        // Report the actual state: plist gone and service no longer loaded.
        return !FileManager.default.fileExists(atPath: plistURL.path) && launchCtlStatus() != 0
    }

    private static func plistData() -> Data? {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [installedAppPath + "/Contents/MacOS/AIQuotaBar"],
            "RunAtLoad": true,
        ]
        return try? PropertyListSerialization.data(
            fromPropertyList: dict,
            format: .xml,
            options: 0
        )
    }

    private static func launchCtlStatus() -> Int32 {
        runLaunchCtl(["print", serviceTarget])
    }

    /// Returns the launchctl exit status (-1 if it could not be launched).
    private static func runLaunchCtl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
