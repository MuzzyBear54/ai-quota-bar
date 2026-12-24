import Combine
import Foundation
import IOKit.ps
import QuotaCore

/// App preferences persisted in a dedicated suite. Used only on the main actor.
/// Observable so UI (popover, settings, menu bar) reacts to changes.
@MainActor
final class Settings: ObservableObject {
    static let suiteName = "io.github.muzzybear54.aiquotabar"
    static let main = Settings()

    /// Auto-refresh interval options (seconds). `0` means off.
    static let autoRefreshOptions: [(label: String, seconds: Int)] = [
        ("Off", 0),
        ("1m", 60),
        ("5m", 300),
        ("15m", 900),
        ("30m", 1800),
    ]

    /// Claude live-probe cadence options (minutes). Default 15.
    static let claudeProbeOptions: [(label: String, minutes: Int)] = [
        ("5m", 5),
        ("10m", 10),
        ("15m", 15),
        ("30m", 30),
    ]

    let defaults: UserDefaults
    private let persistsPreferences: Bool

    /// Auto-refresh interval in seconds. Default 300; 0 = off.
    @Published var autoRefreshSeconds: Int {
        didSet { defaults.set(autoRefreshSeconds, forKey: Keys.autoRefreshSeconds) }
    }

    /// Whether the app should launch at login.
    @Published var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    /// Claude live-probe cadence in minutes. Default 15; allowed 5/10/15/30.
    @Published var claudeProbeMinutes: Int {
        didSet { defaults.set(claudeProbeMinutes, forKey: Keys.claudeProbeMinutes) }
    }

    /// v1.4 provider organization, display, menu bar, notifications, billing,
    /// shortcut, power and quick-launch preferences.
    @Published var prefs: AppPreferences {
        didSet { persistPreferences() }
    }

    init(
        defaults: UserDefaults? = nil,
        initialPreferences: AppPreferences? = nil,
        persist: Bool = true
    ) {
        if let defaults {
            self.defaults = defaults
        } else {
            self.defaults = UserDefaults(suiteName: Self.suiteName) ?? .standard
        }
        self.persistsPreferences = persist
        self.autoRefreshSeconds = self.defaults.object(forKey: Keys.autoRefreshSeconds) as? Int ?? 300
        self.launchAtLogin = self.defaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        let storedProbe = self.defaults.object(forKey: Keys.claudeProbeMinutes) as? Int ?? 15
        self.claudeProbeMinutes = Self.claudeProbeOptions.contains(where: { $0.minutes == storedProbe })
            ? storedProbe : 15
        self.prefs = initialPreferences ?? Self.loadPreferences(from: self.defaults)
    }

    // MARK: - Preference helpers

    func mutatePreferences(_ body: (inout AppPreferences) -> Void) {
        var copy = prefs
        body(&copy)
        prefs = copy
    }

    func displayName(for id: ProviderID) -> String {
        prefs.providers.displayName(for: id)
    }

    func isEnabled(_ id: ProviderID) -> Bool {
        prefs.providers.isEnabled(id)
    }

    func billingInfo(for id: ProviderID) -> BillingInfo {
        prefs.billing.info(for: id)
    }

    /// Effective refresh interval after battery-conscious adjustment.
    var effectiveRefreshInterval: TimeInterval {
        let base = TimeInterval(autoRefreshSeconds)
        guard autoRefreshSeconds > 0 else { return 0 }
        let power = PowerState.current
        return PowerPolicy.effectiveInterval(
            base: base,
            batteryConscious: prefs.batteryConscious,
            onBattery: power.onBattery,
            lowPowerMode: power.lowPowerMode
        )
    }

    private func persistPreferences() {
        guard persistsPreferences else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(prefs) else { return }
        defaults.set(data, forKey: Keys.appPreferences)
    }

    private static func loadPreferences(from defaults: UserDefaults) -> AppPreferences {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = defaults.data(forKey: Keys.appPreferences),
              let decoded = try? decoder.decode(AppPreferences.self, from: data) else {
            return AppPreferences()
        }
        return decoded
    }

    private enum Keys {
        static let autoRefreshSeconds = "autoRefreshSeconds"
        static let launchAtLogin = "launchAtLogin"
        static let claudeProbeMinutes = "claudeProbeMinutes"
        static let appPreferences = "appPreferencesV14"
    }
}

// MARK: - Power state

struct PowerStateSnapshot: Sendable, Equatable {
    let onBattery: Bool
    let lowPowerMode: Bool
}

enum PowerState {
    /// Reads power state on demand; no continuous polling. Battery detection
    /// uses the current power-source snapshot, not a timer.
    static var current: PowerStateSnapshot {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return PowerStateSnapshot(onBattery: isOnBattery(), lowPowerMode: lowPower)
    }

    private static func isOnBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return false
        }
        guard let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            if let state = description[kIOPSPowerSourceStateKey] as? String,
               state == kIOPSBatteryPowerValue {
                return true
            }
        }
        return false
    }
}
