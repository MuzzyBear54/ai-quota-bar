import AppKit
import Darwin
import Foundation
import QuotaCore

/// Command-line entry point for AIQuotaBar.
///
/// CLI flags are handled *before* any UI is created:
/// - `--probe` prints the refresh result as ISO-8601 JSON and exits.
/// - `--render-preview <path> [--appearance light|dark] [--fixture live|stale|unavailable]`
///   renders the popover to a PNG at 2x and exits.
/// - `--render-usage-summary <path> [--appearance light|dark]` renders the
///   usage-summary window to a PNG and exits.
/// - `--render-ag-details <path> [--appearance light|dark]` renders the
///   expanded Google AI Pro details panel to a PNG and exits.
/// - Otherwise the normal menu-bar app is launched.
@main
enum AppMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())

        if let index = args.firstIndex(of: "--open-launch"), index + 1 < args.count {
            runOpenLaunch(args[index + 1])
        } else if let index = args.firstIndex(of: "--write-launch-script"), index + 1 < args.count {
            runWriteLaunchScript(args[index + 1])
        } else if args.contains("--lifecycle-test") {
            runLifecycleTest()
        } else if args.contains("--dump-menubar") {
            runDumpMenuBar(includeDisabled: args.contains("--include-disabled"))
        } else if args.contains("--probe") {
            runProbe()
        } else if let index = args.firstIndex(of: "--render-preview"), index + 1 < args.count {
            let path = args[index + 1]
            let appearance = value(after: "--appearance", in: args) ?? "light"
            let fixture = value(after: "--fixture", in: args) ?? "live"
            runRenderPreview(
                to: path,
                appearance: appearance,
                fixture: fixture,
                includeDisabled: args.contains("--include-disabled"),
                compact: args.contains("--compact"),
                longNames: args.contains("--long-names"),
                collapsedAll: args.contains("--collapsed-all")
            )
        } else if let index = args.firstIndex(of: "--render-settings"), index + 1 < args.count {
            runRenderSettings(
                to: args[index + 1],
                appearance: value(after: "--appearance", in: args) ?? "light",
                tab: Int(value(after: "--settings-tab", in: args) ?? "0") ?? 0
            )
        } else if let index = args.firstIndex(of: "--render-usage-summary"), index + 1 < args.count {
            runRenderUsageSummary(
                to: args[index + 1],
                appearance: value(after: "--appearance", in: args) ?? "light"
            )
        } else if let index = args.firstIndex(of: "--render-ag-details"), index + 1 < args.count {
            runRenderAntigravityDetails(
                to: args[index + 1],
                appearance: value(after: "--appearance", in: args) ?? "light"
            )
        } else {
            runApp()
        }
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    // MARK: - --open-launch

    /// Exercise the exact quick-launch path, including opening the configured
    /// terminal. Used with AIQUOTA_CLAUDE_PATH=/usr/bin/true in verification so
    /// no Claude session or inference is started.
    private static func runOpenLaunch(_ raw: String) -> Never {
        guard let profile = ClaudeLaunchProfile(rawValue: raw) else {
            fputs("unknown profile: \(raw)\n", stderr)
            exit(2)
        }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.finishLaunching()
            let suite = UserDefaults(suiteName: "io.github.muzzybear54.aiquotabar.launchtest.\(UUID().uuidString)") ?? .standard
            let settings = Settings(defaults: suite, initialPreferences: AppPreferences(), persist: false)
            if let error = ClaudeLauncher.launch(profile: profile, settings: settings) {
                fputs("launch failed: \(error)\n", stderr)
                exit(1)
            }
            print("launch opened for \(profile.rawValue)")
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
            exit(0)
        }
        exit(0)
    }

    // MARK: - --write-launch-script

    /// Write the exact launcher script the app uses, without opening a
    /// terminal. Used by verification to check quoting and profile environment.
    private static func runWriteLaunchScript(_ raw: String) -> Never {
        guard let profile = ClaudeLaunchProfile(rawValue: raw) else {
            fputs("unknown profile: \(raw)\n", stderr)
            exit(2)
        }
        guard let executable = ClaudeLaunchCommand.resolveExecutable() else {
            fputs("no claude executable\n", stderr)
            exit(2)
        }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIQuotaBar/launchers", isDirectory: true)
        let file = directory.appendingPathComponent("verify-\(profile.rawValue).command")
        let script = ClaudeLaunchCommand.script(
            profile: profile,
            executable: executable,
            workingDirectory: ClaudeLaunchCommand.resolvedWorkingDirectory(configured: "")
        )
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            print(file.path)
            print(script)
            exit(0)
        } catch {
            fputs("write failed: \(error)\n", stderr)
            exit(1)
        }
    }

    // MARK: - --lifecycle-test

    /// Simulated sleep/wake and duplicate-timer check. Uses an injectable
    /// provider and temp paths; no provider CLI is launched.
    private static func runLifecycleTest() -> Never {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        final class LifecycleProvider: QuotaProvider, @unchecked Sendable {
            let id: ProviderID = .claudePro
            let counter = Counter()
            func snapshot(now: Date) async -> ProviderSnapshot {
                counter.increment()
                return ProviderSnapshot(
                    id: id,
                    health: .ok,
                    windows: [
                        QuotaWindow(
                            id: "w",
                            label: "Weekly",
                            kind: .weekly,
                            remainingFraction: 0.5,
                            resetsAt: now.addingTimeInterval(3600),
                            observedAt: now,
                            availability: .measured
                        ),
                    ],
                    observedAt: now,
                    provenance: .live
                )
            }
        }

        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.finishLaunching()

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("AIQuotaBarLifecycle-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let paths = QuotaPaths(
                availabilityState: directory.appendingPathComponent("state.json"),
                budget: directory.appendingPathComponent("budget.json"),
                policy: directory.appendingPathComponent("policy.json"),
                antigravityState: directory.appendingPathComponent("ag.json"),
                codexSessions: directory.appendingPathComponent("sessions"),
                claudeLiveCache: directory.appendingPathComponent("claude.json"),
                claudeProbeWorkspace: directory.appendingPathComponent("probe")
            )
            let provider = LifecycleProvider()
            let aggregator = QuotaAggregator(paths: paths, providers: [provider])
            let suiteName = "io.github.muzzybear54.aiquotabar.lifecycle.\(UUID().uuidString)"
            let suite = UserDefaults(suiteName: suiteName) ?? .standard
            var prefs = AppPreferences()
            prefs.providers.enabled = [.claudePro]
            let settings = Settings(defaults: suite, initialPreferences: prefs, persist: false)
            settings.autoRefreshSeconds = 0
            let viewModel = QuotaViewModel(aggregator: aggregator, settings: settings)
            let center = NSWorkspace.shared.notificationCenter

            // 1. Duplicate wake notifications within the debounce window.
            for _ in 0..<5 { center.post(name: NSWorkspace.didWakeNotification, object: nil) }
            RunLoop.current.run(until: Date().addingTimeInterval(2.2))
            let afterWakes = provider.counter.count

            // 2. Sleep then a single wake.
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            RunLoop.current.run(until: Date().addingTimeInterval(2.2))
            let afterSecondWake = provider.counter.count

            // 3. Two one-second timer ticks should produce about two
            //    refreshes, never a storm of duplicate timers.
            settings.autoRefreshSeconds = 1
            RunLoop.current.run(until: Date().addingTimeInterval(2.6))
            let afterTimer = provider.counter.count

            let debounceOK = afterWakes == 1
            let sleepWakeOK = afterSecondWake == 2
            let timerOK = afterTimer >= 3 && afterTimer <= 5
            print("lifecycle: wakes=\(afterWakes) secondWake=\(afterSecondWake) withTimer=\(afterTimer)")
            print(debounceOK ? "PASS wake debounce" : "FAIL wake debounce")
            print(sleepWakeOK ? "PASS sleep/wake" : "FAIL sleep/wake")
            print(timerOK ? "PASS single timer" : "FAIL single timer")
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            exit(debounceOK && sleepWakeOK && timerOK ? 0 : 1)
        }
        exit(0)
    }

    // MARK: - --dump-menubar

    private static func runDumpMenuBar(includeDisabled: Bool) -> Never {
        let now = Date()
        let snapshots = PreviewFixture.snapshots(variant: .live, now: now)
        var preferences = AppPreferences()
        if includeDisabled {
            preferences.providers.enabled = Set(ProviderID.allCases)
        }
        for mode in MenuBarMode.allCases {
            let segments = MenuBarComposer.segments(
                mode: mode,
                snapshots: snapshots,
                preferences: preferences.providers,
                thresholds: preferences.thresholds,
                now: now
            )
            print("\(mode.rawValue): \(MenuBarComposer.plainTitle(segments, mode: mode))")
        }
        exit(0)
    }

    // MARK: - --probe

    private static func runProbe() -> Never {
        final class Box {
            var code: Int32 = 2
        }

        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)

        Task {
            let aggregator = QuotaAggregator(paths: .live)
            let result = await aggregator.refresh(now: Date())
            do {
                let json = try encodeProbe(result)
                print(json)
                if result.snapshots.contains(where: { $0.hasMeasuredQuota }) {
                    box.code = 0
                }
            } catch {
                fputs("probe encoding failed: \(error)\n", stderr)
                box.code = 1
            }
            semaphore.signal()
        }

        semaphore.wait()
        exit(box.code)
    }

    private static func encodeProbe(_ result: RefreshResult) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(result)
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - --render-preview

    private static func runRenderPreview(
        to path: String,
        appearance: String,
        fixture: String,
        includeDisabled: Bool = false,
        compact: Bool = false,
        longNames: Bool = false,
        collapsedAll: Bool = false
    ) -> Never {
        var exitCode: Int32 = 0

        // SwiftUI/AppKit rendering must run on the main actor; the CLI entry
        // always executes on the main thread.
        MainActor.assumeIsolated {
            let variant = PreviewFixture.Variant(rawValue: fixture) ?? .live
            let now = Date()
            let snapshots = PreviewFixture.snapshots(variant: variant, now: now)
            let previewAppearance: PreviewAppearance = (appearance == "dark") ? .dark : .light
            var preferences = AppPreferences()
            if includeDisabled {
                preferences.providers.enabled = Set(ProviderID.allCases)
                preferences.providers.menuBarVisible = Set(ProviderID.allCases)
            }
            preferences.display.compact = compact
            if longNames {
                preferences.providers.customNames = [
                    .claudePro: "Claude 1 — Personal Research",
                    .claudeProSecondary: "Claude 2 — Team Account",
                    .claudeWork: "Claude Work — organization seat",
                    .openAI: "OpenAI — ChatGPT Plus",
                    .antigravityGemini: "Google AI Pro — Antigravity",
                ]
            }
            if collapsedAll {
                preferences.display.collapsed = Set(ProviderID.allCases)
            }

            do {
                let data = try PreviewRenderer.render(
                    snapshots: snapshots,
                    now: now,
                    appearance: previewAppearance,
                    preferences: preferences
                )
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                print("wrote preview to \(path)")
            } catch {
                fputs("preview render failed: \(error)\n", stderr)
                exitCode = 1
            }
        }

        exit(exitCode)
    }

    // MARK: - --render-settings

    private static func runRenderSettings(to path: String, appearance: String, tab: Int) -> Never {
        var exitCode: Int32 = 0
        MainActor.assumeIsolated {
            let now = Date()
            let snapshots = PreviewFixture.snapshots(variant: .live, now: now)
            var preferences = AppPreferences()
            preferences.settingsTab = tab
            let viewModel = QuotaViewModel.preview(
                snapshots: snapshots,
                now: now,
                preferences: preferences
            )
            let previewAppearance: PreviewAppearance = appearance == "dark" ? .dark : .light
            do {
                let data = try PreviewRenderer.renderSettings(
                    viewModel: viewModel,
                    appearance: previewAppearance
                )
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                print("wrote settings preview to \(path)")
            } catch {
                fputs("settings preview failed: \(error)\n", stderr)
                exitCode = 1
            }
        }
        exit(exitCode)
    }

    // MARK: - --render-usage-summary

    private static func runRenderUsageSummary(to path: String, appearance: String) -> Never {
        var exitCode: Int32 = 0
        MainActor.assumeIsolated {
            let status = ObservatoryStatus.available(ObservatorySummary(
                rangeLabel: "Last 7 days",
                recordedCostUSD: Decimal(string: "37.20"),
                estimatedCostUSD: Decimal(string: "154.03"),
                modelCalls: 14_168,
                promptTokens: 2_648_062_135,
                cacheReadTokens: 2_541_118_177,
                cacheEfficiency: 0.9598,
                fetchedAt: Date()
            ))
            let previewAppearance: PreviewAppearance = appearance == "dark" ? .dark : .light
            do {
                let data = try PreviewRenderer.renderUsageSummary(
                    status: status,
                    appearance: previewAppearance
                )
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                print("wrote usage summary to \(path)")
            } catch {
                fputs("usage summary render failed: \(error)\n", stderr)
                exitCode = 1
            }
        }
        exit(exitCode)
    }

    // MARK: - --render-ag-details

    private static func runRenderAntigravityDetails(to path: String, appearance: String) -> Never {
        var exitCode: Int32 = 0
        MainActor.assumeIsolated {
            let previewAppearance: PreviewAppearance = appearance == "dark" ? .dark : .light
            do {
                let data = try PreviewRenderer.renderGoogleAIDetails(
                    appearance: previewAppearance
                )
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                print("wrote antigravity details to \(path)")
            } catch {
                fputs("antigravity details render failed: \(error)\n", stderr)
                exitCode = 1
            }
        }
        exit(exitCode)
    }

    // MARK: - Normal app

    private static func runApp() -> Never {
        MainActor.assumeIsolated {
            // Atomic single-instance guard: an exclusive flock on an instance
            // lock file. Only one process can hold it. If we cannot acquire it,
            // another copy is running → exit cleanly before creating any UI.
            guard tryAcquireInstanceLock() else {
                exit(0)
            }
            // Secondary guard: LaunchServices listing (covers instances that do
            // not share our data directory / lock file).
            if hasExistingInstance() {
                exit(0)
            }

            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
        exit(0)
    }

    /// True when another running process shares our bundle identifier.
    @MainActor
    private static func hasExistingInstance() -> Bool {
        let myPID = ProcessInfo.processInfo.processIdentifier
        for candidate in NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID) {
            if candidate.processIdentifier != myPID {
                return true
            }
        }
        return false
    }

    private static let bundleID = "io.github.muzzybear54.aiquotabar"

    // MARK: - Instance lock (flock)

    /// Holds the acquired fd for the process lifetime; never closed.
    @MainActor private static var instanceLockFD: Int32 = -1

    private static var instanceLockPath: String {
        NSString(string: "~/Library/Application Support/AIQuotaBar").expandingTildeInPath
            + "/instance.lock"
    }

    /// Attempt to take an exclusive advisory lock. Returns true only if the lock
    /// was acquired; the fd is retained so the lock lasts the whole process.
    @MainActor private static func tryAcquireInstanceLock() -> Bool {
        let dir = NSString(string: "~/Library/Application Support/AIQuotaBar").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let fd = open(instanceLockPath, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return true } // cannot open → do not block on the guard
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            instanceLockFD = fd
            return true
        }
        close(fd)
        return false
    }
}
