import Foundation
import QuotaCore
import UserNotifications

/// Native notification delivery and persisted dedupe state.
///
/// The decision logic lives in `QuotaCore.NotificationEngine`; this class only
/// asks for permission, persists alert state and posts local notifications.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var lastDeliveryError: String?

    /// UserNotifications requires a real app bundle. CLI previews and
    /// `--probe` are not bundles, so notification APIs are inert there.
    static let isSupported = Bundle.main.bundleURL.pathExtension == "app"

    private var center: UNUserNotificationCenter { .current() }

    override private init() {
        super.init()
        if Self.isSupported {
            center.delegate = self
        }
    }

    // MARK: - Permission

    func refreshAuthorization() {
        guard Self.isSupported else { return }
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.authorizationStatus = settings.authorizationStatus
            }
        }
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard Self.isSupported else { return false }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            refreshAuthorization()
            return granted
        } catch {
            lastDeliveryError = "Notification permission failed: \(error.localizedDescription)"
            refreshAuthorization()
            return false
        }
    }

    var authorizationLabel: String {
        guard Self.isSupported else { return "Unavailable in preview" }
        switch authorizationStatus {
        case .notDetermined: return "Not requested"
        case .denied: return "Denied in System Settings"
        case .authorized: return "Allowed"
        case .provisional: return "Provisional"
        case .ephemeral: return "Ephemeral"
        @unknown default: return "Unknown"
        }
    }

    // MARK: - Evaluation and delivery

    /// Evaluate every snapshot, persist dedupe/threshold state, and deliver
    /// only newly-crossed decisions. Called after each refresh.
    func process(snapshots: [ProviderSnapshot], settings: Settings, now: Date) {
        guard Self.isSupported else { return }
        let prefs = settings.prefs
        guard prefs.notifications.enabled else { return }

        var store = prefs.alertStore
        var decisions: [NotificationDecision] = []
        for snapshot in snapshots {
            let providerName = prefs.providers.displayName(for: snapshot.id)
            let previous = store.providers[snapshot.id]
            let result = NotificationEngine.evaluate(
                snapshot: snapshot,
                previous: previous,
                preferences: prefs.notifications,
                thresholds: prefs.thresholds,
                billing: prefs.billing.info(for: snapshot.id),
                providerName: providerName,
                now: now
            )
            store.providers[snapshot.id] = result.state
            decisions.append(contentsOf: result.decisions)
        }

        if store != prefs.alertStore {
            settings.mutatePreferences { $0.alertStore = store }
        }

        guard !decisions.isEmpty else { return }
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else {
            lastDeliveryError = authorizationStatus == .denied
                ? "Notifications are denied in System Settings."
                : "Notification permission has not been granted."
            return
        }

        for decision in decisions {
            deliver(decision)
        }
    }

    private func deliver(_ decision: NotificationDecision) {
        let content = UNMutableNotificationContent()
        content.title = decision.title
        content.body = decision.body
        content.sound = .default
        content.userInfo = [
            "provider": decision.provider.rawValue,
            "rule": decision.rule.rawValue,
        ]
        let request = UNNotificationRequest(
            identifier: decision.key,
            content: content,
            trigger: nil
        )
        center.add(request) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.lastDeliveryError = error.localizedDescription
            }
        }
    }

    func sendTestNotification() async {
        guard Self.isSupported else { return }
        if authorizationStatus == .notDetermined {
            _ = await requestAuthorization()
        }
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else {
            lastDeliveryError = "Notification permission is not granted."
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "AI Quota Bar test"
        content.body = "Notifications are working. Quota alerts will appear here."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "test.\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
        } catch {
            lastDeliveryError = error.localizedDescription
        }
    }

    // Show banners even when the accessory app is active.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
