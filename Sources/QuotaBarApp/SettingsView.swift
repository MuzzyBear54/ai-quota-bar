import AppKit
import QuotaCore
import SwiftUI
import UniformTypeIdentifiers

/// Native settings window. All values persist through `Settings.prefs`; adding
/// an option never requires a recompile of the monitoring providers.
struct SettingsView: View {
    @ObservedObject var viewModel: QuotaViewModel
    @ObservedObject var settings: Settings

    init(viewModel: QuotaViewModel) {
        self.viewModel = viewModel
        self.settings = viewModel.settings
    }

    var body: some View {
        TabView(selection: tabBinding) {
            general.tabItem { Label("General", systemImage: "gearshape") }.tag(0)
            providers.tabItem { Label("Providers", systemImage: "square.grid.2x2") }.tag(1)
            menuBar.tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }.tag(2)
            notifications.tabItem { Label("Notifications", systemImage: "bell") }.tag(3)
            billing.tabItem { Label("Billing", systemImage: "creditcard") }.tag(4)
            claude.tabItem { Label("Claude", systemImage: "sparkle") }.tag(5)
        }
        .padding(12)
        .frame(minWidth: 640, minHeight: 600)
    }

    private var tabBinding: Binding<Int> {
        Binding(
            get: { settings.prefs.settingsTab },
            set: { value in settings.mutatePreferences { $0.settingsTab = value } }
        )
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppPreferences, T>) -> Binding<T> {
        Binding(
            get: { settings.prefs[keyPath: keyPath] },
            set: { value in settings.mutatePreferences { $0[keyPath: keyPath] = value } }
        )
    }

    // MARK: - General

    private var general: some View {
        Form {
            Section("Refresh") {
                Picker("Auto-refresh", selection: $settings.autoRefreshSeconds) {
                    ForEach(Settings.autoRefreshOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                }
                Picker("Claude probe cadence", selection: $settings.claudeProbeMinutes) {
                    ForEach(Settings.claudeProbeOptions, id: \.minutes) { option in
                        Text(option.label).tag(option.minutes)
                    }
                }
                Toggle("Battery-conscious background refresh", isOn: binding(\.batteryConscious))
                LabeledContent("Effective interval", value: viewModel.refreshIntervalLabel)
                Text("On battery or in Low Power Mode, scheduled refresh is slowed up to 30 minutes. Manual refresh and the passive Claude status line keep working.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Display") {
                Toggle("Compact cards", isOn: binding(\.display.compact))
                Button("Expand all cards") {
                    settings.mutatePreferences { $0.display.collapsed.removeAll() }
                }
                Button("Restore default provider names") {
                    settings.mutatePreferences { $0.providers.resetNames() }
                }
            }

            Section("Launch at Login") {
                Toggle("Launch at Login", isOn: launchAtLoginBinding)
                    .disabled(!LaunchAtLogin.isInstalled)
                if !LaunchAtLogin.isInstalled {
                    Text("Install the app to ~/Applications to enable launch at login.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Global Shortcut") {
                ShortcutRecorderView(settings: settings)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Providers

    private var providers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Drag to reorder, or use the arrows. Disabling a provider stops its probes but keeps its settings and history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Default order") {
                    settings.mutatePreferences { $0.providers.resetOrder() }
                }
            }

            List {
                ForEach(settings.prefs.providers.sanitizedOrder, id: \.self) { id in
                    ProviderSettingsRow(settings: settings, id: id)
                        .listRowSeparator(.visible)
                }
                .onMove { offsets, destination in
                    settings.mutatePreferences {
                        $0.providers.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 360)

            Text("Identifiers, caches and account attribution never change when you rename, reorder or disable a provider.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
    }

    // MARK: - Menu bar

    private var menuBar: some View {
        Form {
            Section("Display") {
                Picker("Menu bar style", selection: binding(\.menuBarMode)) {
                    ForEach(MenuBarMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                LabeledContent("Preview") {
                    Text(menuBarPreview)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Section("Visible providers") {
                ForEach(settings.prefs.providers.sanitizedOrder, id: \.self) { id in
                    Toggle(isOn: menuBarVisibilityBinding(id)) {
                        HStack {
                            Text(settings.prefs.providers.displayName(for: id))
                            if !settings.prefs.providers.isEnabled(id) {
                                Text("monitoring disabled")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!settings.prefs.providers.isEnabled(id))
                }
            }

            Section("Low-quota warnings") {
                ThresholdSlider(
                    title: "Low at",
                    value: binding(\.thresholds.low),
                    range: 0.05...0.50
                )
                ThresholdSlider(
                    title: "Critical at",
                    value: binding(\.thresholds.critical),
                    range: 0.01...0.20
                )
                Text("Warnings use a number, a symbol (! or ✕) and text; colour is never the only cue. Stale or unavailable readings never count as exhausted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.prefs.thresholds.low) { _, newValue in
            if settings.prefs.thresholds.critical > newValue {
                settings.mutatePreferences { $0.thresholds.critical = newValue }
            }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { enabled in
                guard LaunchAtLogin.isInstalled else { return }
                _ = LaunchAtLogin.setEnabled(enabled)
                settings.launchAtLogin = LaunchAtLogin.isEnabled()
            }
        )
    }

    private var menuBarPreview: String {
        let segments = MenuBarComposer.segments(
            mode: settings.prefs.menuBarMode,
            snapshots: viewModel.snapshots,
            preferences: settings.prefs.providers,
            thresholds: settings.prefs.thresholds,
            now: Date()
        )
        return MenuBarComposer.plainTitle(segments, mode: settings.prefs.menuBarMode)
    }

    private func menuBarVisibilityBinding(_ id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { settings.prefs.providers.menuBarVisible.contains(id) },
            set: { visible in
                settings.mutatePreferences {
                    if visible { $0.providers.menuBarVisible.insert(id) }
                    else { $0.providers.menuBarVisible.remove(id) }
                }
            }
        )
    }

    // MARK: - Notifications

    private var notifications: some View {
        Form {
            Section("Permission") {
                LabeledContent("Status", value: NotificationService.shared.authorizationLabel)
                HStack {
                    Button("Request permission") {
                        Task { _ = await NotificationService.shared.requestAuthorization() }
                    }
                    Button("Send test notification") {
                        Task { await NotificationService.shared.sendTestNotification() }
                    }
                }
                if let error = NotificationService.shared.lastDeliveryError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Events") {
                Toggle("Enable notifications", isOn: Binding(
                    get: { settings.prefs.notifications.enabled },
                    set: { enabled in
                        settings.mutatePreferences { $0.notifications.enabled = enabled }
                        if enabled {
                            Task { _ = await NotificationService.shared.requestAuthorization() }
                        }
                    }
                ))
                ForEach(NotificationRule.allCases, id: \.self) { rule in
                    Toggle(rule.label, isOn: ruleBinding(rule))
                        .disabled(!settings.prefs.notifications.enabled)
                }
            }

            Section("Accounts") {
                Text("Quota, failure and billing notifications apply to the selected accounts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(settings.prefs.providers.sanitizedOrder, id: \.self) { id in
                    Toggle(settings.prefs.providers.displayName(for: id), isOn: notificationProviderBinding(id))
                        .disabled(!settings.prefs.notifications.enabled)
                }
            }

            Section("Per-account overrides") {
                Text("Each account uses the global rules unless you customize it here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(settings.prefs.providers.sanitizedOrder, id: \.self) { id in
                    DisclosureGroup(settings.prefs.providers.displayName(for: id)) {
                        ForEach(NotificationRule.allCases, id: \.self) { rule in
                            Toggle(rule.label, isOn: overrideBinding(id, rule))
                        }
                        Button("Use global rules for \(settings.prefs.providers.displayName(for: id))") {
                            settings.mutatePreferences { $0.notifications.clearOverride(for: id) }
                        }
                        .font(.caption)
                    }
                    .disabled(!settings.prefs.notifications.providers.contains(id))
                }
            }

            Section("Thresholds") {
                Stepper(
                    "Failure after \(settings.prefs.notifications.failureThreshold) consecutive failures",
                    value: Binding(
                        get: { settings.prefs.notifications.failureThreshold },
                        set: { value in settings.mutatePreferences { $0.notifications.failureThreshold = max(1, value) } }
                    ),
                    in: 1...20
                )
                Button("Reset notification history") {
                    settings.mutatePreferences { $0.alertStore = AlertStore() }
                }
                Stepper(
                    "Billing reminder \(settings.prefs.notifications.billingLeadDays) days before",
                    value: Binding(
                        get: { settings.prefs.notifications.billingLeadDays },
                        set: { value in settings.mutatePreferences { $0.notifications.billingLeadDays = max(0, min(30, value)) } }
                    ),
                    in: 0...30
                )
            }
        }
        .formStyle(.grouped)
        .onAppear { NotificationService.shared.refreshAuthorization() }
    }

    private func ruleBinding(_ rule: NotificationRule) -> Binding<Bool> {
        Binding(
            get: { settings.prefs.notifications.rules.contains(rule) },
            set: { enabled in
                settings.mutatePreferences {
                    if enabled { $0.notifications.rules.insert(rule) }
                    else { $0.notifications.rules.remove(rule) }
                }
            }
        )
    }

    private func overrideBinding(_ id: ProviderID, _ rule: NotificationRule) -> Binding<Bool> {
        Binding(
            get: { settings.prefs.notifications.rules(for: id).contains(rule) },
            set: { enabled in
                settings.mutatePreferences { prefs in
                    var rules = prefs.notifications.rules(for: id)
                    if enabled { rules.insert(rule) } else { rules.remove(rule) }
                    prefs.notifications.setRules(rules, for: id)
                }
            }
        )
    }

    private func notificationProviderBinding(_ id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { settings.prefs.notifications.providers.contains(id) },
            set: { enabled in
                settings.mutatePreferences {
                    if enabled { $0.notifications.providers.insert(id) }
                    else { $0.notifications.providers.remove(id) }
                }
            }
        )
    }

    // MARK: - Billing

    private var billing: some View {
        Form {
            Section {
                Text("Billing information is entered manually and shown as an estimate. It never reads receipts, e-mail or billing APIs, and it never changes quota data.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(BillingPreferences.supportedProviders, id: \.self) { id in
                Section(settings.prefs.providers.displayName(for: id)) {
                    BillingEditor(settings: settings, id: id)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Claude

    private var claude: some View {
        Form {
            Section("Quick launch") {
                Picker("Terminal", selection: binding(\.terminal)) {
                    ForEach(TerminalChoice.allCases, id: \.self) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                HStack {
                    TextField("Default working directory", text: binding(\.launchWorkingDirectory))
                        .textFieldStyle(.roundedBorder)
                    Button("Choose…") { chooseWorkingDirectory() }
                }
                HStack {
                    Button("Launch Claude 1") { launch(.primary) }
                    Button("Launch Claude 2") { launch(.secondary) }
                    Button("Launch Claude Work") { launch(.work) }
                    Spacer()
                }
                Text("Launches a new terminal window using the selected profile explicitly. It never submits a prompt, switches accounts or stops an existing session. Aliases are not required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Profiles") {
                ForEach(ClaudeLaunchProfile.allCases, id: \.self) { profile in
                    LabeledContent(profile.title, value: "\(profile.displayDirectory) · \(profile.alias)")
                }
                Text("Each account is monitored independently with its own login, cache and status line. Only Claude 1 may fall back to the OpenCode controller telemetry. Claude Work is an organization's Enterprise seat; its card shows the seat and whether usage beyond the plan limit could be billed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.mutatePreferences { $0.launchWorkingDirectory = url.path }
        }
    }

    private func launch(_ profile: ClaudeLaunchProfile) {
        if let error = ClaudeLauncher.launch(profile: profile, settings: settings) {
            let alert = NSAlert()
            alert.messageText = "Could not launch \(profile.title)"
            alert.informativeText = error
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

// MARK: - Provider row

private struct ProviderSettingsRow: View {
    @ObservedObject var settings: Settings
    let id: ProviderID

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .help("Drag to reorder")
            Toggle("", isOn: enabledBinding)
                .labelsHidden()
                .help("Monitor this provider")
            ProviderMarkView(provider: id)
            VStack(alignment: .leading, spacing: 2) {
                TextField(id.displayName, text: nameBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Text(id.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .help("Move up")
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless)
                .help("Move down")
            Toggle("Menu bar", isOn: menuBarBinding)
                .toggleStyle(.checkbox)
                .disabled(!settings.prefs.providers.isEnabled(id))
            Button {
                settings.mutatePreferences { $0.providers.resetName(for: id) }
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.borderless)
            .help("Restore default name")
        }
        .padding(.vertical, 3)
    }

    private func move(_ delta: Int) {
        var order = settings.prefs.providers.sanitizedOrder
        guard let index = order.firstIndex(of: id) else { return }
        let target = index + delta
        guard order.indices.contains(target) else { return }
        order.swapAt(index, target)
        settings.mutatePreferences { $0.providers.order = order }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.prefs.providers.isEnabled(id) },
            set: { enabled in
                settings.mutatePreferences { $0.providers.setEnabled(enabled, for: id) }
            }
        )
    }

    private var nameBinding: Binding<String> {
        Binding(
            get: { settings.prefs.providers.customNames[id] ?? "" },
            set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                settings.mutatePreferences {
                    if trimmed.isEmpty { $0.providers.customNames.removeValue(forKey: id) }
                    else { $0.providers.customNames[id] = String(trimmed.prefix(48)) }
                }
            }
        )
    }

    private var menuBarBinding: Binding<Bool> {
        Binding(
            get: { settings.prefs.providers.menuBarVisible.contains(id) },
            set: { visible in
                settings.mutatePreferences {
                    if visible { $0.providers.menuBarVisible.insert(id) }
                    else { $0.providers.menuBarVisible.remove(id) }
                }
            }
        )
    }
}

// MARK: - Small controls

private struct ThresholdSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value * 100).rounded()))% remaining")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: 0.01)
        }
    }
}

private struct BillingEditor: View {
    @ObservedObject var settings: Settings
    let id: ProviderID

    private var info: BillingInfo { settings.prefs.billing.info(for: id) }

    var body: some View {
        Toggle("Show billing information", isOn: enabledBinding)
        Picker("Cycle", selection: cycleBinding) {
            ForEach(BillingCycle.allCases, id: \.self) { cycle in
                Text(cycle.label).tag(cycle)
            }
        }
        .disabled(!info.enabled)
        HStack {
            Text("Amount")
            Spacer()
            TextField("Amount", value: amountBinding, format: .number.precision(.fractionLength(2)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)
            Picker("Currency", selection: currencyBinding) {
                ForEach(["USD", "EUR", "GBP", "ILS"], id: \.self) { code in
                    Text(code).tag(code)
                }
            }
            .labelsHidden()
            .frame(width: 90)
        }
        .disabled(!info.enabled)
        DatePicker(
            "Next (or last) charge",
            selection: anchorBinding,
            displayedComponents: .date
        )
        .disabled(!info.enabled)
        Text(info.enabled
            ? "Renewals preserve this billing day. The date and amount are estimates, not a provider bill."
            : "No billing information is shown for this provider.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func move(_ delta: Int) {
        var order = settings.prefs.providers.sanitizedOrder
        guard let index = order.firstIndex(of: id) else { return }
        let target = index + delta
        guard order.indices.contains(target) else { return }
        order.swapAt(index, target)
        settings.mutatePreferences { $0.providers.order = order }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { info.enabled },
            set: { value in
                settings.mutatePreferences { prefs in
                    var updated = prefs.billing.info(for: id)
                    updated.enabled = value
                    if updated.anchor == nil { updated.anchor = Date() }
                    prefs.billing.set(updated, for: id)
                }
            }
        )
    }

    private var cycleBinding: Binding<BillingCycle> {
        Binding(
            get: { info.cycle },
            set: { value in
                settings.mutatePreferences { prefs in
                    var updated = prefs.billing.info(for: id)
                    updated.cycle = value
                    prefs.billing.set(updated, for: id)
                }
            }
        )
    }

    private var amountBinding: Binding<Double> {
        Binding(
            get: { NSDecimalNumber(decimal: info.amount).doubleValue },
            set: { value in
                settings.mutatePreferences { prefs in
                    var updated = prefs.billing.info(for: id)
                    updated.amount = Decimal(max(0, value))
                    prefs.billing.set(updated, for: id)
                }
            }
        )
    }

    private var currencyBinding: Binding<String> {
        Binding(
            get: { info.normalizedCurrency },
            set: { value in
                settings.mutatePreferences { prefs in
                    var updated = prefs.billing.info(for: id)
                    updated.currencyCode = value
                    prefs.billing.set(updated, for: id)
                }
            }
        )
    }

    private var anchorBinding: Binding<Date> {
        Binding(
            get: { info.anchor ?? Date() },
            set: { value in
                settings.mutatePreferences { prefs in
                    var updated = prefs.billing.info(for: id)
                    updated.anchor = value
                    prefs.billing.set(updated, for: id)
                }
            }
        )
    }
}

// MARK: - Shortcut recorder

private struct ShortcutRecorderView: View {
    @ObservedObject var settings: Settings
    @State private var recording = false
    @State private var monitor: Any?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(settings.prefs.shortcut.isValid
                    ? settings.prefs.shortcut.display
                    : "Disabled")
                    .font(.system(.body, design: .monospaced))
                Spacer()
                Button(recording ? "Press keys…" : "Record shortcut") {
                    recording ? stop() : start()
                }
                Button("Disable") {
                    stop()
                    settings.mutatePreferences { $0.shortcut.enabled = false }
                    _ = GlobalHotKey.shared.apply(settings.prefs.shortcut)
                }
                Button("Default") {
                    stop()
                    settings.mutatePreferences { $0.shortcut = .defaultValue }
                    _ = GlobalHotKey.shared.apply(settings.prefs.shortcut)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            } else if GlobalHotKey.shared.isRegistered {
                Text("Active while AI Quota Bar is running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if recording {
                Text("Press a modifier + key. Escape cancels.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("The default ⌃⌥⌘Q works while another app is active and needs no Accessibility permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
        recording = true
        error = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape
                stop()
                return nil
            }
            guard let shortcut = ShortcutTranslator.setting(from: event) else {
                error = "Use at least one modifier (⌃, ⌥, ⇧ or ⌘)."
                return nil
            }
            stop()
            let previous = settings.prefs.shortcut
            settings.mutatePreferences { $0.shortcut = shortcut }
            if !GlobalHotKey.shared.apply(shortcut) {
                error = GlobalHotKey.shared.lastError ?? "That shortcut could not be registered."
                // Restore the previously working shortcut instead of leaving
                // the app with no registered hot key.
                settings.mutatePreferences { $0.shortcut = previous }
                _ = GlobalHotKey.shared.apply(previous)
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
