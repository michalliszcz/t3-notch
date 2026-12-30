import AppKit
import Foundation
import IOKit.hid
import OSLog
import Observation
import SwiftUI
import T3NotchCore

@MainActor
@Observable
final class NotchStore {
    var snapshot: DashboardSnapshot = DashboardSnapshot()
    private let defaults: UserDefaults?
    var display: NotchDisplaySettings {
        didSet {
            guard oldValue != display else { return }
            if let defaults { display.save(to: defaults) }
            if let alert = activeEventAlert, !display.showsBanner(for: alert.kind) {
                clearEventBanner()
            }
        }
    }

    var dashboard: DashboardSnapshot {
        display.dashboard(snapshot, now: now, dismissed: dismissedUploadKeys)
    }

    var barDashboard: DashboardSnapshot {
        display.dashboard(snapshot, now: now, dismissed: dismissedUploadKeys, compact: true)
    }

    var onOpenSettings: (() -> Void)?
    var isHovered: Bool = false
    var isClickExpanded: Bool = false
    var isEventExpanded: Bool = false
    var activeEventAlert: NotchEventAlert? = nil
    var isPinned: Bool = false {
        didSet {
            onExpansionChanged?()
        }
    }
    /// Zwinięcie/rozwinięcie Settled to wybór użytkownika: trzymamy go między wysunięciami i restartami.
    var showSettledSection: Bool {
        didSet {
            defaults?.set(showSettledSection, forKey: "t3notch.showSettled")
        }
    }
    /// Starsze nierozliczone wątki Gotowe (>= 24h) startują zwinięte, żeby nie zaśmiecały bieżących zadań.
    var showOlderDoneSection: Bool = false
    var isScreenSleeping: Bool = false {
        didSet {
            guard oldValue != isScreenSleeping else { return }
            syncSuspensionState()
            onSleepStateChanged?()
        }
    }
    var isNotchHidden: Bool {
        didSet {
            guard oldValue != isNotchHidden else { return }
            defaults?.set(isNotchHidden, forKey: "t3notch.isHidden")
            syncSuspensionState()
            onVisibilityChanged?()
        }
    }
    var isMX4HapticsEnabled: Bool {
        didSet {
            guard oldValue != isMX4HapticsEnabled else { return }
            defaults?.set(isMX4HapticsEnabled, forKey: "t3notch.mx4HapticsEnabled")
        }
    }
    var decisionHapticWaveform: MX4HapticWaveform? {
        didSet {
            guard oldValue != decisionHapticWaveform else { return }
            defaults?.set(decisionHapticWaveform.map { Int($0.rawValue) } ?? -1, forKey: "t3notch.hapticDecisionWaveform")
        }
    }
    var completedHapticWaveform: MX4HapticWaveform? {
        didSet {
            guard oldValue != completedHapticWaveform else { return }
            defaults?.set(completedHapticWaveform.map { Int($0.rawValue) } ?? -1, forKey: "t3notch.hapticCompletedWaveform")
        }
    }
    var hapticStatus: HapticDeviceStatus? {
        didSet { if oldValue != hapticStatus { onHapticStatusChanged?() } }
    }
    var onHapticStatusChanged: (() -> Void)?
    var isCheckingMouse = false

    var hapticStatusText: String {
        switch hapticStatus {
        case nil: L10n.pick("Checking mouse…", pl: "Sprawdzam myszkę…")
        case .ready(let device): device.name
        case .inputMonitoringRequired: L10n.pick("Input Monitoring required", pl: "Brak zgody macOS na dostęp do myszki")
        case .restartRequired: L10n.pick("Reopen T3 Notch to refresh access", pl: "Uruchom T3 Notch ponownie, żeby odświeżyć dostęp")
        case .notDetected: L10n.pick("No haptic mouse detected", pl: "Nie wykryto myszki z haptyką")
        case .notResponding: L10n.pick("Mouse did not respond", pl: "Myszka nie odpowiedziała")
        }
    }

    var inputMonitoringButtonTitle: String {
        L10n.pick("Open Input Monitoring…", pl: "Monitorowanie wprowadzania…")
    }

    var hapticsConfig: HapticFeedbackConfig {
        HapticFeedbackConfig(
            isEnabled: isMX4HapticsEnabled,
            decisionWaveform: decisionHapticWaveform,
            completedWaveform: completedHapticWaveform
        )
    }
    var isFullscreenHidden: Bool = false
    var now: Date = Date()

    /// Zdalny host Studio (opcjonalny, jawnie skonfigurowany w `t3notch.remoteHost`)
    let remoteHostAlias: String?
    var isRemoteStudioConnected: Bool = false
    var connectedRemoteEnvironmentLabels: [String] = []

    /// Optymistyczny stan po kliknięciu Settle / Un-settle (reakcja w 0 ms przed zapisem do WAL)
    var optimisticallySettledIds: Set<String> = []
    var optimisticallyUnsettledIds: Set<String> = []
    var queuedSettleAtTurnEndIds: Set<String> = []
    /// Ręcznie zamknięte ukończone wrzuty (`id|completedAtEpoch`)
    var dismissedUploadKeys: Set<String> = []

    var onVisibilityChanged: (() -> Void)?
    var onSleepStateChanged: (() -> Void)?
    var onExpansionChanged: (() -> Void)?

    var isExpanded: Bool {
        isPinned || isHovered || isClickExpanded || isEventExpanded
    }

    var showsAlertOnly: Bool {
        NotchDrawerContent.showsAlertOnly(
            hasAlert: activeEventAlert != nil,
            isHovered: isHovered,
            isClickExpanded: isClickExpanded,
            isEventExpanded: isEventExpanded,
            isPinned: isPinned
        )
    }

    var displayedActiveThreads: [T3ThreadSummary] {
        var list = snapshot.activeThreads.filter { !optimisticallySettledIds.contains($0.id) }
        for item in snapshot.recentCompletedThreads where optimisticallyUnsettledIds.contains(item.id) {
            if !list.contains(where: { $0.id == item.id }) {
                list.append(T3ThreadSummary(
                    id: item.id,
                    environmentId: item.environmentId,
                    title: item.title,
                    projectTitle: item.projectTitle,
                    modelLabel: item.modelLabel,
                    badge: item.badge,
                    startedAt: item.startedAt,
                    updatedAt: item.updatedAt,
                    activeDetail: item.activeDetail,
                    backgroundTaskCount: item.backgroundTaskCount,
                    isSettled: false,
                    sourceHostLabel: item.sourceHostLabel,
                    hasActiveGoal: item.hasActiveGoal,
                    projectMonogram: item.projectMonogram
                ))
            }
        }
        list.sort { lhs, rhs in
            if lhs.badge.sortRank != rhs.badge.sortRank {
                return lhs.badge.sortRank < rhs.badge.sortRank
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        return list
    }

    var displayedSettledThreads: [T3ThreadSummary] {
        guard display[.settled] else { return [] }
        var list = snapshot.recentCompletedThreads.filter { !optimisticallyUnsettledIds.contains($0.id) }
        for item in snapshot.activeThreads where optimisticallySettledIds.contains(item.id) {
            if !list.contains(where: { $0.id == item.id }) {
                list.insert(T3ThreadSummary(
                    id: item.id,
                    environmentId: item.environmentId,
                    title: item.title,
                    projectTitle: item.projectTitle,
                    modelLabel: item.modelLabel,
                    badge: .done,
                    startedAt: item.startedAt,
                    updatedAt: item.updatedAt,
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: true,
                    sourceHostLabel: item.sourceHostLabel,
                    hasActiveGoal: item.hasActiveGoal,
                    projectMonogram: item.projectMonogram
                ), at: 0)
            }
        }
        return list
    }

    var threadGroups: (primary: [T3ThreadSummary], olderDone: [T3ThreadSummary]) {
        display.threadGroups(displayedActiveThreads, now: now, keepInlineIds: optimisticallyUnsettledIds)
    }

    var unsettledDoneThreads: [T3ThreadSummary] {
        threadGroups.primary.filter { $0.badge == .done && canSettle($0) }
    }

    var settleableOlderDoneThreads: [T3ThreadSummary] {
        threadGroups.olderDone.filter { canSettle($0) }
    }

    func isLocalUpload(_ upload: UploadActivity) -> Bool {
        upload.environmentId == nil
            || upload.environmentId?.isEmpty == true
            || localSnapshot.environmentId.isEmpty
            || upload.environmentId == localSnapshot.environmentId
    }

    func dismissCompletedUpload(_ upload: UploadActivity) {
        guard upload.isCompleted else { return }
        let key = upload.dismissKey
        performAnimatedStateChange(expanding: true) {
            dismissedUploadKeys.insert(key)
        }
        if isLocalUpload(upload) {
            let reader = collector.queuesReader
            let id = upload.id
            Task.detached(priority: .utility) {
                reader.removeCompletedUploadState(id: id)
            }
        }
    }

    static let hasLocalQueues = StudioQueuesReader().hasConfiguredLocalQueues

    private let collector = SnapshotCollector()
    private let desktopCacheReader = T3DesktopCacheReader()
    private let organizeClient = T3OrganizeClient()
    private let mx4Haptics = MXMasterHapticsController()
    private var localSnapshot = DashboardSnapshot()
    private var desktopRemoteSnapshots: [RemoteEnvironmentSnapshot] = []
    private var seededRemoteEnvIds: Set<String> = []
    private var remoteSnapshot: DashboardSnapshot? = nil
    private var remoteStream: RemoteStudioStream?
    private var remoteClearTask: Task<Void, Never>?
    private var watcher: DirectoryWatcher?
    private var loopTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var eventDismissTask: Task<Void, Never>?
    private var previousBadges: [String: ThreadBadgeKind]? = nil
    private var lastUploadsCheck: Date = .distantPast
    private var lastClockTick: Date = .distantPast
    private var cachedUploads: [UploadActivity] = []
    private var isRefreshing = false
    private var hasPendingRefresh = false

    /// Previews use nil to avoid reading or changing the user's settings.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        self.display = defaults.map(NotchDisplaySettings.init(defaults:)) ?? .init()
        defaults?.removeObject(forKey: "t3notch.isPinned")
        self.isPinned = false
        self.showSettledSection = defaults?.bool(forKey: "t3notch.showSettled") ?? false
        self.isNotchHidden = defaults?.bool(forKey: "t3notch.isHidden") ?? false
        self.isMX4HapticsEnabled = defaults?.bool(forKey: "t3notch.mx4HapticsEnabled") ?? false
        self.decisionHapticWaveform = Self.loadStoredWaveform(
            defaults: defaults,
            key: "t3notch.hapticDecisionWaveform",
            defaultValue: .happyAlert
        )
        self.completedHapticWaveform = Self.loadStoredWaveform(
            defaults: defaults,
            key: "t3notch.hapticCompletedWaveform",
            defaultValue: .completed
        )
        self.remoteHostAlias = defaults == nil ? nil : RemoteStudioConfig.detectRemoteHostAlias()
    }

    private static func loadStoredWaveform(
        defaults: UserDefaults?,
        key: String,
        defaultValue: MX4HapticWaveform
    ) -> MX4HapticWaveform? {
        guard let defaults, defaults.object(forKey: key) != nil else { return defaultValue }
        let raw = defaults.integer(forKey: key)
        if raw < 0 { return nil }
        return MX4HapticWaveform(rawValue: UInt8(clamping: raw)) ?? defaultValue
    }

    func refreshDetectedHapticDevice() {
        guard !isCheckingMouse else { return }
        isCheckingMouse = true
        mx4Haptics.probeStatus { [weak self] result in
            Task { @MainActor [weak self] in
                self?.isCheckingMouse = false
                self?.hapticStatus = result
            }
        }
    }

    /// Access can only be requested by clicking the permission button in this app.
    func openInputMonitoringSettings() {
        guard hapticStatus == .inputMonitoringRequired else { return }
        if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            refreshDetectedHapticDevice()
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func testHaptic(waveform: MX4HapticWaveform? = nil) {
        let target = waveform ?? decisionHapticWaveform ?? completedHapticWaveform ?? .happyAlert
        mx4Haptics.playAsync(waveform: target) { [weak self] result in
            Task { @MainActor [weak self] in self?.hapticStatus = result }
        }
    }

    func start() {
        if isMX4HapticsEnabled { refreshDetectedHapticDevice() }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let candidateQueueDirs = [
            home.appendingPathComponent(".local/state/resolve-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/gpu-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/mp-wrzut/aktywne"),
        ]
        let ensureDirs = candidateQueueDirs.filter { fm.fileExists(atPath: $0.deletingLastPathComponent().path) }
        let desktopReader = self.desktopCacheReader
        let watchedURLs = [
            home.appendingPathComponent(".t3/userdata"),
            home.appendingPathComponent(".t3/userdata/statev2.sqlite-wal"),
            desktopReader.levelDBDir,
            home.appendingPathComponent(".resolve-lock"),
            home.appendingPathComponent(".local/state/resolve-kolejka"),
            home.appendingPathComponent(".local/state/resolve-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/eksport-dostawa"),
            home.appendingPathComponent(".local/state/gpu-kolejka"),
            home.appendingPathComponent(".local/state/gpu-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/mp-wrzut"),
            home.appendingPathComponent(".local/state/mp-wrzut/aktywne"),
        ]
        watcher = DirectoryWatcher(
            urls: watchedURLs,
            ensureDirectories: ensureDirs,
            dynamicURLProvider: {
                desktopReader.activeWALFileURL().map { [$0] } ?? []
            }
        ) { [weak self] in
            self?.refreshNow(forceUploads: false)
        }

        if let host = remoteHostAlias {
            let stream = RemoteStudioStream(
                host: host,
                onSnapshot: { [weak self] remoteSnap in
                    Task { @MainActor [weak self] in
                        self?.handleRemoteSnapshot(remoteSnap)
                    }
                },
                onConnectionStateChanged: { [weak self] connected in
                    Task { @MainActor [weak self] in
                        self?.handleRemoteConnectionChanged(connected)
                    }
                }
            )
            self.remoteStream = stream
            stream.start()
        }

        if isScreenSleeping || isNotchHidden {
            watcher?.setPaused(true)
            remoteStream?.setSuspended(true)
        } else {
            refreshNow(forceUploads: true)
            startAdaptiveLoop()
        }
    }

    private func syncSuspensionState() {
        let suspended = isScreenSleeping || isNotchHidden
        remoteStream?.setSuspended(suspended)
        watcher?.setPaused(suspended)
        if suspended {
            loopTask?.cancel()
            loopTask = nil
        } else if watcher != nil {
            watcher?.rebindMissingSources()
            refreshNow(forceUploads: true)
            if loopTask == nil {
                startAdaptiveLoop()
            }
        }
    }

    private func handleRemoteConnectionChanged(_ connected: Bool) {
        isRemoteStudioConnected = connected
        remoteClearTask?.cancel()
        if !connected {
            // Jeśli Studio pozostaje nieosiągalne >12 s, czyścimy nieaktualny stan zdalny
            remoteClearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled, let self, !self.isRemoteStudioConnected else { return }
                self.remoteSnapshot = nil
                self.applyCombinedSnapshot(checkTime: Date(), allowAlerts: false)
            }
        }
    }

    private func handleRemoteSnapshot(_ remoteSnap: DashboardSnapshot) {
        remoteClearTask?.cancel()
        let isFirstForEnv = !seededRemoteEnvIds.contains(remoteSnap.environmentId)
        remoteSnapshot = remoteSnap
        isRemoteStudioConnected = true
        // Pierwszy odbiór ze Studio po starcie nie wyzwala fałszywego alertu dla starych ukończonych wątków
        if isFirstForEnv && !remoteSnap.environmentId.isEmpty {
            seededRemoteEnvIds.insert(remoteSnap.environmentId)
            for t in remoteSnap.activeThreads + remoteSnap.recentCompletedThreads {
                previousBadges?[t.id] = t.badge
            }
        }
        applyCombinedSnapshot(checkTime: Date(), allowAlerts: !isFirstForEnv)
    }

    private func startAdaptiveLoop() {
        loopTask?.cancel()
        guard !isScreenSleeping, !isNotchHidden else {
            loopTask = nil
            return
        }
        loopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.isScreenSleeping || self.isNotchHidden {
                    break
                }
                let checkDate = Date()
                let hasSubMin = self.isExpanded && self.snapshot.hasSubMinuteTimers(at: checkDate)
                let idle = self.snapshot.isCompletelyIdle
                // DirectoryWatcher handles instant WAL updates; keep fallback safety polling gentle for battery.
                let sleepNs: UInt64 = hasSubMin ? 1_000_000_000 : (idle ? 30_000_000_000 : 12_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
                guard !Task.isCancelled, !self.isScreenSleeping, !self.isNotchHidden else { break }

                let current = Date()
                if hasSubMin || current.timeIntervalSince(self.lastClockTick) >= 15.0 {
                    if self.isExpanded || !idle {
                        self.now = current
                        self.lastClockTick = current
                    }
                }
                self.refreshNow(forceUploads: false)
            }
        }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        remoteStream?.stop()
        remoteStream = nil
        remoteClearTask?.cancel()
        remoteClearTask = nil
        loopTask?.cancel()
        loopTask = nil
        hoverTask?.cancel()
        hoverTask = nil
        eventDismissTask?.cancel()
        eventDismissTask = nil
        mx4Haptics.stop()
        let client = organizeClient
        Task {
            await client.shutdown()
        }
    }

    // MARK: - Auto-wysuwanie Notcha na zdarzenia sesji (thread completed / input / approval / failed)

    func presentEventAlert(_ alert: NotchEventAlert) {
        if isMX4HapticsEnabled {
            mx4Haptics.trigger(for: alert.kind, config: hapticsConfig) { [weak self] result in
                // No thread, project or device identifiers in diagnostics.
                let log = Logger(subsystem: "dev.t3notch.app", category: "Haptics")
                log.info("Notification result: \(result.diagnostic, privacy: .public)")
                Task { @MainActor [weak self] in self?.hapticStatus = result }
            }
        }
        guard display.showsBanner(for: alert.kind) else { return }
        eventDismissTask?.cancel()
        performAnimatedStateChange(expanding: true) {
            activeEventAlert = alert
            isEventExpanded = true
        }
        onExpansionChanged?()

        let holdNs = UInt64(alert.kind.autoDismissSeconds * 1_000_000_000)
        eventDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: holdNs)
            guard !Task.isCancelled, let self else { return }
            while !Task.isCancelled && self.isHovered {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
            guard !Task.isCancelled else { return }
            let was = self.isExpanded
            self.performAnimatedStateChange(expanding: false) {
                self.isEventExpanded = false
                if !self.isPinned {
                    self.activeEventAlert = nil
                }
            }
            if was != self.isExpanded {
                self.onExpansionChanged?()
            }
        }
    }

    func clearEventBanner() {
        eventDismissTask?.cancel()
        performAnimatedStateChange(expanding: false) {
            activeEventAlert = nil
            isEventExpanded = false
        }
        onExpansionChanged?()
    }

    // MARK: - Settle / Un-settle (1:1 z T3 Code, lokalnie oraz zdalnie przez SSH gdy połączony)

    private func isSSHRemoteThread(_ thread: T3ThreadSummary) -> Bool {
        guard remoteHostAlias != nil,
              isRemoteStudioConnected,
              let remoteEnv = remoteSnapshot?.environmentId,
              !remoteEnv.isEmpty else {
            return false
        }
        return thread.environmentId == remoteEnv && thread.environmentId != localSnapshot.environmentId
    }

    func canSettle(_ thread: T3ThreadSummary) -> Bool {
        if thread.environmentId == localSnapshot.environmentId || localSnapshot.environmentId.isEmpty {
            return true
        }
        return isSSHRemoteThread(thread)
    }

    func settleThread(_ thread: T3ThreadSummary) {
        guard canSettle(thread) else { return }
        let tid = thread.id
        let isRunningNow = thread.badge.isActivelyRunning
        let remote = isSSHRemoteThread(thread)
        let host = remoteHostAlias

        performAnimatedStateChange(expanding: true) {
            optimisticallyUnsettledIds.remove(tid)
            if activeEventAlert?.thread.id == tid {
                activeEventAlert = nil
                isEventExpanded = false
            }
            if isRunningNow {
                queuedSettleAtTurnEndIds.insert(tid)
            } else {
                optimisticallySettledIds.insert(tid)
            }
        }
        onExpansionChanged?()

        let client = organizeClient
        Task {
            do {
                if remote, let host {
                    try await RemoteStudioClient.runRemoteOrganize(host: host, threadIds: [tid], action: .settle)
                } else {
                    try await client.organize(threadId: tid, action: .settle)
                }
                self.refreshNow(forceUploads: false)
            } catch {
                self.performAnimatedStateChange(expanding: true) {
                    self.optimisticallySettledIds.remove(tid)
                    self.queuedSettleAtTurnEndIds.remove(tid)
                }
            }
        }
    }

    func unsettleThread(_ thread: T3ThreadSummary) {
        guard canSettle(thread) else { return }
        let tid = thread.id
        let remote = isSSHRemoteThread(thread)
        let host = remoteHostAlias

        performAnimatedStateChange(expanding: true) {
            optimisticallySettledIds.remove(tid)
            queuedSettleAtTurnEndIds.remove(tid)
            optimisticallyUnsettledIds.insert(tid)
        }

        let client = organizeClient
        Task {
            do {
                if remote, let host {
                    try await RemoteStudioClient.runRemoteOrganize(host: host, threadIds: [tid], action: .unsettle)
                } else {
                    try await client.organize(threadId: tid, action: .unsettle)
                }
                self.refreshNow(forceUploads: false)
            } catch {
                self.performAnimatedStateChange(expanding: true) {
                    self.optimisticallyUnsettledIds.remove(tid)
                }
            }
        }
    }

    func settleAllDoneThreads() {
        settleThreads(unsettledDoneThreads)
    }

    func settleAllOlderDoneThreads() {
        settleThreads(settleableOlderDoneThreads)
    }

    private func settleThreads(_ targets: [T3ThreadSummary]) {
        guard !targets.isEmpty else { return }
        let localIds = targets.filter { !isSSHRemoteThread($0) }.map(\.id)
        let remoteIds = targets.filter { isSSHRemoteThread($0) }.map(\.id)
        let allIds = targets.map(\.id)
        let host = remoteHostAlias

        performAnimatedStateChange(expanding: true) {
            if let alertTid = activeEventAlert?.thread.id, allIds.contains(alertTid) {
                activeEventAlert = nil
                isEventExpanded = false
            }
            for tid in allIds {
                optimisticallyUnsettledIds.remove(tid)
                optimisticallySettledIds.insert(tid)
            }
        }
        onExpansionChanged?()

        let client = organizeClient
        Task {
            do {
                if !localIds.isEmpty {
                    try await client.organizeBatch(threadIds: localIds, action: .settle)
                }
                if !remoteIds.isEmpty, let host {
                    try await RemoteStudioClient.runRemoteOrganize(host: host, threadIds: remoteIds, action: .settle)
                }
            } catch {
                self.performAnimatedStateChange(expanding: true) {
                    for tid in allIds {
                        self.optimisticallySettledIds.remove(tid)
                    }
                }
            }
            self.refreshNow(forceUploads: false)
        }
    }

    // MARK: - Expansion & Pointer

    private func performAnimatedStateChange(expanding: Bool, _ body: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(.easeOut(duration: 0.14)) {
                body()
            }
        } else {
            let spring: Animation = expanding
                ? .spring(response: 0.32, dampingFraction: 0.87)
                : .spring(response: 0.26, dampingFraction: 0.94)
            withAnimation(spring) {
                body()
            }
        }
    }

    func expandByClick() {
        hoverTask?.cancel()
        if isClickExpanded && !isPinned {
            collapseTransientExpansion()
            return
        }
        let was = isExpanded
        performAnimatedStateChange(expanding: true) {
            isClickExpanded = true
        }
        if was != isExpanded {
            onExpansionChanged?()
        }
    }

    func togglePin() {
        if isPinned {
            let was = isExpanded
            performAnimatedStateChange(expanding: false) {
                isPinned = false
                isClickExpanded = false
                isEventExpanded = false
                isHovered = false
            }
            if was != isExpanded {
                onExpansionChanged?()
            }
        } else {
            let was = isExpanded
            performAnimatedStateChange(expanding: true) {
                isPinned = true
            }
            if was != isExpanded {
                onExpansionChanged?()
            }
        }
    }

    func toggleSettledSection() {
        performAnimatedStateChange(expanding: true) {
            showSettledSection.toggle()
        }
    }

    func toggleOlderDoneSection() {
        performAnimatedStateChange(expanding: true) {
            showOlderDoneSection.toggle()
        }
    }

    func dismissFromOutsideClick() {
        hoverTask?.cancel()
        eventDismissTask?.cancel()
        guard isExpanded || activeEventAlert != nil else { return }
        performAnimatedStateChange(expanding: false) {
            isHovered = false
            isClickExpanded = false
            isEventExpanded = false
            isPinned = false
            activeEventAlert = nil
        }
        onExpansionChanged?()
    }

    func forceCollapseAll() {
        hoverTask?.cancel()
        eventDismissTask?.cancel()
        guard isExpanded else { return }
        performAnimatedStateChange(expanding: false) {
            isHovered = false
            isClickExpanded = false
            isEventExpanded = false
            isPinned = false
            activeEventAlert = nil
        }
        onExpansionChanged?()
    }

    func collapseTransientExpansion() {
        hoverTask?.cancel()
        eventDismissTask?.cancel()
        let wasExpanded = isExpanded
        performAnimatedStateChange(expanding: false) {
            isHovered = false
            isClickExpanded = false
            isEventExpanded = false
            activeEventAlert = nil
        }
        if wasExpanded != isExpanded {
            onExpansionChanged?()
        }
    }

    func setPointerInside(_ inside: Bool) {
        hoverTask?.cancel()
        if inside {
            if !isHovered {
                hoverTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 55_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.now = Date()
                    self.performAnimatedStateChange(expanding: true) {
                        self.isHovered = true
                    }
                    self.onExpansionChanged?()
                }
            }
        } else {
            if isHovered {
                hoverTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 165_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.performAnimatedStateChange(expanding: false) {
                        self.isHovered = false
                    }
                    self.onExpansionChanged?()
                }
            }
        }
    }

    func refreshNow(forceUploads: Bool) {
        if isRefreshing {
            hasPendingRefresh = true
            return
        }
        isRefreshing = true
        hasPendingRefresh = false

        let checkTime = Date()
        let shouldScanUploads = Self.hasLocalQueues && (forceUploads || checkTime.timeIntervalSince(lastUploadsCheck) >= 6.0)
        let prevUploads = cachedUploads
        let collector = self.collector
        let desktopReader = self.desktopCacheReader

        Task {
            let (nextLocal, nextDesktopRemotes) = await Self.collectOffMain(
                collector: collector,
                desktopCacheReader: desktopReader,
                now: checkTime,
                includeUploads: shouldScanUploads,
                previousUploads: prevUploads
            )
            if shouldScanUploads {
                self.lastUploadsCheck = checkTime
            }
            if self.cachedUploads != nextLocal.uploads {
                self.cachedUploads = nextLocal.uploads
            }

            self.localSnapshot = nextLocal
            self.desktopRemoteSnapshots = nextDesktopRemotes
            var seededNewEnv = false
            for remote in nextDesktopRemotes where !remote.environmentId.isEmpty {
                if self.seededRemoteEnvIds.insert(remote.environmentId).inserted {
                    seededNewEnv = true
                    for t in remote.snapshot.activeThreads + remote.snapshot.recentCompletedThreads {
                        self.previousBadges?[t.id] = t.badge
                    }
                }
            }
            self.applyCombinedSnapshot(checkTime: checkTime, allowAlerts: !seededNewEnv)

            self.isRefreshing = false
            if self.hasPendingRefresh {
                self.hasPendingRefresh = false
                self.refreshNow(forceUploads: false)
            }
        }
    }

    private func applyCombinedSnapshot(checkTime: Date, allowAlerts: Bool) {
        var remotes: [RemoteEnvironmentSnapshot] = []
        if let sshSnap = remoteSnapshot, !sshSnap.environmentId.isEmpty {
            let label = remoteHostAlias.map { RemoteStudioConfig.remoteDisplayLabel(hostAlias: $0) } ?? "Remote"
            remotes.append(RemoteEnvironmentSnapshot(environmentId: sshSnap.environmentId, label: label, snapshot: sshSnap))
        }
        remotes.append(contentsOf: desktopRemoteSnapshots)

        let nextSnapshot = DashboardSnapshot.merged(local: localSnapshot, remotes: remotes)

        var seenLabels = Set<String>()
        var labels: [String] = []
        for r in remotes where r.environmentId != localSnapshot.environmentId {
            if seenLabels.insert(r.environmentId).inserted {
                labels.append(r.label)
            }
        }
        if self.connectedRemoteEnvironmentLabels != labels {
            self.connectedRemoteEnvironmentLabels = labels
        }

        let activeIdsInDB = Set(nextSnapshot.activeThreads.map(\.id))
        let settledIdsInDB = Set(nextSnapshot.recentCompletedThreads.map(\.id))
        self.optimisticallySettledIds.subtract(settledIdsInDB)
        self.optimisticallyUnsettledIds.subtract(activeIdsInDB)
        self.queuedSettleAtTurnEndIds.subtract(settledIdsInDB)
        if !self.dismissedUploadKeys.isEmpty {
            let liveDoneKeys = Set(nextSnapshot.completedUploads.map(\.dismissKey))
            self.dismissedUploadKeys.formIntersection(liveDoneKeys)
        }

        let (updatedBadges, detectedAlert) = NotchEventDetector.detectTransition(
            previousBadges: self.previousBadges,
            currentSnapshot: nextSnapshot,
            now: checkTime
        )
        self.previousBadges = updatedBadges

        if !self.snapshot.hasSameVisibleContent(as: nextSnapshot) {
            self.snapshot = nextSnapshot
            self.now = checkTime
            self.lastClockTick = checkTime
        }

        if allowAlerts, let alert = detectedAlert, !self.isScreenSleeping, !self.isNotchHidden {
            self.presentEventAlert(alert)
        }
    }

    @concurrent
    private static func collectOffMain(
        collector: SnapshotCollector,
        desktopCacheReader: T3DesktopCacheReader,
        now: Date,
        includeUploads: Bool,
        previousUploads: [UploadActivity]
    ) async -> (DashboardSnapshot, [RemoteEnvironmentSnapshot]) {
        let local = collector.collect(now: now, includeUploads: includeUploads, previousUploads: previousUploads)
        let desktopRemotes = desktopCacheReader.readRemoteEnvironments(excluding: local.environmentId, now: now)
        return (local, desktopRemotes)
    }
}
