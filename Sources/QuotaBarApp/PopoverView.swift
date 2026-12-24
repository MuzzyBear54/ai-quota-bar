import AppKit
import SwiftUI
import QuotaCore

/// The popover root. 392 pt wide; the ScrollView only scrolls when cards plus
/// details exceed the available height.
struct PopoverView: View {
    @ObservedObject var viewModel: QuotaViewModel
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            PopoverHeader(viewModel: viewModel, onClose: onClose)
            Divider()
            ScrollView {
                PopoverBody(viewModel: viewModel)
            }
            Divider()
            PopoverFooter(viewModel: viewModel, settings: viewModel.settings)
        }
        .frame(width: 392)
    }
}

/// Scrollable body: enabled providers in the user's order.
struct PopoverBody: View {
    @ObservedObject var viewModel: QuotaViewModel

    var body: some View {
        VStack(spacing: 6) {
            if viewModel.orderedSnapshots.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text("No providers enabled")
                        .font(.system(size: 12, weight: .medium))
                    Button("Open Settings…") {
                        SettingsWindowController.shared.show(viewModel: viewModel)
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ProviderCardStack(viewModel: viewModel)
            }

            if let next = viewModel.nextReset {
                HStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 9))
                    Text("Next reset: \(resetName(next.provider)) · \(next.windowLabel) · \(QuotaFormat.resetCountdown(to: next.resetsAt, now: viewModel.now))")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func resetName(_ id: ProviderID) -> String {
        if id == .antigravityGemini || id == .antigravityClaude {
            let custom = viewModel.settings.prefs.providers.customNames[.antigravityGemini]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return custom.isEmpty ? "Google AI Pro" : custom
        }
        return viewModel.settings.prefs.providers.displayName(for: id)
    }
}

/// Header: title, pin, refresh all.
struct PopoverHeader: View {
    @ObservedObject var viewModel: QuotaViewModel
    var onClose: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text("AI Quota Bar")
                .font(.system(size: 13, weight: .semibold))
            Spacer()

            Button {
                SettingsWindowController.shared.show(viewModel: viewModel)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Settings")
            .accessibilityLabel("Settings")

            Button {
                viewModel.isPinned.toggle()
            } label: {
                Image(systemName: viewModel.isPinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(viewModel.isPinned ? "Unpin popover" : "Pin popover open")
            .accessibilityLabel(viewModel.isPinned ? "Unpin popover" : "Pin popover")

            if viewModel.isPinned, let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close popover")
                .accessibilityLabel("Close popover")
            }

            Button {
                Task { await viewModel.refresh(manual: true) }
            } label: {
                if viewModel.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .help("Refresh all enabled providers")
            .disabled(viewModel.isRefreshing)
            .accessibilityLabel("Refresh all")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(height: 34)
    }
}

/// Footer: freshness, cadence, settings and Observatory.
struct PopoverFooter: View {
    @ObservedObject var viewModel: QuotaViewModel
    @ObservedObject var settings: Settings
    @State private var launchToggleFailed = false

    var body: some View {
        HStack(spacing: 10) {
            Text(updatedText)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()

            Menu {
                ForEach(Settings.autoRefreshOptions, id: \.seconds) { option in
                    Button {
                        settings.autoRefreshSeconds = option.seconds
                    } label: {
                        if option.seconds == settings.autoRefreshSeconds {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Image(systemName: "timer")
            }
            .menuStyle(.borderlessButton)
            .help("Auto-refresh interval")
            .accessibilityLabel("Auto-refresh interval")

            Menu {
                Toggle(isOn: launchBinding) { Text("Launch at Login") }
                    .disabled(!LaunchAtLogin.isInstalled)

                Divider()

                Button("Settings…") {
                    SettingsWindowController.shared.show(viewModel: viewModel)
                }

                Button("Usage summary…") {
                    UsageSummaryWindow.shared.show()
                }
                .help("Show the local Observatory usage summary")

                Button("Open Observatory") {
                    NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8000")!)
                }

                Divider()

                Button("Launch Claude 1") { launch(.primary) }
                Button("Launch Claude 2") { launch(.secondary) }
                Button("Launch Claude Work") { launch(.work) }

                Divider()

                Menu("Claude probe") {
                    ForEach(Settings.claudeProbeOptions, id: \.minutes) { option in
                        Button {
                            settings.claudeProbeMinutes = option.minutes
                        } label: {
                            if option.minutes == settings.claudeProbeMinutes {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }

                Divider()

                Button("Quit") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(height: 28)
        .overlay(alignment: .bottomLeading) {
            if launchToggleFailed {
                Text("Couldn't update Launch at Login")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .offset(y: 2)
            }
        }
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { enabled in
                guard LaunchAtLogin.isInstalled else { return }
                _ = LaunchAtLogin.setEnabled(enabled)
                let actual = LaunchAtLogin.isEnabled()
                settings.launchAtLogin = actual
                launchToggleFailed = (actual != enabled)
            }
        )
    }

    private var updatedText: String {
        guard let last = viewModel.lastRefresh else { return "Updated —" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return "Updated \(formatter.string(from: last))"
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
