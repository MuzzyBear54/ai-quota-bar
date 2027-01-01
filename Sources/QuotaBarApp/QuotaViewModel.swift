import AppKit
import Combine
import Foundation
import QuotaCore

/// Main-actor view model that owns the aggregator, refresh lifecycle, and
/// auto-refresh timer.
@MainActor
final class QuotaViewModel: ObservableObject {
    /// The latest snapshot of every enabled provider.
    @Published var snapshots: [ProviderSnapshot] = [] { didSet { rebuild() } }
    /// What the panel shows, derived from the snapshots, the preferences, the
    /// recorded readings and the clock.
    @Published private(set) var accounts: [PanelAccount] = []
    /// Recorded readings, for the charts and the pace.
    @Published private(set) var trends: [ProviderID: UsageTrends.Windows] = [:]
    /// The account whose details are open. One at a time keeps the panel small.
    @Published var expanded: ProviderID? { didSet { if expanded != oldValue { showsAllDetails = false } } }
    /// Kept here and not in the view: the panel changes to its scrolling
    /// version, a new view, when the details outgrow the screen.
    @Published var showsAllDetails = false
    @Published var lastRefresh: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingProviders: Set<ProviderID> = []
    @Published private(set) var now = Date() { didSet { rebuild() } }
    /// Session-only pin state for the popover.
    @Published var isPinned = false

    /// Claude readings older than this are read again when the panel opens.
    static let panelReadingAge: TimeInterval = 180
    /// Providers publish a new window some seconds after the reset.
    static let boundaryDelay: TimeInterval = 10

    private let aggregator: QuotaAggregator
    private let trendReader: UsageTrends?
    let settings: Settings
    private var lastAttempt: Date?
    private var refreshGeneration = 0

    private var timer: Timer?
    private var clockTimer: Timer?
    private var boundaryTimer: Timer?
    /// The reset that `boundaryTimer` waits for.
    private var boundary: Date?
    private var lastPanelRequest: Date?
    private var autoRefreshSubscription: AnyCancellable?
    private var prefsSubscription: AnyCancellable?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var powerObserver: NSObjectProtocol?
    private var lastWakeHandled: Date = .distantPast
    private var lastEnabledProviders: Set<ProviderID>
    private let powerMonitor = PowerMonitor()

    init(
        aggregator: QuotaAggregator,
        settings: Settings? = nil,
        trendReader: UsageTrends? = nil,
        snapshots: [ProviderSnapshot] = []
    ) {
        self.aggregator = aggregator
        self.trendReader = trendReader
        self.settings = settings ?? .main
        self.lastEnabledProviders = (settings ?? .main).prefs.providers.enabled
        self.snapshots = snapshots
        if !snapshots.isEmpty {
            self.lastRefresh = Date()
            self.now = Date()
        }
        observeAutoRefreshSetting()
        observePreferences()
        observeSleepWake()
        observePower()
        powerMonitor.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.scheduleTimer() }
        }
        scheduleTimer()
        rebuild()
    }

    deinit {
        timer?.invalidate()
        clockTimer?.invalidate()
        boundaryTimer?.invalidate()
        autoRefreshSubscription?.cancel()
        prefsSubscription?.cancel()
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
        }
    }

    // MARK: - Derived state

    private func rebuild() {
        let updated = PanelModel.accounts(
            snapshots: snapshots,
            preferences: settings.prefs.providers,
            trends: trends,
            warnsAboutPace: settings.prefs.display.warnsAboutPace,
            now: now
        )
        if updated != accounts { accounts = updated }
    }

    /// Reads the recorded history off the main actor. Unchanged files are not
    /// parsed again.
    private func loadTrends() async {
        guard let trendReader else { return }
        let ids = settings.prefs.providers.enabledInOrder
        let at = Date()
        let loaded = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: ids.map { ($0, trendReader.windows(for: $0, now: at)) })
        }.value
        guard loaded != trends else { return }
        trends = loaded
        rebuild()
    }

    var nextReset: NextResetSummary? {
        ResetSummary.next(
            snapshots: snapshots,
            preferences: settings.prefs.providers,
            now: now
        )
    }

    var refreshIntervalLabel: String {
        let interval = settings.effectiveRefreshInterval
        guard interval > 0 else { return "Off" }
        let minutes = Int(interval / 60)
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    // MARK: - Refresh

    func refresh() async {
        await refresh(manual: false)
    }

    func refresh(manual: Bool) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        isRefreshing = true

        let startedAt = Date()
        lastAttempt = startedAt
        let enabled = settings.prefs.providers.enabled
        let result = await aggregator.refresh(
            now: startedAt,
            manual: manual,
            enabled: enabled
        ) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.refreshGeneration == generation else { return }
                self.apply(snapshot)
            }
        }

        guard generation == refreshGeneration else { return }

        snapshots = result.snapshots
        let completedAt = Date()
        now = completedAt
        if SnapshotFreshness.hasFreshMeasuredWindow(result.snapshots, now: completedAt) {
            lastRefresh = completedAt
        }
        isRefreshing = false
        NotificationService.shared.process(
            snapshots: result.snapshots,
            settings: settings,
            now: completedAt
        )
        scheduleBoundaryRefresh()
        await loadTrends()
    }

    func isRefreshing(_ account: PanelAccount) -> Bool {
        !refreshingProviders.isDisjoint(with: account.providers)
    }

    /// Read one account again, both pools of Google AI Pro included.
    func refresh(_ account: PanelAccount) async {
        for id in account.providers { await refresh(providerID: id) }
    }

    /// Refresh exactly one provider. Other providers keep their last reading.
    func refresh(providerID: ProviderID) async {
        guard settings.prefs.providers.isEnabled(providerID),
              !refreshingProviders.contains(providerID) else { return }
        refreshingProviders.insert(providerID)
        defer { refreshingProviders.remove(providerID) }

        let at = Date()
        guard let snapshot = await aggregator.refresh(
            providerID: providerID,
            now: at,
            manual: true
        ) else { return }
        applyPreservingLastReading(snapshot)
        if snapshot.health == .ok {
            lastRefresh = max(lastRefresh ?? .distantPast, Date())
        }
        NotificationService.shared.process(
            snapshots: [snapshot],
            settings: settings,
            now: Date()
        )
        now = Date()
        scheduleBoundaryRefresh()
        await loadTrends()
    }

    /// A single-provider refresh that fails keeps the last measured windows
    /// and marks them stale, rather than blanking the card. The provider's own
    /// cache is the first line of defence; this covers a transient failure with
    /// a still-valid in-memory reading.
    private func applyPreservingLastReading(_ snapshot: ProviderSnapshot) {
        let failed = snapshot.health == .error || snapshot.health == .unavailable
        if failed,
           let old = snapshots.first(where: { $0.id == snapshot.id }),
           old.hasMeasuredQuota {
            let merged = ProviderSnapshot(
                id: snapshot.id,
                title: snapshot.title,
                subtitle: snapshot.subtitle,
                health: .stale,
                statusText: "Refresh failed · showing last reading",
                windows: old.windows,
                money: old.money,
                observedAt: old.observedAt,
                note: snapshot.note,
                controllerNote: old.controllerNote,
                controllerBadge: old.controllerBadge,
                diagnostic: snapshot.diagnostic,
                provenance: .cached,
                sourceSummary: old.sourceSummary,
                details: old.details,
                loginExpiresAt: old.loginExpiresAt
            )
            apply(merged)
        } else {
            apply(snapshot)
        }
    }

    private func apply(_ snapshot: ProviderSnapshot) {
        if let index = snapshots.firstIndex(where: { $0.id == snapshot.id }) {
            snapshots[index] = snapshot
            return
        }
        let order = settings.prefs.providers.sanitizedOrder
        let snapshotOrder = order.firstIndex(of: snapshot.id) ?? 0
        let insertIndex = snapshots.firstIndex { candidate in
            (order.firstIndex(of: candidate.id) ?? 0) > snapshotOrder
        } ?? snapshots.endIndex
        snapshots.insert(snapshot, at: insertIndex)
    }

    func syncLaunchAtLogin() {
        settings.launchAtLogin = LaunchAtLogin.isEnabled()
    }

    /// The owner looks at the numbers: bring them up to date. Files are read
    /// again after a minute, the Claude command only for readings older than
    /// `panelReadingAge`, also if a scheduled refresh has just been.
    func panelOpened() {
        startClock()
        syncLaunchAtLogin()
        let at = Date()
        func isRecent(_ date: Date?, _ age: TimeInterval) -> Bool { date.map { at.timeIntervalSince($0) <= age } ?? false }
        if isRecent(lastRefresh, 60), isRecent(lastPanelRequest, Self.panelReadingAge) { return }
        lastPanelRequest = at
        aggregator.requestReadings(noOlderThan: Self.panelReadingAge)
        Task { await refresh() }
    }

    func panelClosed() {
        stopClock()
        isPinned = false
        expanded = nil
    }

    // MARK: - Popover clock

    func startClock() {
        guard clockTimer == nil else { return }
        now = Date()
        let ticker = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.now = Date()
            }
        }
        ticker.tolerance = 3
        RunLoop.main.add(ticker, forMode: .common)
        clockTimer = ticker
    }

    func stopClock() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    // MARK: - Preview support

    static func preview(
        snapshots: [ProviderSnapshot],
        now: Date,
        preferences: AppPreferences? = nil,
        trends: [ProviderID: UsageTrends.Windows] = [:]
    ) -> QuotaViewModel {
        let suite = UserDefaults(suiteName: "io.github.muzzybear54.aiquotabar.preview") ?? .standard
        let previewPrefs = preferences ?? AppPreferences(
            providers: ProviderPreferences(
                enabled: Set(ProviderID.allCases),
                order: ProviderPreferences.defaultOrder,
                menuBarVisible: Set(ProviderID.allCases)
            )
        )
        let vm = QuotaViewModel(
            aggregator: QuotaAggregator(paths: .live),
            settings: Settings(defaults: suite, initialPreferences: previewPrefs, persist: false),
            snapshots: snapshots
        )
        vm.lastRefresh = now
        vm.trends = trends
        vm.now = now
        return vm
    }

    // MARK: - Auto-refresh timer

    private func scheduleTimer() {
        pauseTimer()
        let i = settings.effectiveRefreshInterval
        guard i > 0 else { return }

        let t = Timer(timeInterval: i, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { await self.refresh() }
        }
        t.tolerance = i * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Refresh once when the next window begins again, instead of showing an
    /// ended one until the next regular tick. Off when auto-refresh is off.
    private func scheduleBoundaryRefresh() {
        let isOn = settings.effectiveRefreshInterval > 0
        // A refresh that began before a reset may end after it, with the old
        // window. The timer for that reset then still has its work to do.
        if isOn, let boundary, boundary <= Date(), boundaryTimer != nil { return }
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        boundary = nil
        guard isOn,
              let next = ResetSummary.nextBoundary(
                  snapshots: snapshots,
                  preferences: settings.prefs.providers,
                  now: Date()
              ) else { return }
        let timer = Timer(fire: next.addingTimeInterval(Self.boundaryDelay), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.boundaryTimer = nil
                self.boundary = nil
                Task { await self.refresh() }
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        boundaryTimer = timer
        boundary = next
    }

    private func pauseTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func resumeTimer() {
        scheduleTimer()
    }

    // MARK: - Observers

    private func observeAutoRefreshSetting() {
        autoRefreshSubscription = settings.$autoRefreshSeconds
            .dropFirst()
            .sink { [weak self] _ in
                // @Published emits in willSet; defer so scheduleTimer reads the
                // new value rather than the previous interval.
                Task { @MainActor [weak self] in
                    self?.scheduleTimer()
                    self?.scheduleBoundaryRefresh()
                }
            }
    }

    private func observePreferences() {
        prefsSubscription = settings.$prefs
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.scheduleTimer()
                    self.scheduleBoundaryRefresh()
                    self.rebuild()
                    let enabled = self.settings.prefs.providers.enabled
                    let newlyEnabled = enabled.subtracting(self.lastEnabledProviders)
                    self.lastEnabledProviders = enabled
                    if self.snapshots.contains(where: { !enabled.contains($0.id) }) {
                        self.snapshots.removeAll { !enabled.contains($0.id) }
                    }
                    for id in newlyEnabled {
                        await self.refresh(providerID: id)
                    }
                }
            }
    }

    private func observeSleepWake() {
        let workspace = NSWorkspace.shared.notificationCenter

        sleepObserver = workspace.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pauseTimer()
            }
        }

        wakeObserver = workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Coalesce duplicate wake notifications from multiple sources.
                let now = Date()
                guard now.timeIntervalSince(self.lastWakeHandled) > 2 else { return }
                self.lastWakeHandled = now
                self.now = now
                self.resumeTimer()
                Task {
                    await self.refresh()
                    // Wi-Fi/Link often comes up a few seconds after wake. One
                    // bounded retry covers that without creating a polling loop;
                    // provider gates still suppress duplicate CLI probes.
                    if !SnapshotFreshness.hasFreshMeasuredWindow(self.snapshots, now: Date()) {
                        try? await Task.sleep(nanoseconds: 20_000_000_000)
                        await self.refresh()
                    }
                }
            }
        }
    }

    private func observePower() {
        powerObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleTimer()
            }
        }
    }
}
