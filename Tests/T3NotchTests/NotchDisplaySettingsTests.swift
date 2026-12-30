import Foundation
import Testing
@testable import T3NotchCore

struct NotchDisplaySettingsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func thread(_ badge: ThreadBadgeKind, age: TimeInterval = 30) -> T3ThreadSummary {
        let start = now.addingTimeInterval(-age)
        return T3ThreadSummary(
            id: "\(badge)-\(age)", environmentId: "test", title: "Test", projectTitle: "Project",
            modelLabel: "Model", badge: badge, startedAt: start, updatedAt: start,
            activeDetail: "Reading", backgroundTaskCount: 0, isSettled: false, sourceHostLabel: "Host"
        )
    }

    private var ticket: ResolveTicket {
        ResolveTicket(id: "1", project: "Next", priority: 1, threadId: nil, createdAt: now, pid: nil)
    }

    private var active: DashboardSnapshot {
        DashboardSnapshot(
            capturedAt: now, environmentId: "local", resolveEnvironmentId: "remote",
            resolve: .init(
                state: .reserved(owner: "app", threadId: nil, project: "Reserved", remainingSeconds: 30),
                tickets: [ticket],
                activeExports: [.init(id: "export", name: "Clip", phase: "post_qa",
                                      resolveReleased: true, threadId: nil, startedAt: now)]
            ),
            gpu: .init(activeJob: .init(name: "Animation", startedAt: now, threadId: nil, pid: nil),
                       waitingTickets: ["one", "two"]),
            uploads: [.init(id: "upload", label: "File", pid: 0, stage: "upload", startedAt: now)]
        )
    }

    @Test func defaultsKeepTheExistingLayout() {
        let display = NotchDisplaySettings()
        #expect(display.dashboard(active, now: now) == active)
        #expect(display.dashboard(active, now: now, compact: true) == active)
        #expect(NotchDisplaySettings.Field.allCases.allSatisfy { display[$0] })
        for configured in [true, false] {
            let rows = display.rows(in: .init(), localQueues: configured)
            #expect(rows.resolve == configured)
            #expect(rows.gpu == configured)
        }
    }

    @Test func hidingOneQueueUpdatesTotalsAndFallbackTitleOnBothSurfaces() {
        var display = NotchDisplaySettings()
        display.resolve = .hidden
        for compact in [true, false] {
            let result = display.dashboard(active, now: now, compact: compact)
            #expect(result.resolve == .init())
            #expect(result.totalQueuedItemsCount == 2)
            #expect(result.glanceMode == .working(activeCount: 1, summary: "GPU: Animation"))
            #expect(result.uploads == active.uploads)
            #expect(!display.rows(in: result, localQueues: true).resolve)
        }
        display.gpu = .hidden
        let result = display.dashboard(active, now: now)
        #expect(result.gpu == .init())
        #expect(result.totalQueuedItemsCount == 0)
        #expect(result.activeUploads.count == 1)
    }

    @Test func onlyThreadsKeepsRemoteIdentityAndAttentionWithoutChangingTheSource() {
        var display = NotchDisplaySettings()
        display.showOnlyThreads()
        let input = thread(.input)
        let data = DashboardSnapshot(
            capturedAt: now, environmentId: "local", resolveEnvironmentId: "remote",
            activeThreads: [input], recentCompletedThreads: [thread(.done)], completedTodayCount: 4,
            resolve: active.resolve, gpu: active.gpu, uploads: active.uploads
        )
        let result = display.dashboard(data, now: now)
        #expect(!result.hasResourceQueuesToDisplay)
        #expect(!display.rows(in: result, localQueues: true).gpu)
        #expect(result.glanceMode == .needsYou(count: 1, primaryTitle: input.title))
        #expect(result.recentCompletedThreads == data.recentCompletedThreads)
        #expect(result.completedTodayCount == 4)
        #expect(result.effectiveResolveEnvironmentId == "remote")
        #expect(data.totalQueuedItemsCount == 3)
        #expect(data.resolve.activeExports.count == 1)
        #expect(display.dashboard(active, now: now, compact: true).glanceMode == .allClear(completedTodayCount: 0))
    }

    @Test func activeOnlyIgnoresLastProjectButKeepsReservationsAndExports() {
        var display = NotchDisplaySettings()
        display.resolve = .whenActive
        let idle = DashboardSnapshot(resolve: .init(state: .free(lastProject: "Previous", releasedAt: nil)))
        let filtered = display.dashboard(idle, now: now)
        #expect(!display.rows(in: filtered, localQueues: false).gpu)
        #expect(!display.rows(in: filtered, localQueues: true).resolve)
        for resolve in [
            ResolveQueueSnapshot(state: active.resolve.state),
            ResolveQueueSnapshot(activeExports: active.resolve.activeExports),
        ] {
            let result = display.dashboard(.init(resolve: resolve), now: now)
            #expect(display.rows(in: result, localQueues: false).resolve)
        }
    }

    @Test func waitingOnlyQueuesDisappearWhenQueueCountsAreOff() {
        var display = NotchDisplaySettings()
        display.resolve = .whenActive
        display.gpu = .whenActive
        let waiting = DashboardSnapshot(resolve: .init(tickets: [ticket]), gpu: .init(waitingTickets: ["next"]))
        let rows = display.rows(in: display.dashboard(waiting, now: now), localQueues: false)
        #expect(rows.resolve && rows.gpu)
        display[.queuedJobs] = false
        let filtered = display.dashboard(waiting, now: now)
        let hidden = display.rows(in: filtered, localQueues: true)
        #expect(!hidden.resolve && !hidden.gpu)
        #expect(filtered.isCompletelyIdle)
        let running = display.dashboard(active, now: now, compact: true)
        #expect(running.totalQueuedItemsCount == 0)
        #expect(running.resolve.isBusyOrReserved && running.gpu.isBusy)
    }

    @Test func compactIndicatorChoiceDoesNotHideTheExpandedQueues() {
        var display = NotchDisplaySettings()
        for style in NotchDisplaySettings.BarStyle.allCases {
            display.barStyle = style
            display[.barResources] = false
            let bar = display.dashboard(active, now: now, compact: true)
            #expect(!bar.hasResourceQueuesToDisplay)
            #expect(bar.glanceMode == .allClear(completedTodayCount: 0))
            #expect(display.dashboard(active, now: now) == active)
            display[.barResources] = true
            #expect(display.dashboard(active, now: now, compact: true) == active)
        }
    }

    @Test func uploadVisibilityHonorsCompletionExpiryAndPerRunDismissal() {
        var display = NotchDisplaySettings()
        let finished = UploadActivity(id: "file", label: "File", pid: 1, stage: "done", completedAt: now)
        let data = DashboardSnapshot(uploads: active.uploads + [finished])
        #expect(display.dashboard(data, now: now).uploads.count == 2)
        let later = now.addingTimeInterval(UploadActivity.completedRetentionSeconds + 1)
        #expect(display.dashboard(data, now: later).uploads == active.uploads)
        #expect(display.dashboard(data, now: now, dismissed: [finished.dismissKey]).uploads == active.uploads)
        display.uploads = .whenActive
        #expect(display.dashboard(data, now: now).uploads == active.uploads)
        display.uploads = .hidden
        #expect(display.dashboard(data, now: now).uploads.isEmpty)
    }

    @Test func doneGroupsFilterIndependentlyAndNeverHideWorkOrDecisions() {
        var display = NotchDisplaySettings()
        let live = ThreadBadgeKind.allCases.filter { $0 != .done }.map { thread($0) }
        let fresh = thread(.done)
        let old = thread(.done, age: CompletedFreshnessPolicy.recentDoneWindowSeconds)
        let all = live + [fresh, old]
        #expect(display.threadGroups(all, now: now).olderDone == [old])
        #expect(display.threadGroups(all, now: now, keepInlineIds: [old.id]).primary == all)
        display[.recentDone] = false
        #expect(display.threadGroups(all, now: now).primary == live)
        #expect(display.threadGroups(all, now: now).olderDone == [old])
        display[.olderDone] = false
        #expect(display.threadGroups(all, now: now).olderDone.isEmpty)
        display[.recentDone] = true
        #expect(display.threadGroups(all, now: now).primary == live + [fresh])
    }

    @Test func subtitleCanBeReducedToOneItemOrRemoved() {
        var display = NotchDisplaySettings()
        let work = thread(.working)
        #expect(display.subtitle(for: work, settled: false).map(\.text) == ["Host", "Project", "Model", "Reading"])
        display[.project] = false
        #expect(display.subtitle(for: thread(.done), settled: false).map(\.text) == ["Model"])
        display[.model] = false
        #expect(display.subtitle(for: work, settled: false).map(\.text) == ["Reading"])
        #expect(display.subtitle(for: work, settled: true).isEmpty)
        display = .init()
        display.useSingleLineThreads()
        #expect(display.subtitle(for: work, settled: false).isEmpty)
        #expect(display[.status] && display[.duration])
    }

    @Test func bannerCategoriesAreIndependent() {
        var display = NotchDisplaySettings()
        let attention: [NotchEventAlert.Kind] = [.needsAction, .needsInput, .needsApproval, .usageLimited, .threadFailed]
        display[.completionBanner] = false
        #expect(!display.showsBanner(for: .threadCompleted))
        #expect(attention.allSatisfy { display.showsBanner(for: $0) })
        display[.completionBanner] = true
        display[.attentionBanner] = false
        #expect(display.showsBanner(for: .threadCompleted))
        #expect(attention.allSatisfy { !display.showsBanner(for: $0) })
    }

    @Test func preferencesRoundTripAndResetLeavesHapticsIntact() throws {
        let suite = "dev.t3notch.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "t3notch.mx4HapticsEnabled")
        var display = NotchDisplaySettings()
        display.resolve = .hidden
        display.gpu = .whenActive
        display.uploads = .hidden
        display.barStyle = .status
        for field in NotchDisplaySettings.Field.allCases { display[field] = false }
        display.save(to: defaults)
        #expect(NotchDisplaySettings(defaults: defaults) == display)
        NotchDisplaySettings().save(to: defaults)
        #expect(defaults.object(forKey: "t3notch.display") == nil)
        #expect(defaults.bool(forKey: "t3notch.mx4HapticsEnabled"))
    }

    @Test func unreadablePreferencesAndFutureOptionsFallBackPerField() throws {
        let suite = "dev.t3notch.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("invalid", forKey: "t3notch.display")
        #expect(NotchDisplaySettings(defaults: defaults) == .init())
        defaults.set(["gpu": "hidden", "resolve": "unknown", "barStyle": 1,
                      "hidden": ["duration", "futureField"]] as [String: Any], forKey: "t3notch.display")
        var expected = NotchDisplaySettings()
        expected.gpu = .hidden
        expected[.duration] = false
        #expect(NotchDisplaySettings(defaults: defaults) == expected)
    }
}
