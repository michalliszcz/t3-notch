import Darwin
import Foundation
import SQLite3
import Synchronization
import Testing
@testable import T3NotchCore

struct T3NotchCoreTests {
    @Test func deepLinkEncodesColonInMcpThreadId() {
        let env = "ab9df5cb-1fa9-44fc-ac43-cba1a8c24239"
        let tid = "mcp:2e63e8b2-bfc1-4e5b-b822-c374fc418899"
        let url = T3DeepLink.appURL(environmentId: env, threadId: tid)
        #expect(url?.absoluteString == "t3code://threads/ab9df5cb-1fa9-44fc-ac43-cba1a8c24239/mcp%3A2e63e8b2-bfc1-4e5b-b822-c374fc418899")
    }

    @Test func zeroAllocISODateParserMatchesFoundationAcrossFormats() {
        let iso1 = "2026-12-03T10:56:04.714Z"
        let parsed1 = T3DatabaseReader.parseISODate(iso1)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ref1 = f.date(from: iso1)!
        #expect(parsed1 != nil)
        #expect(abs(parsed1!.timeIntervalSince(ref1)) < 0.002)

        let isoOffset = "2026-12-04T01:26:52+01:00"
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        let ref2 = f2.date(from: isoOffset)!
        let parsed2 = T3DatabaseReader.parseISODate(isoOffset)
        #expect(parsed2 != nil)
        #expect(abs(parsed2!.timeIntervalSince(ref2)) < 0.002)

        let localStr = "2026-12-03 12:07:16"
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let ref3 = df.date(from: localStr)!
        let parsed3 = T3DatabaseReader.parseISODate(localStr)
        #expect(parsed3 == ref3)
    }

    @Test func snapshotContentEqualityIgnoresCapturedAt() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(45)
        let s0 = DashboardSnapshot(capturedAt: t0, environmentId: "env1", completedTodayCount: 3)
        let s1 = DashboardSnapshot(capturedAt: t1, environmentId: "env1", completedTodayCount: 3)
        #expect(s0 != s1)
        #expect(s0.hasSameVisibleContent(as: s1))
    }

    @Test func studioQueuesSortsTicketsByPriorityAndIgnoresDeadPid() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3notch-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let czekaja = tmp.appendingPathComponent(".local/state/resolve-kolejka/czekaja")
        try FileManager.default.createDirectory(at: czekaja, withIntermediateDirectories: true)

        let myPid = getpid()
        let t1: [String: Any] = [
            "job": "j-podcast",
            "projekt": "Podcast Ep 12",
            "priorytet": 9,
            "watek": "mcp:podcast",
            "zgloszono": 100.0,
            "pid": myPid,
        ]
        let t2: [String: Any] = [
            "job": "j-launch-film",
            "projekt": "Acme Launch",
            "priorytet": 2,
            "watek": "mcp:launch-film",
            "zgloszono": 200.0,
            "pid": myPid,
        ]
        let dead: [String: Any] = [
            "job": "j-dead",
            "projekt": "Ghost",
            "priorytet": 1,
            "pid": 999_999,
        ]

        try JSONSerialization.data(withJSONObject: t1).write(to: czekaja.appendingPathComponent("1.json"))
        try JSONSerialization.data(withJSONObject: t2).write(to: czekaja.appendingPathComponent("2.json"))
        try JSONSerialization.data(withJSONObject: dead).write(to: czekaja.appendingPathComponent("3.json"))

        let lockDict: [String: Any] = [
            "wlasciciel": "t3:mcp:brand-promo",
            "projekt": "Brand Promo",
            "pid": myPid,
            "od": "2026-12-03 12:00:00",
        ]
        try JSONSerialization.data(withJSONObject: lockDict).write(to: tmp.appendingPathComponent(".resolve-lock"))

        let reader = StudioQueuesReader(homeDir: tmp)
        let snap = reader.readResolveSnapshot()

        #expect(snap.isBusyOrReserved)
        #expect(snap.activeProjectLabel == "Brand Promo")
        #expect(snap.activeThreadId == "mcp:brand-promo")
        #expect(snap.tickets.map(\.project) == ["Acme Launch", "Podcast Ep 12"])
    }

    @Test func extractUploadLabelParsesFlagAndFilename() {
        let cmd1 = "python3 /opt/tools/scripts/wrzut.py /Volumes/T7/04_RENDER/Brand_Promo_v3.mp4 --projekt 7 --label \"Brand Promo Final v3\" --standard"
        #expect(StudioQueuesReader.extractUploadLabel(from: cmd1) == "Brand Promo Final v3")

        let cmd2 = "mpa wrzut /Volumes/T7/04_RENDER/Launch_Film_v07.mp4 --standard"
        #expect(StudioQueuesReader.extractUploadLabel(from: cmd2) == "Launch_Film_v07")
    }

    @Test func glanceModeTransitionsBetweenNeedsYouWorkingAndAllClear() {
        let empty = DashboardSnapshot(completedTodayCount: 4)
        #expect(empty.isCompletelyIdle)
        #expect(empty.glanceMode == .allClear(completedTodayCount: 4))

        let workingThread = T3ThreadSummary(
            id: "t1",
            environmentId: "env1",
            title: "#796 Acme Launch Film",
            projectTitle: "mp-resolve",
            modelLabel: "Opus 5.5",
            badge: .working,
            startedAt: Date(),
            updatedAt: Date(),
            activeDetail: "Render 4K",
            backgroundTaskCount: 1,
            isSettled: false
        )
        let busy = DashboardSnapshot(activeThreads: [workingThread])
        #expect(!busy.isCompletelyIdle)
        #expect(busy.glanceMode == .working(activeCount: 1, summary: "#796 Acme Launch Film"))

        let approvalThread = T3ThreadSummary(
            id: "t2",
            environmentId: "env1",
            title: "#797 Podcast exports",
            projectTitle: "mp-resolve",
            modelLabel: "Opus 5.5",
            badge: .approval,
            startedAt: Date(),
            updatedAt: Date(),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false
        )
        let attn = DashboardSnapshot(activeThreads: [workingThread, approvalThread])
        #expect(attn.glanceMode == .needsYou(count: 1, primaryTitle: "#797 Podcast exports"))
    }

    @Test func wsRpcBuilderAndParserHandleHeartbeatSuccessAndFailure() throws {
        let wsUrl = T3OrganizeClient.wsEndpointURL(from: "http://127.0.0.1:3773")
        #expect(wsUrl?.absoluteString == "ws://127.0.0.1:3773/ws?orchestrationProtocol=2")

        let reqData = try T3OrganizeClient.buildRpcRequestData(
            id: "7",
            commandId: "cmd-1",
            threadId: "t-123",
            action: .unsettle
        )
        let reqObj = try #require(JSONSerialization.jsonObject(with: reqData) as? [String: Any])
        #expect(reqObj["_tag"] as? String == "Request")
        #expect(reqObj["id"] as? String == "7")
        #expect(reqObj["tag"] as? String == "orchestration.dispatchCommand")
        let payload = try #require(reqObj["payload"] as? [String: Any])
        #expect(payload["type"] as? String == "thread.unsettle")
        #expect(payload["reason"] as? String == "user")
        #expect(payload["threadId"] as? String == "t-123")

        let pong = #"{"_tag":"Pong"}"#
        #expect(T3OrganizeClient.parseRpcFrame(data: Data(pong.utf8), expectedRequestId: "7") == .keepWaiting)

        let okExit = #"[{"_tag":"Pong"},{"_tag":"Exit","requestId":"7","exit":{"_tag":"Success","value":{"sequence":42}}}]"#
        #expect(T3OrganizeClient.parseRpcFrame(data: Data(okExit.utf8), expectedRequestId: "7") == .succeeded)

        let failExit = #"{"_tag":"Exit","requestId":"7","exit":{"_tag":"Failure","cause":[{"_tag":"Fail","error":{"message":"Thread not found"}}]}}"#
        #expect(T3OrganizeClient.parseRpcFrame(data: Data(failExit.utf8), expectedRequestId: "7") == .failed("Thread not found"))
    }

    @Test func sqliteReaderClassifiesThreadsSkipsStoppedAndSeparatesUnsettledFromSettled() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-studio-1".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path

        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE INDEX orchestration_v2_projection_turn_items_run_ordinal_idx ON orchestration_v2_projection_turn_items (run_id, ordinal);

        INSERT INTO projection_projects VALUES ('p1', 'mp-resolve', NULL);

        INSERT INTO orchestration_v2_projection_provider_threads VALUES (
            'pt-bg',
            '{"pendingBackgroundTasks":[{"description":"Blender 15 scen","awaited":true}]}'
        );

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('mcp:launch-film', 'p1', 'Acme Launch v07', '2026-12-03T12:00:00Z', NULL, NULL, 'pt-bg', '{"modelSelection":{"model":"claude-opus-5-5"},"lineage":{"parentThreadId":null}}'),
            ('mcp:brand-promo', 'p1', 'Brand Promo v10', '2026-12-03T11:30:00Z', NULL, NULL, NULL, '{"modelSelection":{"model":"gemini-4-carbon"},"lineage":{"parentThreadId":null}}'),
            ('mcp:stopped', 'p1', 'Stopped run', '2026-12-03T11:25:00Z', NULL, NULL, NULL, '{"latestRunStopRequested":true,"lineage":{"parentThreadId":null}}'),
            ('mcp:unsettled-done', 'p1', 'Unsettled Done', '2026-12-03T11:22:00Z', NULL, NULL, NULL, '{"lineage":{"parentThreadId":null}}'),
            ('mcp:dup1', 'p1', '#797 Podcast Ep 12', '2026-12-03T11:20:00Z', NULL, NULL, NULL, '{"settledOverride":"settled","lineage":{"parentThreadId":null}}'),
            ('mcp:dup2', 'p1', '#797 Podcast Ep 12', '2026-12-03T11:10:00Z', NULL, NULL, NULL, '{"settledAt":"2026-12-03T11:11:00Z","lineage":{"parentThreadId":null}}'),
            ('sub:1', 'p1', 'Child subagent', '2026-12-03T12:01:00Z', NULL, NULL, NULL, '{"lineage":{"parentThreadId":"mcp:launch-film"}}');

        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r1', 'mcp:launch-film', 1, 'completed', '2026-12-03T11:50:00Z', '2026-12-03T11:55:00Z', '{"startedAt":"2026-12-03T11:50:00Z"}'),
            ('r2', 'mcp:brand-promo', 1, 'running', '2026-12-03T11:30:00Z', NULL, '{"startedAt":"2026-12-03T11:30:00Z"}'),
            ('r3', 'sub:1', 1, 'running', '2026-12-03T12:01:00Z', NULL, '{}'),
            ('r4', 'mcp:stopped', 1, 'completed', '2026-12-03T11:20:00Z', '2026-12-03T11:25:00Z', '{}'),
            ('r4b', 'mcp:unsettled-done', 1, 'completed', '2026-12-03T11:20:00Z', '2026-12-03T11:22:00Z', '{}'),
            ('r5', 'mcp:dup1', 1, 'completed', '2026-12-03T11:15:00Z', '2026-12-03T11:20:00Z', '{}'),
            ('r6', 'mcp:dup2', 1, 'completed', '2026-12-03T11:05:00Z', '2026-12-03T11:10:00Z', '{}');

        INSERT INTO orchestration_v2_projection_turn_items VALUES
            ('r2', 10, 'mcp:brand-promo', 'command_execution', 'in_progress', '2026-12-03T11:31:00Z', '{"input":"eksport-dostawa --detach"}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: T3DatabaseReader.parseISODate("2026-12-03T12:05:00Z")!)

        #expect(res.environmentId == "env-studio-1")
        // Active zawiera: working, waiting oraz unsettled-done!
        #expect(res.active.count == 3)
        #expect(res.active[0].id == "mcp:brand-promo")
        #expect(res.active[1].id == "mcp:launch-film")
        #expect(res.active[2].id == "mcp:unsettled-done")
        #expect(res.active[2].badge == .done)
        #expect(!res.active[2].isSettled)
        // Settled zawiera tylko te z settledOverride="settled" / settledAt != nil, zdeduplikowane po tytule
        #expect(res.recentCompleted.count == 1)
        #expect(res.recentCompleted[0].id == "mcp:dup1")
        #expect(res.recentCompleted[0].isSettled)
    }

    @Test func sqliteReaderPicksRunningRunOverHigherOrdinalCancelledRun() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-studio-1".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path

        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE INDEX orchestration_v2_projection_turn_items_run_ordinal_idx ON orchestration_v2_projection_turn_items (run_id, ordinal);

        INSERT INTO projection_projects VALUES ('p-studio', 'Studio', NULL);
        INSERT INTO orchestration_v2_projection_threads VALUES (
            'c883f0f0', 'p-studio', 'Kolejka Resolve między sesjami', '2026-12-04T08:13:00Z',
            NULL, NULL, NULL, '{"modelSelection":{"model":"gemini-4-neon"},"lineage":{"parentThreadId":null}}'
        );
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r6', 'c883f0f0', 6, 'completed', '2026-12-04T07:31:00Z', '2026-12-04T08:05:00Z', '{}'),
            ('r7', 'c883f0f0', 7, 'interrupted', '2026-12-04T07:36:00Z', '2026-12-04T08:12:45Z', '{}'),
            ('r8', 'c883f0f0', 8, 'running', '2026-12-04T07:47:28Z', NULL, '{"startedAt":"2026-12-04T07:47:28Z"}'),
            ('r9', 'c883f0f0', 9, 'cancelled', '2026-12-04T07:50:33Z', '2026-12-04T08:12:50Z', '{}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: T3DatabaseReader.parseISODate("2026-12-04T08:14:00Z")!)

        #expect(res.active.count == 1)
        #expect(res.active[0].id == "c883f0f0")
        #expect(res.active[0].title == "Kolejka Resolve między sesjami")
        #expect(res.active[0].badge == .working)
    }

    @Test func eventDetectorTriggersOnThreadCompletedAndNeedsInput() {
        let now = Date(timeIntervalSince1970: 1_796_372_000)
        let runningThread = T3ThreadSummary(
            id: "t-1",
            environmentId: "env1",
            title: "#797 podcast-eksporty",
            projectTitle: "mp-resolve",
            modelLabel: "Opus 5.5",
            badge: .working,
            startedAt: now.addingTimeInterval(-120),
            updatedAt: now,
            activeDetail: "Render 4K",
            backgroundTaskCount: 0,
            isSettled: false
        )

        let snap0 = DashboardSnapshot(capturedAt: now, activeThreads: [runningThread])
        let (badges0, alert0) = NotchEventDetector.detectTransition(previousBadges: nil, currentSnapshot: snap0, now: now)
        #expect(alert0 == nil)
        #expect(badges0["t-1"] == .working)

        let doneThread = T3ThreadSummary(
            id: "t-1",
            environmentId: "env1",
            title: "#797 podcast-eksporty",
            projectTitle: "mp-resolve",
            modelLabel: "Opus 5.5",
            badge: .done,
            startedAt: nil,
            updatedAt: now.addingTimeInterval(10),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false
        )
        let snap1 = DashboardSnapshot(capturedAt: now.addingTimeInterval(10), activeThreads: [doneThread])
        let (badges1, alert1) = NotchEventDetector.detectTransition(previousBadges: badges0, currentSnapshot: snap1, now: now.addingTimeInterval(10))
        #expect(alert1?.kind == .threadCompleted)
        #expect(alert1?.thread.id == "t-1")

        let inputThread = T3ThreadSummary(
            id: "t-2",
            environmentId: "env1",
            title: "Oferta dla klienta",
            projectTitle: "mp-admin",
            modelLabel: "Opus 5.5",
            badge: .input,
            startedAt: nil,
            updatedAt: now.addingTimeInterval(20),
            activeDetail: "Czeka na odpowiedź",
            backgroundTaskCount: 0,
            isSettled: false
        )
        let snap2 = DashboardSnapshot(capturedAt: now.addingTimeInterval(20), activeThreads: [inputThread, doneThread])
        let (_, alert2) = NotchEventDetector.detectTransition(previousBadges: badges1, currentSnapshot: snap2, now: now.addingTimeInterval(20))
        #expect(alert2?.kind == .needsInput)
        #expect(alert2?.thread.id == "t-2")
    }

    @Test func displayGeometryDetectsMacBookProHardwareNotchVsStudioDisplay() {
        let studio = NotchDisplayGeometry.resolve(
            safeAreaTop: 0,
            menuBarHeight: 30,
            auxLeftMaxX: nil,
            auxRightMinX: nil
        )
        #expect(!studio.hasHardwareNotch)
        #expect(studio.closedHeight == 30)
        #expect(studio.expandedWidth == 468)

        let mbp14 = NotchDisplayGeometry.resolve(
            safeAreaTop: 38,
            menuBarHeight: 39,
            auxLeftMaxX: 790,
            auxRightMinX: 1010
        )
        #expect(mbp14.hasHardwareNotch)
        #expect(mbp14.closedHeight == 38.5)
        #expect(mbp14.hardwareNotchWidth == 220)
        #expect(mbp14.compactLeftWingWidth == 26)
        #expect(mbp14.expandedWidth == 500)
        #expect(mbp14.canvasWidth == 564)

        let mbpExactMenu = NotchDisplayGeometry.resolve(
            safeAreaTop: 38,
            menuBarHeight: 38,
            auxLeftMaxX: 790,
            auxRightMinX: 1010
        )
        #expect(mbpExactMenu.closedHeight == 38)
    }

    @Test func cardElevationFloatsOnHoverAndDropsBelowActiveWindowWhenPinnedIdle() {
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: true, isClickExpanded: false, isEventExpanded: false, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: true, isEventExpanded: false, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: false, isEventExpanded: true, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: true, isClickExpanded: false, isEventExpanded: false, isPinned: true))
        #expect(!NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: false, isEventExpanded: false, isPinned: true))
    }

    @Test func fullscreenHidesNotchUntilHoverClickOrAlert() {
        #expect(NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isPointerOverNotch: false, isEventExpanded: false))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isPointerOverNotch: true, isEventExpanded: false))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isPointerOverNotch: false, isEventExpanded: true))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: false, isPointerOverNotch: false, isEventExpanded: false))

        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        #expect(NotchFullscreenPolicy.coversWholeScreen(window: screen, screen: screen))
        #expect(!NotchFullscreenPolicy.coversWholeScreen(window: CGRect(x: 0, y: 39, width: 1800, height: 1130), screen: screen))
        #expect(!NotchFullscreenPolicy.coversWholeScreen(window: CGRect(x: 19, y: 44, width: 1769, height: 998), screen: screen))
    }

    @Test func eventAlertAloneShowsOnlyThatThreadNotTheWholeList() {
        #expect(NotchDrawerContent.showsAlertOnly(hasAlert: true, isHovered: false, isClickExpanded: false, isEventExpanded: true, isPinned: false))
        #expect(!NotchDrawerContent.showsAlertOnly(hasAlert: true, isHovered: true, isClickExpanded: false, isEventExpanded: true, isPinned: false))
        #expect(!NotchDrawerContent.showsAlertOnly(hasAlert: true, isHovered: false, isClickExpanded: true, isEventExpanded: true, isPinned: false))
        #expect(!NotchDrawerContent.showsAlertOnly(hasAlert: true, isHovered: false, isClickExpanded: false, isEventExpanded: true, isPinned: true))
        #expect(!NotchDrawerContent.showsAlertOnly(hasAlert: false, isHovered: false, isClickExpanded: false, isEventExpanded: false, isPinned: false))
    }

    @Test func snapshotCodableRoundTripAndLocalRemoteMerge() throws {
        let now = Date(timeIntervalSince1970: 1_796_375_000)
        let localSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: "env-book",
            activeThreads: [],
            recentCompletedThreads: [
                T3ThreadSummary(
                    id: "b1",
                    environmentId: "env-book",
                    title: "Wątek na MacBooku",
                    projectTitle: "MacBook",
                    modelLabel: "Opus 5.5",
                    badge: .done,
                    startedAt: nil,
                    updatedAt: now.addingTimeInterval(-3600),
                    activeDetail: nil,
                    backgroundTaskCount: 0,
                    isSettled: true
                ),
            ],
            completedTodayCount: 1
        )
        let studioThread = T3ThreadSummary(
            id: "s1",
            environmentId: "env-studio",
            title: "#44 quarterly-report-draft",
            projectTitle: "acme-docs",
            modelLabel: "Opus 5.5",
            badge: .working,
            startedAt: now.addingTimeInterval(-120),
            updatedAt: now,
            activeDetail: "Analyzing",
            backgroundTaskCount: 0,
            isSettled: false
        )
        let studioSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: "env-studio",
            activeThreads: [studioThread],
            completedTodayCount: 4,
            resolve: ResolveQueueSnapshot(
                state: .busy(owner: "t3:s1", threadId: "s1", project: "Podcast Ep 12", startedAt: now, pid: 100)
            )
        )

        let encoded = try #require(studioSnap.encodeNDJSONLine())
        let decoded = try #require(DashboardSnapshot.decodeNDJSONLine(encoded))
        #expect(decoded.hasSameVisibleContent(as: studioSnap))

        let merged = DashboardSnapshot.merged(local: localSnap, remote: decoded, remoteLabel: "Studio")
        #expect(merged.activeThreads.count == 1)
        #expect(merged.activeThreads[0].environmentId == "env-studio")
        #expect(merged.activeThreads[0].sourceHostLabel == "Studio")
        #expect(merged.activeThreads[0].deepLinkURL?.absoluteString == "t3code://threads/env-studio/s1")
        #expect(merged.resolve.isBusyOrReserved)
        #expect(merged.effectiveResolveEnvironmentId == "env-studio")
        #expect(merged.completedTodayCount == 5)
    }

    @Test func sshConfigParserAndSafeThreadIdValidation() {
        #expect(RemoteStudioConfig.isSafeHostAlias("studio"))
        #expect(!RemoteStudioConfig.isSafeHostAlias("-oProxyCommand=x"))
        #expect(RemoteStudioConfig.detectRemoteHostAlias(env: [:], defaults: UserDefaults(suiteName: "t3notch.test.empty")!) == nil)
        #expect(RemoteStudioConfig.isSafeThreadId("mcp:f552dc2c-84a5-4773-9068-744caeaa8ad6"))
        #expect(!RemoteStudioConfig.isSafeThreadId("abc; rm -rf /"))
    }

    @Test func snappyDecoderHandlesLiteralsCopiesAndOverlappingRLE() throws {
        // Construct a valid Snappy stream encoding "ABCDE" + RLE copy of "AB" repeated 6 times -> "ABCDEABABAB" (len 11)
        // Wait: overlapping RLE: offset=2, len=6 after "ABCDE" -> copies "DE" x 3 = "ABCDEDEDEDE" (len 11)
        var encoded = Data()
        encoded.append(11) // uncompressed length = 11
        encoded.append(UInt8((5 - 1) << 2)) // literal of length 5
        encoded.append(contentsOf: Array("ABCDE".utf8))
        // Copy with 1-byte offset: tagType=1, len=6 -> ((6-4)<<2) | 1 = 0x09, offset=2
        encoded.append(0x09)
        encoded.append(0x02)

        let decoded = try #require(SnappyDecoder.decompress(encoded))
        #expect(String(data: decoded, encoding: .utf8) == "ABCDEDEDEDE")

        // Invalid offset (offset > outPos) must fail safely without crashing
        let bad = Data([10, 0x00, 0x41, 0x05, 0x10])
        #expect(SnappyDecoder.decompress(bad) == nil)
    }

    @Test func v8StringExtractorHandlesBlinkEnvelopeOneByteAndTwoByteStrings() throws {
        let jsonStr = #"{"schemaVersion":3,"environmentId":"env-1"}"#

        // TwoByteString (UTF-16LE) wrapped in Blink 0xFF 0x15 + trailer + V8 0xFF 0x10 + pad 0x00 + 0x63
        let utf16 = Data(jsonStr.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        var blinkTwoByte = Data([0xFF, 0x15, 0xFE])
        blinkTwoByte.append(Data(repeating: 0x00, count: 12))
        blinkTwoByte.append(contentsOf: [0xFF, 0x10, 0x00, 0x63])
        appendTestVarint(UInt64(utf16.count), to: &blinkTwoByte)
        blinkTwoByte.append(utf16)

        let extractedTwoByte = try #require(T3DesktopCacheReader.extractV8JSONStringData(from: blinkTwoByte))
        #expect(String(data: extractedTwoByte, encoding: .utf8) == jsonStr)

        // OneByteString (0x22)
        var blinkOneByte = Data([0xFF, 0x15, 0xFF, 0x10, 0x22])
        appendTestVarint(UInt64(jsonStr.utf8.count), to: &blinkOneByte)
        blinkOneByte.append(Data(jsonStr.utf8))

        let extractedOneByte = try #require(T3DesktopCacheReader.extractV8JSONStringData(from: blinkOneByte))
        #expect(String(data: extractedOneByte, encoding: .utf8) == jsonStr)
    }

    @Test func desktopCacheReaderReadsMultiEnvWALExternalBlobAndRespectsRunningGuard() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3idb-\(UUID().uuidString)")
        let ldbDir = tmp.appendingPathComponent("IndexedDB/t3code_app_0.indexeddb.leveldb")
        let blobDir = tmp.appendingPathComponent("IndexedDB/t3code_app_0.indexeddb.blob/1/00")
        try FileManager.default.createDirectory(at: ldbDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = T3DatabaseReader.parseISODate("2026-12-09T18:35:00Z")!

        // Build WAL with:
        // - Metadata: store 2 = "shell", store 4 = "server-config"
        // - server-config for env-studio ("Studio") and env-vps ("Build Box")
        // - shell for env-local (should be excluded), env-studio (inline Snappy), env-vps (external blob #42 -> 1/00/2a)
        let studioConfigJSON = #"{"schemaVersion":1,"environmentId":"env-studio","config":{"environment":{"environmentId":"env-studio","label":"Studio"}}}"#
        let vpsConfigJSON = #"{"schemaVersion":1,"environmentId":"env-vps","config":{"environment":{"environmentId":"env-vps","label":"Build Box"}}}"#

        let localShellJSON = """
        {"schemaVersion":3,"environmentId":"env-local","snapshot":{"schemaVersion":2,"projects":[{"id":"p0","title":"Laptop"}],"threads":[
            {"id":"local-1","projectId":"p0","title":"Local Thread","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:34:00Z","modelSelection":{"model":"gemini-4-neon"},"lineage":{"parentThreadId":null}}
        ]}}
        """

        let studioShellJSON = """
        {"schemaVersion":3,"environmentId":"env-studio","snapshot":{"schemaVersion":2,"projects":[{"id":"p1","title":"acme-web"}],"threads":[
            {"id":"st-goal","projectId":"p1","title":"Speed optimization","status":"running","activityRunStatus":"running","activityRunStartedAt":"2026-12-09T18:20:00Z","updatedAt":"2026-12-09T18:34:30Z","modelSelection":{"model":"gemini-4-neon"},"goal":{"objective":"Make it fast","status":"active"},"lineage":{"parentThreadId":null}},
            {"id":"st-input","projectId":"p1","title":"Need API choice","status":"completed","pendingRuntimeRequest":{"kind":"user_input"},"updatedAt":"2026-12-09T18:33:00Z","modelSelection":{"model":"claude-opus-5-5"},"lineage":{"parentThreadId":null}},
            {"id":"st-sub","projectId":"p1","title":"Child worker","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:34:40Z","lineage":{"parentThreadId":"st-goal"}},
            {"id":"st-snoozed","projectId":"p1","title":"Snoozed thread","status":"completed","snoozedUntil":"2026-12-10T10:00:00Z","updatedAt":"2026-12-09T18:00:00Z","lineage":{"parentThreadId":null}},
            {"id":"st-settled","projectId":"p1","title":"Old settled","status":"completed","settledOverride":"settled","settledAt":"2026-12-09T17:00:00Z","updatedAt":"2026-12-09T17:00:00Z","lineage":{"parentThreadId":null}}
        ]}}
        """

        let vpsShellJSON = """
        {"schemaVersion":3,"environmentId":"env-vps","snapshot":{"schemaVersion":2,"projects":[{"id":"p2","title":"deploy-api"}],"threads":[
            {"id":"vps-1","projectId":"p2","title":"Nightly build","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:34:50Z","modelSelection":{"model":"claude-sonnet-5-5"},"lineage":{"parentThreadId":null}}
        ]}}
        """

        // Write external blob file 0x2a (42) containing Snappy-wrapped Blink V8 string
        let vpsExternalPayload = makeSnappyBlinkEnvelope(jsonString: vpsShellJSON)
        try vpsExternalPayload.write(to: blobDir.appendingPathComponent("2a"))

        // Build LevelDB WriteBatch ops
        var ops: [(isPresent: Bool, key: Data, value: Data)] = [
            // Metadata: store 2 = "shell", store 4 = "server-config"
            (true, Data([0x00, 0x01, 0x00, 0x00, 0x32, 0x02, 0x00]), encodeUTF16BE("shell")),
            (true, Data([0x00, 0x01, 0x00, 0x00, 0x32, 0x04, 0x00]), encodeUTF16BE("server-config")),
            // Server configs
            (true, makeIDBDataKey(db: 1, store: 4, index: 1, key: "env-studio"), makeIDBInlineSnappyValue(version: 1, jsonString: studioConfigJSON)),
            (true, makeIDBDataKey(db: 1, store: 4, index: 1, key: "env-vps"), makeIDBInlineSnappyValue(version: 2, jsonString: vpsConfigJSON)),
            // Shells: local + studio inline + vps external blob
            (true, makeIDBDataKey(db: 1, store: 2, index: 1, key: "env-local"), makeIDBInlineSnappyValue(version: 3, jsonString: localShellJSON)),
            (true, makeIDBDataKey(db: 1, store: 2, index: 1, key: "env-studio"), makeIDBInlineSnappyValue(version: 4, jsonString: studioShellJSON)),
            (true, makeIDBDataKey(db: 1, store: 2, index: 1, key: "env-vps"), Data([0x05, 0xFF, 0x11, 0x01, 0x64, 0x00])),
            (true, makeIDBDataKey(db: 1, store: 2, index: 3, key: "env-vps"), Data([0x00, 42])),
        ]

        let batch1 = makeWriteBatch(baseSeq: 100, ops: ops)
        let walData = makeLevelDBLogRecord(payload: batch1)
        try walData.write(to: ldbDir.appendingPathComponent("000005.log"))

        // When desktop app is NOT running -> must return empty to prevent stale threads
        let stoppedReader = T3DesktopCacheReader(desktopDataDir: tmp, isDesktopAppRunning: { false })
        #expect(stoppedReader.readRemoteEnvironments(excluding: "env-local", now: now).isEmpty)

        // When desktop app IS running -> returns both Studio and Build Box, excludes env-local
        let reader = T3DesktopCacheReader(desktopDataDir: tmp, isDesktopAppRunning: { true })
        let remotes = reader.readRemoteEnvironments(excluding: "env-local", now: now)
        #expect(remotes.count == 2)
        #expect(remotes.map(\.label) == ["Build Box", "Studio"])

        let vps = try #require(remotes.first { $0.environmentId == "env-vps" })
        #expect(vps.snapshot.activeThreads.count == 1)
        #expect(vps.snapshot.activeThreads[0].title == "Nightly build")
        #expect(vps.snapshot.activeThreads[0].badge == .working)
        #expect(vps.snapshot.activeThreads[0].deepLinkURL?.absoluteString == "t3code://threads/env-vps/vps-1")

        let studio = try #require(remotes.first { $0.environmentId == "env-studio" })
        // Active: st-input (rank 1), st-goal (rank 3); subagent & snoozed skipped; st-settled in recentCompleted
        #expect(studio.snapshot.activeThreads.count == 2)
        #expect(studio.snapshot.activeThreads[0].id == "st-input")
        #expect(studio.snapshot.activeThreads[0].badge == .input)
        #expect(studio.snapshot.activeThreads[1].id == "st-goal")
        #expect(studio.snapshot.activeThreads[1].badge == .working)
        #expect(studio.snapshot.activeThreads[1].hasActiveGoal)
        #expect(studio.snapshot.activeThreads[1].badgeLabel == "Goal")
        #expect(studio.snapshot.recentCompletedThreads.count == 1)
        #expect(studio.snapshot.recentCompletedThreads[0].id == "st-settled")

        // Tombstone deletion of env-vps in a newer WAL record removes it cleanly
        ops = [(false, makeIDBDataKey(db: 1, store: 2, index: 1, key: "env-vps"), Data())]
        let batch2 = makeWriteBatch(baseSeq: 200, ops: ops)
        var walWithDelete = walData
        walWithDelete.append(makeLevelDBLogRecord(payload: batch2))
        try walWithDelete.write(to: ldbDir.appendingPathComponent("000005.log"))

        let afterDelete = reader.readRemoteEnvironments(excluding: "env-local", now: now)
        #expect(afterDelete.map(\.environmentId) == ["env-studio"])
    }

    @Test func sqliteReaderReadsActiveGoalBadge() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-goal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-local".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );
        INSERT INTO projection_projects VALUES ('p1', 'acme-web', NULL);
        INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt-goal', '{"goal":{"objective":"Optimize","status":"active"}}');
        INSERT INTO orchestration_v2_projection_threads VALUES (
            't-goal', 'p1', 'Long running goal', '2026-12-09T18:30:00Z', NULL, NULL, 'pt-goal',
            '{"modelSelection":{"model":"gemini-4-neon"},"lineage":{"parentThreadId":null}}'
        );
        INSERT INTO orchestration_v2_projection_runs VALUES ('r1', 't-goal', 1, 'running', '2026-12-09T18:20:00Z', NULL, '{"startedAt":"2026-12-09T18:20:00Z"}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: T3DatabaseReader.parseISODate("2026-12-09T18:35:00Z")!)
        #expect(res.active.count == 1)
        #expect(res.active[0].hasActiveGoal)
        #expect(res.active[0].badgeLabel == "Goal")
    }

    @Test func mergedMultiEnvironmentPrefersEarlierSourceAndIncludesThirdEnvironment() {
        let now = Date(timeIntervalSince1970: 1_796_375_000)
        let localSnap = DashboardSnapshot(capturedAt: now, environmentId: "env-book")

        let sshStudioThread = T3ThreadSummary(
            id: "s1", environmentId: "env-studio", title: "From SSH",
            projectTitle: "Studio", modelLabel: "Opus 5.5", badge: .working,
            startedAt: now, updatedAt: now, activeDetail: "Live turn detail",
            backgroundTaskCount: 0, isSettled: false
        )
        let sshStudioSnap = DashboardSnapshot(
            capturedAt: now, environmentId: "env-studio", activeThreads: [sshStudioThread],
            resolve: ResolveQueueSnapshot(state: .busy(owner: "t3:s1", threadId: "s1", project: "Edit", startedAt: now, pid: 1))
        )

        let cacheStudioThread = T3ThreadSummary(
            id: "s1", environmentId: "env-studio", title: "From Cache",
            projectTitle: "Studio", modelLabel: "Opus 5.5", badge: .working,
            startedAt: now, updatedAt: now, activeDetail: nil,
            backgroundTaskCount: 0, isSettled: false
        )
        let cacheStudioSnap = DashboardSnapshot(capturedAt: now, environmentId: "env-studio", activeThreads: [cacheStudioThread])

        let vpsThread = T3ThreadSummary(
            id: "v1", environmentId: "env-vps", title: "Build worker",
            projectTitle: "api", modelLabel: "Sonnet 5.5", badge: .working,
            startedAt: now, updatedAt: now.addingTimeInterval(-10), activeDetail: nil,
            backgroundTaskCount: 0, isSettled: false
        )
        let vpsSnap = DashboardSnapshot(capturedAt: now, environmentId: "env-vps", activeThreads: [vpsThread])

        let merged = DashboardSnapshot.merged(local: localSnap, remotes: [
            RemoteEnvironmentSnapshot(environmentId: "env-studio", label: "Studio", snapshot: sshStudioSnap),
            RemoteEnvironmentSnapshot(environmentId: "env-studio", label: "Studio Cache", snapshot: cacheStudioSnap),
            RemoteEnvironmentSnapshot(environmentId: "env-vps", label: "Build Box", snapshot: vpsSnap),
        ])

        #expect(merged.activeThreads.count == 2)
        let studioMerged = merged.activeThreads.first { $0.environmentId == "env-studio" }
        #expect(studioMerged?.title == "From SSH")
        #expect(studioMerged?.activeDetail == "Live turn detail")
        #expect(merged.resolve.isBusyOrReserved)
        let vpsMerged = merged.activeThreads.first { $0.environmentId == "env-vps" }
        #expect(vpsMerged?.sourceHostLabel == "Build Box")
    }

    @Test func emptyEksportDirectoryDoesNotTriggerLocalQueues() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3queues-empty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent(".local/state/eksport-dostawa"), withIntermediateDirectories: true)

        let reader = StudioQueuesReader(homeDir: tmp)
        #expect(!reader.hasConfiguredLocalQueues)

        try "{}".write(to: tmp.appendingPathComponent(".local/state/eksport-dostawa/job1.json"), atomically: true, encoding: .utf8)
        #expect(reader.hasConfiguredLocalQueues)
    }

    @Test func projectMonogramsReadFromSQLiteAndIndexedDBWithEnvironmentFallback() throws {
        // 1. Direct & legacy parser
        #expect(ProjectMonogram.parse(fromJSONString: #"{"kind":"monogram","text":"MB","color":"sky"}"#) == ProjectMonogram(text: "MB", color: "sky"))
        #expect(ProjectMonogram.parse(fromJSONString: #"{"kind":"lucide","name":"folder","monogramText":"ST","color":"pink"}"#) == ProjectMonogram(text: "ST", color: "pink"))
        #expect(ProjectMonogram.parse(fromJSONString: #"{"kind":"lucide","name":"folder","color":"gray"}"#) == nil)

        // 2. SQLite reader with project_icon_json + umbrella inheritance for sibling project
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-mono-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-book".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT, project_icon_json TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );
        INSERT INTO projection_projects VALUES
            ('p-mb', 'MacBook', NULL, '{"kind":"monogram","text":"MB","color":"sky"}'),
            ('p-dev', 'Developer', NULL, NULL);
        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t1', 'p-mb', 'Main task', '2026-12-09T18:30:00Z', NULL, NULL, NULL, '{"modelSelection":{"model":"gemini-4-neon"},"lineage":{"parentThreadId":null}}'),
            ('t2', 'p-dev', 'Repo task', '2026-12-09T18:29:00Z', NULL, NULL, NULL, '{"modelSelection":{"model":"claude-opus-5-5"},"lineage":{"parentThreadId":null}}');
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r1', 't1', 1, 'running', '2026-12-09T18:20:00Z', NULL, '{"startedAt":"2026-12-09T18:20:00Z"}'),
            ('r2', 't2', 1, 'running', '2026-12-09T18:21:00Z', NULL, '{"startedAt":"2026-12-09T18:21:00Z"}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: T3DatabaseReader.parseISODate("2026-12-09T18:35:00Z")!)
        #expect(res.active.count == 2)
        #expect(res.active[0].projectMonogram == ProjectMonogram(text: "MB", color: "sky"))
        #expect(res.active[1].projectMonogram == ProjectMonogram(text: "MB", color: "sky"))

        // 3. IndexedDB shell parser reads explicit projectIcon and falls back to matching environment label project
        let shellJSON = """
        {"schemaVersion":3,"environmentId":"env-studio","snapshot":{"schemaVersion":2,"projects":[
            {"id":"p-st","title":"Studio","projectIcon":{"kind":"monogram","text":"ST","color":"pink"}},
            {"id":"p-api","title":"acme-api","projectIcon":null},
            {"id":"p-custom","title":"acme-web","projectIcon":{"kind":"monogram","text":"AW","color":"emerald"}}
        ],"threads":[
            {"id":"s1","projectId":"p-st","title":"Umbrella","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:34:00Z","lineage":{"parentThreadId":null}},
            {"id":"s2","projectId":"p-api","title":"Sibling repo","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:33:00Z","lineage":{"parentThreadId":null}},
            {"id":"s3","projectId":"p-custom","title":"Custom repo","status":"running","activityRunStatus":"running","updatedAt":"2026-12-09T18:32:00Z","lineage":{"parentThreadId":null}}
        ]}}
        """
        let parsed = try #require(T3DesktopCacheReader.parseShellSnapshot(
            from: Data(shellJSON.utf8),
            expectedEnvironmentId: "env-studio",
            environmentLabel: "Studio",
            now: T3DatabaseReader.parseISODate("2026-12-09T18:35:00Z")!
        ))
        #expect(parsed.snapshot.activeThreads.count == 3)
        #expect(parsed.snapshot.activeThreads[0].projectMonogram == ProjectMonogram(text: "ST", color: "pink"))
        #expect(parsed.snapshot.activeThreads[1].projectMonogram == ProjectMonogram(text: "ST", color: "pink"))
        #expect(parsed.snapshot.activeThreads[2].projectMonogram == ProjectMonogram(text: "AW", color: "emerald"))
    }

    @Test func swipeToSettlePhysicsEligibilityRubberBandAndMomentumCommit() {
        // Eligibility: only completed unsettled threads that can be settled
        #expect(SwipeToSettlePhysics.isEligible(badge: .done, isSettledRow: false, canSettle: true))
        #expect(!SwipeToSettlePhysics.isEligible(badge: .working, isSettledRow: false, canSettle: true))
        #expect(!SwipeToSettlePhysics.isEligible(badge: .input, isSettledRow: false, canSettle: true))
        #expect(!SwipeToSettlePhysics.isEligible(badge: .done, isSettledRow: true, canSettle: true))
        #expect(!SwipeToSettlePhysics.isEligible(badge: .done, isSettledRow: false, canSettle: false))

        // 1:1 tracking inside travel range, soft rubber-band at right wall and past left overshoot
        #expect(SwipeToSettlePhysics.rubberBand(-50) == -50)
        #expect(SwipeToSettlePhysics.rubberBand(20) > 0 && SwipeToSettlePhysics.rubberBand(20) < 6)
        #expect(SwipeToSettlePhysics.rubberBand(-220) < -SwipeToSettlePhysics.maxUnresistedTravel)
        #expect(SwipeToSettlePhysics.rubberBand(-220) > -180)

        // Armed threshold & progress
        #expect(SwipeToSettlePhysics.progress(offset: 0) == 0)
        #expect(!SwipeToSettlePhysics.isArmed(offset: -75))
        #expect(SwipeToSettlePhysics.isArmed(offset: -76))
        #expect(SwipeToSettlePhysics.progress(offset: -92) == 1)

        // Commit decisions: distance, fast flick momentum projection, slow short release, cancelled gesture
        #expect(SwipeToSettlePhysics.shouldCommit(offset: -76, velocityPxPerSec: 0, cancelled: false))
        #expect(!SwipeToSettlePhysics.shouldCommit(offset: -76, velocityPxPerSec: 0, cancelled: true))
        #expect(!SwipeToSettlePhysics.shouldCommit(offset: -40, velocityPxPerSec: -50, cancelled: false))
        #expect(SwipeToSettlePhysics.shouldCommit(offset: -30, velocityPxPerSec: -800, cancelled: false))
        #expect(!SwipeToSettlePhysics.shouldCommit(offset: -10, velocityPxPerSec: -1200, cancelled: false))
    }

    // MARK: - LevelDB / Chromium IDB Test Fixtures

    private func appendTestVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    private func encodeUTF16BE(_ str: String) -> Data {
        Data(str.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
    }

    private func makeIDBDataKey(db: UInt8, store: UInt8, index: UInt8, key: String) -> Data {
        var d = Data([0x00, db, store, index, 0x01])
        appendTestVarint(UInt64(key.utf16.count), to: &d)
        d.append(encodeUTF16BE(key))
        return d
    }

    private func snappyEncodeUncompressed(_ raw: Data) -> Data {
        var out = Data()
        appendTestVarint(UInt64(raw.count), to: &out)
        var offset = 0
        while offset < raw.count {
            let chunk = min(60, raw.count - offset)
            out.append(UInt8((chunk - 1) << 2))
            out.append(raw.subdata(in: offset..<(offset + chunk)))
            offset += chunk
        }
        return out
    }

    private func makeSnappyBlinkEnvelope(jsonString: String) -> Data {
        let utf16 = Data(jsonString.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        var blink = Data([0xFF, 0x15, 0xFE])
        blink.append(Data(repeating: 0x00, count: 12))
        blink.append(contentsOf: [0xFF, 0x10, 0x00, 0x63])
        appendTestVarint(UInt64(utf16.count), to: &blink)
        blink.append(utf16)

        var wrapped = Data([0xFF, 0x11, 0x02])
        wrapped.append(snappyEncodeUncompressed(blink))
        return wrapped
    }

    private func makeIDBInlineSnappyValue(version: UInt64, jsonString: String) -> Data {
        var out = Data()
        appendTestVarint(version, to: &out)
        out.append(makeSnappyBlinkEnvelope(jsonString: jsonString))
        return out
    }

    private func makeWriteBatch(baseSeq: UInt64, ops: [(isPresent: Bool, key: Data, value: Data)]) -> Data {
        var batch = Data()
        var seqLE = baseSeq.littleEndian
        var cntLE = UInt32(ops.count).littleEndian
        withUnsafeBytes(of: &seqLE) { batch.append(contentsOf: $0) }
        withUnsafeBytes(of: &cntLE) { batch.append(contentsOf: $0) }
        for op in ops {
            batch.append(op.isPresent ? 1 : 0)
            appendTestVarint(UInt64(op.key.count), to: &batch)
            batch.append(op.key)
            if op.isPresent {
                appendTestVarint(UInt64(op.value.count), to: &batch)
                batch.append(op.value)
            }
        }
        return batch
    }

    private func makeLevelDBLogRecord(payload: Data) -> Data {
        var out = Data()
        let maxChunk = 32_768 - 7
        var offset = 0
        var first = true
        while offset < payload.count || first {
            let chunkLen = min(maxChunk, payload.count - offset)
            let isLast = (offset + chunkLen) >= payload.count
            let rtype: UInt8 = first && isLast ? 1 : (first ? 2 : (isLast ? 4 : 3))
            // 4-byte CRC placeholder (reader skips CRC), 2-byte length LE, 1-byte type
            out.append(contentsOf: [0, 0, 0, 0, UInt8(chunkLen & 0xFF), UInt8((chunkLen >> 8) & 0xFF), rtype])
            if chunkLen > 0 {
                out.append(payload.subdata(in: offset..<(offset + chunkLen)))
            }
            offset += chunkLen
            first = false
            if offset >= payload.count { break }
        }
        return out
    }

    @Test func remoteStudioStreamBackoffCapsAt300SecondsAndResetsAfterTraffic() {
        var backoff: TimeInterval = 5.0
        var seen: [TimeInterval] = []
        for _ in 0..<8 {
            backoff = RemoteStudioStream.nextBackoffSeconds(current: backoff, receivedAny: false)
            seen.append(backoff)
        }
        #expect(seen == [10.0, 20.0, 40.0, 80.0, 160.0, 300.0, 300.0, 300.0])
        #expect(RemoteStudioStream.nextBackoffSeconds(current: backoff, receivedAny: true) == 5.0)
    }

    @Test func completedFreshnessPolicySplitsOlderDoneWithoutHidingRunningOrSettled() {
        let now = Date(timeIntervalSince1970: 1_765_300_000)
        let runningOld = T3ThreadSummary(
            id: "running-old",
            environmentId: "env-1",
            title: "Long goal",
            projectTitle: "Studio",
            modelLabel: "Gemini",
            badge: .working,
            startedAt: now.addingTimeInterval(-36 * 3600),
            updatedAt: now.addingTimeInterval(-36 * 3600),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false,
            hasActiveGoal: true
        )
        let freshDone = T3ThreadSummary(
            id: "done-fresh",
            environmentId: "env-1",
            title: "Just finished",
            projectTitle: "Laptop",
            modelLabel: "Opus",
            badge: .done,
            startedAt: now.addingTimeInterval(-23 * 3600),
            updatedAt: now.addingTimeInterval(-23 * 3600),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false
        )
        let staleDone = T3ThreadSummary(
            id: "done-stale",
            environmentId: "env-2",
            title: "Ten days ago",
            projectTitle: "Studio",
            modelLabel: "Opus",
            badge: .done,
            startedAt: now.addingTimeInterval(-240 * 3600),
            updatedAt: now.addingTimeInterval(-240 * 3600),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false
        )
        let recentlyUnsettled = T3ThreadSummary(
            id: "done-unsettled-by-user",
            environmentId: "env-1",
            title: "Unsettled manually",
            projectTitle: "Laptop",
            modelLabel: "Opus",
            badge: .done,
            startedAt: now.addingTimeInterval(-72 * 3600),
            updatedAt: now.addingTimeInterval(-72 * 3600),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: false
        )
        let alreadySettledOld = T3ThreadSummary(
            id: "settled-old",
            environmentId: "env-1",
            title: "Already settled",
            projectTitle: "Laptop",
            modelLabel: "Opus",
            badge: .done,
            startedAt: now.addingTimeInterval(-96 * 3600),
            updatedAt: now.addingTimeInterval(-96 * 3600),
            activeDetail: nil,
            backgroundTaskCount: 0,
            isSettled: true
        )

        #expect(!CompletedFreshnessPolicy.isStaleUnsettledDone(runningOld, now: now))
        #expect(!CompletedFreshnessPolicy.isStaleUnsettledDone(freshDone, now: now))
        #expect(CompletedFreshnessPolicy.isStaleUnsettledDone(staleDone, now: now))
        #expect(!CompletedFreshnessPolicy.isStaleUnsettledDone(alreadySettledOld, now: now))

        let split = CompletedFreshnessPolicy.partitionActiveThreads(
            [runningOld, freshDone, staleDone, recentlyUnsettled],
            now: now,
            keepInlineIds: ["done-unsettled-by-user"]
        )
        #expect(split.primary.map(\.id) == ["running-old", "done-fresh", "done-unsettled-by-user"])
        #expect(split.olderDone.map(\.id) == ["done-stale"])
    }

    @Test func extractUploadLabelFromArgsPreservesSpacesAndFallback() {
        let args = [
            "/opt/homebrew/bin/python3",
            "/Users/me/claude-skills/mp-wrzut/scripts/wrzut.py",
            "--plik", "/tmp/Acme_Launch_Film_v1.mp4",
            "--projekt", "7",
            "--label", "Launch Film Final v1",
            "--hero", "--priorytet",
        ]
        #expect(StudioQueuesReader.extractUploadLabel(fromArgs: args) == "Launch Film Final v1")

        let eqArgs = ["python3", "wrzut.py", "--label=Teaser B v2", "--standard"]
        #expect(StudioQueuesReader.extractUploadLabel(fromArgs: eqArgs) == "Teaser B v2")

        let unquotedCmd = "python3 wrzut.py --label Launch Film Final v1 --hero"
        #expect(StudioQueuesReader.extractUploadLabel(from: unquotedCmd) == "Launch Film Final v1")
    }

    @Test func uploadTelemetryFilesDecodeMergeParentAndFilterDeadPids() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3notch-upload-\(UUID().uuidString)")
        let activeDir = tmp.appendingPathComponent(".local/state/mp-wrzut/aktywne")
        try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let myPid = getpid()
        let parentPid = getppid()

        let parentJSON: [String: Any] = [
            "id": "mpa-\(parentPid)",
            "pid": parentPid,
            "label": "Launch Film Cut v1",
            "project": "Acme / Launch Film",
            "stage": "onedrive",
            "progress": 40,
            "thread_id": "mcp:launch:test-123",
            "started_at": "2026-12-10T15:55:00Z",
            "stage_started_at": "2026-12-10T15:56:00Z",
            "updated_at": "2026-12-10T15:56:10Z",
        ]
        let childJSON: [String: Any] = [
            "id": "wrzut-\(myPid)",
            "pid": myPid,
            "parent_pid": parentPid,
            "label": "Launch Film Cut v1",
            "project": "Acme / Launch Film",
            "stage": "bunny_encode",
            "progress": 35,
            "tier": "premium",
            "bunny_guid": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "bunny_status": 3,
            "size_mb": 40,
            "started_at": "2026-12-10T15:55:12Z",
            "stage_started_at": "2026-12-10T15:55:25Z",
            "updated_at": "2026-12-10T15:56:15Z",
            "progress_changed_at": "2026-12-10T15:56:12Z",
        ]
        let deadJSON: [String: Any] = [
            "id": "wrzut-999999",
            "pid": 999_999,
            "label": "Stale Ghost",
            "stage": "bunny_encode",
        ]

        try JSONSerialization.data(withJSONObject: parentJSON).write(to: activeDir.appendingPathComponent("mpa-\(parentPid).json"))
        try JSONSerialization.data(withJSONObject: childJSON).write(to: activeDir.appendingPathComponent("wrzut-\(myPid).json"))
        try JSONSerialization.data(withJSONObject: deadJSON).write(to: activeDir.appendingPathComponent("dead.json"))

        let reader = StudioQueuesReader(homeDir: tmp)
        #expect(reader.hasConfiguredLocalQueues)
        let uploads = reader.readActiveUploads(scanProcesses: false)
        #expect(uploads.count == 1)

        let up = try #require(uploads.first)
        #expect(up.pid == myPid)
        #expect(up.label == "Launch Film Cut v1")
        #expect(up.stage == "bunny_encode")
        #expect(up.pipelineStep == .encode)
        #expect(up.progress == 35)
        #expect(up.bunnyStatus == 3)
        #expect(up.parallelNote == "OneDrive 40%")
        #expect(up.threadId == "mcp:launch:test-123")
        #expect(up.startedAt == T3DatabaseReader.parseISODate("2026-12-10T15:55:00Z"))
    }

    @Test func uploadStallDetectionFlagsFrozenBunnyEncodeAndHeartbeatGap() {
        let now = Date(timeIntervalSince1970: 1_796_918_800)

        let healthy = UploadActivity(
            id: "u-ok",
            label: "Spot v1",
            pid: 100,
            stage: "bunny_upload",
            progress: 55,
            speedMbps: 82.0,
            sizeMB: 40,
            sentMB: 22,
            startedAt: now.addingTimeInterval(-30),
            stageStartedAt: now.addingTimeInterval(-20),
            updatedAt: now.addingTimeInterval(-2),
            progressChangedAt: now.addingTimeInterval(-3)
        )
        #expect(!healthy.isStalled(at: now))
        #expect(healthy.pipelineStep == .upload)
        #expect(healthy.summaryDetail(at: now).contains("82 Mbps"))
        #expect(healthy.summaryDetail(at: now).contains("22/40 MB"))

        let stalledPremium = UploadActivity(
            id: "u-stuck",
            label: "Launch Film Cut v1",
            pid: 101,
            stage: "bunny_encode",
            progress: 0,
            tier: "premium",
            bunnyStatus: 2,
            startedAt: now.addingTimeInterval(-660),
            stageStartedAt: now.addingTimeInterval(-620),
            updatedAt: now.addingTimeInterval(-5),
            progressChangedAt: now.addingTimeInterval(-620)
        )
        #expect(stalledPremium.isStalled(at: now))
        let detail = stalledPremium.summaryDetail(at: now)
        #expect(detail.contains("Premium"))
        #expect(detail.contains("status 2"))
        #expect(detail.contains("10m"))

        let stdEarly = UploadActivity(
            id: "u-std-early",
            label: "Spot v1",
            pid: 102,
            stage: "bunny_encode",
            progress: 0,
            tier: "standard",
            bunnyStatus: 2,
            startedAt: now.addingTimeInterval(-150),
            stageStartedAt: now.addingTimeInterval(-120),
            updatedAt: now.addingTimeInterval(-4),
            progressChangedAt: now.addingTimeInterval(-120)
        )
        #expect(!stdEarly.isStalled(at: now))

        let staleHeartbeat = UploadActivity(
            id: "u-hb",
            label: "Spot v1",
            pid: 103,
            stage: "bunny_upload",
            progress: 12,
            startedAt: now.addingTimeInterval(-110),
            stageStartedAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-95),
            progressChangedAt: now.addingTimeInterval(-20)
        )
        #expect(staleHeartbeat.isStalled(at: now))
    }

    @Test func legacyUploadActivityJSONDecodesCleanlyAndRemoteMergeSetsEnvironmentId() throws {
        let legacyJSON = #"{"id":"wrzut-42","label":"Legacy Film","pid":42}"#
        let decoded = try JSONDecoder().decode(UploadActivity.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == "wrzut-42")
        #expect(decoded.label == "Legacy Film")
        #expect(decoded.pid == 42)
        #expect(decoded.stage == nil)
        #expect(decoded.progress == nil)

        let now = Date(timeIntervalSince1970: 1_796_918_800)
        let localSnap = DashboardSnapshot(capturedAt: now, environmentId: "env-book")
        let studioSnap = DashboardSnapshot(
            capturedAt: now,
            environmentId: "env-studio",
            uploads: [
                UploadActivity(id: "u1", label: "Spot v1", pid: 77, stage: "bunny_encode", progress: 42, threadId: "mcp:t1"),
            ]
        )
        let merged = DashboardSnapshot.merged(local: localSnap, remote: studioSnap, remoteLabel: "Studio")
        #expect(merged.uploads.count == 1)
        #expect(merged.uploads[0].environmentId == "env-studio")
        #expect(merged.uploads[0].threadId == "mcp:t1")
    }

    @Test func uploadStepActionsResolveFinderBunnySafariAndProjectShowcase() throws {
        let now = Date(timeIntervalSince1970: 1_796_920_000)

        let encoding = UploadActivity(
            id: "u-enc",
            label: "Launch Film v1",
            pid: 500,
            project: "Acme / Launch",
            stage: "bunny_encode",
            progress: 12,
            bunnyGuid: "11111111-2222-3333-4444-555555555555",
            bunnyLibraryId: "100001",
            bunnyStatus: 3,
            filePath: "/tmp/Launch_Film_v1.mp4",
            projectUrl: "https://example.com/project/acme-launch",
            projectMode: "showcase",
            startedAt: now.addingTimeInterval(-60)
        )
        #expect(UploadPipelineStep.prepare.shortLabel == "Finder")
        #expect(!encoding.isCompleted)
        #expect(encoding.resolvedBunnyURL?.absoluteString == "https://dash.bunny.net/stream/100001/library/overview?vid=11111111-2222-3333-4444-555555555555")
        #expect(encoding.action(for: .prepare) == .revealFile(path: "/tmp/Launch_Film_v1.mp4"))
        #expect(encoding.action(for: .prepare, allowLocalReveal: false) == nil)
        #expect(encoding.action(for: .upload) == .openSafari(url: try #require(encoding.resolvedBunnyURL)))
        #expect(encoding.action(for: .encode) == .openSafari(url: try #require(encoding.resolvedBunnyURL)))
        #expect(encoding.action(for: .finalize) == nil)

        let done = UploadActivity(
            id: "u-done",
            label: "Launch Film v1",
            pid: 500,
            project: "Acme / Launch",
            stage: "done",
            progress: 100,
            bunnyGuid: "11111111-2222-3333-4444-555555555555",
            bunnyUrl: "https://dash.bunny.net/stream/100001/library/overview?vid=11111111-2222-3333-4444-555555555555",
            filePath: "/tmp/Launch_Film_v1.mp4",
            projectUrl: "https://example.com/project/acme-launch",
            projectMode: "showcase",
            startedAt: now.addingTimeInterval(-120),
            completedAt: now.addingTimeInterval(-10)
        )
        #expect(done.isCompleted)
        #expect(!done.isStalled(at: now))
        #expect(done.isShowcaseProject)
        #expect(done.destinationLabel == "Showcase")
        #expect(done.action(for: .prepare) == .revealFile(path: "/tmp/Launch_Film_v1.mp4"))
        #expect(done.action(for: .encode) == .openSafari(url: try #require(done.resolvedBunnyURL)))
        #expect(done.action(for: .finalize) == .openSafari(url: URL(string: "https://example.com/project/acme-launch")!))

        // Reject non-HTTP schemes
        let badScheme = UploadActivity(
            id: "u-bad",
            label: "Bad",
            pid: 501,
            stage: "done",
            bunnyUrl: "file:///etc/passwd",
            projectUrl: "javascript:alert(1)",
            completedAt: now
        )
        #expect(badScheme.resolvedBunnyURL == nil)
        #expect(badScheme.resolvedProjectURL == nil)

        // Completed uploads must not mark the machine busy or trigger working glanceMode
        let snap = DashboardSnapshot(capturedAt: now, environmentId: "env-1", uploads: [done])
        #expect(snap.isCompletelyIdle)
        #expect(snap.activeUploads.isEmpty)
        #expect(snap.completedUploads.count == 1)
        if case .allClear = snap.glanceMode {
            // expected
        } else {
            Issue.record("Expected .allClear when only completed upload is present, got \(snap.glanceMode)")
        }
    }

    @Test func completedUploadRetentionDeduplicationDismissAndArgFilePathExtraction() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3notch-done-\(UUID().uuidString)")
        let activeDir = tmp.appendingPathComponent(".local/state/mp-wrzut/aktywne")
        try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = T3DatabaseReader.parseISODate("2026-12-10T17:00:00Z")!

        // Fresh done (dead PID 999991, completed 2 min ago) + older duplicate of same GUID + expired done (20 min ago)
        let freshDone: [String: Any] = [
            "id": "mpa-999991",
            "pid": 999_991,
            "label": "Spot v1",
            "project": "Acme / Spot",
            "stage": "done",
            "progress": 100,
            "bunny_library_id": "100001",
            "bunny_guid": "guid-shared-1",
            "file_path": "/tmp/Spot_4K.mp4",
            "project_url": "https://example.com/project/acme-spot",
            "project_mode": "delivery",
            "started_at": "2026-12-10T16:56:00Z",
            "updated_at": "2026-12-10T16:58:00Z",
            "completed_at": "2026-12-10T16:58:00Z",
        ]
        let dupDone: [String: Any] = [
            "id": "wrzut-999992",
            "pid": 999_992,
            "label": "Spot v1",
            "stage": "done",
            "progress": 100,
            "bunny_guid": "guid-shared-1",
            "completed_at": "2026-12-10T16:57:30Z",
        ]
        let expiredDone: [String: Any] = [
            "id": "wrzut-999993",
            "pid": 999_993,
            "label": "Old Spot v0",
            "stage": "done",
            "progress": 100,
            "bunny_guid": "guid-old-0",
            "completed_at": "2026-12-10T16:40:00Z",
        ]

        try JSONSerialization.data(withJSONObject: freshDone).write(to: activeDir.appendingPathComponent("mpa-999991.json"))
        try JSONSerialization.data(withJSONObject: dupDone).write(to: activeDir.appendingPathComponent("wrzut-999992.json"))
        try JSONSerialization.data(withJSONObject: expiredDone).write(to: activeDir.appendingPathComponent("wrzut-999993.json"))

        let reader = StudioQueuesReader(homeDir: tmp)
        let list = reader.readActiveUploads(scanProcesses: false, now: now)
        #expect(list.count == 1)
        #expect(list[0].id == "mpa-999991")
        #expect(list[0].isCompleted)
        #expect(list[0].filePath == "/tmp/Spot_4K.mp4")

        // Dismiss deletes completed file safely
        reader.removeCompletedUploadState(id: "mpa-999991")
        #expect(!FileManager.default.fileExists(atPath: activeDir.appendingPathComponent("mpa-999991.json").path))

        // Arg file path extraction prefers --master over --plik
        let args = ["python3", "wrzut.py", "--plik", "/tmp/Spot_1080p.mp4", "--master", "/tmp/Spot_4K.mp4", "--standard"]
        #expect(StudioQueuesReader.extractUploadFilePath(fromArgs: args) == "/tmp/Spot_4K.mp4")
        let argsPlik = ["python3", "wrzut.py", "--plik=/tmp/Direct.mp4", "--standard"]
        #expect(StudioQueuesReader.extractUploadFilePath(fromArgs: argsPlik) == "/tmp/Direct.mp4")
    }

    @Test func kqueueFastRefreshPreservesArgFilePathAndAppliesDefaultBunnyLibraryId() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3notch-kqueue-fp-\(UUID().uuidString)")
        let activeDir = tmp.appendingPathComponent(".local/state/mp-wrzut/aktywne")
        try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let myPid = getpid()
        let legacyState: [String: Any] = [
            "id": "wrzut-\(myPid)",
            "pid": myPid,
            "label": "Legacy Running Spot v1",
            "stage": "bunny_encode",
            "progress": 0,
            "bunny_guid": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "bunny_status": 2,
            "started_at": "2026-12-10T16:27:14Z",
            "updated_at": "2026-12-10T16:40:00Z",
        ]
        try JSONSerialization.data(withJSONObject: legacyState).write(to: activeDir.appendingPathComponent("wrzut-\(myPid).json"))

        let reader = StudioQueuesReader(homeDir: tmp, defaultBunnyLibraryId: "100001")
        let prev = UploadActivity(
            id: "wrzut-\(myPid)",
            label: "Legacy Running Spot v1",
            pid: myPid,
            parentPid: 123,
            stage: "bunny_encode",
            filePath: "/tmp/Legacy_Spot_v1.mp4"
        )

        // Fast kqueue refresh (scanProcesses: false) MUST NOT wipe filePath/parentPid learned from prior process scan
        let refreshed = reader.readActiveUploads(scanProcesses: false, previousUploads: [prev])
        #expect(refreshed.count == 1)
        let item = try #require(refreshed.first)
        #expect(item.filePath == "/tmp/Legacy_Spot_v1.mp4")
        #expect(item.parentPid == 123)
        #expect(item.bunnyLibraryId == "100001")
        #expect(item.resolvedBunnyURL?.absoluteString == "https://dash.bunny.net/stream/100001/library/overview?vid=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        #expect(item.action(for: .prepare) == .revealFile(path: "/tmp/Legacy_Spot_v1.mp4"))
        #expect(item.action(for: .encode) == .openSafari(url: URL(string: "https://dash.bunny.net/stream/100001/library/overview?vid=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!))
    }

    @Test func sqliteReaderTracksPullRequestWatchBackgroundTurnItemsThreadWaitAndSubagentRequests() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-laptop-1".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path

        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );

        INSERT INTO projection_projects VALUES ('p1', 'Laptop', NULL);

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t-pr-watch', 'p1', 'PR Watch Pending', '2026-12-11T18:33:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null},"pullRequests":[{"host":"github.com","repository":"acme/app","number":42,"source":"created","snapshot":{"state":"open"},"watch":{"checksPending":true,"until":"merged"}}]}'),
            ('t-pr-ended', 'p1', 'PR Watch Ended', '2026-12-11T18:32:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null},"pullRequests":[{"host":"github.com","repository":"acme/app","number":43,"source":"created","snapshot":{"state":"merged"},"endedWatch":{"passed":true}}]}'),
            ('t-pr-dismissed', 'p1', 'PR Stack Dismissed', '2026-12-11T18:31:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null},"pullRequests":[{"host":"github.com","repository":"acme/app","number":44,"source":"stack-dismissed","snapshot":{"state":"open"},"watch":{"checksPending":true}}]}'),
            ('t-bg-subagent', 'p1', 'Async Subagent Running', '2026-12-11T18:30:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null}}'),
            ('t-bg-persistent', 'p1', 'Persistent Tool Done', '2026-12-11T18:29:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null}}'),
            ('t-thread-wait', 'p1', 'Blocked On Thread Wait', '2026-12-11T18:28:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null}}'),
            ('t-parent-subreq', 'p1', 'Parent With Subagent Approval', '2026-12-11T18:27:00Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":null}}'),
            ('t-child-subreq', 'p1', 'Child Reviewer', '2026-12-11T18:27:05Z', NULL, NULL, NULL,
             '{"lineage":{"parentThreadId":"t-parent-subreq","relationshipToParent":"subagent"}}');

        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r-pr1', 't-pr-watch', 1, 'completed', '2026-12-11T18:30:00Z', '2026-12-11T18:31:00Z', '{}'),
            ('r-pr2', 't-pr-ended', 1, 'completed', '2026-12-11T18:30:00Z', '2026-12-11T18:31:00Z', '{}'),
            ('r-pr3', 't-pr-dismissed', 1, 'completed', '2026-12-11T18:30:00Z', '2026-12-11T18:31:00Z', '{}'),
            ('r-bg1', 't-bg-subagent', 1, 'completed', '2026-12-11T18:28:00Z', '2026-12-11T18:29:00Z', '{}'),
            ('r-bg2', 't-bg-persistent', 1, 'completed', '2026-12-11T18:28:00Z', '2026-12-11T18:29:00Z', '{}'),
            ('r-wait', 't-thread-wait', 1, 'running', '2026-12-11T18:27:00Z', NULL, '{}'),
            ('r-par', 't-parent-subreq', 1, 'completed', '2026-12-11T18:26:00Z', '2026-12-11T18:26:30Z', '{}'),
            ('r-chi', 't-child-subreq', 1, 'running', '2026-12-11T18:26:10Z', NULL, '{}');

        INSERT INTO orchestration_v2_projection_turn_items VALUES
            ('r-bg1', 1, 't-bg-subagent', 'subagent', 'running', '2026-12-11T18:29:30Z', '{"id":"sub-1","title":"Code Reviewer"}'),
            ('r-bg2', 1, 't-bg-persistent', 'dynamic_tool', 'running', '2026-12-11T18:29:30Z', '{"id":"dt-1","toolName":"watcher","input":{"persistent":true}}'),
            ('r-wait', 1, 't-thread-wait', 'dynamic_tool', 'running', '2026-12-11T18:27:10Z', '{"id":"dt-2","toolName":"t3_thread_wait","title":"Waiting on peer thread"}');

        INSERT INTO orchestration_v2_projection_runtime_requests VALUES
            ('t-child-subreq', 'command', 'pending', NULL, '2026-12-11T18:27:05Z', '{"command":"git status"}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: T3DatabaseReader.parseISODate("2026-12-11T18:33:10Z")!)
        let byId = Dictionary(uniqueKeysWithValues: res.active.map { ($0.id, $0) })

        #expect(byId["t-pr-watch"]?.badge == .waiting)
        #expect(byId["t-pr-watch"]?.activeDetail?.contains("#42") == true)
        #expect(byId["t-pr-ended"]?.badge == .done)
        #expect(byId["t-pr-dismissed"]?.badge == .done)
        #expect(byId["t-bg-subagent"]?.badge == .waiting)
        #expect(byId["t-bg-subagent"]?.activeDetail == "Code Reviewer")
        #expect(byId["t-bg-persistent"]?.badge == .done)
        #expect(byId["t-thread-wait"]?.badge == .waiting)
        #expect(byId["t-parent-subreq"]?.badge == .approval)
        #expect(byId["t-child-subreq"] == nil)
    }

    @Test func desktopCacheReaderHandlesBlockedOnThreadWaitSubagentKindPrWatchAndSubagentRequests() throws {
        let shellObj: [String: Any] = [
            "environmentId": "env-laptop-2",
            "snapshot": [
                "projects": [
                    ["id": "p1", "title": "Laptop"],
                ],
                "threads": [
                    [
                        "id": "t-wait-peer",
                        "projectId": "p1",
                        "title": "Waiting on delegate",
                        "status": "running",
                        "activityRunStatus": "running",
                        "blockedOnThreadWait": true,
                        "updatedAt": "2026-12-11T18:33:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "t-subagent-bg",
                        "projectId": "p1",
                        "title": "Subagent bg without awaited flag",
                        "status": "completed",
                        "updatedAt": "2026-12-11T18:32:00Z",
                        "pendingBackgroundTasks": [
                            ["taskId": "sub-9", "kind": "subagent", "description": "Spec Reviewer"],
                        ],
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "t-idle-pr-watch",
                        "projectId": "p1",
                        "title": "Idle with PR watch",
                        "status": "idle",
                        "updatedAt": "2026-12-11T18:31:00Z",
                        "pullRequests": [
                            [
                                "host": "github.com",
                                "repository": "acme/app",
                                "number": 99,
                                "source": "created",
                                "snapshot": ["state": "open"],
                                "watch": ["checksPending": true, "until": "merged"],
                            ],
                        ],
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "t-cmd-unawaited",
                        "projectId": "p1",
                        "title": "Background dev server does not hold completion",
                        "status": "completed",
                        "updatedAt": "2026-12-11T18:30:00Z",
                        "pendingBackgroundTasks": [
                            ["taskId": "cmd-1", "kind": "command", "description": "npm run dev"],
                        ],
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "t-parent",
                        "projectId": "p1",
                        "title": "Parent thread",
                        "status": "completed",
                        "updatedAt": "2026-12-11T18:29:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "t-child",
                        "projectId": "p1",
                        "title": "Child subagent",
                        "status": "running",
                        "activityRunStatus": "running",
                        "updatedAt": "2026-12-11T18:29:10Z",
                        "pendingRuntimeRequest": ["kind": "user_input", "userOnly": true],
                        "lineage": ["parentThreadId": "t-parent", "relationshipToParent": "subagent"],
                    ],
                ],
            ],
        ]

        let data = try JSONSerialization.data(withJSONObject: shellObj)
        let parsed = try #require(T3DesktopCacheReader.parseShellSnapshot(
            from: data,
            expectedEnvironmentId: "env-laptop-2",
            now: T3DatabaseReader.parseISODate("2026-12-11T18:33:10Z")!
        ))
        let byId = Dictionary(uniqueKeysWithValues: parsed.snapshot.activeThreads.map { ($0.id, $0) })

        #expect(byId["t-wait-peer"]?.badge == .waiting)
        #expect(byId["t-subagent-bg"]?.badge == .waiting)
        #expect(byId["t-idle-pr-watch"]?.badge == .waiting)
        #expect(byId["t-cmd-unawaited"]?.badge == .done)
        #expect(byId["t-parent"]?.badge == .input)
        #expect(byId["t-child"] == nil)
    }

    private static func countOpenPipeFDs() -> Int {
        var count = 0
        for fd: Int32 in 0..<1024 {
            var st = stat()
            if fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO {
                count += 1
            }
        }
        return count
    }

    @Test func remoteStudioStreamDoesNotLeakPipeFileDescriptorsAcrossRepeatedSessions() async throws {
        let sessionsCount = Mutex<Int>(0)
        let targetSessions = 16

        let stream = RemoteStudioStream(
            host: "testhost",
            initialBackoffSeconds: 0.005,
            processBuilder: { _ in
                sessionsCount.withLock { $0 += 1 }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                proc.arguments = []
                return proc
            },
            onSnapshot: { _ in },
            onConnectionStateChanged: { _ in }
        )

        let baselinePipes = Self.countOpenPipeFDs()
        stream.start()

        let deadline = Date().addingTimeInterval(10.0)
        while sessionsCount.withLock({ $0 }) < targetSessions && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        stream.stop()
        try await Task.sleep(nanoseconds: 150_000_000)

        let executedSessions = sessionsCount.withLock { $0 }
        #expect(executedSessions >= targetSessions)

        let afterPipes = Self.countOpenPipeFDs()
        // Bez jawnego zamykania końców Pipe + autoreleasepool 16 sesji wyciekało >=16-32 PIPE FD.
        #expect(afterPipes - baselinePipes <= 2, "Wykryto wyciek PIPE FD: przed=\(baselinePipes), po=\(afterPipes), sesje=\(executedSessions)")
    }

    @Test func humanizeModelMapsT3Code018Models() {
        #expect(T3DatabaseReader.humanizeModel("gpt-6.3-astra") == "GPT-6.3 Astra")
        #expect(T3DatabaseReader.humanizeModel("gpt-6.2-astra") == "GPT-6.2 Astra")
        #expect(T3DatabaseReader.humanizeModel("gpt-6.2-sol") == "GPT-6.2 Sol")
        #expect(T3DatabaseReader.humanizeModel("gpt-6.1-terra") == "GPT-6.1 Terra")
        #expect(T3DatabaseReader.humanizeModel("gpt-6.1-sol") == "GPT-6.1 Sol")
        #expect(T3DatabaseReader.humanizeModel("gpt-6-astra") == "GPT-6 Astra")
        #expect(T3DatabaseReader.humanizeModel("gpt-6-luna") == "GPT-6 Luna")
        #expect(T3DatabaseReader.humanizeModel("gemini-helium") == "Gemini Helium")
        #expect(T3DatabaseReader.humanizeModel("gemini-pro-orchestrator-neon") == "Orchestrator Neon")
        #expect(T3DatabaseReader.humanizeModel("gemini-pro-orchestrator") == "Orchestrator")
    }

    @Test func sqliteAndDesktopReadersHandleNeedsUserActionAndStrictLimitedCondition() throws {
        // 1. SQLite: needsUserAction + ścisły warunek limitRecovery.runId == currentRunId
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3db-018-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try "env-studio-018".write(to: tmp.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = tmp.appendingPathComponent("statev2.sqlite").path

        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE projection_projects (project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT,
            deleted_at TEXT, archived_at TEXT, active_provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT,
            requested_at TEXT, completed_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            thread_id TEXT, kind TEXT, status TEXT, resolved_at TEXT, created_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            run_id TEXT, ordinal INTEGER, thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT
        );

        INSERT INTO projection_projects VALUES ('p1', 'Studio', NULL);

        INSERT INTO orchestration_v2_projection_provider_threads VALUES
            ('pt-action', '{"pendingBackgroundTasks":[{"taskId":"bg-1","description":"Zaloguj się w Safari","needsUserAction":true}]}'),
            ('pt-wait', '{"pendingBackgroundTasks":[{"taskId":"bg-2","description":"Czeka na build","awaited":true,"needsUserAction":false}]}');

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t-action', 'p1', 'Browser login needed', '2026-12-27T17:00:00Z', NULL, NULL, 'pt-action',
             '{"modelSelection":{"model":"gpt-6.3-astra"},"lineage":{"parentThreadId":null}}'),
            ('t-wait', 'p1', 'Normal background wait', '2026-12-27T16:59:00Z', NULL, NULL, 'pt-wait',
             '{"modelSelection":{"model":"gemini-pro-orchestrator-neon"},"lineage":{"parentThreadId":null}}'),
            ('t-limited-live', 'p1', 'Current run hit usage limit', '2026-12-27T16:58:00Z', NULL, NULL, NULL,
             '{"limitRecovery":{"runId":"r-lim-cur","resetAt":"2026-12-27T18:00:00Z"},"lineage":{"parentThreadId":null}}'),
            ('t-stale-limit-completed', 'p1', 'Historical limit recovery completed', '2026-12-27T16:57:00Z', NULL, NULL, NULL,
             '{"limitRecovery":{"runId":"r-old-25","resetAt":"2026-11-25T17:10:00Z"},"lineage":{"parentThreadId":null}}'),
            ('t-stale-limit-failed', 'p1', 'Historical limit recovery other failed run', '2026-12-27T16:56:00Z', NULL, NULL, NULL,
             '{"limitRecovery":{"runId":"r-old-10","resetAt":"2026-11-25T17:10:00Z"},"lineage":{"parentThreadId":null}}'),
            ('t-limited-settled', 'p1', 'Settled limited thread', '2026-12-27T16:55:00Z', NULL, NULL, NULL,
             '{"settledOverride":"settled","limitRecovery":{"runId":"r-lim-set","resetAt":"2026-12-27T18:00:00Z"},"lineage":{"parentThreadId":null}}'),
            ('t-limited-with-req', 'p1', 'Failed limited with pending request', '2026-12-27T16:54:00Z', NULL, NULL, NULL,
             '{"limitRecovery":{"runId":"r-lim-req","resetAt":"2026-12-27T18:00:00Z"},"lineage":{"parentThreadId":null}}');

        INSERT INTO orchestration_v2_projection_runs VALUES
            ('r-act', 't-action', 1, 'completed', '2026-12-27T16:50:00Z', '2026-12-27T16:51:00Z', '{}'),
            ('r-wait', 't-wait', 1, 'completed', '2026-12-27T16:50:00Z', '2026-12-27T16:51:00Z', '{}'),
            ('r-lim-cur', 't-limited-live', 2, 'failed', '2026-12-27T16:50:00Z', '2026-12-27T16:52:00Z', '{}'),
            ('r-old-64', 't-stale-limit-completed', 64, 'completed', '2026-12-27T16:50:00Z', '2026-12-27T16:52:00Z', '{}'),
            ('r-new-11', 't-stale-limit-failed', 11, 'failed', '2026-12-27T16:50:00Z', '2026-12-27T16:52:00Z', '{}'),
            ('r-lim-set', 't-limited-settled', 1, 'failed', '2026-12-27T16:50:00Z', '2026-12-27T16:52:00Z', '{}'),
            ('r-lim-req', 't-limited-with-req', 1, 'failed', '2026-12-27T16:50:00Z', '2026-12-27T16:52:00Z', '{}');

        INSERT INTO orchestration_v2_projection_runtime_requests VALUES
            ('t-limited-with-req', 'user_input', 'pending', NULL, '2026-12-27T16:54:00Z', '{}');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let now = T3DatabaseReader.parseISODate("2026-12-27T17:05:00Z")!
        let reader = T3DatabaseReader(userDataDir: tmp)
        let res = reader.readThreads(now: now)
        let activeById = Dictionary(uniqueKeysWithValues: res.active.map { ($0.id, $0) })

        #expect(activeById["t-action"]?.badge == .action)
        #expect(activeById["t-action"]?.badge.needsUserAttention == true)
        #expect(activeById["t-action"]?.badge.sortRank == 1)
        #expect(activeById["t-action"]?.modelLabel == "GPT-6.3 Astra")
        #expect(activeById["t-action"]?.activeDetail == "Zaloguj się w Safari")

        #expect(activeById["t-wait"]?.badge == .waiting)
        #expect(activeById["t-wait"]?.modelLabel == "Orchestrator Neon")

        #expect(activeById["t-limited-live"]?.badge == .limited)
        #expect(activeById["t-limited-live"]?.badge.needsUserAttention == true)

        #expect(activeById["t-stale-limit-completed"]?.badge == .done)
        #expect(activeById["t-stale-limit-failed"]?.badge == .failed)
        #expect(activeById["t-limited-with-req"]?.badge == .input)
        #expect(res.recentCompleted.contains { $0.id == "t-limited-settled" && $0.badge == .done })

        // Auto-alert w NotchEventDetector dla przejścia na .action i .limited
        let workingAction = T3ThreadSummary(
            id: "t-action", environmentId: "env-studio-018", title: "Browser login needed",
            projectTitle: "Studio", modelLabel: "GPT-6.3 Astra", badge: .working,
            startedAt: now, updatedAt: now, activeDetail: nil, backgroundTaskCount: 0, isSettled: false
        )
        let (badges0, _) = NotchEventDetector.detectTransition(
            previousBadges: nil,
            currentSnapshot: DashboardSnapshot(capturedAt: now, activeThreads: [workingAction]),
            now: now
        )
        let (_, actionAlert) = NotchEventDetector.detectTransition(
            previousBadges: badges0,
            currentSnapshot: DashboardSnapshot(capturedAt: now.addingTimeInterval(5), activeThreads: [try #require(activeById["t-action"])]),
            now: now.addingTimeInterval(5)
        )
        #expect(actionAlert?.kind == .needsAction)
        #expect(actionAlert?.thread.id == "t-action")

        let (_, limitedAlert) = NotchEventDetector.detectTransition(
            previousBadges: ["t-limited-live": .working],
            currentSnapshot: DashboardSnapshot(capturedAt: now.addingTimeInterval(5), activeThreads: [try #require(activeById["t-limited-live"])]),
            now: now.addingTimeInterval(5)
        )
        #expect(limitedAlert?.kind == .usageLimited)
        #expect(limitedAlert?.thread.id == "t-limited-live")

        // 2. Desktop cache (IndexedDB): needsUserAction + lastErrorClass == "usage_limit"
        let shellObj: [String: Any] = [
            "environmentId": "env-book-018",
            "snapshot": [
                "projects": [["id": "p1", "title": "Book"]],
                "threads": [
                    [
                        "id": "d-action",
                        "projectId": "p1",
                        "title": "Action in desktop cache",
                        "status": "completed",
                        "updatedAt": "2026-12-27T17:00:00Z",
                        "pendingBackgroundTasks": [
                            ["taskId": "bg-a", "description": "Potwierdź logowanie", "needsUserAction": true],
                        ],
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "d-limited",
                        "projectId": "p1",
                        "title": "Usage limit hit",
                        "status": "failed",
                        "lastErrorClass": "usage_limit",
                        "lastError": "Weekly quota exhausted",
                        "updatedAt": "2026-12-27T16:59:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "d-failed-other",
                        "projectId": "p1",
                        "title": "Normal failure",
                        "status": "failed",
                        "lastErrorClass": "provider_error",
                        "updatedAt": "2026-12-27T16:58:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "d-completed-with-old-error-class",
                        "projectId": "p1",
                        "title": "Recovered after limit",
                        "status": "completed",
                        "lastErrorClass": "usage_limit",
                        "updatedAt": "2026-12-27T16:57:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                    [
                        "id": "d-limited-with-req",
                        "projectId": "p1",
                        "title": "Limited with pending approval",
                        "status": "failed",
                        "lastErrorClass": "usage_limit",
                        "pendingRuntimeRequest": ["kind": "command"],
                        "updatedAt": "2026-12-27T16:56:00Z",
                        "lineage": ["parentThreadId": NSNull()],
                    ],
                ],
            ],
        ]
        let shellData = try JSONSerialization.data(withJSONObject: shellObj)
        let parsed = try #require(T3DesktopCacheReader.parseShellSnapshot(
            from: shellData,
            expectedEnvironmentId: "env-book-018",
            now: now
        ))
        let desktopById = Dictionary(uniqueKeysWithValues: parsed.snapshot.activeThreads.map { ($0.id, $0) })

        #expect(desktopById["d-action"]?.badge == .action)
        #expect(desktopById["d-action"]?.activeDetail == "Potwierdź logowanie")
        #expect(desktopById["d-limited"]?.badge == .limited)
        #expect(desktopById["d-limited"]?.activeDetail == "Weekly quota exhausted")
        #expect(desktopById["d-failed-other"]?.badge == .failed)
        #expect(desktopById["d-completed-with-old-error-class"]?.badge == .done)
        #expect(desktopById["d-limited-with-req"]?.badge == .approval)
    }

    @MainActor
    @Test func directoryWatcherPausesAndResumesKqueueSources() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t3watch-pause-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let targetFile = tmp.appendingPathComponent("state.txt")
        try "init".write(to: targetFile, atomically: true, encoding: .utf8)

        var emitCount = 0
        let watcher = DirectoryWatcher(urls: [tmp, targetFile]) {
            emitCount += 1
        }
        defer { watcher.stop() }

        #expect(!watcher.isPaused)
        #expect(watcher.activeSourceCount == 2)

        watcher.setPaused(true)
        #expect(watcher.isPaused)
        #expect(watcher.activeSourceCount == 0)

        // Zapis podczas pauzy nie może wyzwolić kqueue ani callbacku onChange
        try "during-pause".write(to: targetFile, atomically: false, encoding: .utf8)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(emitCount == 0)

        watcher.setPaused(false)
        #expect(!watcher.isPaused)
        #expect(watcher.activeSourceCount == 2)

        try "after-resume".write(to: targetFile, atomically: false, encoding: .utf8)
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(emitCount >= 1)
    }

    @Test func pointerGateStateGatesExternalClicksAndMoveZones() {
        var gate = PointerGateState(
            combinedZone: CGRect(x: 400, y: 800, width: 500, height: 300),
            activeZoneMinY: 1050,
            mustTrackExit: false,
            hasTransientExpansion: false,
            isPinned: false
        )

        #expect(!gate.shouldHandleExternalClick)
        #expect(!gate.shouldTrackMove(at: CGPoint(x: 500, y: 900)))
        #expect(gate.shouldTrackMove(at: CGPoint(x: 500, y: 1060)))
        #expect(!gate.shouldTrackMove(at: CGPoint(x: 100, y: 1060)))

        gate.mustTrackExit = true
        #expect(gate.shouldTrackMove(at: CGPoint(x: 10, y: 10)))

        gate.hasTransientExpansion = true
        #expect(gate.shouldHandleExternalClick)

        gate.hasTransientExpansion = false
        gate.isPinned = true
        #expect(gate.shouldHandleExternalClick)
    }
}
