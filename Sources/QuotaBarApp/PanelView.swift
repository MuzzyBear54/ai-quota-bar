import AppKit
import QuotaCore
import SwiftUI

/// The popover: a small table with one row per account, the 5-hour window and
/// the week in fixed columns, so that accounts compare at a glance.
struct PanelView: View {
    @ObservedObject var viewModel: QuotaViewModel
    /// The panel grows with its content up to this height, then it scrolls.
    var maximumHeight: CGFloat = 760
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader()
            ViewThatFits(in: .vertical) {
                AccountList(viewModel: viewModel)
                ScrollView { AccountList(viewModel: viewModel) }
            }
            PanelFooter(viewModel: viewModel, onClose: onClose)
        }
        .frame(width: DS.width)
        .frame(maxHeight: maximumHeight)
    }
}

struct PanelHeader: View {
    var body: some View {
        HStack(spacing: DS.columnGap) {
            Text("Quota left").frame(maxWidth: .infinity, alignment: .leading)
            Text("5 hours").frame(width: DS.cell, alignment: .leading)
            Text("Week").frame(width: DS.cell, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, DS.inset + DS.rowInset)
        .padding(.top, 13)
        .padding(.bottom, 5)
        .accessibilityHidden(true)
    }
}

struct AccountList: View {
    @ObservedObject var viewModel: QuotaViewModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(viewModel.accounts) { AccountView(account: $0, viewModel: viewModel) }
            if viewModel.accounts.isEmpty { empty }
        }
        .padding(.horizontal, DS.inset)
        .padding(.bottom, 4)
    }

    @ViewBuilder private var empty: some View {
        if viewModel.settings.prefs.providers.enabled.isEmpty {
            VStack(spacing: 8) {
                Text("No accounts are switched on").foregroundStyle(.secondary)
                Button("Choose accounts…") { SettingsWindowController.shared.show(viewModel: viewModel, pane: .accounts) }
                    .controlSize(.small)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 32)
        }
    }
}

struct PanelFooter: View {
    @ObservedObject var viewModel: QuotaViewModel
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Text(status)
                .font(DS.small)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Spacer()
            ZStack {
                if viewModel.isRefreshing {
                    ProgressView().controlSize(.small).frame(width: 26, height: 24)
                } else {
                    IconButton(symbol: "arrow.clockwise", label: "Read all accounts again (⌘R)") {
                        Task { await viewModel.refresh(manual: true) }
                    }
                }
            }
            IconButton(
                symbol: viewModel.isPinned ? "pin.fill" : "pin",
                label: viewModel.isPinned ? "Let the panel close by itself" : "Keep the panel open",
                isOn: viewModel.isPinned
            ) { viewModel.isPinned.toggle() }
            menu
        }
        .padding(.leading, DS.inset + DS.rowInset)
        .padding(.trailing, DS.inset)
        .padding(.vertical, 7)
        .background(alignment: .top) { Divider().padding(.horizontal, DS.inset + DS.rowInset) }
        .background { shortcuts }
    }

    private var status: String {
        if viewModel.isRefreshing { return "Reading…" }
        guard let last = viewModel.lastRefresh else { return "No current reading" }
        return "Updated \(QuotaFormat.age(since: last, now: viewModel.now))"
    }

    private var menu: some View {
        Menu {
            Button("Settings…") { SettingsWindowController.shared.show(viewModel: viewModel) }
            Divider()
            Section("Open in Terminal") {
                ForEach(ClaudeLaunchProfile.allCases, id: \.self) { profile in
                    Button(viewModel.settings.displayName(for: profile.providerID)) {
                        ClaudeLauncher.launchOrExplain(profile, settings: viewModel.settings)
                    }
                }
            }
            Section("OpenCode") {
                Button("Usage summary…") { UsageSummaryWindow.shared.show() }
                Button("Open Observatory") { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8000")!) }
            }
            Divider()
            Button("Quit AI Quota Bar") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .frame(width: 26, height: 24)
        .help("More")
        .accessibilityLabel("More")
    }

    /// Keyboard shortcuts of the panel, without visible buttons.
    private var shortcuts: some View {
        ZStack {
            Button("") { Task { await viewModel.refresh(manual: true) } }.keyboardShortcut("r")
            Button("") { SettingsWindowController.shared.show(viewModel: viewModel) }.keyboardShortcut(",")
            Button("", action: onClose).keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
