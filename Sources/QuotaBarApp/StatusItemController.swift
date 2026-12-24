import AppKit
import Combine
import QuotaCore
import SwiftUI

/// Owns the `NSStatusItem`, the popover, the global shortcut and the
/// context menu. Left-click keeps the existing toggle behaviour.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate, NSMenuDelegate {
    private let viewModel: QuotaViewModel
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var outsideClickMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    private var menuRefreshTimer: Timer?
    private var contextMenu: NSMenu?
    private var appliedShortcut: ShortcutSetting?

    init(viewModel: QuotaViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        if let button = item.button {
            button.image = Self.iconImage()
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            button.toolTip = "AI Quotas"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = NSSize(width: 392, height: 620)
        let host = NSHostingView(rootView: PopoverView(
            viewModel: viewModel,
            onClose: { [weak self] in self?.popover.performClose(nil) }
        ))
        let contentVC = NSViewController()
        contentVC.view = host
        popover.contentViewController = contentVC
        popover.delegate = self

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

        guard !segments.isEmpty else {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = Self.iconImage()
            button.image?.isTemplate = true
            button.toolTip = "AI Quotas"
            return
        }

        if prefs.menuBarMode == .minimal {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = Self.iconImage()
            button.image?.isTemplate = true
            button.toolTip = minimalTooltip()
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
                if let icon = Self.menuBarIcon(for: provider) {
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

    private func minimalTooltip() -> String {
        let prefs = viewModel.settings.prefs
        var lines = ["AI Quotas"]
        if let next = viewModel.nextReset {
            let name = prefs.providers.displayName(for: next.provider)
            lines.append("Next reset: \(name) · \(next.windowLabel) · \(QuotaFormat.resetCountdown(to: next.resetsAt, now: Date()))")
        }
        return lines.joined(separator: "\n")
    }

    @MainActor private static func menuBarIcon(for provider: ProviderID) -> NSImage? {
        // Render the same stylized provider mark used in the popover as a
        // template image. AppKit tints it for light/dark menu bars.
        let content: AnyView
        switch provider {
        case .openAI:
            content = AnyView(ProviderMark.OpenAI().fill(Color.white))
        case .claudePro, .claudeProSecondary, .claudeWork:
            content = AnyView(ProviderMark.Claude().fill(Color.white))
        case .antigravityGemini, .antigravityClaude:
            content = AnyView(ProviderMark.GoogleSpark().fill(Color.white))
        case .geminiAPI:
            content = AnyView(ProviderMark.Gemini().stroke(Color.white, lineWidth: 1.4))
        case .deepSeek:
            content = AnyView(ProviderMark.DeepSeek().stroke(Color.white, lineWidth: 1.6))
        }
        let renderer = ImageRenderer(
            content: content
                .frame(width: 13, height: 13)
                .padding(1)
        )
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = true
        return image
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
        updateContentSize()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        applyPinBehavior()
        viewModel.startClock()
        viewModel.syncLaunchAtLogin()
        viewModel.maybeRefreshIfStale()
    }

    /// Size the popover to its content, capped so it never exceeds a usable
    /// screen height. The measurement view omits the ScrollView, whose flexible
    /// height would otherwise report an arbitrary size.
    private func updateContentSize() {
        let measured = VStack(spacing: 0) {
            PopoverHeader(viewModel: viewModel)
            Divider()
            PopoverBody(viewModel: viewModel)
            Divider()
            PopoverFooter(viewModel: viewModel, settings: viewModel.settings)
        }
        .frame(width: 392)
        let host = NSHostingView(rootView: measured)
        let fitting = host.fittingSize
        let cap: CGFloat = 680
        let height = min(cap, max(260, fitting.height))
        if abs(popover.contentSize.height - height) > 1 {
            popover.contentSize = NSSize(width: 392, height: height)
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
        viewModel.stopClock()
        viewModel.isPinned = false
    }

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

    // MARK: - Context menu

    private func showContextMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let open = NSMenuItem(title: "Open AI Quota Bar", action: #selector(contextOpen), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let refresh = NSMenuItem(title: "Refresh All Enabled", action: #selector(contextRefreshAll), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        menu.addItem(.separator())

        let observatory = NSMenuItem(title: "Open Observatory", action: #selector(contextObservatory), keyEquivalent: "")
        observatory.target = self
        menu.addItem(observatory)

        let settings = NSMenuItem(title: "Settings…", action: #selector(contextSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let claude1 = NSMenuItem(title: "Launch Claude 1", action: #selector(contextLaunchClaude1), keyEquivalent: "")
        claude1.target = self
        menu.addItem(claude1)
        let claude2 = NSMenuItem(title: "Launch Claude 2", action: #selector(contextLaunchClaude2), keyEquivalent: "")
        claude2.target = self
        menu.addItem(claude2)
        let claudeWork = NSMenuItem(title: "Launch Claude Work", action: #selector(contextLaunchClaudeWork), keyEquivalent: "")
        claudeWork.target = self
        menu.addItem(claudeWork)

        menu.addItem(.separator())

        let pin = NSMenuItem(
            title: viewModel.isPinned ? "Unpin Popover" : "Pin Popover",
            action: #selector(contextTogglePin),
            keyEquivalent: ""
        )
        pin.target = self
        menu.addItem(pin)

        let quit = NSMenuItem(title: "Quit", action: #selector(contextQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        contextMenu = menu
        if let button = statusItem?.button {
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: 0, y: 0),
                in: button
            )
        }
    }

    @objc private func contextOpen() { showPopover(nil) }
    @objc private func contextRefreshAll() { Task { await viewModel.refresh(manual: true) } }
    @objc private func contextObservatory() {
        NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8000")!)
    }
    @objc private func contextSettings() {
        SettingsWindowController.shared.show(viewModel: viewModel)
    }
    @objc private func contextLaunchClaude1() { launch(.primary) }
    @objc private func contextLaunchClaude2() { launch(.secondary) }
    @objc private func contextLaunchClaudeWork() { launch(.work) }
    @objc private func contextTogglePin() { viewModel.isPinned.toggle() }
    @objc private func contextQuit() { NSApp.terminate(nil) }

    private func launch(_ profile: ClaudeLaunchProfile) {
        if let error = ClaudeLauncher.launch(profile: profile, settings: viewModel.settings) {
            let alert = NSAlert()
            alert.messageText = "Could not launch \(profile.title)"
            alert.informativeText = error
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    // MARK: - Icon

    static func iconImage() -> NSImage? {
        let candidates = [
            "gauge.with.dots.needle.50percent",
            "gauge.medium",
            "chart.bar",
        ]
        for name in candidates {
            if let image = NSImage(
                systemSymbolName: name,
                accessibilityDescription: "AI Quotas"
            ) {
                return image
            }
        }
        return nil
    }
}
