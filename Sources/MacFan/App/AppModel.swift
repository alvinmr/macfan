import AppKit
import IOKit.ps
import MacFanCore
import Observation
import os
import OSLog

/// The single source of truth for the UI. Polls the hardware, drives fan control,
/// alerts and logging, and reacts to sleep/wake and termination.
@Observable
final class AppModel {
    static let shared = AppModel()

    let preferences = Preferences()
    let helper = HelperManager()
    let updates = UpdateManager()
    @ObservationIgnored private(set) lazy var windows = WindowPresenter { [preferences] in preferences.showsDockIcon }
    let cooling: FanControlEngine

    /// The latest readings. Always current for code that asks; views reading it are only
    /// refreshed while some window or the menu bar panel is on screen (see `keepDisplayCurrent`).
    var snapshot: HardwareSnapshot {
        _ = displayRevision
        return liveSnapshot
    }

    /// Like `snapshot`: always recorded, but only pushed to views while they can be seen.
    var history: HistoryStore {
        _ = displayRevision
        return liveHistory
    }
    /// Hot moments and cooling history. Like `snapshot`, only pushed to views while visible.
    var insights: InsightsData {
        _ = displayRevision
        return liveInsights
    }

    /// The hot moment happening right now, if any.
    /// This week's cooling against the weeks before, under whoever drives the fans now
    /// (macOS when it's Fixed Speed or Max). `nil` until there's enough to compare.
    var coolingComparison: CoolingComparison? {
        _ = displayRevision
        let controller = preferences.cooling.learningController ?? .macOS
        let now = Date()
        // The log changes by a minute at a time, so once an hour is fresh enough.
        let key = "\(controller.key)|\(liveInsights.cooling.entries.count)|\(Int(now.timeIntervalSinceReferenceDate / 3600))"
        if let cached = comparisonCache, cached.key == key { return cached.value }
        let value = liveInsights.cooling.comparison(under: controller, now: now)
        comparisonCache = (key, value)
        return value
    }

    var hotMomentInProgress: HotMoment? {
        _ = displayRevision
        return hotMoments.inProgress
    }

    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    private(set) var hasStarted = false
    /// Busiest apps, busiest first. Only kept current while a view showing them is on screen.
    private(set) var topApps: [AppActivity] = []
    /// How busy the whole Mac is, 0…100. Kept current alongside `topApps`.
    private(set) var cpuBusy: Double?
    /// What the menu bar shows. Assigned only when it changes, so the status item isn't
    /// redrawn on every refresh.
    private(set) var menuBarContent = MenuBarContent(symbol: "thermometer.medium", text: nil)

    @ObservationIgnored private var liveSnapshot = HardwareSnapshot.empty
    @ObservationIgnored private var liveHistory = HistoryStore()
    /// Bumped on each refresh while UI is visible. Hidden SwiftUI views still re-render and
    /// re-measure when what they read changes, so readings only reach views through this.
    private var displayRevision = 0
    @ObservationIgnored private var visibleViews = 0

    @ObservationIgnored private var liveInsights = InsightsData()
    @ObservationIgnored private var comparisonCache: (key: String, value: CoolingComparison?)?
    @ObservationIgnored private var hotMoments = HotMomentRecorder()
    @ObservationIgnored private var coolingSampler = CoolingSampler()
    @ObservationIgnored private var cpuShare = CPUShareMeter()
    @ObservationIgnored private let insightsFile = InsightsFile()
    @ObservationIgnored private var insightsChanged = false
    @ObservationIgnored private var lastInsightsSave = Date()

    @ObservationIgnored private let monitor = HardwareMonitor()
    @ObservationIgnored private var lastCoolingState = ""
    @ObservationIgnored private let activity = ActivityMonitor()
    @ObservationIgnored private var activityWatchers = 0
    @ObservationIgnored private var activitySampling = ActivitySampling()
    @ObservationIgnored private var cachedActivity: (apps: [AppActivity], busy: Double)?
    @ObservationIgnored private var samplingActivity = false
    @ObservationIgnored private var powerSourceNotification: CFRunLoopSource?
    @ObservationIgnored private var isOnBattery: Bool?
    @ObservationIgnored private let alerts = AlertCenter()
    @ObservationIgnored private let logger = CSVLogger(directory: CSVLogger.defaultDirectory)
    @ObservationIgnored private let log = Logger(subsystem: "io.github.alvinmr.MacFan", category: "model")
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshRequested = false
    @ObservationIgnored private var pendingSleep: Task<Void, Never>?
    @ObservationIgnored private var lastLogged = Date.distantPast
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        cooling = FanControlEngine(commander: helper)
    }

    var logDirectory: URL { logger.directory }

    // MARK: Lifecycle

    func start() {
        guard loop == nil else { return }
        let loaded = insightsFile.loadReportingProblems()
        liveInsights = loaded.insights
        if let problem = loaded.problem {
            log.error("Insights file unreadable, moved to \(loaded.setAside?.lastPathComponent ?? "nowhere", privacy: .public): \(problem, privacy: .public)")
        }
        observeSystemEvents()
        observePowerSource()
        loop = Task { [weak self] in
            await self?.helper.refresh()
            while let self, !Task.isCancelled {
                self.refreshRequested = false
                await self.tick()
                // Wake can arrive during the tick, before there is a delay to cancel.
                if self.refreshRequested { continue }
                let interval = self.preferences.refreshInterval
                let sleep = Task { _ = try? await Task.sleep(for: .seconds(interval)) }
                self.pendingSleep = sleep
                await sleep.value
            }
        }
    }

    /// Runs the next tick now instead of waiting — so a mode change takes effect immediately.
    func refreshNow() {
        refreshRequested = true
        pendingSleep?.cancel()
    }

    func prepareForTermination() {
        loop?.cancel()
        cooling.shutdown()
        saveInsights()
        Task { await logger.close() }
    }

    // MARK: Derived state

    var summaries: [CategorySummary] {
        snapshot.summaries(includeUnidentified: preferences.showsUnidentifiedSensors)
    }

    var visibleReadings: [SensorReading] {
        snapshot.readings
            .filter { preferences.showsUnidentifiedSensors || $0.sensor.isIdentified }
            .sorted(by: SensorReading.displayOrder)
    }

    var status: ThermalStatus {
        ThermalStatus(snapshot: snapshot, thermalState: thermalState, hasStarted: hasStarted)
    }

    /// What the menu bar shows: the chosen sensor, else the hottest CPU.
    var menuBarReading: SensorReading? {
        preferences.menuBarSensorID.flatMap(snapshot.reading(id:)) ?? snapshot.hottest(in: [.cpu]) ?? snapshot.hottest()
    }

    var fastestFanRPM: Double? {
        snapshot.fans.map(\.currentRPM).max()
    }

    /// The app most worth mentioning when the Mac is warm: busy enough to matter (half a
    /// core or more), and something the user could quit, so never macOS itself.
    var busiestApp: AppActivity? {
        topApps.first { !$0.isSystemComponent && $0.cpuPercent >= 50 }
    }

    func updateMenuBarContent() {
        let reading = menuBarReading
        let temperature = reading.map { preferences.unit.format($0.celsius) }
        let rpm = fastestFanRPM.map { Int($0.rounded()).formatted() }
        let content = switch preferences.menuBarDisplay {
        case .temperature: MenuBarContent(symbol: (reading?.level ?? .cool).symbol, text: temperature)
        case .fanSpeed: MenuBarContent(symbol: "fan", text: rpm ?? temperature)
        case .both: MenuBarContent(symbol: (reading?.level ?? .cool).symbol,
                                   text: [temperature, rpm].compactMap { $0 }.joined(separator: " · "))
        case .iconOnly: MenuBarContent(symbol: (reading?.level ?? .cool).symbol, text: nil)
        }
        if content != menuBarContent { menuBarContent = content }
    }

    // MARK: Visibility

    /// Keeps views supplied with fresh readings for as long as the calling task runs. Use from
    /// `whileVisible` at the root of each window, so nothing off screen is recomputed.
    func keepDisplayCurrent() async {
        visibleViews += 1
        // Catch up at once: readings kept arriving while nothing was shown.
        displayRevision &+= 1
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        visibleViews -= 1
    }

    // MARK: App activity

    /// Keeps `topApps` current for as long as the calling task runs. Use from `whileVisible`
    /// on views that show it, so MacFan only walks the process list while someone is looking.
    func watchActivity() async {
        guard !Task.isCancelled else { return }
        activityWatchers += 1
        defer {
            activityWatchers -= 1
            if activityWatchers == 0 {
                activitySampling.pause()
                topApps = []
                cpuBusy = nil
            }
        }
        if activityWatchers == 1 {
            if !samplingActivity, let cachedActivity, activitySampling.canReuse(at: Date(), refreshInterval: preferences.refreshInterval) {
                topApps = cachedActivity.apps
                cpuBusy = cachedActivity.busy
            } else {
                await sampleActivity()
            }
        }
        // A cold start needs two counter reads. Only wait once, and let the normal
        // tick win if it already produced a result. Closing the view cancels the wait.
        if cpuBusy == nil {
            do { try await Task.sleep(for: .seconds(ActivitySampling.firstInterval)) }
            catch { return }
            if cpuBusy == nil { await sampleActivity() }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    private func sampleActivity() async {
        guard !samplingActivity else { return }
        let now = Date()
        let action = activitySampling.request(at: now, visible: activityWatchers > 0, recording: hotMoments.wantsActivity)
        guard action != .wait else { return }
        samplingActivity = true
        defer { samplingActivity = false }
        if action == .baseline {
            cachedActivity = nil
            if activityWatchers > 0 {
                topApps = []
                cpuBusy = nil
            }
            await activity.reset()
        }
        guard let apps = await activity.sample(at: now) else { return }
        let busiest = Array(apps.prefix(5))
        let busy = min(apps.reduce(0) { $0 + $1.shareOfMac }, 100)
        cachedActivity = (busiest, busy)
        if activityWatchers > 0 {
            topApps = busiest
            cpuBusy = busy
        }
        hotMoments.record(apps)
        log.debug("Sampled app activity (\(self.activityWatchers) visible view(s), hot moment: \(self.hotMoments.wantsActivity))")
    }

    // MARK: Tick

    private func tick() async {
        let snapshot = await monitor.snapshot()
        liveSnapshot = snapshot
        liveHistory.record(snapshot)
        thermalState = ProcessInfo.processInfo.thermalState
        hasStarted = true
        if visibleViews > 0 { displayRevision &+= 1 }

        updateMenuBarContent()
        updateInsights(with: snapshot)
        if activityWatchers > 0 || hotMoments.wantsActivity { await sampleActivity() }

        await cooling.update(settings: preferences.cooling, snapshot: snapshot)
        if cooling.state.logDescription != lastCoolingState {
            lastCoolingState = cooling.state.logDescription
            log.notice("Fan control: \(self.lastCoolingState, privacy: .public) (mode \(self.preferences.cooling.mode.rawValue, privacy: .public))")
        }
        alerts.evaluate(snapshot, preferences: preferences, unit: preferences.unit)

        if preferences.loggingEnabled, snapshot.date.timeIntervalSince(lastLogged) >= preferences.loggingInterval {
            lastLogged = snapshot.date
            do {
                try await logger.append(snapshot)
            } catch {
                log.error("CSV logging failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Insights

    private func updateInsights(with snapshot: HardwareSnapshot) {
        let isThrottling = thermalState == .serious || thermalState == .critical
        if let moment = hotMoments.update(snapshot, isThrottling: isThrottling) {
            liveInsights.add(moment)
            insightsChanged = true
            saveInsights()
        }

        // Watts where the Mac reports them; otherwise how busy the CPU is.
        let load: Double?
        let kind: CoolingLog.LoadKind
        if let watts = snapshot.systemPower {
            load = watts
            kind = .watts
        } else {
            load = CPULoad.current().flatMap { cpuShare.update($0) }
            kind = .cpuShare
        }
        // macOS has the fans whenever MacFan isn't driving them, whatever mode is chosen.
        let controller: CoolingController? = if case .controlling = cooling.state { preferences.cooling.learningController } else { .macOS }
        if let sample = coolingSampler.add(snapshot, load: load, controller: controller) {
            liveInsights.cooling.add(sample, kind: kind)
            insightsChanged = true
            log.debug("Cooling sample: load \(sample.load, format: .fixed(precision: 1)), rise \(sample.rise, format: .fixed(precision: 1))")
            // A minute's sample isn't worth a disk write; an hour's are.
            if Date().timeIntervalSince(lastInsightsSave) >= 3600 { saveInsights() }
        }
    }

    private func saveInsights() {
        guard insightsChanged else { return }
        do {
            try insightsFile.save(liveInsights)
            insightsChanged = false
            lastInsightsSave = Date()
        } catch {
            log.error("Saving insights failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clearHotMoments() {
        liveInsights.clearMoments()
        insightsChanged = true
        displayRevision &+= 1
        saveInsights()
    }

    // MARK: Actions

    func setCoolingMode(_ mode: CoolingMode) {
        preferences.cooling.mode = mode
        refreshNow()
    }

    func setPowerProfilesEnabled(_ enabled: Bool) {
        preferences.powerProfiles.isEnabled = enabled
        if enabled, let isOnBattery {
            setCoolingMode(preferences.powerProfiles.mode(onBattery: isOnBattery))
        }
    }

    func enableAlerts(_ enabled: Bool) async {
        if enabled {
            preferences.alertsEnabled = await alerts.requestAuthorization()
        } else {
            preferences.alertsEnabled = false
        }
    }

    func applyDockIconPreference() {
        windows.update()
    }

    func rediscoverSensors() {
        Task {
            await monitor.discover()
            refreshNow()
        }
    }

    // MARK: Power source

    private func observePowerSource() {
        powerSourceChanged()
        // Fires on every battery percentage change too; `powerSourceChanged` ignores those.
        guard let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { AppModel.shared.powerSourceChanged() }
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSourceNotification = source
    }

    private func powerSourceChanged() {
        guard let onBattery = PowerSource.isOnBattery(), onBattery != isOnBattery else { return }
        let isLaunch = isOnBattery == nil
        isOnBattery = onBattery
        if preferences.powerProfiles.isEnabled {
            setCoolingMode(preferences.powerProfiles.mode(onBattery: onBattery))
        }
        if !isLaunch {
            Task {
                await monitor.invalidateBattery()
                refreshNow()
            }
        }
    }

    // MARK: System events

    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let model = AppModel.shared
                Task { await model.cooling.suspend() }
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let model = AppModel.shared
                model.activitySampling.pause()
                model.cooling.resume()
                model.refreshNow()
            }
        })
        // Picks up approval in System Settings → Login Items as soon as the user comes back.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let model = AppModel.shared
                Task { await model.helper.refresh() }
            }
        })
    }
}

struct MenuBarContent: Equatable {
    let symbol: String
    let text: String?
}

// MARK: - Diagnostics

extension AppModel {
    /// Everything `DiagnosticsReport` can't find out alone: MacFan's own state and recent log.
    func diagnosticsReport() async -> String {
        let cooling = preferences.cooling
        let profiles = preferences.powerProfiles
        var details: [DiagnosticsReport.Detail] = [
            ("Helper", String(describing: helper.status)),
            ("Fan control", self.cooling.state.logDescription),
            ("Cooling mode", cooling.mode.rawValue),
            ("Curve", cooling.preset == .custom
                ? "custom: " + cooling.customCurve.points.map { "\(Int($0.temperature))°=\(Int(($0.speed * 100).rounded()))%" }.joined(separator: " ")
                : cooling.preset.rawValue),
            ("Follows", String(describing: cooling.source)),
            ("Fixed speed", "\(Int((cooling.fixedSpeed * 100).rounded()))%"),
            ("Power profiles", profiles.isEnabled ? "battery \(profiles.onBattery.rawValue), adapter \(profiles.onAdapter.rawValue)" : "off"),
            ("Update every", "\(preferences.refreshInterval) s"),
        ]
        if let error = helper.lastError { details.append(("Helper error", Self.redacted(error))) }
        return await DiagnosticsReport.make(monitor: monitor, appVersion: "\(updates.currentVersion)", details: details, log: Self.recentLog())
    }

    /// MacFan's own log from the last two hours, with the home folder and user name hidden.
    private static func recentLog() -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let since = store.position(date: Date().addingTimeInterval(-2 * 3600))
        let predicate = NSPredicate(format: "subsystem == %@", "io.github.alvinmr.MacFan")
        guard let entries = try? store.getEntries(at: since, matching: predicate) else { return [] }
        let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        let lines = entries.compactMap { $0 as? OSLogEntryLog }.map { entry in
            "\(entry.date.formatted(time)) [\(entry.category)] \(redacted(entry.composedMessage))"
        }
        return Array(lines.suffix(300))
    }

    private static func redacted(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: NSUserName(), with: "<user>")
    }
}

extension FanControlEngine.State {
    /// Without the speed, so it only changes when the state does.
    var logDescription: String {
        switch self {
        case .system: "macOS in control"
        case .emergency: "macOS in control (part critically hot)"
        case .noData: "macOS in control (no temperature data)"
        case .controlling: "MacFan in control"
        case .needsHelper: "waiting for the helper"
        case .failed(let message): "failed: \(message)"
        }
    }
}
