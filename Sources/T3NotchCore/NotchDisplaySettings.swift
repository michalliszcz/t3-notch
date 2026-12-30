import Foundation

/// Local presentation only. Never filter the snapshot consumed by event detection, SSH or the CLI.
package struct NotchDisplaySettings: Equatable, Sendable {
    package enum Visibility: String, Sendable, CaseIterable {
        case automatic, whenActive, hidden

        func showsRow(available: Bool, active: Bool) -> Bool {
            switch self {
            case .automatic: available || active
            case .whenActive: active
            case .hidden: false
            }
        }
    }

    package enum BarStyle: String, Sendable, CaseIterable {
        case full, status, icon
    }

    /// The original layout shows all of these. Only opt-outs need to be persisted.
    package enum Field: String, Sendable, CaseIterable {
        case queuedJobs, animateIcons
        case recentDone, olderDone, settled, project, model, activity, status, duration
        case barResources, completionCounts
        case attentionBanner, completionBanner
    }

    package var resolve: Visibility = .automatic
    package var gpu: Visibility = .automatic
    package var uploads: Visibility = .automatic
    package var barStyle: BarStyle = .full
    private var hidden: Set<Field> = []

    package init() {}

    package subscript(_ field: Field) -> Bool {
        get { !hidden.contains(field) }
        set {
            if newValue { hidden.remove(field) }
            else { hidden.insert(field) }
        }
    }

    package var showsOnlyThreads: Bool {
        resolve == .hidden && gpu == .hidden && uploads == .hidden
    }

    package mutating func showOnlyThreads() {
        resolve = .hidden
        gpu = .hidden
        uploads = .hidden
    }

    package mutating func useSingleLineThreads() {
        self[.project] = false
        self[.model] = false
        self[.activity] = false
    }

    package func showsBanner(for kind: NotchEventAlert.Kind) -> Bool {
        self[kind == .threadCompleted ? .completionBanner : .attentionBanner]
    }

    package func threadGroups(
        _ threads: [T3ThreadSummary], now: Date, keepInlineIds: Set<String> = []
    ) -> (primary: [T3ThreadSummary], olderDone: [T3ThreadSummary]) {
        let groups = CompletedFreshnessPolicy.partitionActiveThreads(threads, now: now, keepInlineIds: keepInlineIds)
        return (
            self[.recentDone] ? groups.primary : groups.primary.filter { $0.badge != .done },
            self[.olderDone] ? groups.olderDone : []
        )
    }

    package struct SubtitleItem: Equatable, Sendable {
        package enum Kind: Sendable { case host, project, model, activity }
        package let kind: Kind
        package let text: String
    }

    package func subtitle(for thread: T3ThreadSummary, settled: Bool) -> [SubtitleItem] {
        var items: [SubtitleItem] = []
        if self[.project] {
            let host = thread.sourceHostLabel ?? ""
            if !host.isEmpty {
                items.append(.init(kind: .host, text: host))
            }
            if !thread.projectTitle.isEmpty, host.caseInsensitiveCompare(thread.projectTitle) != .orderedSame {
                items.append(.init(kind: .project, text: thread.projectTitle))
            }
        }
        if self[.model], !thread.modelLabel.isEmpty {
            items.append(.init(kind: .model, text: thread.modelLabel))
        }
        if self[.activity], !settled, thread.badge != .done, let detail = thread.activeDetail, !detail.isEmpty {
            items.append(.init(kind: .activity, text: detail))
        }
        return items
    }

    private static let key = "t3notch.display"

    package init(defaults: UserDefaults) {
        guard let values = defaults.dictionary(forKey: Self.key) else { return }
        resolve = Visibility(rawValue: values["resolve"] as? String ?? "") ?? .automatic
        gpu = Visibility(rawValue: values["gpu"] as? String ?? "") ?? .automatic
        uploads = Visibility(rawValue: values["uploads"] as? String ?? "") ?? .automatic
        barStyle = BarStyle(rawValue: values["barStyle"] as? String ?? "") ?? .full
        hidden = Set((values["hidden"] as? [String] ?? []).compactMap(Field.init(rawValue:)))
    }

    package func save(to defaults: UserDefaults) {
        if self == Self() {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set([
            "resolve": resolve.rawValue,
            "gpu": gpu.rawValue,
            "uploads": uploads.rawValue,
            "barStyle": barStyle.rawValue,
            "hidden": hidden.map(\.rawValue).sorted(),
        ] as [String: Any], forKey: Self.key)
    }

    /// Use the same filtered resources for rows, queue totals, compact dots and the primary headline.
    package func dashboard(
        _ source: DashboardSnapshot,
        now: Date,
        dismissed: Set<String> = [],
        compact: Bool = false
    ) -> DashboardSnapshot {
        let resources = !compact || self[.barResources]
        let showResolve = resources && resolve != .hidden
        let showGPU = resources && gpu != .hidden
        let showUploads = resources && uploads != .hidden
        let showQueue = self[.queuedJobs]
        // An idle project's name must not make another automatic row appear on a remote host.
        let showResolveState = showResolve && (resolve == .automatic || source.resolve.isBusyOrReserved)
        let visibleResolve = ResolveQueueSnapshot(
            state: showResolveState ? source.resolve.state : .free(lastProject: nil, releasedAt: nil),
            tickets: showResolve && showQueue ? source.resolve.tickets : [],
            activeExports: showResolve ? source.resolve.activeExports : []
        )
        let visibleGPU = GPUQueueSnapshot(
            activeJob: showGPU ? source.gpu.activeJob : nil,
            waitingTickets: showGPU && showQueue ? source.gpu.waitingTickets : []
        )
        let visibleUploads = showUploads ? source.uploads.filter { upload in
            !upload.isCompleted || (uploads == .automatic
                && !upload.isExpiredCompleted(at: now)
                && !dismissed.contains(upload.dismissKey))
        } : []

        return DashboardSnapshot(
            capturedAt: source.capturedAt,
            environmentId: source.environmentId,
            resolveEnvironmentId: source.resolveEnvironmentId,
            activeThreads: source.activeThreads,
            recentCompletedThreads: source.recentCompletedThreads,
            completedTodayCount: source.completedTodayCount,
            resolve: visibleResolve,
            gpu: visibleGPU,
            uploads: visibleUploads
        )
    }

    package func rows(in dashboard: DashboardSnapshot, localQueues: Bool) -> (resolve: Bool, gpu: Bool) {
        let available = localQueues || dashboard.hasResourceQueuesToDisplay
        let r = dashboard.resolve
        let g = dashboard.gpu
        return (
            resolve.showsRow(available: available, active: r.isBusyOrReserved || !r.tickets.isEmpty || !r.activeExports.isEmpty),
            gpu.showsRow(available: available, active: g.isBusy || !g.waitingTickets.isEmpty)
        )
    }
}

extension UploadActivity {
    package var dismissKey: String {
        "\(id)|\(Int(completedAt?.timeIntervalSince1970 ?? 0))"
    }
}
