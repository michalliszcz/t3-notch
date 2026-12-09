import Darwin
import Foundation

public struct StudioQueuesReader: Sendable {
    public let homeDir: URL
    public let resolveLockURL: URL
    public let resolveQueueDir: URL
    public let eksportDir: URL
    public let gpuQueueDir: URL

    public init(homeDir: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDir = homeDir
        self.resolveLockURL = homeDir.appendingPathComponent(".resolve-lock")
        self.resolveQueueDir = homeDir.appendingPathComponent(".local/state/resolve-kolejka")
        self.eksportDir = homeDir.appendingPathComponent(".local/state/eksport-dostawa")
        self.gpuQueueDir = homeDir.appendingPathComponent(".local/state/gpu-kolejka")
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

    /// Bezprocesowy skaner aktywnych wysyłek `mpa wrzut` / `wrzut.py` przez `proc_listallpids` + `proc_name` + `KERN_PROCARGS2` (~0,2 ms, zero fork/exec).
    public func readActiveUploads() -> [UploadActivity] {
        let estCount = proc_listallpids(nil, 0)
        guard estCount > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estCount) + 64)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return [] }
        let total = Int(bytes) / MemoryLayout<pid_t>.stride
        let selfPid = getpid()

        struct Candidate {
            let pid: Int32
            let ppid: Int32
            let command: String
            let isPythonChild: Bool
        }

        var candidates: [Candidate] = []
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

            guard let cmd = Self.readProcessCommandLine(pid: pid, buffer: &argBuf) else { continue }
            if cmd.contains("grep") || cmd.contains("T3Notch") { continue }
            let isPythonUpload = cmd.contains("/scripts/wrzut.py")
            let isShellUpload = cmd.contains("mpa wrzut")
            guard isPythonUpload || isShellUpload else { continue }

            let ppid = Self.readParentPid(pid: pid)
            candidates.append(Candidate(pid: pid, ppid: ppid, command: cmd, isPythonChild: isPythonUpload))
        }

        guard !candidates.isEmpty else { return [] }
        // Deduplikacja po drzewie procesów: jeśli dziecko (`wrzut.py`) wskazuje na rodzica (`mpa wrzut`), pomijamy wrapper rodzica, ale niezależne wrzuty zostawiamy oba!
        let parentPidsToHide = Set(candidates.filter(\.isPythonChild).map(\.ppid))
        return candidates
            .filter { !parentPidsToHide.contains($0.pid) }
            .sorted { $0.pid < $1.pid }
            .map { UploadActivity(id: "wrzut-\($0.pid)", label: Self.extractUploadLabel(from: $0.command), pid: $0.pid) }
    }

    private static func readParentPid(pid: Int32) -> Int32 {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    private static func readProcessCommandLine(pid: Int32, buffer: inout [UInt8]) -> String? {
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
        return args.isEmpty ? nil : args.joined(separator: " ")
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
            } else if let space = after.firstIndex(of: " ") {
                return String(after[..<space])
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
