import AppKit
import SwiftUI

/// The raw value is stored, so a new pane takes a new number whatever its place.
enum SettingsPane: Int, CaseIterable {
    case general = 0, accounts = 1, panel = 5, menuBar = 2, alerts = 3, billing = 4

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .general: return "General"
        case .accounts: return "Accounts"
        case .panel: return "Panel"
        case .menuBar: return "Menu Bar"
        case .alerts: return "Alerts"
        case .billing: return "Billing"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .accounts: return "person.2"
        case .panel: return "macwindow"
        case .menuBar: return "menubar.rectangle"
        case .alerts: return "bell.badge"
        case .billing: return "creditcard"
        }
    }

    var height: CGFloat {
        switch self {
        case .general: return 510
        case .accounts: return 410
        case .panel: return 385
        case .menuBar: return 570
        case .alerts: return 620
        case .billing: return 540
        }
    }

    static let width: CGFloat = 540
}

/// The one Settings window: a toolbar with panes, as in other Mac apps. The
/// accessory app can show it without becoming a Dock app.
@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private var tabs: SettingsTabController?

    private override init() { super.init() }

    func show(viewModel: QuotaViewModel, pane: SettingsPane? = nil) {
        viewModel.syncLaunchAtLogin()
        // Read first: the new window selects its first pane, which is stored.
        let target = pane ?? SettingsPane(rawValue: viewModel.settings.prefs.settingsTab) ?? .general
        if window == nil {
            let tabs = SettingsTabController(viewModel: viewModel)
            let created = NSWindow(contentViewController: tabs)
            created.styleMask = [.titled, .closable]
            created.toolbarStyle = .preference
            created.isReleasedWhenClosed = false
            // Restores the position only: the panes have their own sizes.
            let name = "AIQuotaBarSettingsWindow"
            let isRestored = created.setFrameUsingName(name)
            let isVisible = NSScreen.screens.contains { $0.visibleFrame.intersects(created.frame.insetBy(dx: 40, dy: 40)) }
            if !isRestored || !isVisible { created.center() }
            created.setFrameAutosaveName(name)
            window = created
            self.tabs = tabs
        }
        tabs?.selectedTabViewItemIndex = target.index
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class SettingsTabController: NSTabViewController {
    private let viewModel: QuotaViewModel

    init(viewModel: QuotaViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        for pane in SettingsPane.allCases {
            let host = NSHostingController(rootView: SettingsPaneView(pane: pane, viewModel: viewModel))
            host.sizingOptions = .preferredContentSize
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            addTabViewItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var selectedPane: SettingsPane? {
        SettingsPane.allCases.indices.contains(selectedTabViewItemIndex)
            ? SettingsPane.allCases[selectedTabViewItemIndex] : nil
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        view.window?.title = item?.label ?? ""
        if let pane = selectedPane, viewModel.settings.prefs.settingsTab != pane.rawValue {
            viewModel.settings.mutatePreferences { $0.settingsTab = pane.rawValue }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        view.window?.title = selectedPane?.title ?? ""
    }
}
