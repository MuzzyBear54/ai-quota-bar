import AppKit
import QuotaCore
import SwiftUI

/// One pane of the Settings window. Every value is stored in `Settings`.
struct SettingsPaneView: View {
    let pane: SettingsPane
    @ObservedObject var viewModel: QuotaViewModel
    @ObservedObject var settings: Settings

    init(pane: SettingsPane, viewModel: QuotaViewModel) {
        self.pane = pane
        self.viewModel = viewModel
        self.settings = viewModel.settings
    }

    var body: some View {
        Group {
            switch pane {
            case .general: general
            case .accounts: accounts
            case .panel: panel
            case .menuBar: menuBar
            case .alerts: alerts
            case .billing: billing
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width, height: pane.height)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppPreferences, T>) -> Binding<T> {
        Binding(
            get: { settings.prefs[keyPath: keyPath] },
            set: { value in settings.mutatePreferences { $0[keyPath: keyPath] = value } }
        )
    }

    /// A switch for the membership of `element` in a stored set.
    private func membership<T: Hashable>(_ element: T, in keyPath: WritableKeyPath<AppPreferences, Set<T>>) -> Binding<Bool> {
        Binding(
            get: { settings.prefs[keyPath: keyPath].contains(element) },
            set: { isMember in
                settings.mutatePreferences {
                    if isMember { $0[keyPath: keyPath].insert(element) } else { $0[keyPath: keyPath].remove(element) }
                }
            }
        )
    }

    private func name(_ id: ProviderID) -> String { settings.displayName(for: id) }

    // MARK: - General

    private var general: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: launchAtLogin)
                    .disabled(!LaunchAtLogin.isInstalled)
                LabeledContent("Shortcut") { ShortcutRecorderView(settings: settings) }
            }
            Section {
                Picker("Check for new readings", selection: $settings.autoRefreshSeconds) {
                    ForEach(Settings.autoRefreshOptions, id: \.seconds) { option in
                        Text(option.seconds == 0 ? "Only by hand" : "Every \(Self.minutes(option.seconds / 60))").tag(option.seconds)
                    }
                }
                Picker("Ask Claude Code", selection: $settings.claudeProbeMinutes) {
                    ForEach(Settings.claudeProbeOptions, id: \.minutes) { option in
                        Text("Every \(Self.minutes(option.minutes))").tag(option.minutes)
                    }
                }
                Toggle("Check less often on battery", isOn: binding(\.batteryConscious))
            } header: {
                Text("Readings")
            } footer: {
                Text("Opening the panel reads Claude again when its numbers are older than three minutes. After every reset the app reads by itself. No reading uses any quota.")
            }
            Section {
                Picker("Terminal", selection: binding(\.terminal)) {
                    ForEach(TerminalChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                LabeledContent("Start in") {
                    HStack {
                        Text(settings.prefs.launchWorkingDirectory.isEmpty
                            ? "Home folder" : (settings.prefs.launchWorkingDirectory as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        if !settings.prefs.launchWorkingDirectory.isEmpty {
                            Button { settings.mutatePreferences { $0.launchWorkingDirectory = "" } } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Use the home folder")
                        }
                        Button("Choose…", action: chooseWorkingDirectory)
                    }
                }
            } header: {
                Text("Open Claude in Terminal")
            } footer: {
                Text("Opens a new window with the account you choose. It sends no message and leaves running sessions alone.")
            }
        }
    }

    private static func minutes(_ count: Int) -> String { count == 1 ? "minute" : "\(count) minutes" }

    private var launchAtLogin: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { enabled in
                guard LaunchAtLogin.isInstalled else { return }
                _ = LaunchAtLogin.setEnabled(enabled)
                settings.launchAtLogin = LaunchAtLogin.isEnabled()
            }
        )
    }

    private func chooseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.mutatePreferences { $0.launchWorkingDirectory = url.path }
        }
    }

    // MARK: - Accounts

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(settings.prefs.providers.sanitizedOrder, id: \.self) { id in
                    AccountSettingsRow(settings: settings, id: id)
                }
                .onMove { offsets, destination in
                    settings.mutatePreferences { $0.providers.move(fromOffsets: offsets, toOffset: destination) }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Text("Drag to reorder. An account that is off is not read.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Restore Defaults") {
                    settings.mutatePreferences { $0.providers.resetOrder(); $0.providers.resetNames() }
                }
                .help("Restores the names and the order")
            }
        }
        .padding(20)
    }

    // MARK: - Panel

    private var panel: some View {
        Form {
            Section("Design") {
                HStack(spacing: 12) {
                    ForEach(PanelDesign.allCases, id: \.self) { design in
                        DesignChoice(design: design, isChosen: settings.prefs.display.design == design) {
                            settings.mutatePreferences { $0.display.design = design }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                Toggle("Show “at this pace” warnings", isOn: binding(\.display.warnsAboutPace))
            } footer: {
                Text("They say when a window will run out before its reset, judged by your recent use.")
            }
            Section {
                Toggle("Mark even use on the bars", isOn: binding(\.display.marksEvenUse))
            } footer: {
                Text("The small line on a bar is what would be left now if you spread the quota evenly until the reset. A bar that ends before the line is being used up too fast.")
            }
        }
    }

    // MARK: - Menu bar

    private var menuBar: some View {
        Form {
            Section {
                Picker("Show", selection: binding(\.menuBarMode)) {
                    Text("Meter").tag(MenuBarMode.minimal)
                    Divider()
                    ForEach(MenuBarMode.allCases.filter { $0 != .minimal }, id: \.self) { Text($0.label).tag($0) }
                }
                LabeledContent("Now") { MenuBarPreview(viewModel: viewModel) }
            } footer: {
                Text(settings.prefs.menuBarMode == .minimal
                    ? "One bar per account: what is left of its tightest window. A bar turns amber or red when it runs low."
                    : "Accounts that run low are marked with !, !! or ✕.")
            }
            Section("Accounts in the menu bar") {
                ForEach(settings.prefs.providers.enabledInOrder, id: \.self) { id in
                    Toggle(name(id), isOn: membership(id, in: \.providers.menuBarVisible))
                }
            }
            Section("Running low") {
                threshold("Amber below", \.thresholds.low, 0.05...0.50)
                threshold("Red below", \.thresholds.critical, 0.01...0.20)
            }
        }
        .onChange(of: settings.prefs.thresholds.low) { _, low in
            if settings.prefs.thresholds.critical > low {
                settings.mutatePreferences { $0.thresholds.critical = low }
            }
        }
    }

    private func threshold(
        _ title: String,
        _ keyPath: WritableKeyPath<AppPreferences, Double>,
        _ range: ClosedRange<Double>
    ) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: binding(keyPath), in: range).frame(width: 190)
                Text(QuotaFormat.percentRemaining(settings.prefs[keyPath: keyPath]))
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
            }
        }
    }

    // MARK: - Alerts

    private var alerts: some View {
        let isOn = settings.prefs.notifications.enabled
        return Form {
            Section {
                Toggle("Send notifications", isOn: Binding(
                    get: { settings.prefs.notifications.enabled },
                    set: { enabled in
                        settings.mutatePreferences { $0.notifications.enabled = enabled }
                        if enabled { Task { _ = await NotificationService.shared.requestAuthorization() } }
                    }
                ))
                LabeledContent("macOS permission") {
                    HStack {
                        Text(NotificationService.shared.authorizationLabel)
                        Button("Send a Test") { Task { await NotificationService.shared.sendTestNotification() } }
                            .disabled(!isOn)
                    }
                }
                if let error = NotificationService.shared.lastDeliveryError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("When") {
                ForEach(NotificationRule.allCases, id: \.self) { rule in
                    Toggle(rule.label, isOn: membership(rule, in: \.notifications.rules))
                }
                Stepper(value: binding(\.notifications.failureThreshold), in: 1...20) {
                    LabeledContent("Failed readings before an alert", value: "\(settings.prefs.notifications.failureThreshold)")
                }
                Stepper(value: binding(\.notifications.billingLeadDays), in: 0...30) {
                    LabeledContent("Days before a charge", value: "\(settings.prefs.notifications.billingLeadDays)")
                }
            }
            .disabled(!isOn)
            Section {
                ForEach(settings.prefs.providers.enabledInOrder, id: \.self) { id in
                    DisclosureGroup {
                        ForEach(NotificationRule.allCases, id: \.self) { rule in
                            Toggle(rule.label, isOn: overrideBinding(id, rule))
                        }
                        Button("Same as the Others") {
                            settings.mutatePreferences { $0.notifications.clearOverride(for: id) }
                        }
                    } label: {
                        Toggle(name(id), isOn: membership(id, in: \.notifications.providers))
                    }
                }
            } header: {
                Text("For")
            } footer: {
                HStack {
                    Text("Open an account to give it its own choices.")
                    Spacer()
                    Button("Forget Sent Alerts") { settings.mutatePreferences { $0.alertStore = AlertStore() } }
                        .controlSize(.small)
                        .help("Alerts that were sent once can be sent again")
                }
            }
            .disabled(!isOn)
        }
        .onAppear { NotificationService.shared.refreshAuthorization() }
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

    // MARK: - Billing

    private var billing: some View {
        Form {
            Section {} footer: {
                Text("Your own notes, for the reminder and the details in the panel. The app reads no bills.")
            }
            ForEach(BillingPreferences.supportedProviders, id: \.self) { id in
                Section(name(id)) { BillingEditor(settings: settings, id: id) }
            }
        }
    }
}

// MARK: - Account row

private struct AccountSettingsRow: View {
    @ObservedObject var settings: Settings
    let id: ProviderID

    private var isOn: Bool { settings.prefs.providers.isEnabled(id) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            ProviderMarkView(provider: id).opacity(isOn ? 1 : 0.4)
            TextField(id.displayName, text: nameBinding)
                .textFieldStyle(.plain)
                .foregroundStyle(isOn ? .primary : .secondary)
            Toggle("Read \(settings.displayName(for: id))", isOn: Binding(
                get: { isOn },
                set: { enabled in settings.mutatePreferences { $0.providers.setEnabled(enabled, for: id) } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button("Move Up") { move(-1) }
            Button("Move Down") { move(1) }
            Divider()
            Button("Restore Name") { settings.mutatePreferences { $0.providers.resetName(for: id) } }
        }
        .accessibilityAction(named: "Move up") { move(-1) }
        .accessibilityAction(named: "Move down") { move(1) }
    }

    private func move(_ delta: Int) {
        var order = settings.prefs.providers.sanitizedOrder
        guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return }
        order.swapAt(index, index + delta)
        settings.mutatePreferences { $0.providers.order = order }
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
}

// MARK: - Design choice

/// A small drawing of one design, like the appearance choice of macOS.
private struct DesignChoice: View {
    let design: PanelDesign
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 7) {
                sketch
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .frame(height: 84)
                    .background(DS.tile)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isChosen ? Color.accentColor : .primary.opacity(0.12), lineWidth: isChosen ? 2.5 : 1)
                    }
                Text(design.label).fontWeight(isChosen ? .semibold : .regular)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(design.label)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// Invented levels, one pair per account.
    private static let levels: [(five: Double, week: Double, low: Bool)] = [
        (0.9, 0.6, false), (0.3, 0.8, true), (0.7, 0.9, false), (0.5, 0.7, false), (0.8, 0.4, false),
    ]

    @ViewBuilder private var sketch: some View {
        switch design {
        case .compact:
            VStack(spacing: 7.5) {
                ForEach(0..<5, id: \.self) { index in
                    let level = Self.levels[index]
                    HStack(spacing: 5) {
                        name(width: 24, height: 3)
                        Spacer(minLength: 0)
                        bar(level.five, width: 17, height: 2.5, color: level.low ? DS.low : DS.ink)
                        bar(level.week, width: 17, height: 2.5, color: DS.ink)
                    }
                }
            }
        case .table:
            VStack(spacing: 11) {
                ForEach(0..<3, id: \.self) { index in
                    let level = Self.levels[index]
                    HStack(spacing: 6) {
                        name(width: 22, height: 4)
                        Spacer(minLength: 0)
                        cell(level.five, color: level.low ? DS.low : DS.ink)
                        cell(level.week, color: DS.ink)
                    }
                }
            }
        case .rings:
            VStack(spacing: 8) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(0..<2, id: \.self) { column in
                            let level = Self.levels[row * 2 + column]
                            HStack(spacing: 3) {
                                ring(level.five, color: level.low ? DS.lowArea : DS.goodArea)
                                ring(level.week, color: DS.goodArea)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        case .large:
            VStack(alignment: .leading, spacing: 5) {
                ForEach(0..<2, id: \.self) { index in
                    let level = Self.levels[index]
                    name(width: 30, height: 4)
                    HStack(spacing: 5) {
                        tile(level.five, color: level.low ? DS.lowArea : DS.goodArea)
                        tile(level.week, color: DS.goodArea)
                    }
                }
            }
        }
    }

    private func name(width: CGFloat, height: CGFloat) -> some View {
        Capsule().fill(.primary.opacity(0.35)).frame(width: width, height: height)
    }

    private func bar(_ left: Double, width: CGFloat, height: CGFloat, color: Color) -> some View {
        Capsule().fill(DS.track)
            .overlay(alignment: .leading) { Capsule().fill(color).frame(width: width * left) }
            .frame(width: width, height: height)
    }

    private func cell(_ left: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule().fill(.primary.opacity(0.6)).frame(width: 10, height: 4)
            bar(left, width: 20, height: 3, color: color)
        }
    }

    private func ring(_ left: Double, color: Color) -> some View {
        Circle().stroke(DS.track, lineWidth: 3)
            .overlay {
                Circle().trim(from: 0, to: left).stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
    }

    private func tile(_ left: Double, color: Color) -> some View {
        GeometryReader { proxy in
            color.opacity(0.13)
            color.opacity(0.5).frame(width: proxy.size.width * left)
        }
        .frame(height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

// MARK: - Menu bar preview

private struct MenuBarPreview: View {
    @ObservedObject var viewModel: QuotaViewModel

    var body: some View {
        let prefs = viewModel.settings.prefs
        if prefs.menuBarMode == .minimal {
            Image(nsImage: MenuBarIcon.meter(MenuBarMeter.levels(
                snapshots: viewModel.snapshots, preferences: prefs.providers,
                thresholds: prefs.thresholds, now: viewModel.now
            )))
        } else {
            Text(MenuBarComposer.plainTitle(
                MenuBarComposer.segments(
                    mode: prefs.menuBarMode, snapshots: viewModel.snapshots, preferences: prefs.providers,
                    thresholds: prefs.thresholds, now: viewModel.now
                ),
                mode: prefs.menuBarMode
            ))
            .monospacedDigit().lineLimit(1).truncationMode(.tail)
        }
    }
}

// MARK: - Billing editor

private struct BillingEditor: View {
    @ObservedObject var settings: Settings
    let id: ProviderID

    private var info: BillingInfo { settings.prefs.billing.info(for: id) }

    var body: some View {
        Toggle("Keep track", isOn: enabledBinding)
        if info.enabled {
            Picker("Paid", selection: cycleBinding) {
                ForEach(BillingCycle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            LabeledContent("Amount") {
                HStack {
                    TextField("Amount", value: amountBinding, format: .number.precision(.fractionLength(2)))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                    Picker("Currency", selection: currencyBinding) {
                        ForEach(["USD", "EUR", "GBP", "ILS"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            DatePicker("Next or last charge", selection: anchorBinding, displayedComponents: .date)
        }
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
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Button(recording ? "Type a shortcut…" : settings.prefs.shortcut.isValid ? settings.prefs.shortcut.display : "None") {
                    recording ? stop() : start()
                }
                .help("Click, then press the keys. Escape cancels.")
                Menu("Shortcut options", systemImage: "ellipsis.circle") {
                    Button("Use \(ShortcutSetting.defaultValue.display)") { set(.defaultValue) }
                    Button("No Shortcut") {
                        stop()
                        settings.mutatePreferences { $0.shortcut.enabled = false }
                        _ = GlobalHotKey.shared.apply(settings.prefs.shortcut)
                    }
                }
                .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
        }
        .onDisappear { stop() }
    }

    private func set(_ shortcut: ShortcutSetting) {
        stop()
        settings.mutatePreferences { $0.shortcut = shortcut }
        _ = GlobalHotKey.shared.apply(shortcut)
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
