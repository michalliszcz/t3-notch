import Darwin
import Foundation
import SQLite3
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
        #expect(mbp14.closedHeight == 38)
        #expect(mbp14.hardwareNotchWidth == 220)
        #expect(mbp14.expandedWidth == 500)
        #expect(mbp14.canvasWidth == 564)
    }

    @Test func cardElevationFloatsOnHoverAndDropsBelowActiveWindowWhenPinnedIdle() {
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: true, isClickExpanded: false, isEventExpanded: false, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: true, isEventExpanded: false, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: false, isEventExpanded: true, isPinned: false))
        #expect(NotchCardElevation.shouldFloatAboveWindows(isHovered: true, isClickExpanded: false, isEventExpanded: false, isPinned: true))
        #expect(!NotchCardElevation.shouldFloatAboveWindows(isHovered: false, isClickExpanded: false, isEventExpanded: false, isPinned: true))
    }

    @Test func fullscreenHidesNotchUntilHoverClickOrAlert() {
        #expect(NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isHovered: false, isClickExpanded: false, isEventExpanded: false))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isHovered: true, isClickExpanded: false, isEventExpanded: false))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isHovered: false, isClickExpanded: true, isEventExpanded: false))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: true, isHovered: false, isClickExpanded: false, isEventExpanded: true))
        #expect(!NotchFullscreenPolicy.hidesNotch(isFullscreen: false, isHovered: false, isClickExpanded: false, isEventExpanded: false))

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
}
