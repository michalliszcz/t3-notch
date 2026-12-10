import Darwin
import Foundation

public struct StudioQueuesReader: Sendable {
    public let homeDir: URL
    public let resolveLockURL: URL
    public let resolveQueueDir: URL
    public let eksportDir: URL
    public let gpuQueueDir: URL
    public let uploadsStateDir: URL
    public let defaultBunnyLibraryId: String?

    public init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaultBunnyLibraryId: String? = StudioQueuesReader.configuredDefaultBunnyLibraryId()
    ) {
        self.homeDir = homeDir
        self.resolveLockURL = homeDir.appendingPathComponent(".resolve-lock")
        self.resolveQueueDir = homeDir.appendingPathComponent(".local/state/resolve-kolejka")
        self.eksportDir = homeDir.appendingPathComponent(".local/state/eksport-dostawa")
        self.gpuQueueDir = homeDir.appendingPathComponent(".local/state/gpu-kolejka")
        self.uploadsStateDir = homeDir.appendingPathComponent(".local/state/mp-wrzut/aktywne")
        let trimmedLib = defaultBunnyLibraryId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultBunnyLibraryId = (trimmedLib?.isEmpty == false) ? trimmedLib : nil
    }

    public static func configuredDefaultBunnyLibraryId() -> String? {
        guard let raw = UserDefaults.standard.string(forKey: "t3notch.defaultBunnyLibraryId")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public var hasConfiguredLocalQueues: Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: resolveLockURL.path)
            || fm.fileExists(atPath: resolveQueueDir.path)
            || fm.fileExists(atPath: gpuQueueDir.path) {
            return true
        }
        if let files = try? fm.contentsOfDirectory(atPath: eksportDir.path),
           files.contains(where: { $0.hasSuffix(".json") && !$0.hasPrefix(".") }) {
            return true
        }
        if let files = try? fm.contentsOfDirectory(atPath: uploadsStateDir.path),
           files.contains(where: { $0.hasSuffix(".json") && !$0.hasPrefix(".") }) {
            return true
        }
        return false
    }

    public func readResolveSnapshot(now: Date = Date()) -> ResolveQueueSnapshot {
        let tickets = readResolveTickets()
        let activeExports = readActiveExports()

        if let lockDict = readJSONDict(at: resolveLockURL) {
            let owner = (lockDict["wlasciciel"] as? String) ?? "sesja"
            let project = (lockDict["projekt"] as? String) ?? ""
            let pid = (lockDict["pid"] as? NSNumber)?.int32Value
            let startedAt = T3DatabaseReader.parseISODate(lockDict["od"] as? String)
            let threadId = Self.extractThreadId(fromOwner: owner)

            if let pid, pid > 0, !Self.isProcessAlive(pid) {
                let delivering = activeExports.contains { !$0.resolveReleased }
                if delivering {
                    return ResolveQueueSnapshot(
                        state: .busy(owner: owner, threadId: threadId, project: project, startedAt: startedAt, pid: pid),
                        tickets: tickets,
                        activeExports: activeExports
                    )
                }
            } else {
                return ResolveQueueSnapshot(
                    state: .busy(owner: owner, threadId: threadId, project: project, startedAt: startedAt, pid: pid),
                    tickets: tickets,
                    activeExports: activeExports
                )
            }
        }

        let rezURL = resolveQueueDir.appendingPathComponent("rezerwacja.json")
        if let rezDict = readJSONDict(at: rezURL),
           let expires = (rezDict["wygasa"] as? NSNumber)?.doubleValue {
            let remaining = Int(ceil(expires - now.timeIntervalSince1970))
            if remaining > 0 {
                let owner = (rezDict["wlasciciel"] as? String) ?? ""
                let watek = (rezDict["watek"] as? String) ?? Self.extractThreadId(fromOwner: owner)
                let project = (rezDict["projekt"] as? String) ?? L10n.pick("Reserved", pl: "Rezerwacja")
                return ResolveQueueSnapshot(
                    state: .reserved(
                        owner: owner,
                        threadId: watek?.isEmpty == true ? nil : watek,
                        project: project,
                        remainingSeconds: remaining
                    ),
                    tickets: tickets,
                    activeExports: activeExports
                )
            }
        }

        let lastURL = resolveQueueDir.appendingPathComponent("ostatni.json")
        let lastDict = readJSONDict(at: lastURL)
        let lastProj = lastDict?["projekt"] as? String
        let lastReleased = lastDict?["zwolniono"] as? String

        return ResolveQueueSnapshot(
            state: .free(lastProject: lastProj, releasedAt: lastReleased),
            tickets: tickets,
            activeExports: activeExports
        )
    }

    private func readResolveTickets() -> [ResolveTicket] {
        let dir = resolveQueueDir.appendingPathComponent("czekaja")
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [ResolveTicket] = []
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix(".") {
            guard let d = readJSONDict(at: file) else { continue }
            let pid = (d["pid"] as? NSNumber)?.int32Value
            if let pid, pid > 0, !Self.isProcessAlive(pid) {
                continue
            }
            let id = (d["job"] as? String) ?? file.deletingPathExtension().lastPathComponent
            let project = (d["projekt"] as? String) ?? "Projekt"
            let priority = (d["priorytet"] as? NSNumber)?.intValue ?? 5
            let rawThread = (d["watek"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let threadId = (rawThread?.isEmpty == false) ? rawThread : Self.extractThreadId(fromOwner: d["wlasciciel"] as? String)
            let createdEpoch = (d["zgloszono"] as? NSNumber)?.doubleValue
            let createdAt = createdEpoch.map { Date(timeIntervalSince1970: $0) }
            result.append(ResolveTicket(
                id: id,
                project: project,
                priority: priority,
                threadId: threadId,
                createdAt: createdAt,
                pid: pid
            ))
        }
        result.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return (lhs.createdAt ?? .distantPast) < (rhs.createdAt ?? .distantPast)
        }
        return result
    }

    private func readActiveExports() -> [DeliveryExportStatus] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: eksportDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [DeliveryExportStatus] = []
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix(".") {
            guard let d = readJSONDict(at: file) else { continue }
            let state = (d["stan"] as? String) ?? ""
            guard state == "running" || state == "starting" else { continue }
            let pid = (d["pid"] as? NSNumber)?.int32Value
            if let pid, pid > 0, !Self.isProcessAlive(pid) { continue }
            let id = (d["job"] as? String) ?? file.deletingPathExtension().lastPathComponent
            let name = (d["nazwa"] as? String) ?? id
            let phase = (d["faza"] as? String) ?? "eksport"
            let released = (d["resolve_zwolniony"] as? Bool) ?? false
            let watek = (d["watek"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let started = T3DatabaseReader.parseISODate(d["start"] as? String)
            result.append(DeliveryExportStatus(
                id: id,
                name: name,
                phase: phase,
                resolveReleased: released,
                threadId: watek?.isEmpty == false ? watek : nil,
                startedAt: started
            ))
        }
        return result
    }

    public func readGPUSnapshot() -> GPUQueueSnapshot {
        let lockFile = gpuQueueDir.appendingPathComponent("lock")
        var active: GPUJob? = nil

        if Self.isFlockHeld(at: lockFile) {
            let holderURL = gpuQueueDir.appendingPathComponent("trzyma.json")
            if let d = readJSONDict(at: holderURL) {
                let name = (d["name"] as? String) ?? (d["nazwa"] as? String) ?? "Render GPU"
                let pid = (d["pid"] as? NSNumber)?.int32Value
                let threadId = (d["notify_t3"] as? String) ?? (d["watek"] as? String)
                var startedAt: Date? = nil
                if let ts = (d["started_at"] as? NSNumber)?.doubleValue ?? (d["start"] as? NSNumber)?.doubleValue {
                    startedAt = Date(timeIntervalSince1970: ts)
                } else if let iso = (d["started_at"] as? String) ?? (d["od"] as? String) {
                    startedAt = T3DatabaseReader.parseISODate(iso)
                }
                active = GPUJob(
                    name: name,
                    startedAt: startedAt,
                    threadId: threadId?.isEmpty == false ? threadId : nil,
                    pid: pid
                )
            } else if let raw = try? String(contentsOf: holderURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty {
                active = GPUJob(name: raw, startedAt: nil, threadId: nil, pid: nil)
            } else {
                active = GPUJob(name: "Render GPU", startedAt: nil, threadId: nil, pid: nil)
            }
        }

        let waitDir = gpuQueueDir.appendingPathComponent("czekaja")
        var waiting: [String] = []
        if let files = try? FileManager.default.contentsOfDirectory(at: waitDir, includingPropertiesForKeys: nil) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix(".") {
                if Self.isFlockHeld(at: file) {
                    if let d = readJSONDict(at: file),
                       let name = (d["name"] as? String) ?? (d["nazwa"] as? String), !name.isEmpty {
                        waiting.append(name)
                    } else {
                        waiting.append("Zadanie GPU")
                    }
                }
            }
        }

        return GPUQueueSnapshot(activeJob: active, waitingTickets: waiting)
    }

    /// Odczytuje pliki telemetrii wrzutów (`~/.local/state/mp-wrzut/aktywne/*.json`).
    /// Dla aktywnych wrzutów filtruje martwe PID-y; dla ukończonych (`stage == "done"`) trzyma wpis przez `completedRetentionSeconds` (15 min), żeby można było kliknąć Finał / projekt.
    public func readUploadStateFiles(now: Date = Date()) -> [UploadActivity] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: uploadsStateDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [UploadActivity] = []
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix(".") {
            guard let d = readJSONDict(at: file) else { continue }
            let pid = (d["pid"] as? NSNumber)?.int32Value ?? 0
            let stage = (d["stage"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let completedAt = Self.parseFlexibleDate(d["completed_at"])
            let updatedAt = Self.parseFlexibleDate(d["updated_at"])
            let startedAt = Self.parseFlexibleDate(d["started_at"])
            let isDone = (stage?.lowercased() == "done") || (completedAt != nil)

            if isDone {
                guard let ref = completedAt ?? updatedAt ?? startedAt,
                      now.timeIntervalSince(ref) <= UploadActivity.completedRetentionSeconds else {
                    continue
                }
            } else {
                guard pid > 0, Self.isProcessAlive(pid) else { continue }
            }

            let id = (d["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? file.deletingPathExtension().lastPathComponent
            let label = (d["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalLabel = (label?.isEmpty == false) ? label! : L10n.pick("Upload", pl: "Wysyłka MPA")
            let parentPid = (d["parent_pid"] as? NSNumber)?.int32Value
            let project = (d["project"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let detail = (d["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let progress = (d["progress"] as? NSNumber)?.intValue
            let speedMbps = (d["speed_mbps"] as? NSNumber)?.doubleValue
            let sizeMB = (d["size_mb"] as? NSNumber)?.intValue
            let sentMB = (d["sent_mb"] as? NSNumber)?.intValue
            let tier = (d["tier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let bunnyGuid = (d["bunny_guid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let rawBunnyLibraryId = ((d["bunny_library_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let bunnyLibraryId = rawBunnyLibraryId ?? (bunnyGuid != nil ? defaultBunnyLibraryId : nil)
            let bunnyUrl = ((d["bunny_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let bunnyStatus = (d["bunny_status"] as? NSNumber)?.intValue
            let filePath = ((d["file_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let projectUrl = ((d["project_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let projectMode = ((d["project_mode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let retryNote = (d["retry_note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let parallelNote = (d["parallel_note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let threadId = ((d["thread_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let stageStartedAt = Self.parseFlexibleDate(d["stage_started_at"])
            let progressChangedAt = Self.parseFlexibleDate(d["progress_changed_at"])

            result.append(UploadActivity(
                id: id,
                label: finalLabel,
                pid: pid,
                parentPid: parentPid,
                project: project,
                stage: stage,
                detail: detail,
                progress: progress,
                speedMbps: speedMbps,
                sizeMB: sizeMB,
                sentMB: sentMB,
                tier: tier,
                bunnyGuid: bunnyGuid,
                bunnyLibraryId: bunnyLibraryId,
                bunnyUrl: bunnyUrl,
                bunnyStatus: bunnyStatus,
                filePath: filePath,
                projectUrl: projectUrl,
                projectMode: projectMode,
                retryNote: retryNote,
                parallelNote: parallelNote,
                threadId: threadId,
                startedAt: startedAt,
                stageStartedAt: stageStartedAt,
                updatedAt: updatedAt,
                progressChangedAt: progressChangedAt,
                completedAt: completedAt
            ))
        }
        return result.sorted { $0.pid < $1.pid }
    }

    /// Usuwa lokalny plik zakończonego wrzutu (`stage == "done"`), gdy użytkownik zamknie wpis krzyżykiem w Notchu.
    public func removeCompletedUploadState(id: String) {
        guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), !id.contains("..") else { return }
        let file = uploadsStateDir.appendingPathComponent("\(id).json")
        guard let d = readJSONDict(at: file) else { return }
        let stage = (d["stage"] as? String)?.lowercased()
        guard stage == "done" || d["completed_at"] != nil else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Łączy żywą telemetrię z `~/.local/state/mp-wrzut/aktywne/*.json` ze skanem procesów (`proc_listallpids` + `KERN_PROCARGS2`).
    /// Gdy `scanProcesses == false` (szybka ścieżka `kqueue`), czyta wyłącznie pliki JSON (~0,05 ms) i zachowuje żywe fallbacki z poprzedniego skanu.
    public func readActiveUploads(scanProcesses: Bool = true, previousUploads: [UploadActivity] = [], now: Date = Date()) -> [UploadActivity] {
        let stateList = readUploadStateFiles(now: now)
        var activeByPid: [Int32: UploadActivity] = [:]
        var completedItems: [UploadActivity] = []
        var isPythonChildByPid: [Int32: Bool] = [:]

        for item in stateList {
            if item.isCompleted {
                completedItems.append(item)
            } else {
                activeByPid[item.pid] = item
            }
        }

        if scanProcesses {
            let procList = scanActiveUploadProcesses()
            for candidate in procList {
                isPythonChildByPid[candidate.pid] = candidate.isPythonChild
                let argFilePath = Self.extractUploadFilePath(fromArgs: candidate.args)
                if let existing = activeByPid[candidate.pid] {
                    if (existing.parentPid == nil && candidate.ppid > 0) || (existing.filePath == nil && argFilePath != nil) {
                        activeByPid[candidate.pid] = UploadActivity(
                            id: existing.id,
                            label: existing.label,
                            pid: existing.pid,
                            parentPid: existing.parentPid ?? (candidate.ppid > 0 ? candidate.ppid : nil),
                            project: existing.project,
                            stage: existing.stage,
                            detail: existing.detail,
                            progress: existing.progress,
                            speedMbps: existing.speedMbps,
                            sizeMB: existing.sizeMB,
                            sentMB: existing.sentMB,
                            tier: existing.tier,
                            bunnyGuid: existing.bunnyGuid,
                            bunnyLibraryId: existing.bunnyLibraryId,
                            bunnyUrl: existing.bunnyUrl,
                            bunnyStatus: existing.bunnyStatus,
                            filePath: existing.filePath ?? argFilePath,
                            projectUrl: existing.projectUrl,
                            projectMode: existing.projectMode,
                            retryNote: existing.retryNote,
                            parallelNote: existing.parallelNote,
                            threadId: existing.threadId,
                            environmentId: existing.environmentId,
                            startedAt: existing.startedAt ?? candidate.startedAt,
                            stageStartedAt: existing.stageStartedAt,
                            updatedAt: existing.updatedAt,
                            progressChangedAt: existing.progressChangedAt,
                            completedAt: existing.completedAt
                        )
                    }
                } else {
                    activeByPid[candidate.pid] = UploadActivity(
                        id: "wrzut-\(candidate.pid)",
                        label: Self.extractUploadLabel(fromArgs: candidate.args),
                        pid: candidate.pid,
                        parentPid: candidate.ppid > 0 ? candidate.ppid : nil,
                        filePath: argFilePath,
                        startedAt: candidate.startedAt
                    )
                }
            }
        } else {
            for prev in previousUploads where !prev.isCompleted {
                if let cur = activeByPid[prev.pid] {
                    if (cur.filePath == nil && prev.filePath != nil)
                        || (cur.parentPid == nil && prev.parentPid != nil)
                        || (cur.bunnyLibraryId == nil && prev.bunnyLibraryId != nil)
                        || (cur.startedAt == nil && prev.startedAt != nil) {
                        activeByPid[prev.pid] = UploadActivity(
                            id: cur.id,
                            label: cur.label,
                            pid: cur.pid,
                            parentPid: cur.parentPid ?? prev.parentPid,
                            project: cur.project,
                            stage: cur.stage,
                            detail: cur.detail,
                            progress: cur.progress,
                            speedMbps: cur.speedMbps,
                            sizeMB: cur.sizeMB,
                            sentMB: cur.sentMB,
                            tier: cur.tier,
                            bunnyGuid: cur.bunnyGuid,
                            bunnyLibraryId: cur.bunnyLibraryId ?? prev.bunnyLibraryId,
                            bunnyUrl: cur.bunnyUrl,
                            bunnyStatus: cur.bunnyStatus,
                            filePath: cur.filePath ?? prev.filePath,
                            projectUrl: cur.projectUrl,
                            projectMode: cur.projectMode,
                            retryNote: cur.retryNote,
                            parallelNote: cur.parallelNote,
                            threadId: cur.threadId,
                            environmentId: cur.environmentId,
                            startedAt: cur.startedAt ?? prev.startedAt,
                            stageStartedAt: cur.stageStartedAt,
                            updatedAt: cur.updatedAt,
                            progressChangedAt: cur.progressChangedAt,
                            completedAt: cur.completedAt
                        )
                    }
                } else if prev.stage == nil && Self.isProcessAlive(prev.pid) {
                    activeByPid[prev.pid] = prev
                }
            }
        }

        // Deduplikacja aktywny rodzic (`mpa wrzut`) + aktywne dziecko (`wrzut.py`):
        // jeśli dziecko wskazuje na obecnego rodzica, scalamy równoległy stan (np. OneDrive w tle) i ukrywamy duplikat wrappera.
        var parentPidsToHide = Set<Int32>()
        for (pid, item) in activeByPid {
            if let ppid = item.parentPid, ppid > 0, let parent = activeByPid[ppid], ppid != pid {
                let isChild = isPythonChildByPid[pid] ?? (parent.stage != nil || item.bunnyGuid != nil || item.stage == "bunny_upload" || item.stage == "bunny_encode" || item.stage == "qa" || item.stage == "thumbnail" || item.stage == "admin_attach")
                if isChild {
                    activeByPid[pid] = item.mergingParent(parent)
                    parentPidsToHide.insert(ppid)
                }
            }
        }

        let activeSorted = activeByPid.values
            .filter { !parentPidsToHide.contains($0.pid) }
            .sorted { lhs, rhs in
                if let a = lhs.startedAt, let b = rhs.startedAt, a != b {
                    return a < b
                }
                return lhs.pid < rhs.pid
            }

        // Deduplikacja ukończonych: ukryj gotowy wpis jeśli nadal trwa aktywny o tym samym GUID, i zostaw najświeższy per GUID.
        let activeGuids = Set(activeSorted.compactMap(\.bunnyGuid).filter { !$0.isEmpty })
        let sortedCompleted = completedItems.sorted { lhs, rhs in
            let a = lhs.completedAt ?? lhs.updatedAt ?? .distantPast
            let b = rhs.completedAt ?? rhs.updatedAt ?? .distantPast
            if a != b { return a > b }
            return lhs.id < rhs.id
        }
        var seenDoneGuids = Set<String>()
        var dedupCompleted: [UploadActivity] = []
        for item in sortedCompleted {
            if let guid = item.bunnyGuid, !guid.isEmpty {
                if activeGuids.contains(guid) { continue }
                if !seenDoneGuids.insert(guid).inserted { continue }
            }
            dedupCompleted.append(item)
        }

        return activeSorted + dedupCompleted
    }

    private struct ProcessUploadCandidate {
        let pid: Int32
        let ppid: Int32
        let args: [String]
        let isPythonChild: Bool
        let startedAt: Date?
    }

    /// Bezprocesowy skaner aktywnych wysyłek `mpa wrzut` / `wrzut.py` przez `proc_listallpids` + `proc_name` + `KERN_PROCARGS2` (~0,2 ms, zero fork/exec).
    private func scanActiveUploadProcesses() -> [ProcessUploadCandidate] {
        let estCount = proc_listallpids(nil, 0)
        guard estCount > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estCount) + 64)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return [] }
        let total = Int(bytes) / MemoryLayout<pid_t>.stride
        let selfPid = getpid()

        var candidates: [ProcessUploadCandidate] = []
        var nameBuf = [UInt8](repeating: 0, count: 64)
        var argBuf = [UInt8](repeating: 0, count: 16384)

        for i in 0..<total {
            let pid = pids[i]
            guard pid > 0, pid != selfPid else { continue }
            let nameLen = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            guard nameLen > 0 else { continue }
            let procName = String(decoding: nameBuf.prefix(Int(nameLen)), as: UTF8.self)
            // Sprawdzamy wyłącznie procesy mogące wykonywać `mpa wrzut` lub `wrzut.py`
            let lowerName = procName.lowercased()
            guard lowerName.hasPrefix("python") || lowerName == "bash" || lowerName == "zsh" || lowerName == "mpa" || lowerName == "sh" else {
                continue
            }

            guard let args = Self.readProcessArguments(pid: pid, buffer: &argBuf) else { continue }
            let cmd = args.joined(separator: " ")
            if cmd.contains("grep") || cmd.contains("T3Notch") { continue }
            let isPythonUpload = args.contains { $0.contains("/scripts/wrzut.py") || $0.hasSuffix("wrzut.py") }
            let isShellUpload = cmd.contains("mpa wrzut")
            guard isPythonUpload || isShellUpload else { continue }

            let procInfo = Self.readProcessBasicInfo(pid: pid)
            candidates.append(ProcessUploadCandidate(
                pid: pid,
                ppid: procInfo.ppid,
                args: args,
                isPythonChild: isPythonUpload,
                startedAt: procInfo.startedAt
            ))
        }
        return candidates
    }

    private static func readProcessBasicInfo(pid: Int32) -> (ppid: Int32, startedAt: Date?) {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return (0, nil) }
        let ppid = info.kp_eproc.e_ppid
        let tv = info.kp_proc.p_starttime
        let startedAt: Date? = tv.tv_sec > 0
            ? Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000.0)
            : nil
        return (ppid, startedAt)
    }

    private static func readProcessArguments(pid: Int32, buffer: inout [UInt8]) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        let rc = sysctl(&mib, 3, &buffer, &size, nil, 0)
        // Nawet przy ENOMEM dla ogromnego env pierwszy blok zawiera argc + pełne argv na początku bufora!
        guard rc == 0 || errno == ENOMEM, size > MemoryLayout<Int32>.size else { return nil }
        let limit = min(size, buffer.count)

        var argc: Int32 = 0
        _ = withUnsafeMutableBytes(of: &argc) { dst in
            buffer.withUnsafeBytes { src in
                memcpy(dst.baseAddress!, src.baseAddress!, MemoryLayout<Int32>.size)
            }
        }
        guard argc > 0, argc < 512 else { return nil }

        var offset = MemoryLayout<Int32>.size
        // Pomiń ścieżkę exec + padding zer
        while offset < limit && buffer[offset] != 0 { offset += 1 }
        while offset < limit && buffer[offset] == 0 { offset += 1 }

        var args: [String] = []
        args.reserveCapacity(Int(min(argc, 32)))
        for _ in 0..<argc {
            guard offset < limit else { break }
            let start = offset
            while offset < limit && buffer[offset] != 0 { offset += 1 }
            if offset > start {
                let s = String(decoding: buffer[start..<offset], as: UTF8.self)
                args.append(s)
            }
            offset += 1 // pojedynczy NUL między argv[i]
        }
        return args.isEmpty ? nil : args
    }

    /// Wyciąga ścieżkę pliku wideo z `argv` procesu (`--master` ma pierwszeństwo nad `--plik`).
    public static func extractUploadFilePath(fromArgs args: [String]) -> String? {
        func extractFlag(_ name: String) -> String? {
            for (idx, arg) in args.enumerated() {
                if arg == name, idx + 1 < args.count {
                    let val = args[idx + 1].trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n"))
                    if !val.isEmpty { return (val as NSString).expandingTildeInPath }
                } else if arg.hasPrefix(name + "=") {
                    let val = String(arg.dropFirst(name.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n"))
                    if !val.isEmpty { return (val as NSString).expandingTildeInPath }
                }
            }
            return nil
        }
        if let master = extractFlag("--master") { return master }
        if let plik = extractFlag("--plik") { return plik }
        for arg in args {
            let clean = arg.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let lower = clean.lowercased()
            if (clean.hasPrefix("/") || clean.hasPrefix("~")),
               (lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || lower.hasSuffix(".mxf") || lower.hasSuffix(".m4v") || lower.hasSuffix(".webm")) {
                return (clean as NSString).expandingTildeInPath
            }
        }
        return nil
    }

    /// Czyta pełną etykietę z tablicy `argv` (`KERN_PROCARGS2`), nie ucinając spacji po `--label`.
    public static func extractUploadLabel(fromArgs args: [String]) -> String {
        for (idx, arg) in args.enumerated() {
            if arg == "--label", idx + 1 < args.count {
                let val = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty { return val }
            } else if arg.hasPrefix("--label=") {
                let val = String(arg.dropFirst("--label=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty { return val }
            }
        }
        for arg in args {
            let clean = arg.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let lower = clean.lowercased()
            if lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || lower.hasSuffix(".mxf") || lower.hasSuffix(".m4v") {
                return URL(fileURLWithPath: clean).deletingPathExtension().lastPathComponent
            }
        }
        return L10n.pick("Upload", pl: "Wysyłka MPA")
    }

    public static func extractUploadLabel(from command: String) -> String {
        if let range = command.range(of: "--label ") {
            let after = command[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if after.hasPrefix("\"") || after.hasPrefix("'") {
                let quote = after.first!
                let rest = after.dropFirst()
                if let endQuote = rest.firstIndex(of: quote) {
                    return String(rest[..<endQuote])
                }
            } else if let flagRange = after.range(of: " --") {
                return String(after[..<flagRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else if !after.isEmpty {
                return String(after)
            }
        }
        for token in command.split(separator: " ") {
            let clean = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if clean.lowercased().hasSuffix(".mp4") || clean.lowercased().hasSuffix(".mov") {
                return URL(fileURLWithPath: clean).deletingPathExtension().lastPathComponent
            }
        }
        return L10n.pick("Upload", pl: "Wysyłka MPA")
    }

    private static func parseFlexibleDate(_ value: Any?) -> Date? {
        if let iso = value as? String {
            return T3DatabaseReader.parseISODate(iso)
        }
        if let num = value as? NSNumber {
            let v = num.doubleValue
            return v > 0 ? Date(timeIntervalSince1970: v) : nil
        }
        return nil
    }

    public static func extractThreadId(fromOwner owner: String?) -> String? {
        guard let owner else { return nil }
        if owner.hasPrefix("t3:") {
            let tid = String(owner.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return tid.isEmpty ? nil : tid
        }
        return nil
    }

    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    public static func isFlockHeld(at url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN
    }

    private func readJSONDict(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }
}
