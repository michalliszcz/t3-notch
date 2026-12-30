import AppKit
import Foundation
import SwiftUI
import T3NotchCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = NotchStore()
    private var windowController: NotchWindowController!
    private var statusItem: NSStatusItem!
    private lazy var settingsWindow = NotchSettingsWindow(store: store)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        windowController = NotchWindowController(store: store)
        store.onOpenSettings = { [weak self] in self?.showSettings() }
        setupStatusBarMenu()
        store.onHapticStatusChanged = { [weak self] in self?.updateHapticMenu() }
        store.start()
        windowController.show()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.isScreenSleeping = true
            }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.isScreenSleeping = false
                self?.store.refreshNow(forceUploads: true)
                self?.windowController.repositionOnPrimaryScreen()
            }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.isScreenSleeping = false
                self?.store.refreshNow(forceUploads: true)
                self?.windowController.repositionOnPrimaryScreen()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
    }

    private func setupStatusBarMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = makeMenuBarIcon()
            button.toolTip = L10n.pick("T3 Notch - T3 Code thread status", pl: "T3 Notch - status wątków T3 Code")
        }

        let menu = NSMenu()
        let envStatusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        envStatusLine.isEnabled = false
        envStatusLine.tag = 901
        envStatusLine.isHidden = true
        menu.addItem(envStatusLine)

        let envSeparator = NSMenuItem.separator()
        envSeparator.tag = 904
        envSeparator.isHidden = true
        menu.addItem(envSeparator)

        let settings = NSMenuItem(
            title: L10n.pick("Settings…", pl: "Ustawienia…"),
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settings.target = self
        menu.addItem(settings)

        let togglePin = NSMenuItem(title: L10n.pick("Pin open panel", pl: "Przypnij otwarty panel"), action: #selector(togglePinned), keyEquivalent: "p")
        togglePin.target = self
        togglePin.tag = 902
        menu.addItem(togglePin)

        let toggleHide = NSMenuItem(title: L10n.pick("Hide notch on screen", pl: "Ukryj notch na ekranie"), action: #selector(toggleHidden), keyEquivalent: "h")
        toggleHide.target = self
        toggleHide.tag = 903
        menu.addItem(toggleHide)

        let hapticsRoot = NSMenuItem(title: L10n.pick("Mouse haptics (Logitech)", pl: "Haptyka myszki (Logitech)"), action: nil, keyEquivalent: "")
        hapticsRoot.tag = 905
        hapticsRoot.submenu = buildHapticsSubmenu()
        menu.addItem(hapticsRoot)

        menu.addItem(.separator())

        let openT3 = NSMenuItem(title: L10n.pick("Open T3 Code", pl: "Otwórz T3 Code"), action: #selector(openT3App), keyEquivalent: "o")
        openT3.target = self
        menu.addItem(openT3)

        let refreshItem = NSMenuItem(title: L10n.pick("Refresh now", pl: "Odśwież teraz"), action: #selector(forceRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.pick("Quit T3 Notch", pl: "Zakończ T3 Notch"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        statusItem.menu = menu
    }

    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.setStroke()
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 5.8
            for idx in 0..<8 {
                let start = CGFloat(idx) * 45.0 - 11.0
                let end = start + 22.0
                let arc = NSBezierPath()
                arc.lineWidth = 1.6
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end)
                arc.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    @objc private func showSettings() {
        settingsWindow.present()
    }

    @objc private func togglePinned() {
        store.togglePin()
    }

    private func buildHapticsSubmenu() -> NSMenu {
        let sub = NSMenu()
        sub.delegate = self

        let enableItem = NSMenuItem(
            title: L10n.pick("Enable haptics", pl: "Włącz haptykę"),
            action: #selector(toggleMX4Haptics),
            keyEquivalent: ""
        )
        enableItem.target = self
        enableItem.tag = 910
        sub.addItem(enableItem)

        let deviceItem = NSMenuItem(
            title: L10n.pick("Checking mouse...", pl: "Sprawdzanie myszki..."),
            action: nil,
            keyEquivalent: ""
        )
        deviceItem.isEnabled = false
        deviceItem.tag = 911
        sub.addItem(deviceItem)

        let permission = NSMenuItem(
            title: store.inputMonitoringButtonTitle, action: #selector(openInputMonitoring), keyEquivalent: ""
        )
        permission.tag = 915
        permission.isHidden = true
        permission.target = self
        sub.addItem(permission)

        sub.addItem(.separator())

        let decisionItem = NSMenuItem(
            title: L10n.pick("Decision / attention", pl: "Decyzja / uwaga"),
            action: nil,
            keyEquivalent: ""
        )
        decisionItem.tag = 912
        decisionItem.submenu = buildWaveformMenu(action: #selector(selectDecisionWaveform(_:)), baseTag: 920)
        sub.addItem(decisionItem)

        let completedItem = NSMenuItem(
            title: L10n.pick("Thread completed", pl: "Ukończony wątek"),
            action: nil,
            keyEquivalent: ""
        )
        completedItem.tag = 913
        completedItem.submenu = buildWaveformMenu(action: #selector(selectCompletedWaveform(_:)), baseTag: 940)
        sub.addItem(completedItem)

        sub.addItem(.separator())

        let testItem = NSMenuItem(
            title: L10n.pick("Test vibration", pl: "Testuj wibrację"),
            action: #selector(testHapticVibration),
            keyEquivalent: ""
        )
        testItem.target = self
        testItem.tag = 914
        sub.addItem(testItem)

        return sub
    }

    private func buildWaveformMenu(action: Selector, baseTag: Int) -> NSMenu {
        let menu = NSMenu()
        for (idx, wf) in MX4HapticWaveform.menuChoices.enumerated() {
            let item = NSMenuItem(title: wf.displayName, action: action, keyEquivalent: "")
            item.target = self
            item.tag = baseTag + idx
            item.representedObject = Int(wf.rawValue)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let offItem = NSMenuItem(title: L10n.pick("Off", pl: "Wyłączone"), action: action, keyEquivalent: "")
        offItem.target = self
        offItem.tag = baseTag + 99
        offItem.representedObject = -1
        menu.addItem(offItem)
        return menu
    }

    @objc private func toggleHidden() {
        store.isNotchHidden.toggle()
    }

    @objc private func openInputMonitoring() {
        store.openInputMonitoringSettings()
    }

    @objc private func toggleMX4Haptics() {
        store.isMX4HapticsEnabled.toggle()
        if store.isMX4HapticsEnabled {
            store.testHaptic()
        }
    }

    @objc private func selectDecisionWaveform(_ sender: NSMenuItem) {
        let raw = (sender.representedObject as? Int) ?? -1
        let selected = raw >= 0 ? MX4HapticWaveform(rawValue: UInt8(clamping: raw)) : nil
        store.decisionHapticWaveform = selected
        if let wf = selected {
            store.testHaptic(waveform: wf)
        }
    }

    @objc private func selectCompletedWaveform(_ sender: NSMenuItem) {
        let raw = (sender.representedObject as? Int) ?? -1
        let selected = raw >= 0 ? MX4HapticWaveform(rawValue: UInt8(clamping: raw)) : nil
        store.completedHapticWaveform = selected
        if let wf = selected {
            store.testHaptic(waveform: wf)
        }
    }

    @objc private func testHapticVibration() {
        store.testHaptic()
    }

    @objc private func openT3App() {
        T3Navigator.activateT3Code()
    }

    @objc private func forceRefresh() {
        store.refreshNow(forceUploads: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        if let remoteItem = menu.item(withTag: 901), let sep = menu.item(withTag: 904) {
            let labels = store.connectedRemoteEnvironmentLabels
            if !labels.isEmpty {
                let joined = labels.joined(separator: ", ")
                let suffix = store.isRemoteStudioConnected ? " (SSH)" : ""
                remoteItem.title = L10n.pick("Remote: \(joined)\(suffix)", pl: "Zdalne: \(joined)\(suffix)")
                remoteItem.isHidden = false
                sep.isHidden = false
            } else if let remoteHost = store.remoteHostAlias {
                remoteItem.title = L10n.pick("\(remoteHost.capitalized): offline (retrying)", pl: "\(remoteHost.capitalized): offline (ponawiam)")
                remoteItem.isHidden = false
                sep.isHidden = false
            } else {
                remoteItem.isHidden = true
                sep.isHidden = true
            }
        }
        menu.item(withTag: 902)?.state = store.isPinned ? .on : .off
        menu.item(withTag: 903)?.state = store.isNotchHidden ? .on : .off
        if (menu == statusItem.menu && store.isMX4HapticsEnabled) || menu.item(withTag: 910) != nil {
            store.refreshDetectedHapticDevice()
        }
        updateHapticMenu()
    }

    private func updateHapticMenu() {
        guard let root = statusItem.menu?.item(withTag: 905), let hapticsMenu = root.submenu else { return }
        let needsPermission = store.hapticStatus == .inputMonitoringRequired
        root.title = needsPermission && store.isMX4HapticsEnabled
            ? L10n.pick("Mouse haptics · permission required", pl: "Haptyka myszki · wymagana zgoda")
            : L10n.pick("Mouse haptics (Logitech)", pl: "Haptyka myszki (Logitech)")
        hapticsMenu.item(withTag: 910)?.state = store.isMX4HapticsEnabled ? .on : .off
        hapticsMenu.item(withTag: 911)?.title = store.hapticStatusText
        hapticsMenu.item(withTag: 915)?.isHidden = !needsPermission
        hapticsMenu.item(withTag: 914)?.isHidden = needsPermission
        if let decisionMenu = hapticsMenu.item(withTag: 912)?.submenu {
            let currentRaw = store.decisionHapticWaveform.map { Int($0.rawValue) } ?? -1
            for item in decisionMenu.items where item.representedObject != nil {
                item.state = ((item.representedObject as? Int) == currentRaw) ? .on : .off
            }
        }
        if let completedMenu = hapticsMenu.item(withTag: 913)?.submenu {
            let currentRaw = store.completedHapticWaveform.map { Int($0.rawValue) } ?? -1
            for item in completedMenu.items where item.representedObject != nil {
                item.state = ((item.representedObject as? Int) == currentRaw) ? .on : .off
            }
        }
    }
}

enum CLIEntry {
    static let version = "0.3.20"

    static func handleArguments(_ args: [String]) -> Bool {
        if args.contains("--version") {
            print("T3Notch \(version)")
            return true
        }
        if args.contains("--haptic-status") {
            let status = MXMasterHapticsController().statusSync()
            let device = status.device.map { ", device=\($0.name)" } ?? ""
            print("mx4-haptic status=\(status.diagnostic)\(device)")
            return true
        }
        if let idx = args.firstIndex(of: "--test-haptic") {
            let mode = (idx + 1 < args.count && !args[idx + 1].hasPrefix("--")) ? args[idx + 1] : "decision"
            let kind: NotchEventAlert.Kind = (mode == "completed" || mode == "done") ? .threadCompleted : .needsInput
            let wf = MX4HapticWaveform.waveform(for: kind)
            let result = MXMasterHapticsController().statusSync(playing: wf)
            let message = result.device == nil ? result.diagnostic : "sent"
            let device = result.device.map { ", device=\($0.name)" } ?? ""
            print("mx4-haptic \(mode) (waveform=\(wf.rawValue)\(device)): \(message)")
            if result.device == nil { Darwin.exit(1) }
            return true
        }
        if args.contains("--snapshot-json") {
            let snap = SnapshotCollector().collect()
            if let line = snap.encodeNDJSONLine() {
                FileHandle.standardOutput.write(line)
            }
            return true
        }
        if args.contains("--watch-stream") {
            MainActor.assumeIsolated {
                runWatchStream()
            }
            return true
        }
        if let idx = args.firstIndex(of: "--settle"), idx + 1 < args.count {
            runOrganizeCLI(threadIds: [args[idx + 1]], action: .settle)
            return true
        }
        if let idx = args.firstIndex(of: "--unsettle"), idx + 1 < args.count {
            runOrganizeCLI(threadIds: [args[idx + 1]], action: .unsettle)
            return true
        }
        if let idx = args.firstIndex(of: "--settle-batch"), idx + 1 < args.count {
            let ids = Array(args[(idx + 1)...].prefix { !$0.hasPrefix("--") })
            runOrganizeCLI(threadIds: ids, action: .settle)
            return true
        }
        if let idx = args.firstIndex(of: "--unsettle-batch"), idx + 1 < args.count {
            let ids = Array(args[(idx + 1)...].prefix { !$0.hasPrefix("--") })
            runOrganizeCLI(threadIds: ids, action: .unsettle)
            return true
        }
        if args.contains("--benchmark") {
            runBenchmark()
            return true
        }
        if let idx = args.firstIndex(of: "--render-preview"), idx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[idx + 1])
            MainActor.assumeIsolated {
                renderPreviews(to: outDir)
            }
            return true
        }
        if args.contains("--dump-state") {
            let localSnap = SnapshotCollector().collect()
            let sshHost = RemoteStudioConfig.detectRemoteHostAlias()
            let sshRemoteSnap: DashboardSnapshot? = sshHost.flatMap {
                RemoteStudioClient.fetchOneShotSnapshot(host: $0)
            }
            let desktopRemotes = T3DesktopCacheReader().readRemoteEnvironments(excluding: localSnap.environmentId)
            var allRemotes: [RemoteEnvironmentSnapshot] = []
            if let sshRemoteSnap, !sshRemoteSnap.environmentId.isEmpty {
                let label = sshHost.map { RemoteStudioConfig.remoteDisplayLabel(hostAlias: $0) } ?? "Remote"
                allRemotes.append(RemoteEnvironmentSnapshot(environmentId: sshRemoteSnap.environmentId, label: label, snapshot: sshRemoteSnap))
            }
            allRemotes.append(contentsOf: desktopRemotes)

            let snap = DashboardSnapshot.merged(local: localSnap, remotes: allRemotes)
            var dict: [String: Any] = [
                "environmentId": snap.environmentId,
                "remoteConnected": sshRemoteSnap != nil || !desktopRemotes.isEmpty,
                "sshRemoteConnected": sshRemoteSnap != nil,
                "desktopRemoteEnvironments": desktopRemotes.map { ["environmentId": $0.environmentId, "label": $0.label, "activeCount": $0.snapshot.activeThreads.count] },
                "isCompletelyIdle": snap.isCompletelyIdle,
                "completedTodayCount": snap.completedTodayCount,
                "totalQueuedItemsCount": snap.totalQueuedItemsCount,
                "activeThreads": snap.activeThreads.map { t in
                    [
                        "id": t.id,
                        "environmentId": t.environmentId,
                        "sourceHost": t.sourceHostLabel ?? "",
                        "title": t.title,
                        "project": t.projectTitle,
                        "model": t.modelLabel,
                        "badge": t.badge.rawValue,
                        "badgeLabel": t.badgeLabel,
                        "hasActiveGoal": t.hasActiveGoal,
                        "monogram": t.projectMonogram.map { ["text": $0.text, "color": $0.color] } ?? [:],
                        "detail": t.activeDetail ?? "",
                        "deepLink": t.deepLinkURL?.absoluteString ?? "",
                    ]
                },
                "recentCompletedThreads": snap.recentCompletedThreads.map { t in
                    [
                        "id": t.id,
                        "environmentId": t.environmentId,
                        "sourceHost": t.sourceHostLabel ?? "",
                        "title": t.title,
                        "project": t.projectTitle,
                        "deepLink": t.deepLinkURL?.absoluteString ?? "",
                    ]
                },
                "resolveBusyOrReserved": snap.resolve.isBusyOrReserved,
                "resolveActiveProject": snap.resolve.activeProjectLabel ?? "",
                "resolveQueueCount": snap.resolve.tickets.count,
                "gpuBusy": snap.gpu.isBusy,
                "gpuActiveJob": snap.gpu.activeJob?.name ?? "",
                "uploadsCount": snap.uploads.count,
                "uploads": snap.uploads.map { u in
                    [
                        "id": u.id,
                        "pid": u.pid,
                        "label": u.label,
                        "project": u.project ?? "",
                        "stage": u.stage ?? "",
                        "progress": u.progress as Any,
                        "speedMbps": u.speedMbps as Any,
                        "sizeMB": u.sizeMB as Any,
                        "sentMB": u.sentMB as Any,
                        "tier": u.tier ?? "",
                        "bunnyGuid": u.bunnyGuid ?? "",
                        "bunnyLibraryId": u.bunnyLibraryId ?? "",
                        "bunnyUrl": u.resolvedBunnyURL?.absoluteString ?? "",
                        "bunnyStatus": u.bunnyStatus as Any,
                        "filePath": u.filePath ?? "",
                        "projectUrl": u.resolvedProjectURL?.absoluteString ?? "",
                        "projectMode": u.projectMode ?? "",
                        "isCompleted": u.isCompleted,
                        "isStalled": u.isStalled(at: snap.capturedAt),
                        "summary": u.summaryDetail(at: snap.capturedAt),
                        "threadId": u.threadId ?? "",
                    ] as [String: Any]
                },
            ]
            switch snap.glanceMode {
            case .needsYou(let count, let title):
                dict["glance"] = "needsYou(\(count)): \(title)"
            case .working(let count, let summary):
                dict["glance"] = "working(\(count)): \(summary)"
            case .allClear(let done):
                dict["glance"] = "allClear(\(done))"
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            return true
        }
        return false
    }

    @MainActor
    private static func runWatchStream() {
        signal(SIGPIPE, SIG_IGN)

        // Gdy klient SSH rozłączy sesję, stdin natychmiast dostaje EOF - natychmiast kończymy proces bez sierot na Studio.
        DispatchQueue.global(qos: .utility).async {
            var buf = [UInt8](repeating: 0, count: 64)
            while true {
                let n = Darwin.read(STDIN_FILENO, &buf, buf.count)
                if n <= 0 {
                    Darwin.exit(0)
                }
            }
        }

        let emitter = WatchStreamEmitter()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let watchedURLs = [
            home.appendingPathComponent(".t3/userdata"),
            home.appendingPathComponent(".t3/userdata/statev2.sqlite-wal"),
            home.appendingPathComponent(".resolve-lock"),
            home.appendingPathComponent(".local/state/resolve-kolejka"),
            home.appendingPathComponent(".local/state/resolve-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/eksport-dostawa"),
            home.appendingPathComponent(".local/state/gpu-kolejka"),
            home.appendingPathComponent(".local/state/gpu-kolejka/czekaja"),
            home.appendingPathComponent(".local/state/mp-wrzut"),
            home.appendingPathComponent(".local/state/mp-wrzut/aktywne"),
        ]

        let watcher = DirectoryWatcher(urls: watchedURLs, ensureDirectories: []) {
            emitter.trigger(force: false, forceUploads: false)
        }
        _ = watcher

        emitter.trigger(force: true, forceUploads: true)

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 8.0, repeating: 8.0, leeway: .seconds(1))
        timer.setEventHandler {
            emitter.trigger(force: false, forceUploads: false)
        }
        timer.resume()

        RunLoop.main.run()
    }

    private static func runOrganizeCLI(threadIds: [String], action: T3OrganizeClient.Action) {
        let box = OrganizeExitBox()
        Task {
            let client = T3OrganizeClient()
            do {
                try await client.organizeBatch(threadIds: threadIds, action: action)
                await client.shutdown()
                print("OK \(action.rawValue) \(threadIds.joined(separator: ","))")
                box.finish(code: 0)
            } catch {
                await client.shutdown()
                fputs("ERROR: \(error.localizedDescription)\n", stderr)
                box.finish(code: 1)
            }
        }
        box.wait()
    }

    private static func runBenchmark() {
        let collector = SnapshotCollector()
        let now = Date()
        // Rozgrzewka połączenia SQLite
        _ = collector.collect(now: now, includeUploads: true)

        let iterations = 200
        var sqliteSamplesMs: [Double] = []
        sqliteSamplesMs.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = collector.collect(now: now, includeUploads: false)
            sqliteSamplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        sqliteSamplesMs.sort()

        var uploadSamplesMs: [Double] = []
        for _ in 0..<50 {
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = collector.queuesReader.readActiveUploads()
            uploadSamplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        uploadSamplesMs.sort()

        let avg = sqliteSamplesMs.reduce(0, +) / Double(iterations)
        let p50 = sqliteSamplesMs[iterations / 2]
        let p95 = sqliteSamplesMs[Int(Double(iterations) * 0.95)]
        let maxMs = sqliteSamplesMs.last ?? 0

        let upAvg = uploadSamplesMs.reduce(0, +) / Double(uploadSamplesMs.count)
        let upP95 = uploadSamplesMs[Int(Double(uploadSamplesMs.count) * 0.95)]

        let localEnvId = collector.t3Reader.readEnvironmentId()
        let desktopReader = T3DesktopCacheReader()
        let tCold0 = CFAbsoluteTimeGetCurrent()
        let coldRemotes = desktopReader.readRemoteEnvironments(excluding: localEnvId, now: now)
        let coldMs = (CFAbsoluteTimeGetCurrent() - tCold0) * 1000.0
        var desktopSamplesMs: [Double] = []
        for _ in 0..<50 {
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = desktopReader.readRemoteEnvironments(excluding: localEnvId, now: now)
            desktopSamplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        desktopSamplesMs.sort()
        let dP50 = desktopSamplesMs[desktopSamplesMs.count / 2]
        let dP95 = desktopSamplesMs[Int(Double(desktopSamplesMs.count) * 0.95)]

        print(String(format: "SQLite+Queues (%d iter): min=%.3f ms p50=%.3f ms avg=%.3f ms p95=%.3f ms max=%.3f ms", iterations, sqliteSamplesMs.first ?? 0, p50, avg, p95, maxMs))
        print(String(format: "Zero-fork Upload Scan (50 iter): min=%.3f ms avg=%.3f ms p95=%.3f ms", uploadSamplesMs.first ?? 0, upAvg, upP95))
        print(String(format: "Desktop Multi-Env Cache (%d remote envs): cold=%.3f ms warm_p50=%.3f ms warm_p95=%.3f ms", coldRemotes.count, coldMs, dP50, dP95))
    }

    @MainActor
    private static func renderPreviews(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        // Zrzuty do README: wyłącznie dane demo, zero prawdziwych wątków z maszyny.
        let liveSnap = DashboardSnapshot(capturedAt: now, environmentId: "demo")
        let demoCompleted: [T3ThreadSummary] = [
            ("demo:site", "#39 landing-page-hero-copy", "acme-web", -1800),
            ("demo:inv", "#40 invoice-export-fix", "acme-admin", -3600),
            ("demo:docs", "#41 api-docs-refresh", "acme-docs", -5400),
        ].map { id, title, project, ago in
            T3ThreadSummary(
                id: id, environmentId: "demo", title: title, projectTitle: project,
                modelLabel: "Opus 5.5", badge: .done,
                startedAt: now.addingTimeInterval(TimeInterval(ago - 600)),
                updatedAt: now.addingTimeInterval(TimeInterval(ago)),
                activeDetail: nil, backgroundTaskCount: 0, isSettled: true
            )
        }

        let demoBusySnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: liveSnap.environmentId,
            activeThreads: [
                T3ThreadSummary(
                    id: "demo:launch-film",
                    environmentId: liveSnap.environmentId,
                    title: "#42 launch-film-color-pass",
                    projectTitle: "acme-video",
                    modelLabel: "Opus 5.5",
                    badge: .working,
                    startedAt: now.addingTimeInterval(-740),
                    updatedAt: now,
                    activeDetail: "Replacing 15 title cards on the timeline",
                    backgroundTaskCount: 0,
                    isSettled: false,
                    sourceHostLabel: "Studio",
                    hasActiveGoal: true,
                    projectMonogram: ProjectMonogram(text: "ST", color: "pink")
                ),
                T3ThreadSummary(
                    id: "demo:podcast-ep12",
                    environmentId: liveSnap.environmentId,
                    title: "#43 podcast-ep12-exports",
                    projectTitle: "Laptop",
                    modelLabel: "Sonnet 5.5",
                    badge: .working,
                    startedAt: now.addingTimeInterval(-310),
                    updatedAt: now,
                    activeDetail: "Waiting for build",
                    backgroundTaskCount: 0,
                    isSettled: false,
                    projectMonogram: ProjectMonogram(text: "MB", color: "sky")
                ),
                T3ThreadSummary(
                    id: "demo:done-mid",
                    environmentId: liveSnap.environmentId,
                    title: "#44 api-rate-limit-fix",
                    projectTitle: "Laptop",
                    modelLabel: "Opus 5.5",
                    badge: .done,
                    startedAt: now.addingTimeInterval(-180),
                    updatedAt: now.addingTimeInterval(-60),
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: false,
                    projectMonogram: ProjectMonogram(text: "MB", color: "sky")
                ),
                T3ThreadSummary(
                    id: "demo:done-armed",
                    environmentId: liveSnap.environmentId,
                    title: "#45 cache-warmup-pass",
                    projectTitle: "Studio",
                    modelLabel: "Gemini 4 Neon",
                    badge: .done,
                    startedAt: now.addingTimeInterval(-420),
                    updatedAt: now.addingTimeInterval(-120),
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: false,
                    sourceHostLabel: "Studio",
                    projectMonogram: ProjectMonogram(text: "ST", color: "pink")
                ),
                T3ThreadSummary(
                    id: "demo:stale-done-1",
                    environmentId: liveSnap.environmentId,
                    title: "#38 archive-cleanup-job",
                    projectTitle: "Studio",
                    modelLabel: "Opus 5.5",
                    badge: .done,
                    startedAt: now.addingTimeInterval(-240 * 3600),
                    updatedAt: now.addingTimeInterval(-240 * 3600),
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: false,
                    sourceHostLabel: "Studio",
                    projectMonogram: ProjectMonogram(text: "ST", color: "pink")
                ),
                T3ThreadSummary(
                    id: "demo:stale-done-2",
                    environmentId: liveSnap.environmentId,
                    title: "#39 shader-bake-pass",
                    projectTitle: "Studio",
                    modelLabel: "Gemini 4 Neon",
                    badge: .done,
                    startedAt: now.addingTimeInterval(-318 * 3600),
                    updatedAt: now.addingTimeInterval(-318 * 3600),
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: false,
                    sourceHostLabel: "Studio",
                    projectMonogram: ProjectMonogram(text: "ST", color: "pink")
                ),
            ],
            recentCompletedThreads: demoCompleted,
            completedTodayCount: 6,
            resolve: ResolveQueueSnapshot(
                state: .busy(
                    owner: "t3:demo:launch-film",
                    threadId: "demo:launch-film",
                    project: "Acme Launch Film",
                    startedAt: now.addingTimeInterval(-260),
                    pid: 1
                ),
                tickets: [
                    ResolveTicket(id: "t1", project: "Podcast Ep. 12", priority: 9, threadId: "demo:podcast-ep12", createdAt: now, pid: 1),
                ],
                activeExports: [
                    DeliveryExportStatus(id: "e1", name: "Brand_Promo_v3", phase: "post_qa", resolveReleased: true, threadId: "demo:brand-promo", startedAt: now.addingTimeInterval(-95)),
                ]
            ),
            gpu: GPUQueueSnapshot(
                activeJob: GPUJob(name: "launch-film-upscale", startedAt: now.addingTimeInterval(-840), threadId: "demo:launch-film", pid: 1),
                waitingTickets: []
            ),
            uploads: [
                UploadActivity(
                    id: "u1",
                    label: "Brand Promo v3",
                    pid: 1,
                    project: "Acme / Brand Promo",
                    stage: "bunny_upload",
                    progress: 64,
                    speedMbps: 84.2,
                    sizeMB: 42,
                    sentMB: 27,
                    tier: "standard",
                    bunnyGuid: "11111111-2222-3333-4444-555555555555",
                    bunnyLibraryId: "100001",
                    filePath: "/Users/demo/Renders/Brand_Promo_v3.mp4",
                    threadId: "demo:launch-film",
                    environmentId: liveSnap.environmentId,
                    startedAt: now.addingTimeInterval(-38),
                    stageStartedAt: now.addingTimeInterval(-25),
                    updatedAt: now.addingTimeInterval(-2),
                    progressChangedAt: now.addingTimeInterval(-2)
                ),
            ]
        )

        let demoStalledUploadSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: liveSnap.environmentId,
            activeThreads: Array(demoBusySnap.activeThreads.prefix(2)),
            recentCompletedThreads: demoCompleted,
            completedTodayCount: 6,
            resolve: ResolveQueueSnapshot(state: .free(lastProject: "Acme Launch Film", releasedAt: nil)),
            gpu: GPUQueueSnapshot(),
            uploads: [
                UploadActivity(
                    id: "u-stalled",
                    label: "Launch Film Cut v1",
                    pid: 42001,
                    project: "Acme / Launch Film",
                    stage: "bunny_encode",
                    progress: 0,
                    sizeMB: 40,
                    tier: "premium",
                    bunnyGuid: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                    bunnyLibraryId: "100001",
                    bunnyStatus: 2,
                    filePath: "/Users/demo/Renders/Launch_Film_Cut_v1.mp4",
                    threadId: "demo:launch-film",
                    environmentId: liveSnap.environmentId,
                    startedAt: now.addingTimeInterval(-660),
                    stageStartedAt: now.addingTimeInterval(-620),
                    updatedAt: now.addingTimeInterval(-4),
                    progressChangedAt: now.addingTimeInterval(-620)
                ),
            ]
        )

        let demoCompletedUploadSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: liveSnap.environmentId,
            activeThreads: [],
            recentCompletedThreads: demoCompleted,
            completedTodayCount: 6,
            resolve: ResolveQueueSnapshot(state: .free(lastProject: "Acme Launch Film", releasedAt: nil)),
            gpu: GPUQueueSnapshot(),
            uploads: [
                UploadActivity(
                    id: "u-done",
                    label: "Launch Film Cut v1",
                    pid: 42002,
                    project: "Acme / Launch Film",
                    stage: "done",
                    progress: 100,
                    sizeMB: 40,
                    tier: "standard",
                    bunnyGuid: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                    bunnyLibraryId: "100001",
                    filePath: "/Users/demo/Renders/Launch_Film_Cut_v1.mp4",
                    projectUrl: "https://example.com/project/acme-launch-film",
                    projectMode: "showcase",
                    threadId: "demo:launch-film",
                    environmentId: liveSnap.environmentId,
                    startedAt: now.addingTimeInterval(-140),
                    stageStartedAt: now.addingTimeInterval(-12),
                    updatedAt: now.addingTimeInterval(-12),
                    progressChangedAt: now.addingTimeInterval(-12),
                    completedAt: now.addingTimeInterval(-12)
                ),
            ]
        )

        let demoClearSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: liveSnap.environmentId,
            activeThreads: [],
            recentCompletedThreads: demoCompleted,
            completedTodayCount: 6
        )

        let studioGeom = NotchDisplayGeometry(closedHeight: 30, hardwareNotchWidth: 0)
        let mbpGeom = NotchDisplayGeometry(closedHeight: 38.5, hardwareNotchWidth: 220)

        var minimal = NotchDisplaySettings()
        minimal.showOnlyThreads()
        minimal.useSingleLineThreads()
        minimal.barStyle = .icon
        savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: true, display: minimal,
                    width: 520, height: 300, to: dir.appendingPathComponent("expanded-threads-only.png"))
        savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: false, display: minimal,
                    width: 160, height: 56, to: dir.appendingPathComponent("compact-icon.png"))

        savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: false, width: 420, height: 56, to: dir.appendingPathComponent("compact-busy.png"))
        savePreview(snapshot: demoStalledUploadSnap, geometry: studioGeom, expanded: false, width: 460, height: 56, to: dir.appendingPathComponent("compact-upload-stalled.png"))
        savePreview(snapshot: demoCompletedUploadSnap, geometry: studioGeom, expanded: false, width: 420, height: 56, to: dir.appendingPathComponent("compact-upload-done.png"))
        savePreview(snapshot: demoClearSnap, geometry: studioGeom, expanded: false, width: 320, height: 56, to: dir.appendingPathComponent("compact-clear.png"))
        savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: true, width: 520, height: 540, to: dir.appendingPathComponent("expanded-busy.png"))
        savePreview(snapshot: demoStalledUploadSnap, geometry: studioGeom, expanded: true, width: 520, height: 340, to: dir.appendingPathComponent("expanded-upload-stalled.png"))
        savePreview(snapshot: demoCompletedUploadSnap, geometry: studioGeom, expanded: true, width: 520, height: 280, to: dir.appendingPathComponent("expanded-upload-done.png"))
        savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: true, width: 520, height: 540, to: dir.appendingPathComponent("expanded-live.png"))

        savePreview(snapshot: demoClearSnap, geometry: mbpGeom, expanded: false, width: 564, height: 64, to: dir.appendingPathComponent("mbp-compact-left-dot.png"))
        savePreview(snapshot: demoBusySnap, geometry: mbpGeom, expanded: false, width: 564, height: 64, to: dir.appendingPathComponent("mbp-compact-working-dot.png"))
        savePreview(snapshot: demoBusySnap, geometry: mbpGeom, expanded: true, width: 564, height: 560, to: dir.appendingPathComponent("mbp-expanded.png"))
        savePreview(
            snapshot: demoBusySnap,
            geometry: mbpGeom,
            expanded: true,
            previewSwipeOffsets: ["demo:done-mid": -54, "demo:done-armed": -92],
            width: 564,
            height: 540,
            to: dir.appendingPathComponent("mbp-swipe-settle.png")
        )

        if let sampleDone = demoCompleted.first {
            let alert = NotchEventAlert(kind: .threadCompleted, thread: sampleDone, triggeredAt: now)
            savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: true, alert: alert, width: 520, height: 510, to: dir.appendingPathComponent("expanded-event-completed.png"))
            savePreview(snapshot: demoBusySnap, geometry: studioGeom, expanded: false, alert: alert, width: 520, height: 160, to: dir.appendingPathComponent("event-completed-alone.png"))
        }
    }

    @MainActor
    private static func savePreview(
        snapshot: DashboardSnapshot,
        geometry: NotchDisplayGeometry,
        expanded: Bool,
        display: NotchDisplaySettings = .init(),
        alert: NotchEventAlert? = nil,
        previewSwipeOffsets: [String: CGFloat] = [:],
        width: CGFloat,
        height: CGFloat,
        to url: URL
    ) {
        let store = NotchStore(defaults: nil)
        store.display = display
        store.snapshot = snapshot
        store.isPinned = expanded
        store.activeEventAlert = alert
        store.isEventExpanded = alert != nil && !expanded
        store.now = snapshot.capturedAt

        let view = ZStack(alignment: .top) {
            Color(red: 0.14, green: 0.15, blue: 0.18)
            NotchRootView(store: store, geometry: geometry, allowAnimations: false, previewSwipeOffsets: previewSwipeOffsets) { _ in }
        }
        .environment(\.t3NotchIsStaticPreview, true)
        .frame(width: width, height: height)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        if let nsImage = renderer.nsImage,
           let tiff = nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
            print("Saved \(url.path)")
        }
    }
}

private final class WatchStreamEmitter: @unchecked Sendable {
    private let collector = SnapshotCollector()
    private let queue = DispatchQueue(label: "dev.t3notch.watch-stream", qos: .utility)
    private var lastEmitted: DashboardSnapshot? = nil
    private var lastUploadsAt = Date.distantPast
    private var cachedUploads: [UploadActivity] = []
    private var lastWriteAt = Date.distantPast

    func trigger(force: Bool, forceUploads: Bool) {
        queue.async {
            self.emitIfChanged(force: force, forceUploads: forceUploads)
        }
    }

    private func writeAll(_ data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(STDOUT_FILENO, base.advanced(by: written), data.count - written)
                if n <= 0 {
                    Darwin.exit(0)
                }
                written += n
            }
        }
        lastWriteAt = Date()
    }

    private func emitIfChanged(force: Bool, forceUploads: Bool) {
        let now = Date()
        let scanUploads = forceUploads || now.timeIntervalSince(lastUploadsAt) >= 6.0
        let next = collector.collect(now: now, includeUploads: scanUploads, previousUploads: cachedUploads)
        if scanUploads {
            lastUploadsAt = now
        }
        if cachedUploads != next.uploads {
            cachedUploads = next.uploads
        }
        if force || lastEmitted == nil || !(lastEmitted?.hasSameVisibleContent(as: next) ?? false) {
            lastEmitted = next
            if let line = next.encodeNDJSONLine() {
                writeAll(line)
            }
        } else if now.timeIntervalSince(lastWriteAt) >= 25.0 {
            writeAll(Data("{\"keepalive\":true}\n".utf8))
        }
    }
}

private final class OrganizeExitBox: Sendable {
    private let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) private var exitCode: Int32 = 0

    func finish(code: Int32) {
        exitCode = code
        sem.signal()
    }

    func wait() {
        sem.wait()
        if exitCode != 0 {
            Darwin.exit(exitCode)
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if !CLIEntry.handleArguments(arguments) {
    // Jedna instancja UI: launchd (KeepAlive) + `open` potrafiły odpalić dwie kopie z podwójnymi oknami.
    // Blokada pliku znika sama, gdy proces kończy się albo pada. exit(0) = launchd nie wznawia duplikatu.
    let lockPath = NSTemporaryDirectory() + "dev.t3notch.app.lock"
    let lockFd = open(lockPath, O_CREAT | O_RDWR, 0o600)
    if lockFd >= 0 && flock(lockFd, LOCK_EX | LOCK_NB) != 0 {
        Darwin.exit(0)
    }
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
