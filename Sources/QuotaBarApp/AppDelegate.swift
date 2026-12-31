import AppKit
import QuotaCore

/// App delegate for the accessory (menu-bar) application.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel: QuotaViewModel
    private var statusItemController: StatusItemController?

    override init() {
        self.viewModel = QuotaViewModel(
            aggregator: QuotaAggregator(paths: .live, adoptsSharedReadings: true),
            settings: .main,
            trendReader: UsageTrends(paths: .live)
        )
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StatusItemController(viewModel: viewModel)
        controller.install()
        statusItemController = controller

        // One-shot, non-blocking cleanup of probe project directories that
        // older versions created (each refresh used to make a new UUID dir).
        // Runs off the main actor and never blocks launch.
        Task.detached(priority: .utility) {
            let projects = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude/projects", isDirectory: true)
            _ = ProbeWorkspace.cleanupLegacy(projectsRoot: projects)
        }

        // Notification permission is requested only when the user has already
        // enabled notifications; otherwise Settings requests it on enable.
        NotificationService.shared.refreshAuthorization()
        if viewModel.settings.prefs.notifications.enabled {
            Task { _ = await NotificationService.shared.requestAuthorization() }
        }

        // Initial refresh on launch (not manual: respects the probe cadence).
        Task { await viewModel.refresh() }
    }
}
