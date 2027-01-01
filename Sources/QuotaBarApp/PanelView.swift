import AppKit
import QuotaCore
import SwiftUI

/// The popover: every account with its 5-hour window and its week, in the
/// design the owner chose.
struct PanelView: View {
    @ObservedObject var viewModel: QuotaViewModel
    /// Observed by itself, so that a choice in Settings shows at once.
    @ObservedObject private var settings: Settings
    /// The panel grows with its content up to this height, then it scrolls.
    let maximumHeight: CGFloat
    let onClose: () -> Void

    init(viewModel: QuotaViewModel, maximumHeight: CGFloat = 760, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.settings = viewModel.settings
        self.maximumHeight = maximumHeight
        self.onClose = onClose
    }

    var body: some View {
        let style = PanelStyle(settings.prefs)
        VStack(spacing: 0) {
            PanelHeader()
            ViewThatFits(in: .vertical) {
                AccountList(viewModel: viewModel)
                ScrollView { AccountList(viewModel: viewModel) }
            }
            PanelFooter(viewModel: viewModel, settings: settings, onClose: onClose)
        }
        .frame(width: style.design.width)
        .frame(maxHeight: maximumHeight)
        .environment(\.panelStyle, style)
    }
}

struct PanelHeader: View {
    @Environment(\.panelStyle) private var style

    var body: some View {
        HStack(spacing: style.design.columnGap) {
            switch style.design {
            case .compact, .table:
                Text("Quota left").frame(maxWidth: .infinity, alignment: .leading)
                Text("5 hours").frame(width: style.design.cell, alignment: .leading)
                Text("Week").frame(width: style.design.cell, alignment: .leading)
            case .rings:
                Text("Quota left").frame(maxWidth: .infinity, alignment: .leading)
            case .large:
                Text("5-hour quota left").padding(.leading, 12).frame(width: style.design.cell, alignment: .leading)
                Text("Weekly quota left").padding(.leading, 12).frame(width: style.design.cell, alignment: .leading)
            }
        }
        .font(.system(size: style.design == .large ? 12 : 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, DS.inset + DS.rowInset)
        .padding(.top, 13)
        .padding(.bottom, style.design == .rings ? 8 : 5)
        .accessibilityHidden(true)
    }
}

struct AccountList: View {
    @ObservedObject var viewModel: QuotaViewModel
    @Environment(\.panelStyle) private var style

    var body: some View {
        VStack(spacing: style.design == .rings ? 8 : style.design == .compact ? 0 : 2) {
            if style.design == .rings {
                ForEach(pairs, id: \.first?.id) { pair($0) }
            } else {
                ForEach(viewModel.accounts) { AccountView(account: $0, viewModel: viewModel) }
            }
            if viewModel.accounts.isEmpty { empty }
        }
        .padding(.horizontal, DS.inset)
        .padding(.bottom, style.design == .rings ? 10 : 4)
    }

    // MARK: Two accounts beside each other

    private var pairs: [[PanelAccount]] {
        let all = viewModel.accounts
        return stride(from: 0, to: all.count, by: 2).map { Array(all[$0..<min($0 + 2, all.count)]) }
    }

    @ViewBuilder private func pair(_ accounts: [PanelAccount]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(accounts) { AccountView(account: $0, viewModel: viewModel).frame(maxWidth: .infinity) }
        }
        .environment(\.isWideTile, accounts.count == 1)
        .fixedSize(horizontal: false, vertical: true)
        if let open = accounts.first(where: { $0.id == viewModel.expanded }) {
            VStack(alignment: .leading, spacing: 8) {
                // Two accounts are above it, so it says whose details these are.
                Text(open.title).font(DS.title).lineLimit(1)
                AccountDetails(account: open, viewModel: viewModel)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.hover))
            .transition(.opacity)
        }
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
    @ObservedObject var settings: Settings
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
            Menu("Design") {
                Picker("Design", selection: $settings.prefs.display.design) {
                    ForEach(PanelDesign.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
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
