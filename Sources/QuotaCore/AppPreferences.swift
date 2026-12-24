import Foundation

// MARK: - Keyboard shortcut preference

public enum ShortcutModifier: String, Codable, CaseIterable, Sendable {
    case control
    case option
    case command
    case shift

    public var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .command: return "⌘"
        case .shift: return "⇧"
        }
    }
}

public struct ShortcutSetting: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var keyCode: UInt16
    public var keyLabel: String
    public var modifiers: Set<ShortcutModifier>

    public init(
        enabled: Bool = true,
        keyCode: UInt16 = 12, // kVK_ANSI_Q
        keyLabel: String = "Q",
        modifiers: Set<ShortcutModifier> = [.control, .option, .command]
    ) {
        self.enabled = enabled
        self.keyCode = keyCode
        self.keyLabel = keyLabel
        self.modifiers = modifiers
    }

    public static let defaultValue = ShortcutSetting()

    public var display: String {
        let order: [ShortcutModifier] = [.control, .option, .shift, .command]
        let prefix = order.filter { modifiers.contains($0) }.map(\.symbol).joined()
        return prefix + keyLabel.uppercased()
    }

    public var isValid: Bool { enabled && !modifiers.isEmpty && !keyLabel.isEmpty }
}

public enum TerminalChoice: String, Codable, CaseIterable, Sendable {
    case systemDefault
    case terminal
    case iterm
    case warp

    public var label: String {
        switch self {
        case .systemDefault: return "System default"
        case .terminal: return "Terminal"
        case .iterm: return "iTerm"
        case .warp: return "Warp"
        }
    }

    public var bundleIdentifier: String? {
        switch self {
        case .systemDefault: return nil
        case .terminal: return "com.apple.Terminal"
        case .iterm: return "com.googlecode.iterm2"
        case .warp: return "dev.warp.Warp-Stable"
        }
    }
}

// MARK: - Composite preferences

/// Everything v1.4 persists beyond the three legacy cadence preferences.
/// Stored as one JSON blob in the app's UserDefaults suite.
public struct AppPreferences: Codable, Equatable, Sendable {
    public var providers: ProviderPreferences
    public var display: DisplayPreferences
    public var menuBarMode: MenuBarMode
    public var thresholds: QuotaThresholds
    public var notifications: NotificationPreferences
    public var billing: BillingPreferences
    public var batteryConscious: Bool
    public var alertStore: AlertStore
    public var shortcut: ShortcutSetting
    public var terminal: TerminalChoice
    public var launchWorkingDirectory: String
    public var settingsTab: Int

    public init(
        providers: ProviderPreferences = ProviderPreferences(),
        display: DisplayPreferences = DisplayPreferences(),
        menuBarMode: MenuBarMode = .fiveHour,
        thresholds: QuotaThresholds = QuotaThresholds(),
        notifications: NotificationPreferences = NotificationPreferences(),
        billing: BillingPreferences = BillingPreferences(),
        batteryConscious: Bool = false,
        alertStore: AlertStore = AlertStore(),
        shortcut: ShortcutSetting = .defaultValue,
        terminal: TerminalChoice = .systemDefault,
        launchWorkingDirectory: String = "",
        settingsTab: Int = 0
    ) {
        self.providers = providers
        self.display = display
        self.menuBarMode = menuBarMode
        self.thresholds = thresholds
        self.notifications = notifications
        self.billing = billing
        self.batteryConscious = batteryConscious
        self.alertStore = alertStore
        self.shortcut = shortcut
        self.terminal = terminal
        self.launchWorkingDirectory = launchWorkingDirectory
        self.settingsTab = settingsTab
    }

    private enum CodingKeys: String, CodingKey {
        case providers, display, menuBarMode, thresholds, notifications, billing
        case batteryConscious, alertStore, shortcut, terminal, launchWorkingDirectory, settingsTab
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decodeIfPresent(ProviderPreferences.self, forKey: .providers)
            ?? ProviderPreferences()
        display = try c.decodeIfPresent(DisplayPreferences.self, forKey: .display)
            ?? DisplayPreferences()
        menuBarMode = try c.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode)
            ?? .fiveHour
        thresholds = try c.decodeIfPresent(QuotaThresholds.self, forKey: .thresholds)
            ?? QuotaThresholds()
        notifications = try c.decodeIfPresent(NotificationPreferences.self, forKey: .notifications)
            ?? NotificationPreferences()
        billing = try c.decodeIfPresent(BillingPreferences.self, forKey: .billing)
            ?? BillingPreferences()
        batteryConscious = try c.decodeIfPresent(Bool.self, forKey: .batteryConscious) ?? false
        alertStore = try c.decodeIfPresent(AlertStore.self, forKey: .alertStore) ?? AlertStore()
        shortcut = try c.decodeIfPresent(ShortcutSetting.self, forKey: .shortcut)
            ?? .defaultValue
        terminal = try c.decodeIfPresent(TerminalChoice.self, forKey: .terminal)
            ?? .systemDefault
        launchWorkingDirectory = try c.decodeIfPresent(String.self, forKey: .launchWorkingDirectory)
            ?? ""
        settingsTab = try c.decodeIfPresent(Int.self, forKey: .settingsTab) ?? 0
        // Providers added since this blob was saved (e.g. Claude Work in 1.5)
        // join the order after their default predecessor and the notification
        // set where the defaults include them. Existing choices are kept.
        let added = providers.adoptNewProviders()
        notifications.providers.formUnion(
            added.intersection(NotificationPreferences.defaultProviders)
        )
    }
}
