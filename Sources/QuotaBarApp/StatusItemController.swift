import AppKit
import Combine
import QuotaCore
import SwiftUI

/// Owns the `NSStatusItem`, the popover, the global shortcut and the context
/// menu. A click toggles the panel, a right-click opens the menu.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let viewModel: QuotaViewModel
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var panelHost: NSHostingController<PanelView>?
    private var outsideClickMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    private var menuRefreshTimer: Timer?
    private var appliedShortcut: ShortcutSetting?
    private var shownLevels: [MeterLevel] = []

    init(viewModel: QuotaViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        if let button = item.button {
            button.image = MenuBarIcon.placeholder()
            button.imagePosition = .imageLeading
            button.toolTip = "AI quotas"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: panel(maximumHeight: 760))
        // The popover follows the size of its content, also while it is open.
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        panelHost = host

        observeState()
        updateStatusItem()

        GlobalHotKey.shared.onPress = { [weak self] in
            self?.togglePopoverFromHotKey()
        }
        appliedShortcut = viewModel.settings.prefs.shortcut
        _ = GlobalHotKey.shared.apply(viewModel.settings.prefs.shortcut)

        // Countdown-style menu bar modes need to tick while the popover is
        // closed; this timer only redraws text, it never refreshes providers.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusItem() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        menuRefreshTimer = timer
    }

    // MARK: - State observation

    private func observeState() {
        viewModel.$snapshots
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)

        viewModel.$isPinned
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyPinBehavior() }
            .store(in: &cancellables)

        viewModel.settings.$prefs
            .receive(on: RunLoop.main)
            .sink { [weak self] prefs in
                guard let self else { return }
                self.updateStatusItem()
                if self.appliedShortcut != prefs.shortcut {
                    self.appliedShortcut = prefs.shortcut
                    _ = GlobalHotKey.shared.apply(prefs.shortcut)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Status item content

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let prefs = viewModel.settings.prefs
        let segments = MenuBarComposer.segments(
            mode: prefs.menuBarMode,
            snapshots: viewModel.snapshots,
            preferences: prefs.providers,
            thresholds: prefs.thresholds,
            now: Date()
        )

        if prefs.menuBarMode == .minimal || segments.isEmpty {
            let levels = MenuBarMeter.levels(
                snapshots: viewModel.snapshots,
                preferences: prefs.providers,
                thresholds: prefs.thresholds,
                now: Date()
            )
            button.attributedTitle = NSAttributedString(string: "")
            if viewModel.snapshots.isEmpty || levels.isEmpty {
                button.image = MenuBarIcon.placeholder()
            } else if levels != shownLevels || button.image == nil {
                button.image = MenuBarIcon.meter(levels)
            }
            shownLevels = levels
            // The panel's own list rests while the panel is closed.
            var shown = prefs.providers
            shown.enabled.formIntersection(shown.menuBarVisible)
            let summary = MenuBarMeter.summary(
                PanelModel.accounts(snapshots: viewModel.snapshots, preferences: shown, now: Date())
            )
            button.toolTip = summary.isEmpty ? "AI quotas" : summary
            return
        }

        let rendered = render(segments: segments, mode: prefs.menuBarMode, prefs: prefs)
        button.image = nil
        button.attributedTitle = rendered.string
        button.toolTip = rendered.tooltip
    }

    private func render(
        segments: [MenuBarSegment],
        mode: MenuBarMode,
        prefs: AppPreferences
    ) -> (string: NSAttributedString, tooltip: String) {
        let result = NSMutableAttributedString()
        var tooltipLines: [String] = []

        for (index, segment) in segments.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "  "))
            }
            if segment.showsIcon, let provider = segment.provider {
                if let icon = MenuBarIcon.mark(provider) {
                    let attachment = NSTextAttachment()
                    attachment.image = icon
                    attachment.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
                    result.append(NSAttributedString(attachment: attachment))
                }
            }
            var text = segment.text
            if mode == .icons, let provider = segment.provider {
                // Identical marks need a visible index: Claude accounts 1/2/H,
                // and the two Antigravity pools G/C.
                switch provider {
                case .claudePro: text = "1"
                case .claudeProSecondary: text = "2"
                case .claudeWork: text = "W"
                case .antigravityGemini: text = "G"
                case .antigravityClaude: text = "C"
                default: break
                }
            }
            let marker: String
            switch segment.severity {
            case .low: marker = "!"
            case .critical: marker = "!!"
            case .exhausted: marker = " ✕"
            default: marker = ""
            }
            if !text.isEmpty {
                let value = (index > 0 && segment.showsIcon ? " " : "") + text + marker
                result.append(NSAttributedString(
                    string: value,
                    attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)]
                ))
            } else if !marker.isEmpty {
                result.append(NSAttributedString(string: marker))
            }

            if let provider = segment.provider {
                let name = prefs.providers.displayName(for: provider)
                tooltipLines.append("\(name)\(segment.text.isEmpty ? "" : " · \(segment.text)")")
            }
        }

        if tooltipLines.isEmpty {
            tooltipLines = segments.map(\.text).filter { !$0.isEmpty }
        }
        return (result, tooltipLines.joined(separator: "\n"))
    }

    // MARK: - Click, popover, pin

    @objc private func statusItemClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopoverFromHotKey() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover(nil)
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover(sender)
        }
    }

    private func showPopover(_ sender: Any?) {
        guard let button = statusItem?.button, !popover.isShown else { return }
        if let screen = button.window?.screen ?? NSScreen.main {
            panelHost?.rootView = panel(maximumHeight: screen.visibleFrame.height - 40)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Lets the panel take Escape and its shortcuts without activating the app.
        popover.contentViewController?.view.window?.makeKey()
        applyPinBehavior()
        viewModel.panelOpened()
    }

    private func panel(maximumHeight: CGFloat) -> PanelView {
        PanelView(viewModel: viewModel, maximumHeight: maximumHeight) { [weak self] in
            self?.popover.performClose(nil)
        }
    }

    private func applyPinBehavior() {
        if viewModel.isPinned {
            popover.behavior = .applicationDefined
            removeOutsideClickMonitor()
        } else {
            popover.behavior = .transient
            if popover.isShown {
                installOutsideClickMonitor()
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        viewModel.panelClosed()
    }

    /// Dragging the panel away from the menu bar keeps it open.
    func popoverShouldDetach(_ popover: NSPopover) -> Bool { true }

    func popoverDidDetach(_ popover: NSPopover) { viewModel.isPinned = true }

    /// `.transient` only auto-dismisses on outside clicks while the app is
    /// active. This accessory app never activates, so a global monitor catches
    /// clicks in other applications. Pinned mode deliberately skips this.
    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil, !viewModel.isPinned else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.popover.isShown, !self.viewModel.isPinned else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func removeOutsideClickMonitor() {
        guard let monitor = outsideClickMonitor else { return }
        NSEvent.removeMonitor(monitor)
        outsideClickMonitor = nil
    }

    // MARK: - Demonstration

    /// Opens the panel, then the details of the first account, and reports
    /// what the window server made of it. For `--demo` only.
    func demonstrate(for seconds: Double) async {
        func report(_ step: String) {
            let window = popover.contentViewController?.view.window
            let bar = statusItem?.button.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "none"
            print("\(step): item \(bar), panel shown=\(popover.isShown) key=\(window?.isKeyWindow ?? false) "
                + "content=\(popover.contentSize) window=\(window?.frame ?? .zero) accounts=\(viewModel.accounts.count)")
        }
        showPopover(nil)
        viewModel.isPinned = true
        try? await Task.sleep(for: .seconds(seconds / 3))
        report("opened")
        viewModel.expanded = viewModel.accounts.first?.id
        try? await Task.sleep(for: .seconds(seconds / 3))
        report("details")
        // The tallest account with everything open, on a short screen.
        panelHost?.rootView = panel(maximumHeight: 520)
        viewModel.expanded = viewModel.accounts.max { $0.lanes.count < $1.lanes.count }?.id
        viewModel.showsAllDetails = true
        try? await Task.sleep(for: .seconds(seconds / 3))
        report("all details, at most 520 high, still open=\(viewModel.showsAllDetails)")
        viewModel.expanded = nil
        try? await Task.sleep(for: .seconds(seconds / 3))
        report("closed again")
        // The open panel takes the size of every design.
        panelHost?.rootView = panel(maximumHeight: 760)
        let chosen = viewModel.settings.prefs.display.design
        for design in PanelDesign.allCases {
            viewModel.settings.mutatePreferences { $0.display.design = design }
            try? await Task.sleep(for: .seconds(seconds / 3))
            report(design.label)
        }
        viewModel.settings.mutatePreferences { $0.display.design = chosen }
        // The panel has to take the keyboard without the app being active.
        if let window = popover.contentViewController?.view.window,
           let escape = NSEvent.keyEvent(
               with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
               windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
           ) {
            NSApp.sendEvent(escape)
        }
        try? await Task.sleep(for: .seconds(0.6))
        report("after Escape")
        popover.performClose(nil)
    }

    // MARK: - Context menu

    private func showContextMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ run: @escaping @MainActor () -> Void) {
            menu.addItem(ActionItem(title: title, key: key, run: run))
        }
        add("Open") { [weak self] in self?.showPopover(nil) }
        add("Read All Accounts Again", "r") { [weak self] in
            guard let self else { return }
            Task { await self.viewModel.refresh(manual: true) }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Open in Terminal"))
        for profile in ClaudeLaunchProfile.allCases {
            add(viewModel.settings.displayName(for: profile.providerID)) { [weak self] in
                guard let self else { return }
                ClaudeLauncher.launchOrExplain(profile, settings: self.viewModel.settings)
            }
        }
        menu.addItem(.separator())
        add("Settings…", ",") { [weak self] in
            guard let self else { return }
            SettingsWindowController.shared.show(viewModel: self.viewModel)
        }
        add("Quit AI Quota Bar", "q") { NSApp.terminate(nil) }

        if let button = statusItem?.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
        }
    }
}

/// A menu item that runs a closure.
@MainActor
private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, key: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(act), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func act() { run() }
}
