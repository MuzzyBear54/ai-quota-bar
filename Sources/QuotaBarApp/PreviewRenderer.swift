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
        case missingAntigravityPools
        case accountRowsNotDeduped(String)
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

    @MainActor
    static func render(
        snapshots: [ProviderSnapshot],
        now: Date,
        appearance: PreviewAppearance,
        preferences: AppPreferences? = nil,
        width: CGFloat = 392,
        scale: CGFloat = 2
    ) throws -> Data {
        ensureAppKitReady()

        let viewModel = QuotaViewModel.preview(
            snapshots: snapshots,
            now: now,
            preferences: preferences
        )

        // Compose header + body + footer without a ScrollView so the ideal
        // height can be measured (a ScrollView's fitting size collapses).
        let content = VStack(spacing: 0) {
            PopoverHeader(viewModel: viewModel)
            Divider()
            PopoverBody(viewModel: viewModel)
            Divider()
            PopoverFooter(viewModel: viewModel, settings: viewModel.settings)
        }
        .frame(width: width)

        return try renderView(content, appearance: appearance, width: width, scale: scale)
    }


    /// Render the Settings window for visual review. Preview-only; no
    /// preferences are persisted because the preview Settings instance is
    /// created with `persist: false`.
    @MainActor
    static func renderSettings(
        viewModel: QuotaViewModel,
        appearance: PreviewAppearance,
        width: CGFloat = 680,
        height: CGFloat = 700,
        scale: CGFloat = 1
    ) throws -> Data {
        ensureAppKitReady()
        let content = SettingsView(viewModel: viewModel)
        return try renderView(
            content,
            appearance: appearance,
            width: width,
            height: height,
            scale: scale
        )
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

    /// Render the expanded Google AI Pro details panel — the same
    /// `CombinedPoolDetails` view the popover shows when the card is expanded —
    /// so the deduplicated account rows can be reviewed visually.
    ///
    /// Preview-only. The `.stale` fixture carries the same v1.2 account rows
    /// the provider emits, on both pools, and this method verifies that they
    /// deduplicate before rendering. Nothing in the running app uses this.
    @MainActor
    static func renderGoogleAIDetails(
        appearance: PreviewAppearance,
        width: CGFloat = 392,
        height: CGFloat = 420
    ) throws -> Data {
        ensureAppKitReady()

        let now = Date()
        let fixtures = PreviewFixture.snapshots(variant: .stale, now: now)
        guard let gemini = fixtures.first(where: { $0.id == .antigravityGemini }),
              let claude = fixtures.first(where: { $0.id == .antigravityClaude }) else {
            throw RenderError.missingAntigravityPools
        }

        try verifyAntigravityRows(gemini: gemini, claude: claude, now: now)

        let content = VStack(alignment: .leading, spacing: 0) {
            CombinedPoolDetails(gemini: gemini, claude: claude, now: now)
        }
        // Match the popover content width: 392 body − 12×2 body padding −
        // 10×2 card padding = 348 pt.
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(width: width, alignment: .leading)

        // Start from the requested height but never clip the natural content.
        let probe = NSHostingView(
            rootView: content.environment(\.colorScheme, appearance.colorScheme)
        )
        probe.layoutSubtreeIfNeeded()
        let resolvedHeight = max(height, probe.fittingSize.height)

        return try renderView(
            content,
            appearance: appearance,
            width: width,
            height: resolvedHeight,
            scale: 2
        )
    }

    /// Preview-time guard: both fixture pools must expose the same
    /// account-level ids, and neither per-pool section may repeat one. This is
    /// what makes the deduplicated panel acceptance check meaningful.
    private static func verifyAntigravityRows(
        gemini: ProviderSnapshot,
        claude: ProviderSnapshot,
        now: Date
    ) throws {
        let geminiAccount = accountDetailRows(snapshot: gemini, now: now)
        let claudeAccount = accountDetailRows(snapshot: claude, now: now)
        let accountIDs = geminiAccount.map(\.id)

        guard Set(accountIDs).count == accountIDs.count else {
            throw RenderError.accountRowsNotDeduped(
                "duplicate account id in the Gemini fixture snapshot"
            )
        }
        guard Set(accountIDs) == Set(claudeAccount.map(\.id)) else {
            throw RenderError.accountRowsNotDeduped(
                "fixture pools expose different account-level ids"
            )
        }
        let required: Set<String> = [
            "antigravity.credits.purchased",
            "antigravity.credits.caption",
            "antigravity.included-allowance",
            "antigravity.consumer-gemini",
            "antigravity.last-poll",
        ]
        guard Set(accountIDs).isSuperset(of: required) else {
            throw RenderError.accountRowsNotDeduped(
                "fixture is missing the v1.2 Antigravity account rows"
            )
        }

        // Stable first-seen merge, exactly like `CombinedPoolDetails`.
        var merged: [String] = []
        var seen = Set<String>()
        for row in geminiAccount + claudeAccount where seen.insert(row.id).inserted {
            merged.append(row.id)
        }
        guard merged == accountIDs else {
            throw RenderError.accountRowsNotDeduped(
                "merged account rows are not one-per-id in stable order"
            )
        }

        let accountDiagnostic = gemini.diagnostic ?? claude.diagnostic
        for snapshot in [gemini, claude] {
            let poolIDs = Set(
                poolDetailRows(
                    snapshot: snapshot,
                    now: now,
                    accountDiagnostic: accountDiagnostic
                ).map(\.id)
            )
            guard poolIDs.isDisjoint(with: Set(accountIDs)) else {
                throw RenderError.accountRowsNotDeduped(
                    "pool \(snapshot.id.rawValue) repeats an account row"
                )
            }
        }

        print(
            "verified account rows: \(Set(accountIDs).count) unique ids, "
                + "pool sections repeat none"
        )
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
