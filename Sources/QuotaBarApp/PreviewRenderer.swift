import AppKit
import SwiftUI
import QuotaCore

enum PreviewAppearance: Equatable {
    case light
    case dark

    var colorScheme: ColorScheme {
        self == .dark ? .dark : .light
    }
}

/// Renders the popover content to a PNG at 2x.
///
/// Rendering is done through an offscreen `NSWindow` + `NSHostingView`
/// + `cacheDisplay`, after initializing `NSApplication`, so SF Symbols and
/// system controls resolve correctly (a bare CLI `ImageRenderer` leaves them
/// as yellow prohibition-slash placeholders). Creates no status item.
enum PreviewRenderer {
    enum RenderError: Error {
        case failedToCreateBitmap
        case failedToRender
        case failedToEncodePNG
    }

    @MainActor
    private static var appKitReady = false

    @MainActor
    private static func ensureAppKitReady() {
        guard !appKitReady else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        appKitReady = true
    }

    /// The panel at its natural height, for `--render-preview`.
    @MainActor
    static func render(
        snapshots: [ProviderSnapshot],
        trends: [ProviderID: UsageTrends.Windows],
        now: Date,
        appearance: PreviewAppearance,
        preferences: AppPreferences,
        expanded: ProviderID? = nil,
        showsAllDetails: Bool = false,
        maximumHeight: CGFloat = 2000
    ) throws -> Data {
        ensureAppKitReady()
        let viewModel = QuotaViewModel.preview(
            snapshots: snapshots, now: now, preferences: preferences, trends: trends
        )
        viewModel.expanded = expanded
        viewModel.showsAllDetails = showsAllDetails
        return try renderView(
            PanelView(viewModel: viewModel, maximumHeight: maximumHeight),
            appearance: appearance, width: preferences.display.design.width
        )
    }

    /// One pane of the Settings window. Nothing is stored: the preview's
    /// `Settings` is created with `persist: false`.
    @MainActor
    static func renderSettings(
        viewModel: QuotaViewModel,
        pane: SettingsPane,
        appearance: PreviewAppearance
    ) throws -> Data {
        ensureAppKitReady()
        return try renderView(
            SettingsPaneView(pane: pane, viewModel: viewModel),
            appearance: appearance, width: SettingsPane.width, height: pane.height
        )
    }

    /// The menu-bar meter, enlarged, on a light or a dark menu bar.
    @MainActor
    static func renderMeter(_ rows: [[MeterLevel]], appearance: PreviewAppearance) throws -> Data {
        ensureAppKitReady()
        let content = HStack(spacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, levels in
                Image(nsImage: MenuBarIcon.meter(levels))
            }
        }
        .padding(8)
        return try renderView(content, appearance: appearance, width: 190, height: 30, scale: 6)
    }

    /// Render the on-demand usage summary to a PNG at 2x. Fixed 360×240.
    @MainActor
    static func renderUsageSummary(
        status: ObservatoryStatus,
        appearance: PreviewAppearance
    ) throws -> Data {
        ensureAppKitReady()

        let content = UsageSummaryView.preview(status: status)
        return try renderView(content, appearance: appearance, width: 360, height: 240, scale: 2)
    }

    /// Offscreen `NSWindow` + `NSHostingView` + `cacheDisplay` render, shared by
    /// all preview entry points. Creates no status item.
    @MainActor
    private static func renderView<Content: View>(
        _ content: Content,
        appearance: PreviewAppearance,
        width: CGFloat,
        height: CGFloat? = nil,
        scale: CGFloat = 2
    ) throws -> Data {
        let fixedContent = content
            .environment(\.colorScheme, appearance.colorScheme)
            // Paint an explicit window background behind the content so adaptive
            // card fills (e.g. white 6% in dark) composite over the correct
            // surface instead of a white offscreen root.
            .background(Color(nsColor: .windowBackgroundColor))

        let hosting = NSHostingView(rootView: fixedContent)

        // Measure the natural height unless a fixed one was provided, then
        // render at that exact (2x) size.
        let resolvedHeight: CGFloat
        if let height {
            resolvedHeight = height
        } else {
            let fitting = hosting.fittingSize
            resolvedHeight = max(fitting.height, 120)
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: resolvedHeight)
        hosting.frame = bounds
        hosting.layoutSubtreeIfNeeded()

        // Force the offscreen hosting view and window to the requested AppKit
        // appearance so adaptive `NSColor` providers (and SwiftUI text) resolve
        // consistently in dark mode. This is scoped to the preview process.
        let nsAppearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        hosting.appearance = nsAppearance

        // Attach to an offscreen window so AppKit controls actually draw.
        let window = NSWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = nsAppearance
        window.contentView = hosting
        window.orderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * scale),
            pixelsHigh: Int(resolvedHeight * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw RenderError.failedToCreateBitmap
        }
        rep.size = NSSize(width: width, height: resolvedHeight)

        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        guard let tiff = rep.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RenderError.failedToEncodePNG
        }
        return png
    }
}
