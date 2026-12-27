import Darwin
import Foundation
import SQLite3
import Synchronization

public final class T3DatabaseReader: Sendable {
    public let userDataDir: URL
    private let connection = Mutex<CachedSQLiteConnection>(CachedSQLiteConnection())

    public init(userDataDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata")) {
        self.userDataDir = userDataDir
    }

    deinit {
        connection.withLock { $0.close() }
    }

    public var databaseURL: URL {
        userDataDir.appendingPathComponent("statev2.sqlite")
    }

    public var walURL: URL {
        userDataDir.appendingPathComponent("statev2.sqlite-wal")
    }

    public func readEnvironmentId() -> String {
        let envFile = userDataDir.appendingPathComponent("environment-id")
        if let text = try? String(contentsOf: envFile, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "local"
    }

    public func readThreads(now: Date = Date(), recentCompletedLimit: Int = 6) -> (
        environmentId: String,
        active: [T3ThreadSummary],
        recentCompleted: [T3ThreadSummary],
        completedTodayCount: Int
    ) {
        let envId = readEnvironmentId()
        let dbPath = databaseURL.path

        return connection.withLock { cached in
            guard let db = cached.openIfNeeded(path: dbPath) else {
                return (envId, [], [], 0)
            }

            let loadedProjects = Self.loadProjects(db: db)
            let projects = loadedProjects.titles
            let projectMonograms = loadedProjects.monograms
            let fallbackEnvMonogram = loadedProjects.fallbackEnvironmentMonogram
            let pendingRequests = Self.loadOpenRuntimeRequests(db: db)
            let pendingTurnBgTasks = Self.loadPendingBackgroundTurnItems(db: db)

            let sql = """
            SELECT
                t.thread_id,
                t.project_id,
                t.title,
                t.updated_at,
                json_extract(t.payload_json, '$.lineage.parentThreadId'),
                json_extract(t.payload_json, '$.snoozedUntil'),
                json_extract(t.payload_json, '$.settledOverride'),
                json_extract(t.payload_json, '$.settledAt'),
                json_extract(t.payload_json, '$.latestRunStopRequested'),
                COALESCE(
                    json_extract(r.payload_json, '$.modelSelection.model'),
                    json_extract(t.payload_json, '$.modelSelection.model')
                ),
                r.run_id,
                r.status,
                COALESCE(json_extract(r.payload_json, '$.startedAt'), r.requested_at),
                r.completed_at,
                json_extract(pt.payload_json, '$.pendingBackgroundTasks'),
                json_extract(pt.payload_json, '$.goal.status'),
                json_extract(t.payload_json, '$.pullRequests'),
                json_extract(t.payload_json, '$.limitRecovery.runId')
            FROM orchestration_v2_projection_threads t
            LEFT JOIN orchestration_v2_projection_runs r
                ON r.run_id = (
                    SELECT r2.run_id
                    FROM orchestration_v2_projection_runs r2
                    WHERE r2.thread_id = t.thread_id
                      AND r2.status != 'cancelled'
                    ORDER BY
                      CASE
                        WHEN r2.status IN ('running', 'starting', 'preparing', 'waiting') THEN 0
                        WHEN r2.status = 'queued' THEN 1
                        ELSE 2
                      END ASC,
                      r2.ordinal DESC
                    LIMIT 1
                )
            LEFT JOIN orchestration_v2_projection_provider_threads pt
                ON pt.provider_thread_id = t.active_provider_thread_id
            WHERE t.deleted_at IS NULL
              AND t.archived_at IS NULL
            ORDER BY t.updated_at DESC
            LIMIT 80;
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return (envId, [], [], 0)
            }
            defer { sqlite3_finalize(stmt) }

            var active: [T3ThreadSummary] = []
            var completedRecent: [T3ThreadSummary] = []
            var seenCompletedTitles = Set<String>()
            var completedTodayIds = Set<String>()
            let startOfToday = Calendar.current.startOfDay(for: now)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let threadId = Self.columnString(stmt, 0) ?? ""
                guard !threadId.isEmpty else { continue }

                // Pomijamy wątki podagentów dokładnie jak sidebar T3 Code
                if let parent = Self.columnString(stmt, 4), !parent.isEmpty {
                    continue
                }

                // Pomijamy wątki uśpione (snoozed) w przyszłości
                if let snoozedUntilIso = Self.columnString(stmt, 5),
                   let snoozedDate = Self.parseISODate(snoozedUntilIso),
                   snoozedDate > now {
                    continue
                }

                let projectId = Self.columnString(stmt, 1) ?? ""
                let rawTitle = Self.columnString(stmt, 2) ?? L10n.pick("Thread", pl: "Wątek")
                let updatedIso = Self.columnString(stmt, 3) ?? ""
                let settledOverride = Self.columnString(stmt, 6)
                let settledAtIso = Self.columnString(stmt, 7)
                let isSettled = (settledOverride == "settled") || (settledAtIso != nil && !(settledAtIso?.isEmpty ?? true))
                let stopRequested = sqlite3_column_int(stmt, 8) != 0
                let modelSlug = Self.columnString(stmt, 9) ?? ""
                let runId = Self.columnString(stmt, 10)
                let runStatus = Self.columnString(stmt, 11)
                let runStartedIso = Self.columnString(stmt, 12)
                let runCompletedIso = Self.columnString(stmt, 13)
                let bgTasksJSON = Self.columnString(stmt, 14)
                let hasActiveGoal = Self.columnString(stmt, 15) == "active"
                let pullRequestsJSON = Self.columnString(stmt, 16)
                let limitRecoveryRunId = Self.columnString(stmt, 17)

                let isRunActivelyExecuting = runStatus == "preparing" || runStatus == "starting" || runStatus == "running" || runStatus == "queued"
                let bgTasks: [BackgroundTaskInfo]
                if isRunActivelyExecuting {
                    bgTasks = []
                } else if runStatus == nil || runStatus == "rolled_back" {
                    bgTasks = Self.extractPullRequestWatchTasks(fromArrayJSON: pullRequestsJSON)
                } else {
                    bgTasks = Self.mergeBackgroundTasks(
                        providerTasks: Self.extractBackgroundTasksFromArrayJSON(bgTasksJSON),
                        turnItemTasks: pendingTurnBgTasks[threadId] ?? [],
                        pullRequestWatchTasks: Self.extractPullRequestWatchTasks(fromArrayJSON: pullRequestsJSON)
                    )
                }
                let actionBgTasks = bgTasks.filter(\.needsUserAction)
                let holdingBgTasks = bgTasks.filter(\.holdsCompletion)

                let activeRunState: ActiveRunTurnState = {
                    if runStatus == "running" || runStatus == "preparing" || runStatus == "starting" || runStatus == "queued",
                       let runId, !runId.isEmpty {
                        return Self.loadActiveRunTurnState(db: db, runId: runId, checkThreadWait: runStatus == "running")
                    }
                    return ActiveRunTurnState(detail: nil, blockedOnThreadWait: false)
                }()

                let openReqKind = pendingRequests[threadId]
                let isUsageLimited: Bool = {
                    guard let runId, !runId.isEmpty,
                          let limitRecoveryRunId, !limitRecoveryRunId.isEmpty else {
                        return false
                    }
                    return limitRecoveryRunId == runId
                }()
                guard let badge = Self.resolveBadge(
                    runStatus: runStatus,
                    openRequestKind: openReqKind,
                    hasAwaitedBackgroundTasks: !holdingBgTasks.isEmpty,
                    isSettled: isSettled,
                    stopRequested: stopRequested,
                    blockedOnThreadWait: activeRunState.blockedOnThreadWait,
                    hasUserActionBackgroundTasks: !actionBgTasks.isEmpty,
                    isUsageLimited: isUsageLimited
                ) else {
                    continue
                }

                let updatedAt = Self.parseISODate(updatedIso) ?? now
                let runCompletedAt = Self.parseISODate(runCompletedIso)

                // Wczesne pominięcie starych rozliczonych wierszy, gdy lista recentCompleted (Settled) jest już pełna
                if badge == .done && isSettled {
                    let doneDate = runCompletedAt ?? updatedAt
                    if doneDate >= startOfToday {
                        completedTodayIds.insert(threadId)
                    }
                    if completedRecent.count >= recentCompletedLimit && doneDate < startOfToday {
                        continue
                    }
                } else if badge == .done {
                    let doneDate = runCompletedAt ?? updatedAt
                    if doneDate >= startOfToday {
                        completedTodayIds.insert(threadId)
                    }
                }

                let modelLabel = Self.humanizeModel(modelSlug)
                let projectTitle = projects[projectId] ?? "Projekt"
                let projectMonogram = projectMonograms[projectId] ?? fallbackEnvMonogram
                let runStartedAt = Self.parseISODate(runStartedIso)

                var detail: String? = nil
                if let firstAction = actionBgTasks.first {
                    detail = firstAction.description
                } else if let firstBg = holdingBgTasks.first ?? bgTasks.first {
                    detail = firstBg.description
                } else if badge == .working || badge == .preparing || (badge == .waiting && activeRunState.blockedOnThreadWait) {
                    detail = activeRunState.detail
                } else if badge == .approval {
                    detail = L10n.pick("Waiting for approval in T3 Code", pl: "Czeka na zatwierdzenie akcji w T3 Code")
                } else if badge == .action {
                    detail = L10n.pick("Needs your action in T3 Code", pl: "Wymaga Twojej akcji w T3 Code")
                } else if badge == .input {
                    detail = L10n.pick("Waiting for your reply in T3 Code", pl: "Czeka na Twoją odpowiedź w T3 Code")
                } else if badge == .limited {
                    detail = L10n.pick("Usage limit reached", pl: "Osiągnięto limit użycia")
                } else if badge == .failed {
                    detail = L10n.pick("Last run failed", pl: "Ostatni bieg zakończył się błędem")
                }

                let cleanTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = cleanTitle.isEmpty ? L10n.pick("New thread", pl: "Nowy wątek") : cleanTitle

                let summary = T3ThreadSummary(
                    id: threadId,
                    environmentId: envId,
                    title: finalTitle,
                    projectTitle: projectTitle,
                    modelLabel: modelLabel,
                    badge: badge,
                    startedAt: badge.isActivelyRunning ? (runStartedAt ?? updatedAt) : runCompletedAt,
                    updatedAt: updatedAt,
                    activeDetail: detail,
                    backgroundTaskCount: holdingBgTasks.count,
                    isSettled: isSettled,
                    hasActiveGoal: hasActiveGoal,
                    projectMonogram: projectMonogram
                )

                // 1:1 jak T3 Code: nierozliczone wątki (oraz wątki nadal pracujące) siedzą w Active; do Settled trafiają ukończone po Settle.
                if isSettled && badge == .done {
                    let dedupKey = "\(projectId)|\(finalTitle)"
                    if completedRecent.count < recentCompletedLimit, !seenCompletedTitles.contains(dedupKey) {
                        seenCompletedTitles.insert(dedupKey)
                        completedRecent.append(summary)
                    }
                } else {
                    active.append(summary)
                }
            }

            let extraToday = Self.countCompletedTodayFast(db: db, startOfToday: startOfToday, fallbackCount: completedTodayIds.count)

            active.sort { lhs, rhs in
                if lhs.badge.sortRank != rhs.badge.sortRank {
                    return lhs.badge.sortRank < rhs.badge.sortRank
                }
                return lhs.updatedAt > rhs.updatedAt
            }

            return (envId, active, completedRecent, max(completedTodayIds.count, extraToday))
        }
    }

    public static func resolveBadge(
        runStatus: String?,
        openRequestKind: String?,
        hasAwaitedBackgroundTasks: Bool,
        isSettled: Bool,
        stopRequested: Bool,
        blockedOnThreadWait: Bool = false,
        hasUserActionBackgroundTasks: Bool = false,
        isUsageLimited: Bool = false
    ) -> ThreadBadgeKind? {
        if let kind = openRequestKind, kind != "auth_refresh" {
            return kind == "user_input" ? .input : .approval
        }
        guard let status = runStatus else {
            if hasUserActionBackgroundTasks { return .action }
            return hasAwaitedBackgroundTasks ? .waiting : nil
        }
        switch status {
        case "preparing", "starting", "queued":
            return .preparing
        case "running":
            return blockedOnThreadWait ? .waiting : .working
        case "waiting":
            return hasUserActionBackgroundTasks ? .action : .waiting
        case "completed", "interrupted":
            if hasUserActionBackgroundTasks {
                return .action
            }
            if hasAwaitedBackgroundTasks {
                return .waiting
            }
            if stopRequested {
                return nil
            }
            return .done
        case "failed":
            if isSettled { return .done }
            return isUsageLimited ? .limited : .failed
        case "idle", "rolled_back":
            if hasUserActionBackgroundTasks { return .action }
            return hasAwaitedBackgroundTasks ? .waiting : nil
        default:
            if hasUserActionBackgroundTasks { return .action }
            return hasAwaitedBackgroundTasks ? .waiting : nil
        }
    }

    public static func backgroundTaskHoldsCompletion(
        kind: String?,
        awaited: Bool?,
        taskId: String? = nil,
        latestRunBackgroundWake: Bool = false
    ) -> Bool {
        if awaited == true { return true }
        switch kind {
        case "subagent", "background_task":
            return true
        case "monitor":
            if latestRunBackgroundWake {
                let isPRWatch = taskId?.hasPrefix("pull-request-watch:") ?? false
                return !isPRWatch
            }
            return false
        case "command":
            return false
        default:
            return awaited ?? true
        }
    }

    private struct ActiveRunTurnState {
        let detail: String?
        let blockedOnThreadWait: Bool
    }

    private static let activeWorkTurnItemTypes: Set<String> = [
        "command_execution", "dynamic_tool", "subagent",
        "file_change", "file_search", "web_search", "compaction",
    ]

    /// Używa indeksu `orchestration_v2_projection_turn_items_run_ordinal_idx (run_id, ordinal)` - ~0,015 ms zamiast 65 ms skanu tabeli!
    private static func loadActiveRunTurnState(db: OpaquePointer, runId: String, checkThreadWait: Bool) -> ActiveRunTurnState {
        let sql = """
        SELECT type, status, payload_json
        FROM orchestration_v2_projection_turn_items
        WHERE run_id = ?
        ORDER BY ordinal DESC
        LIMIT 16;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return ActiveRunTurnState(detail: nil, blockedOnThreadWait: false)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (runId as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))

        var detail: String? = nil
        var sawThreadWaitWork = false
        var sawNonThreadWaitWork = false

        while sqlite3_step(stmt) == SQLITE_ROW {
            let itemType = columnString(stmt, 0) ?? ""
            let status = columnString(stmt, 1) ?? ""
            let isDetailActive = status == "in_progress" || status == "running" || status == "started" || status == "waiting"
            let isWaitCheckActive = status == "running" || status == "waiting"
            guard isDetailActive || isWaitCheckActive else { continue }

            let payload = parseJSONDict(columnString(stmt, 2))

            if checkThreadWait && isWaitCheckActive && activeWorkTurnItemTypes.contains(itemType) {
                let isAppOwnedSubagent = itemType == "subagent" && (payload["origin"] as? String) == "app_owned"
                if !isAppOwnedSubagent {
                    if itemType == "dynamic_tool", isThreadWaitDynamicTool(payload: payload) {
                        sawThreadWaitWork = true
                    } else {
                        sawNonThreadWaitWork = true
                    }
                }
            }

            if detail == nil && isDetailActive {
                if let cmd = payload["input"] as? String, !cmd.isEmpty {
                    let firstLine = cmd.components(separatedBy: .newlines).first ?? cmd
                    detail = String(firstLine.trimmingCharacters(in: .whitespaces).prefix(56))
                } else if let rawTitle = payload["title"] as? String, !rawTitle.isEmpty {
                    detail = localizeTurnTitle(rawTitle)
                } else if itemType == "subagent" {
                    detail = L10n.pick("Subagent working", pl: "Podagent pracuje")
                }
            }
        }

        let blocked = checkThreadWait && sawThreadWaitWork && !sawNonThreadWaitWork
        return ActiveRunTurnState(detail: detail, blockedOnThreadWait: blocked)
    }

    private static func isThreadWaitDynamicTool(payload: [String: Any]) -> Bool {
        guard let rawName = payload["toolName"] as? String, !rawName.isEmpty else { return false }
        let lower = rawName.lowercased()
        if lower == "t3_thread_wait" || lower.hasSuffix("_t3_thread_wait") || lower.hasSuffix(":t3_thread_wait") || lower.hasSuffix(".t3_thread_wait") || lower.hasSuffix("/t3_thread_wait") {
            return true
        }
        if lower == "delegate_task" || lower.hasSuffix("_delegate_task") || lower.hasSuffix(":delegate_task") || lower.hasSuffix(".delegate_task") || lower.hasSuffix("/delegate_task") {
            if let input = payload["input"] as? [String: Any], (input["mode"] as? String) == "wait" {
                return true
            }
        }
        return false
    }

    private static func countCompletedTodayFast(db: OpaquePointer, startOfToday: Date, fallbackCount: Int) -> Int {
        var gm = tm()
        var epoch = Int(startOfToday.timeIntervalSince1970)
        gmtime_r(&epoch, &gm)
        let isoStart = String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.000Z",
            gm.tm_year + 1900, gm.tm_mon + 1, gm.tm_mday,
            gm.tm_hour, gm.tm_min, gm.tm_sec
        )

        let sql = """
        SELECT COUNT(*)
        FROM orchestration_v2_projection_threads t
        INNER JOIN orchestration_v2_projection_runs r
            ON r.thread_id = t.thread_id
            AND r.ordinal = (
                SELECT MAX(r2.ordinal)
                FROM orchestration_v2_projection_runs r2
                WHERE r2.thread_id = t.thread_id
            )
        WHERE t.deleted_at IS NULL
          AND t.archived_at IS NULL
          AND t.updated_at >= ?
          AND r.status = 'completed'
          AND (r.completed_at IS NULL OR r.completed_at >= ?)
          AND json_extract(t.payload_json, '$.lineage.parentThreadId') IS NULL
          AND COALESCE(json_extract(t.payload_json, '$.latestRunStopRequested'), 0) = 0;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return fallbackCount }
        defer { sqlite3_finalize(stmt) }
        let isoCStr = (isoStart as NSString).utf8String
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, isoCStr, -1, transient)
        sqlite3_bind_text(stmt, 2, isoCStr, -1, transient)

        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return fallbackCount
    }

    private static func localizeTurnTitle(_ raw: String) -> String {
        switch raw {
        case "Ran command", "Running command":
            return L10n.pick("Running command", pl: "Uruchamia komendę")
        case "Read file", "Reading file":
            return L10n.pick("Reading file", pl: "Czyta plik")
        case "Edited file", "Editing file":
            return L10n.pick("Editing file", pl: "Edytuje plik")
        case "Wrote file", "Writing file":
            return L10n.pick("Writing file", pl: "Zapisuje plik")
        default:
            return raw
        }
    }

    public struct BackgroundTaskInfo: Sendable, Equatable {
        public let taskId: String?
        public let description: String
        public let kind: String?
        public let awaited: Bool?
        public let needsUserAction: Bool
        public let holdsCompletion: Bool

        public init(
            taskId: String? = nil,
            description: String,
            kind: String? = nil,
            awaited: Bool? = nil,
            needsUserAction: Bool = false,
            latestRunBackgroundWake: Bool = false
        ) {
            self.taskId = taskId
            self.description = description
            self.kind = kind
            self.awaited = awaited
            self.needsUserAction = needsUserAction
            self.holdsCompletion = needsUserAction || T3DatabaseReader.backgroundTaskHoldsCompletion(
                kind: kind,
                awaited: awaited,
                taskId: taskId,
                latestRunBackgroundWake: latestRunBackgroundWake
            )
        }
    }

    private static func extractBackgroundTasksFromArrayJSON(_ rawJSON: String?) -> [BackgroundTaskInfo] {
        guard let rawJSON, !rawJSON.isEmpty, rawJSON != "[]",
              let data = rawJSON.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return extractBackgroundTasks(from: list, latestRunBackgroundWake: false)
    }

    public static func extractBackgroundTasks(
        from raw: Any?,
        latestRunBackgroundWake: Bool = false
    ) -> [BackgroundTaskInfo] {
        guard let list = raw as? [[String: Any]], !list.isEmpty else { return [] }
        return list.map { item in
            let taskId = (item["taskId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cmd = (item["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (desc?.isEmpty == false ? desc : cmd) ?? L10n.pick("Background task", pl: "Zadanie w tle")
            let kind = (item["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let awaited = item["awaited"] as? Bool
            let needsUserAction = (item["needsUserAction"] as? Bool) == true
            return BackgroundTaskInfo(
                taskId: taskId?.isEmpty == false ? taskId : nil,
                description: label,
                kind: kind?.isEmpty == false ? kind : nil,
                awaited: awaited,
                needsUserAction: needsUserAction,
                latestRunBackgroundWake: latestRunBackgroundWake
            )
        }
    }

    public static func extractPullRequestWatchTasks(fromArrayJSON rawJSON: String?) -> [BackgroundTaskInfo] {
        guard let rawJSON, !rawJSON.isEmpty, rawJSON != "[]",
              let data = rawJSON.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return extractPullRequestWatchTasks(from: list)
    }

    /// Mirrors T3 Code `pullRequestWatchTasks(pullRequests)`: any linked PR with an active `watch`
    /// (excluding `source == "stack-dismissed"`) keeps the thread in `Waiting` while checks/merge are pending.
    public static func extractPullRequestWatchTasks(from raw: Any?) -> [BackgroundTaskInfo] {
        guard let list = raw as? [[String: Any]], !list.isEmpty else { return [] }
        var tasks: [BackgroundTaskInfo] = []
        for pr in list {
            guard let watch = pr["watch"] as? [String: Any] else { continue }
            if (pr["source"] as? String) == "stack-dismissed" { continue }

            let checksPending = watch["checksPending"] as? Bool
            let until = watch["until"] as? String
            let snapshotState = (pr["snapshot"] as? [String: Any])?["state"] as? String
            let awaited = !(checksPending == false && until != "merged" && snapshotState != "merged")

            let number = (pr["number"] as? NSNumber)?.intValue
            let host = ((pr["host"] as? String) ?? "github.com").lowercased()
            let repo = ((pr["repository"] as? String) ?? "").lowercased()
            let taskId = number.map { "pull-request-watch:\(host)/\(repo)#\($0)" }
            let label = number.map {
                L10n.pick("Watching PR #\($0)", pl: "Obserwuje PR #\($0)")
            } ?? L10n.pick("Watching pull request", pl: "Obserwuje PR")

            tasks.append(BackgroundTaskInfo(
                taskId: taskId,
                description: label,
                kind: "monitor",
                awaited: awaited
            ))
        }
        return tasks
    }

    public static func mergeBackgroundTasks(
        providerTasks: [BackgroundTaskInfo],
        turnItemTasks: [BackgroundTaskInfo],
        pullRequestWatchTasks: [BackgroundTaskInfo]
    ) -> [BackgroundTaskInfo] {
        var result: [BackgroundTaskInfo] = []
        var seenTaskIds = Set<String>()

        func appendUnique(_ list: [BackgroundTaskInfo], overwriteExisting: Bool = false) {
            for item in list {
                if let tid = item.taskId, !tid.isEmpty {
                    if seenTaskIds.contains(tid) {
                        if overwriteExisting, let idx = result.firstIndex(where: { $0.taskId == tid }) {
                            result[idx] = item
                        }
                        continue
                    }
                    seenTaskIds.insert(tid)
                }
                result.append(item)
            }
        }

        appendUnique(providerTasks)
        appendUnique(turnItemTasks)
        appendUnique(pullRequestWatchTasks, overwriteExisting: true)
        return result
    }

    /// Uses partial index `orchestration_v2_projection_turn_items_recovery_idx` (~0.05 ms on a 1.5 GB DB).
    private static func loadPendingBackgroundTurnItems(db: OpaquePointer) -> [String: [BackgroundTaskInfo]] {
        var byThread: [String: [BackgroundTaskInfo]] = [:]
        let sql = """
        SELECT ti.thread_id, ti.type, ti.payload_json, r.status
        FROM orchestration_v2_projection_turn_items ti
        LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = ti.run_id
        WHERE ti.type IN ('command_execution', 'dynamic_tool', 'subagent')
          AND ti.status IN ('pending', 'running', 'waiting');
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return byThread }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let threadId = columnString(stmt, 0), !threadId.isEmpty,
                  let itemType = columnString(stmt, 1) else {
                continue
            }
            let runStatus = columnString(stmt, 3)
            if runStatus == "rolled_back" { continue }

            let payload = parseJSONDict(columnString(stmt, 2))
            if itemType == "dynamic_tool",
               let input = payload["input"] as? [String: Any],
               (input["persistent"] as? Bool) == true {
                continue
            }

            let kind: String
            switch itemType {
            case "subagent":
                kind = "subagent"
            case "command_execution":
                kind = (payload["monitor"] as? Bool) == true ? "monitor" : "command"
            default:
                kind = "background_task"
            }

            let taskId: String? = {
                if itemType == "subagent", (payload["origin"] as? String) == "app_owned",
                   let sid = payload["subagentId"] as? String, !sid.isEmpty {
                    return sid
                }
                if let ref = payload["nativeItemRef"] as? [String: Any],
                   let nid = ref["nativeId"] as? String, !nid.isEmpty {
                    return nid
                }
                if let id = payload["id"] as? String, !id.isEmpty {
                    return id
                }
                return nil
            }()

            let description: String = {
                if let title = (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                    return title
                }
                if itemType == "command_execution",
                   let cmd = (payload["input"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                    let firstLine = cmd.components(separatedBy: .newlines).first ?? cmd
                    return String(firstLine.prefix(56))
                }
                if itemType == "dynamic_tool",
                   let toolName = (payload["toolName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !toolName.isEmpty {
                    return toolName
                }
                if itemType == "subagent",
                   let prompt = (payload["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
                    let firstLine = prompt.components(separatedBy: .newlines).first ?? prompt
                    return String(firstLine.prefix(56))
                }
                return itemType == "subagent"
                    ? L10n.pick("Subagent working", pl: "Podagent pracuje")
                    : L10n.pick("Background task", pl: "Zadanie w tle")
            }()

            byThread[threadId, default: []].append(BackgroundTaskInfo(
                taskId: taskId,
                description: description,
                kind: kind,
                awaited: nil
            ))
        }
        return byThread
    }

    public static func humanizeModel(_ slug: String) -> String {
        let lower = slug.lowercased()
        if lower.contains("claude-opus-5-5") { return "Opus 5.5" }
        if lower.contains("claude-sonnet-5-5") { return "Sonnet 5.5" }
        if lower.contains("claude-fable-5-2") { return "Fable 5.2" }
        if lower.contains("claude-haiku-5-5") { return "Haiku 5.5" }
        if lower.contains("gpt-6.3-astra") { return "GPT-6.3 Astra" }
        if lower.contains("gpt-6.2-astra") { return "GPT-6.2 Astra" }
        if lower.contains("gpt-6.2-sol") { return "GPT-6.2 Sol" }
        if lower.contains("gpt-6.1-terra") { return "GPT-6.1 Terra" }
        if lower.contains("gpt-6.1-sol") { return "GPT-6.1 Sol" }
        if lower.contains("gpt-6-astra") { return "GPT-6 Astra" }
        if lower.contains("gpt-6-luna") { return "GPT-6 Luna" }
        if lower.contains("gemini-pro-orchestrator-neon") { return "Orchestrator Neon" }
        if lower.contains("gemini-pro-orchestrator") { return "Orchestrator" }
        if lower.contains("gemini-helium") { return "Gemini Helium" }
        if lower.contains("gemini-4-carbon") { return "Gemini 4 Carbon" }
        if lower.contains("gemini-4-neon") { return "Gemini 4 Neon" }
        if lower.contains("gemini-4-argon") { return "Gemini 4 Argon" }
        if lower.contains("gemini-4-hydrogen") { return "Gemini 4 Hydrogen" }
        if lower.contains("gemini-3.8-flash") || lower.contains("gemini-3-8-flash") { return "Gemini 3.8 Flash" }
        return slug
    }

    private struct LoadedProjects {
        let titles: [String: String]
        let monograms: [String: ProjectMonogram]
        let fallbackEnvironmentMonogram: ProjectMonogram?
    }

    private static func loadProjects(db: OpaquePointer) -> LoadedProjects {
        var titles: [String: String] = [:]
        var monograms: [String: ProjectMonogram] = [:]

        let sqlWithIcon = "SELECT project_id, title, project_icon_json FROM projection_projects WHERE deleted_at IS NULL;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sqlWithIcon, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = columnString(stmt, 0), let title = columnString(stmt, 1) {
                    titles[id] = title
                    if let icon = ProjectMonogram.parse(fromJSONString: columnString(stmt, 2)) {
                        monograms[id] = icon
                    }
                }
            }
        } else {
            // Backwards compatibility for older schemas without `project_icon_json`
            let sqlLegacy = "SELECT project_id, title FROM projection_projects WHERE deleted_at IS NULL;"
            var legacyStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sqlLegacy, -1, &legacyStmt, nil) == SQLITE_OK, let legacyStmt {
                defer { sqlite3_finalize(legacyStmt) }
                while sqlite3_step(legacyStmt) == SQLITE_ROW {
                    if let id = columnString(legacyStmt, 0), let title = columnString(legacyStmt, 1) {
                        titles[id] = title
                    }
                }
            }
        }

        // If this environment has a single monogrammed umbrella project (e.g. "MacBook" or "Studio"),
        // inherit it for sibling repo projects in the same environment that don't have their own monogram.
        let fallback: ProjectMonogram? = monograms.count == 1 ? monograms.values.first : nil
        return LoadedProjects(titles: titles, monograms: monograms, fallbackEnvironmentMonogram: fallback)
    }

    private static func loadOpenRuntimeRequests(db: OpaquePointer) -> [String: String] {
        var direct: [String: String] = [:]
        var fromSubagent: [String: String] = [:]

        let sqlFull = """
        SELECT
            rr.thread_id,
            rr.kind,
            json_extract(rr.payload_json, '$.userOnly'),
            json_extract(t.payload_json, '$.lineage.parentThreadId'),
            json_extract(t.payload_json, '$.lineage.relationshipToParent')
        FROM orchestration_v2_projection_runtime_requests rr
        LEFT JOIN orchestration_v2_projection_threads t ON t.thread_id = rr.thread_id
        WHERE rr.resolved_at IS NULL AND rr.status = 'pending'
        ORDER BY rr.created_at DESC;
        """
        let sqlLegacy = """
        SELECT
            rr.thread_id,
            rr.kind,
            NULL,
            json_extract(t.payload_json, '$.lineage.parentThreadId'),
            json_extract(t.payload_json, '$.lineage.relationshipToParent')
        FROM orchestration_v2_projection_runtime_requests rr
        LEFT JOIN orchestration_v2_projection_threads t ON t.thread_id = rr.thread_id
        WHERE rr.resolved_at IS NULL AND rr.status = 'pending'
        ORDER BY rr.created_at DESC;
        """

        var stmt: OpaquePointer?
        var hasUserOnlyColumn = true
        if sqlite3_prepare_v2(db, sqlFull, -1, &stmt, nil) != SQLITE_OK {
            hasUserOnlyColumn = false
            guard sqlite3_prepare_v2(db, sqlLegacy, -1, &stmt, nil) == SQLITE_OK else { return direct }
        }
        guard let stmt else { return direct }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let tid = columnString(stmt, 0), let kind = columnString(stmt, 1) else { continue }
            if kind == "auth_refresh" { continue }

            let parentThreadId = columnString(stmt, 3)
            let relationship = columnString(stmt, 4)
            if let parent = parentThreadId, !parent.isEmpty {
                let isSubagent = relationship == nil || relationship == "subagent"
                let userOnly = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? !hasUserOnlyColumn : (sqlite3_column_int(stmt, 2) != 0)
                if isSubagent && (kind != "user_input" || userOnly) {
                    if fromSubagent[parent] == nil || (fromSubagent[parent] == "user_input" && kind != "user_input") {
                        fromSubagent[parent] = kind
                    }
                }
            } else if direct[tid] == nil {
                direct[tid] = kind
            }
        }

        for (parent, kind) in fromSubagent where direct[parent] == nil {
            direct[parent] = kind
        }
        return direct
    }

    private static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private static func parseJSONDict(_ raw: String?) -> [String: Any] {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    /// Bezalokacyjny parser dat ISO-8601 (`2026-12-03T10:56:04.714Z`) i lokalnych (`2026-12-03 12:07:16`) na bajtach UTF-8 (~50 ns).
    public static func parseISODate(_ raw: String?) -> Date? {
        guard var raw, raw.utf8.count >= 19 else { return nil }
        return raw.withUTF8 { buf -> Date? in
            guard buf.count >= 19 else { return nil }
            func digit(_ i: Int) -> Int? {
                let b = buf[i]
                return (b >= 48 && b <= 57) ? Int(b - 48) : nil
            }
            func num2(_ i: Int) -> Int? {
                guard let a = digit(i), let b = digit(i + 1) else { return nil }
                return a * 10 + b
            }
            func num4(_ i: Int) -> Int? {
                guard let a = num2(i), let b = num2(i + 2) else { return nil }
                return a * 100 + b
            }
            guard buf[4] == 45, buf[7] == 45, (buf[10] == 84 || buf[10] == 32), buf[13] == 58, buf[16] == 58,
                  let year = num4(0), let month = num2(5), let day = num2(8),
                  let hour = num2(11), let minute = num2(14), let second = num2(17) else {
                return fallbackParseDate(String(decoding: buf, as: UTF8.self))
            }

            let sep = buf[10]
            var idx = 19
            var frac = 0.0
            if idx < buf.count && buf[idx] == 46 {
                idx += 1
                var scale = 0.1
                while idx < buf.count, let d = digit(idx) {
                    frac += Double(d) * scale
                    scale *= 0.1
                    idx += 1
                }
            }

            var t = tm()
            t.tm_year = Int32(year - 1900)
            t.tm_mon = Int32(month - 1)
            t.tm_mday = Int32(day)
            t.tm_hour = Int32(hour)
            t.tm_min = Int32(minute)
            t.tm_sec = Int32(second)

            if sep == 32 && idx == buf.count {
                t.tm_isdst = -1
                let localEpoch = mktime(&t)
                guard localEpoch != -1 else { return nil }
                return Date(timeIntervalSince1970: Double(localEpoch) + frac)
            }

            var tzOffsetSeconds = 0
            if idx < buf.count {
                let tzByte = buf[idx]
                if tzByte == 90 || tzByte == 122 {
                    tzOffsetSeconds = 0
                } else if (tzByte == 43 || tzByte == 45) && idx + 5 <= buf.count {
                    let sign = tzByte == 45 ? -1 : 1
                    guard let tzh = num2(idx + 1) else { return nil }
                    let minIdx = (idx + 3 < buf.count && buf[idx + 3] == 58) ? idx + 4 : idx + 3
                    guard minIdx + 2 <= buf.count, let tzm = num2(minIdx) else { return nil }
                    tzOffsetSeconds = sign * (tzh * 3600 + tzm * 60)
                }
            }

            let utcEpoch = timegm(&t)
            guard utcEpoch != -1 else { return nil }
            return Date(timeIntervalSince1970: Double(utcEpoch - tzOffsetSeconds) + frac)
        }
    }

    private static func fallbackParseDate(_ str: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: str)
    }
}

private struct CachedSQLiteConnection: ~Copyable {
    private var db: OpaquePointer?
    private var openedPath: String = ""
    private var openedInode: ino_t = 0

    init() {}

    mutating func openIfNeeded(path: String) -> OpaquePointer? {
        var st = stat()
        guard stat(path, &st) == 0 else {
            close()
            return nil
        }

        if let db, openedPath == path, openedInode == st.st_ino {
            return db
        }

        close()
        var handle: OpaquePointer?
        let uri = "file:\(path)?mode=ro"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(handle, 60)
        sqlite3_exec(handle, "PRAGMA cache_size = -4000; PRAGMA temp_store = MEMORY;", nil, nil, nil)
        self.db = handle
        self.openedPath = path
        self.openedInode = st.st_ino
        return handle
    }

    mutating func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
            self.openedPath = ""
            self.openedInode = 0
        }
    }
}
