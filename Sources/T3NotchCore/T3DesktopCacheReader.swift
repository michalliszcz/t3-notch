import Darwin
import Foundation
import Synchronization

/// Reads cached remote environment snapshots (`shell` + `server-config`) maintained live by T3 Code Desktop
/// in its Chromium IndexedDB LevelDB store (`~/Library/Application Support/t3code-v2/IndexedDB/t3code_app_0.indexeddb.leveldb`).
///
/// Zero network calls, zero SSH, zero credentials: whenever T3 Code Desktop is connected to any environment
/// (LAN, Tailscale, or T3 Connect), it writes `saveShell` updates here within milliseconds.
public final class T3DesktopCacheReader: Sendable {
    public let desktopDataDir: URL
    public let levelDBDir: URL
    public let blobDir: URL
    private let isDesktopAppRunningCheck: @Sendable () -> Bool
    private let cache = Mutex<SSTableCache>(SSTableCache())

    public init(
        desktopDataDir: URL? = nil,
        levelDBDir: URL? = nil,
        blobDir: URL? = nil,
        isDesktopAppRunning: (@Sendable () -> Bool)? = nil
    ) {
        let resolvedDesktopDir = desktopDataDir ?? Self.defaultDesktopDataDir()
        self.desktopDataDir = resolvedDesktopDir
        let idbRoot = resolvedDesktopDir.appendingPathComponent("IndexedDB")
        self.levelDBDir = levelDBDir ?? idbRoot.appendingPathComponent("t3code_app_0.indexeddb.leveldb")
        self.blobDir = blobDir ?? idbRoot.appendingPathComponent("t3code_app_0.indexeddb.blob")
        self.isDesktopAppRunningCheck = isDesktopAppRunning ?? {
            Self.isElectronSingletonAlive(in: resolvedDesktopDir)
        }
    }

    public static func defaultDesktopDataDir(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let custom = env["T3NOTCH_DESKTOP_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return homeDir.appendingPathComponent("Library/Application Support/t3code-v2")
    }

    /// Checks Electron's `SingletonLock` symlink (`<hostname>-<pid>`) to verify T3 Code Desktop is alive.
    /// Avoids reporting stale cached "Working" threads after T3 Code Desktop has been quit.
    public static func isElectronSingletonAlive(in desktopDir: URL) -> Bool {
        let lockPath = desktopDir.appendingPathComponent("SingletonLock").path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lockPath) else {
            return false
        }
        guard let dashIdx = target.lastIndex(of: "-") else { return false }
        let pidStr = String(target[target.index(after: dashIdx)...])
        guard let pid = Int32(pidStr), pid > 0 else { return false }
        return StudioQueuesReader.isProcessAlive(pid)
    }

    /// Returns snapshots for all non-local environments currently cached by a running T3 Code Desktop instance.
    public func readRemoteEnvironments(
        excluding localEnvironmentId: String,
        now: Date = Date(),
        recentCompletedLimit: Int = 6
    ) -> [RemoteEnvironmentSnapshot] {
        guard isDesktopAppRunningCheck() else {
            cache.withLock { $0.lastResult = nil }
            return []
        }
        guard FileManager.default.fileExists(atPath: levelDBDir.path) else {
            cache.withLock { $0.lastResult = nil }
            return []
        }

        let startOfToday = Calendar.current.startOfDay(for: now)
        if let fingerprint = Self.computeDirectoryFingerprint(in: levelDBDir) {
            if let cached = cache.withLock({ state -> [RemoteEnvironmentSnapshot]? in
                guard let last = state.lastResult,
                      last.fingerprint == fingerprint,
                      last.localEnvironmentId == localEnvironmentId,
                      last.recentCompletedLimit == recentCompletedLimit,
                      last.startOfToday == startOfToday else {
                    return nil
                }
                return last.remotes
            }) {
                return cached
            }

            let extracted = readLatestStoreEntries()
            let results = decodeExtractedStores(
                extracted,
                excluding: localEnvironmentId,
                now: now,
                startOfToday: startOfToday,
                recentCompletedLimit: recentCompletedLimit
            )
            cache.withLock { state in
                state.lastResult = CachedRemoteResult(
                    fingerprint: fingerprint,
                    localEnvironmentId: localEnvironmentId,
                    recentCompletedLimit: recentCompletedLimit,
                    startOfToday: startOfToday,
                    remotes: results
                )
            }
            return results
        }

        let extracted = readLatestStoreEntries()
        return decodeExtractedStores(
            extracted,
            excluding: localEnvironmentId,
            now: now,
            startOfToday: startOfToday,
            recentCompletedLimit: recentCompletedLimit
        )
    }

    private func decodeExtractedStores(
        _ extracted: ExtractedStores,
        excluding localEnvironmentId: String,
        now: Date,
        startOfToday: Date,
        recentCompletedLimit: Int
    ) -> [RemoteEnvironmentSnapshot] {
        guard !extracted.shells.isEmpty else { return [] }

        var results: [RemoteEnvironmentSnapshot] = []
        results.reserveCapacity(extracted.shells.count)

        for (envId, shellEntry) in extracted.shells {
            if !localEnvironmentId.isEmpty && envId == localEnvironmentId {
                continue
            }
            let shellBlob = extracted.shellBlobs[envId]
            let configEntry = extracted.serverConfigs[envId]
            let configBlob = extracted.serverConfigBlobs[envId]

            let envKey = DecodedEnvCacheKey(
                envId: envId,
                shellSeq: shellEntry.seq,
                shellBlobSeq: shellBlob?.seq ?? 0,
                configSeq: configEntry?.seq ?? 0,
                configBlobSeq: configBlob?.seq ?? 0,
                recentCompletedLimit: recentCompletedLimit,
                startOfToday: startOfToday
            )

            if let cachedEnv = cache.withLock({ $0.decodedEnvs[envId] }), cachedEnv.key == envKey {
                results.append(cachedEnv.snapshot)
                continue
            }

            let labelFromConfig: String? = {
                guard let configEntry,
                      let cfgJSON = decodeIDBValueToJSONData(configEntry.value, blobEntry: configBlob?.value, databaseId: extracted.databaseId) else {
                    return nil
                }
                return Self.parseServerConfigLabel(from: cfgJSON)
            }()

            guard let jsonData = decodeIDBValueToJSONData(shellEntry.value, blobEntry: shellBlob?.value, databaseId: extracted.databaseId),
                  let parsed = Self.parseShellSnapshot(
                      from: jsonData,
                      expectedEnvironmentId: envId,
                      environmentLabel: labelFromConfig,
                      now: now,
                      recentCompletedLimit: recentCompletedLimit
                  ) else {
                continue
            }
            let label = labelFromConfig
                ?? parsed.fallbackLabel
                ?? L10n.pick("Remote", pl: "Zdalne")
            let remoteSnap = RemoteEnvironmentSnapshot(
                environmentId: envId,
                label: label,
                snapshot: parsed.snapshot
            )
            cache.withLock { $0.decodedEnvs[envId] = CachedDecodedEnv(key: envKey, snapshot: remoteSnap) }
            results.append(remoteSnap)
        }

        results.sort { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        return results
    }

    /// Returns the newest active LevelDB WAL (`*.log`) URL inside `levelDBDir`, for `kqueue` watching.
    public func activeWALFileURL() -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: levelDBDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return files
            .filter { $0.pathExtension == "log" }
            .sorted { lhs, rhs in
                let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lm != rm { return lm > rm }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
            .first
    }

    // MARK: - LevelDB + IndexedDB Extraction

    private struct ExtractedStores {
        var databaseId: Int64
        var shells: [String: VersionedValue]
        var shellBlobs: [String: VersionedValue]
        var serverConfigs: [String: VersionedValue]
        var serverConfigBlobs: [String: VersionedValue]
    }

    private struct VersionedValue: Sendable {
        let seq: UInt64
        let value: Data
    }

    private struct FileFingerprint: Equatable, Sendable {
        let name: String
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private struct DecodedEnvCacheKey: Equatable, Sendable {
        let envId: String
        let shellSeq: UInt64
        let shellBlobSeq: UInt64
        let configSeq: UInt64
        let configBlobSeq: UInt64
        let recentCompletedLimit: Int
        let startOfToday: Date
    }

    private struct CachedDecodedEnv: Sendable {
        let key: DecodedEnvCacheKey
        let snapshot: RemoteEnvironmentSnapshot
    }

    private struct CachedRemoteResult: Sendable {
        let fingerprint: [FileFingerprint]
        let localEnvironmentId: String
        let recentCompletedLimit: Int
        let startOfToday: Date
        let remotes: [RemoteEnvironmentSnapshot]
    }

    private struct VersionedEntry: Sendable {
        var seq: UInt64
        var isPresent: Bool
        var value: Data
    }

    private struct CachedSSTable: Sendable {
        let inode: ino_t
        let size: off_t
        let storeNames: [Int64: [Int64: String]] // dbId -> (storeId -> name)
        let entries: [ParsedIDBEntry]
    }

    private struct ParsedIDBEntry: Sendable {
        let dbId: Int64
        let storeId: Int64
        let indexId: Int64
        let keyString: String
        let seq: UInt64
        let isPresent: Bool
        let value: Data
    }

    private struct SSTableCache: Sendable {
        var tables: [String: CachedSSTable] = [:]
        var knownDatabaseId: Int64 = 1
        var knownShellStoreId: Int64 = 2
        var knownServerConfigStoreId: Int64 = 4
        var decodedEnvs: [String: CachedDecodedEnv] = [:]
        var lastResult: CachedRemoteResult? = nil
    }

    private static func computeDirectoryFingerprint(in dir: URL) -> [FileFingerprint]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return nil
        }
        var items: [FileFingerprint] = []
        items.reserveCapacity(names.count)
        for name in names.sorted() {
            guard name == "CURRENT"
                || name.hasPrefix("MANIFEST-")
                || name.hasSuffix(".ldb")
                || name.hasSuffix(".sst")
                || name.hasSuffix(".log") else {
                continue
            }
            var st = stat()
            let path = dir.appendingPathComponent(name).path
            guard stat(path, &st) == 0 else { continue }
            items.append(FileFingerprint(
                name: name,
                inode: st.st_ino,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec
            ))
        }
        return items
    }

    private func readLatestStoreEntries() -> ExtractedStores {
        let fm = FileManager.default
        guard let dirContents = try? fm.contentsOfDirectory(at: levelDBDir, includingPropertiesForKeys: nil) else {
            return ExtractedStores(databaseId: 1, shells: [:], shellBlobs: [:], serverConfigs: [:], serverConfigBlobs: [:])
        }

        let liveInfo = Self.readLiveFileNumbersFromManifest(in: levelDBDir)
        var ldbFiles: [URL] = []
        var logFiles: [URL] = []

        for url in dirContents {
            let ext = url.pathExtension
            if ext == "ldb" || ext == "sst" {
                if let liveSet = liveInfo?.liveTableNumbers {
                    if let num = UInt64(url.deletingPathExtension().lastPathComponent), liveSet.contains(num) {
                        ldbFiles.append(url)
                    }
                } else {
                    ldbFiles.append(url)
                }
            } else if ext == "log" {
                if let minLog = liveInfo?.minLogNumber {
                    if let num = UInt64(url.deletingPathExtension().lastPathComponent), num >= minLog {
                        logFiles.append(url)
                    }
                } else {
                    logFiles.append(url)
                }
            }
        }

        ldbFiles.sort { $0.lastPathComponent < $1.lastPathComponent }
        logFiles.sort { $0.lastPathComponent < $1.lastPathComponent }

        // 1. Load/cache immutable SSTables (.ldb)
        let (dbId, shellStoreId, configStoreId, cachedEntries) = cache.withLock { state -> (Int64, Int64, Int64, [ParsedIDBEntry]) in
            var activeNames = Set<String>()
            var allStoreNames: [Int64: [Int64: String]] = [:]

            for url in ldbFiles {
                let name = url.lastPathComponent
                activeNames.insert(name)
                var st = stat()
                guard stat(url.path, &st) == 0 else { continue }
                if let existing = state.tables[name], existing.inode == st.st_ino, existing.size == st.st_size {
                    Self.mergeStoreNames(into: &allStoreNames, from: existing.storeNames)
                    continue
                }
                if let parsed = Self.parseSSTable(
                    at: url,
                    inode: st.st_ino,
                    size: st.st_size,
                    targetDbId: state.knownDatabaseId,
                    shellStoreId: state.knownShellStoreId,
                    configStoreId: state.knownServerConfigStoreId
                ) {
                    state.tables[name] = parsed
                    Self.mergeStoreNames(into: &allStoreNames, from: parsed.storeNames)
                }
            }

            // Evict compacted/deleted SSTables from cache
            for key in Array(state.tables.keys) where !activeNames.contains(key) {
                state.tables.removeValue(forKey: key)
            }

            // Update discovered dbId / storeIds if metadata revealed non-default IDs
            var discoveredChanged = false
            for (candidateDbId, stores) in allStoreNames {
                if let sid = stores.first(where: { $0.value == "shell" })?.key {
                    let cid = stores.first(where: { $0.value == "server-config" })?.key ?? state.knownServerConfigStoreId
                    if candidateDbId != state.knownDatabaseId || sid != state.knownShellStoreId || cid != state.knownServerConfigStoreId {
                        state.knownDatabaseId = candidateDbId
                        state.knownShellStoreId = sid
                        state.knownServerConfigStoreId = cid
                        discoveredChanged = true
                    }
                    break
                }
            }

            // If IDs differed from defaults, re-parse tables once with discovered IDs
            if discoveredChanged {
                for url in ldbFiles {
                    let name = url.lastPathComponent
                    var st = stat()
                    guard stat(url.path, &st) == 0 else { continue }
                    if let parsed = Self.parseSSTable(
                        at: url,
                        inode: st.st_ino,
                        size: st.st_size,
                        targetDbId: state.knownDatabaseId,
                        shellStoreId: state.knownShellStoreId,
                        configStoreId: state.knownServerConfigStoreId
                    ) {
                        state.tables[name] = parsed
                    }
                }
            }

            var combined: [ParsedIDBEntry] = []
            for name in activeNames {
                if let table = state.tables[name] {
                    combined.append(contentsOf: table.entries)
                }
            }
            return (state.knownDatabaseId, state.knownShellStoreId, state.knownServerConfigStoreId, combined)
        }

        var logOps: [ParsedIDBEntry] = []
        var walStoreNames: [Int64: [Int64: String]] = [:]
        var effectiveDbId = dbId
        var effectiveShellStoreId = shellStoreId
        var effectiveConfigStoreId = configStoreId

        // First scan WAL for any metadata (brand-new DBs that have not compacted to .ldb yet)
        var rawLogBatches: [Data] = []
        for logURL in logFiles {
            guard let logData = try? Data(contentsOf: logURL, options: .mappedIfSafe) else { continue }
            let batches = LevelDBLogReader.readRecords(from: logData)
            rawLogBatches.append(contentsOf: batches)
            for batch in batches {
                LevelDBLogReader.iterateWriteBatch(batch) { seq, isPresent, keyPtr, keyLen, valPtr, valLen in
                    guard isPresent, keyLen >= 7, keyPtr[0] == 0, keyPtr[2] == 0, keyPtr[3] == 0, keyPtr[4] == 0x32 else { return }
                    let keyData = Data(bytes: keyPtr, count: keyLen)
                    let valData = Data(bytes: valPtr, count: valLen)
                    if let meta = Self.parseObjectStoreNameMeta(userKey: keyData, value: valData) {
                        walStoreNames[meta.dbId, default: [:]][meta.storeId] = meta.name
                    }
                    _ = seq
                }
            }
        }

        for (candidateDbId, stores) in walStoreNames {
            if let sid = stores.first(where: { $0.value == "shell" })?.key {
                effectiveDbId = candidateDbId
                effectiveShellStoreId = sid
                if let cid = stores.first(where: { $0.value == "server-config" })?.key {
                    effectiveConfigStoreId = cid
                }
                cache.withLock { state in
                    state.knownDatabaseId = effectiveDbId
                    state.knownShellStoreId = effectiveShellStoreId
                    state.knownServerConfigStoreId = effectiveConfigStoreId
                }
                break
            }
        }

        // Extract only matching store keys from WAL (zero allocation for unrelated keys)
        for batch in rawLogBatches {
            LevelDBLogReader.iterateWriteBatch(batch) { seq, isPresent, keyPtr, keyLen, valPtr, valLen in
                guard keyLen >= 5 else { return }
                // Fast pre-filter for common 1-byte IDB prefix (0x00 <db> <store> <index>)
                if keyPtr[0] == 0x00 {
                    let kDb = Int64(keyPtr[1])
                    let kStore = Int64(keyPtr[2])
                    let kIdx = Int64(keyPtr[3])
                    guard kDb == effectiveDbId,
                          (kStore == effectiveShellStoreId || kStore == effectiveConfigStoreId),
                          (kIdx == 1 || kIdx == 3) else {
                        return
                    }
                }
                let keyData = Data(bytes: keyPtr, count: keyLen)
                let valData = isPresent ? Data(bytes: valPtr, count: valLen) : Data()
                if let parsed = Self.parseIDBDataKey(
                    keyData,
                    seq: seq,
                    isPresent: isPresent,
                    value: valData,
                    targetDbId: effectiveDbId,
                    shellStoreId: effectiveShellStoreId,
                    configStoreId: effectiveConfigStoreId
                ) {
                    logOps.append(parsed)
                }
            }
        }

        // 2. Merge SSTable entries + active WAL (.log) entries by highest LevelDB sequence number
        var shellMap: [String: VersionedEntry] = [:]
        var shellBlobMap: [String: VersionedEntry] = [:]
        var configMap: [String: VersionedEntry] = [:]
        var configBlobMap: [String: VersionedEntry] = [:]

        func record(_ entry: ParsedIDBEntry) {
            guard entry.dbId == effectiveDbId else { return }
            let next = VersionedEntry(seq: entry.seq, isPresent: entry.isPresent, value: entry.value)
            if entry.storeId == effectiveShellStoreId {
                if entry.indexId == 1 {
                    if let cur = shellMap[entry.keyString], cur.seq > entry.seq { return }
                    shellMap[entry.keyString] = next
                } else if entry.indexId == 3 {
                    if let cur = shellBlobMap[entry.keyString], cur.seq > entry.seq { return }
                    shellBlobMap[entry.keyString] = next
                }
            } else if entry.storeId == effectiveConfigStoreId {
                if entry.indexId == 1 {
                    if let cur = configMap[entry.keyString], cur.seq > entry.seq { return }
                    configMap[entry.keyString] = next
                } else if entry.indexId == 3 {
                    if let cur = configBlobMap[entry.keyString], cur.seq > entry.seq { return }
                    configBlobMap[entry.keyString] = next
                }
            }
        }

        for e in cachedEntries {
            record(e)
        }
        for e in logOps {
            record(e)
        }

        return ExtractedStores(
            databaseId: effectiveDbId,
            shells: shellMap.compactMapValues { $0.isPresent ? VersionedValue(seq: $0.seq, value: $0.value) : nil },
            shellBlobs: shellBlobMap.compactMapValues { $0.isPresent ? VersionedValue(seq: $0.seq, value: $0.value) : nil },
            serverConfigs: configMap.compactMapValues { $0.isPresent ? VersionedValue(seq: $0.seq, value: $0.value) : nil },
            serverConfigBlobs: configBlobMap.compactMapValues { $0.isPresent ? VersionedValue(seq: $0.seq, value: $0.value) : nil }
        )
    }

    private static func mergeStoreNames(into dest: inout [Int64: [Int64: String]], from src: [Int64: [Int64: String]]) {
        for (dbId, stores) in src {
            for (storeId, name) in stores {
                dest[dbId, default: [:]][storeId] = name
            }
        }
    }

    private struct ManifestLiveFiles {
        var liveTableNumbers: Set<UInt64>
        var minLogNumber: UInt64
    }

    private static func readLiveFileNumbersFromManifest(in dir: URL) -> ManifestLiveFiles? {
        let currentURL = dir.appendingPathComponent("CURRENT")
        guard let currentText = try? String(contentsOf: currentURL, encoding: .utf8) else { return nil }
        let manifestName = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !manifestName.isEmpty,
              let data = try? Data(contentsOf: dir.appendingPathComponent(manifestName), options: .mappedIfSafe) else {
            return nil
        }

        var liveTables = Set<UInt64>()
        var logNumber: UInt64 = 0
        var prevLogNumber: UInt64 = 0
        var parsedAny = false

        for record in LevelDBLogReader.readRecords(from: data) {
            record.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                let count = raw.count
                var i = 0
                while i < count {
                    guard let tag = readVarint(base, count: count, offset: &i) else { break }
                    parsedAny = true
                    switch tag {
                    case 1: // Comparator (length-prefixed slice)
                        guard let len = readVarint(base, count: count, offset: &i), i + Int(len) <= count else { return }
                        i += Int(len)
                    case 2: // LogNumber
                        guard let v = readVarint(base, count: count, offset: &i) else { return }
                        logNumber = v
                    case 3, 4: // NextFileNumber, LastSequence
                        guard readVarint(base, count: count, offset: &i) != nil else { return }
                    case 5: // CompactPointer (level, slice)
                        guard readVarint(base, count: count, offset: &i) != nil,
                              let len = readVarint(base, count: count, offset: &i), i + Int(len) <= count else { return }
                        i += Int(len)
                    case 6: // DeletedFile (level, fileNumber)
                        guard readVarint(base, count: count, offset: &i) != nil,
                              let fnum = readVarint(base, count: count, offset: &i) else { return }
                        liveTables.remove(fnum)
                    case 7: // NewFile (level, fileNumber, fileSize, smallest, largest)
                        guard readVarint(base, count: count, offset: &i) != nil,
                              let fnum = readVarint(base, count: count, offset: &i),
                              readVarint(base, count: count, offset: &i) != nil,
                              let sLen = readVarint(base, count: count, offset: &i), i + Int(sLen) <= count else { return }
                        i += Int(sLen)
                        guard let lLen = readVarint(base, count: count, offset: &i), i + Int(lLen) <= count else { return }
                        i += Int(lLen)
                        liveTables.insert(fnum)
                    case 9: // PrevLogNumber
                        guard let v = readVarint(base, count: count, offset: &i) else { return }
                        prevLogNumber = v
                    default:
                        return
                    }
                }
            }
        }

        guard parsedAny, !liveTables.isEmpty || logNumber > 0 else { return nil }
        let minLog = prevLogNumber > 0 ? min(logNumber, prevLogNumber) : logNumber
        return ManifestLiveFiles(liveTableNumbers: liveTables, minLogNumber: minLog)
    }

    private static func parseSSTable(
        at url: URL,
        inode: ino_t,
        size: off_t,
        targetDbId: Int64,
        shellStoreId: Int64,
        configStoreId: Int64
    ) -> CachedSSTable? {
        guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe), raw.count >= 48 else {
            return nil
        }

        // LevelDB SSTable footer: 48 bytes, last 8 bytes = magic 0xdb4775248b80fb57
        let magic: UInt64 = raw.withUnsafeBytes { buf in
            let p = buf.baseAddress!.advanced(by: raw.count - 8)
            var val: UInt64 = 0
            memcpy(&val, p, 8)
            return UInt64(littleEndian: val)
        }
        guard magic == 0xdb4775248b80fb57 else { return nil }

        let footerStart = raw.count - 48
        var idxOff: UInt64 = 0
        var idxSize: UInt64 = 0
        let footerOK: Bool = raw.withUnsafeBytes { buf in
            let base = buf.bindMemory(to: UInt8.self).baseAddress!
            var off = footerStart
            guard readVarint(base, count: raw.count - 8, offset: &off) != nil,
                  readVarint(base, count: raw.count - 8, offset: &off) != nil,
                  let io = readVarint(base, count: raw.count - 8, offset: &off),
                  let isz = readVarint(base, count: raw.count - 8, offset: &off) else {
                return false
            }
            idxOff = io
            idxSize = isz
            return true
        }
        guard footerOK,
              let indexBlock = readSSTableBlock(raw: raw, offset: Int(idxOff), size: Int(idxSize)) else {
            return nil
        }

        // Key ranges of interest (sorted lexicographically in LevelDB):
        // 1. Metadata: 0x00 <db> 0x00 0x00 0x32 (any dbId 1..8) -> [0x00, 0x01, 0x00, 0x00] ..< [0x00, 0x09, 0x00, 0x00] (only when dbId fits 1 byte)
        // 2. Shell store: prefix [0x00, targetDbId, shellStoreId]
        // 3. Server-config store: prefix [0x00, targetDbId, configStoreId]
        let ranges: [(lower: [UInt8], upper: [UInt8])] = {
            var r: [(lower: [UInt8], upper: [UInt8])] = []
            if targetDbId >= 1 && targetDbId <= 255 {
                let db = UInt8(targetDbId)
                // ObjectStore metadata for small database IDs (1..8) so non-default dbId is always discovered
                for metaDb: UInt8 in 1...8 {
                    r.append(([0x00, metaDb, 0x00, 0x00, 0x32], [0x00, metaDb, 0x00, 0x00, 0x33]))
                }
                if db > 8 {
                    r.append(([0x00, db, 0x00, 0x00, 0x32], [0x00, db, 0x00, 0x00, 0x33]))
                }
                if shellStoreId >= 1 && shellStoreId < 255 {
                    let s = UInt8(shellStoreId)
                    r.append(([0x00, db, s, 0x01], [0x00, db, s, 0x04]))
                }
                if configStoreId >= 1 && configStoreId < 255 {
                    let c = UInt8(configStoreId)
                    r.append(([0x00, db, c, 0x01], [0x00, db, c, 0x04]))
                }
            }
            return r
        }()

        var storeNames: [Int64: [Int64: String]] = [:]
        var entries: [ParsedIDBEntry] = []
        var prevSepUserKey: [UInt8] = []

        iterateSSTableBlock(indexBlock) { sepInternalKey, handleBytes in
            let currSepUserKey: [UInt8] = sepInternalKey.count >= 8
                ? Array(sepInternalKey.dropLast(8))
                : Array(sepInternalKey)
            defer { prevSepUserKey = currSepUserKey }

            if !ranges.isEmpty {
                let overlaps = ranges.contains { range in
                    // Block has keys in [prevSepUserKey, currSepUserKey] (for user key order).
                    // Skip if currSepUserKey < range.lower or (!prevSepUserKey.isEmpty && prevSepUserKey >= range.upper).
                    let notBefore = !lexLess(currSepUserKey, range.lower)
                    let notAfter = prevSepUserKey.isEmpty || lexLess(prevSepUserKey, range.upper)
                    return notBefore && notAfter
                }
                if !overlaps { return }
            }

            var boff: UInt64 = 0
            var bsize: UInt64 = 0
            let ok: Bool = handleBytes.withUnsafeBytes { buf in
                guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return false }
                var j = 0
                guard let o = readVarint(base, count: buf.count, offset: &j),
                      let s = readVarint(base, count: buf.count, offset: &j) else {
                    return false
                }
                boff = o
                bsize = s
                return true
            }
            guard ok, let dataBlock = readSSTableBlock(raw: raw, offset: Int(boff), size: Int(bsize)) else {
                return
            }

            iterateSSTableBlock(dataBlock) { internalKey, value in
                guard internalKey.count >= 8 else { return }
                let userKey = internalKey.subdata(in: 0..<(internalKey.count - 8))
                var trailer: UInt64 = 0
                internalKey.withUnsafeBytes { buf in
                    _ = memcpy(&trailer, buf.baseAddress!.advanced(by: internalKey.count - 8), 8)
                }
                trailer = UInt64(littleEndian: trailer)
                let vtype = UInt8(trailer & 0xFF)
                let seq = trailer >> 8
                let isPresent = (vtype == 1)

                if isPresent, let meta = parseObjectStoreNameMeta(userKey: userKey, value: value) {
                    storeNames[meta.dbId, default: [:]][meta.storeId] = meta.name
                    return
                }

                if let parsed = parseIDBDataKey(
                    userKey,
                    seq: seq,
                    isPresent: isPresent,
                    value: value,
                    targetDbId: targetDbId,
                    shellStoreId: shellStoreId,
                    configStoreId: configStoreId
                ) {
                    entries.append(parsed)
                }
            }
        }

        return CachedSSTable(inode: inode, size: size, storeNames: storeNames, entries: entries)
    }

    private static func readSSTableBlock(raw: Data, offset: Int, size: Int) -> Data? {
        guard offset >= 0, size >= 0, offset + size + 1 <= raw.count else { return nil }
        let blockType = raw[offset + size]
        let slice = raw.subdata(in: offset..<(offset + size))
        switch blockType {
        case 0:
            return slice
        case 1:
            return SnappyDecoder.decompress(slice)
        default:
            return nil
        }
    }

    private static func iterateSSTableBlock(_ block: Data, _ body: (Data, Data) -> Void) {
        guard block.count >= 4 else { return }
        var numRestartsLE: UInt32 = 0
        block.withUnsafeBytes { buf in
            _ = memcpy(&numRestartsLE, buf.baseAddress!.advanced(by: block.count - 4), 4)
        }
        let numRestarts = Int(UInt32(littleEndian: numRestartsLE))
        let restartsBytes = 4 + numRestarts * 4
        guard restartsBytes <= block.count else { return }
        let limit = block.count - restartsBytes

        block.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return }
            var i = 0
            var prevKey = Data()
            while i < limit {
                guard let shared = readVarint(base, count: limit, offset: &i),
                      let nonShared = readVarint(base, count: limit, offset: &i),
                      let valLen = readVarint(base, count: limit, offset: &i) else {
                    break
                }
                let sh = Int(shared)
                let ns = Int(nonShared)
                let vl = Int(valLen)
                guard sh <= prevKey.count, i + ns + vl <= limit else { break }

                var key = Data(capacity: sh + ns)
                if sh > 0 {
                    key.append(prevKey.subdata(in: 0..<sh))
                }
                if ns > 0 {
                    key.append(base.advanced(by: i), count: ns)
                }
                i += ns
                let val = Data(bytes: base.advanced(by: i), count: vl)
                i += vl
                prevKey = key
                body(key, val)
            }
        }
    }

    /// Parses Chromium IDB `ObjectStoreMetaDataKey` where `metaDataType == 0` (object store name).
    private static func parseObjectStoreNameMeta(userKey: Data, value: Data) -> (dbId: Int64, storeId: Int64, name: String)? {
        guard let prefix = decodeIDBKeyPrefix(userKey),
              prefix.dbId > 0, prefix.storeId == 0, prefix.indexId == 0,
              prefix.nextOffset + 2 <= userKey.count,
              userKey[prefix.nextOffset] == 0x32 else {
            return nil
        }
        var off = prefix.nextOffset + 1
        let storeIdVal: UInt64? = userKey.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return readVarint(base, count: userKey.count, offset: &off)
        }
        guard let sid = storeIdVal, off < userKey.count, userKey[off] == 0x00 else {
            return nil
        }
        guard let name = decodeUTF16BE(value), !name.isEmpty else { return nil }
        return (prefix.dbId, Int64(sid), name)
    }

    private static func parseIDBDataKey(
        _ userKey: Data,
        seq: UInt64,
        isPresent: Bool,
        value: Data,
        targetDbId: Int64,
        shellStoreId: Int64,
        configStoreId: Int64
    ) -> ParsedIDBEntry? {
        guard let prefix = decodeIDBKeyPrefix(userKey),
              prefix.dbId == targetDbId,
              (prefix.storeId == shellStoreId || prefix.storeId == configStoreId),
              (prefix.indexId == 1 || prefix.indexId == 3) else {
            return nil
        }
        guard let keyString = decodeIDBStringKey(userKey, startingAt: prefix.nextOffset), !keyString.isEmpty else {
            return nil
        }
        return ParsedIDBEntry(
            dbId: prefix.dbId,
            storeId: prefix.storeId,
            indexId: prefix.indexId,
            keyString: keyString,
            seq: seq,
            isPresent: isPresent,
            value: value
        )
    }

    private static func decodeIDBKeyPrefix(_ key: Data) -> (dbId: Int64, storeId: Int64, indexId: Int64, nextOffset: Int)? {
        guard !key.isEmpty else { return nil }
        let b0 = key[0]
        let dbBytes = Int((b0 >> 5) & 0x07) + 1
        let storeBytes = Int((b0 >> 2) & 0x07) + 1
        let indexBytes = Int(b0 & 0x03) + 1
        let total = 1 + dbBytes + storeBytes + indexBytes
        guard total <= key.count else { return nil }

        func readLEInt(offset: Int, count: Int) -> Int64 {
            var acc: UInt64 = 0
            for idx in 0..<count {
                acc |= UInt64(key[offset + idx]) << UInt64(idx * 8)
            }
            return Int64(bitPattern: acc)
        }

        let dbId = readLEInt(offset: 1, count: dbBytes)
        let storeId = readLEInt(offset: 1 + dbBytes, count: storeBytes)
        let indexId = readLEInt(offset: 1 + dbBytes + storeBytes, count: indexBytes)
        return (dbId, storeId, indexId, total)
    }

    /// Decodes a Chromium IDB String key (`0x01 <charCount varint> <UTF-16BE bytes>`).
    private static func decodeIDBStringKey(_ key: Data, startingAt offset: Int) -> String? {
        guard offset < key.count, key[offset] == 0x01 else { return nil }
        var i = offset + 1
        let charCount: UInt64? = key.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return readVarint(base, count: key.count, offset: &i)
        }
        guard let chars = charCount, chars <= 512 else { return nil }
        let byteLen = Int(chars) * 2
        guard i + byteLen <= key.count else { return nil }
        return decodeUTF16BE(key.subdata(in: i..<(i + byteLen)))
    }

    private static func decodeUTF16BE(_ data: Data) -> String? {
        guard data.count % 2 == 0 else { return nil }
        return String(data: data, encoding: .utf16BigEndian)
    }

    // MARK: - Blink/V8 Value Decoding (inline Snappy, external wrapped blob, or raw)

    private func decodeIDBValueToJSONData(_ rawRecord: Data, blobEntry: Data?, databaseId: Int64) -> Data? {
        // ObjectStoreDataValue begins with a varint version number
        var off = 0
        let verOK: Bool = rawRecord.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return false }
            return Self.readVarint(base, count: rawRecord.count, offset: &off) != nil
        }
        guard verOK, off < rawRecord.count else { return nil }
        let payload = rawRecord.subdata(in: off..<rawRecord.count)
        return decodeBlinkEnvelopeToJSONData(payload, blobEntry: blobEntry, databaseId: databaseId)
    }

    private func decodeBlinkEnvelopeToJSONData(_ payload: Data, blobEntry: Data?, databaseId: Int64) -> Data? {
        var blinkData = payload

        // Blink IDB wrapper tag: 0xFF 0x11 <mode>
        if blinkData.count >= 3 && blinkData[0] == 0xFF && blinkData[1] == 0x11 {
            let mode = blinkData[2]
            switch mode {
            case 0x01:
                // External wrapped blob: resolve blobNumber from `BlobEntryKey` (indexId == 3)
                guard let blobEntry,
                      let blobNum = Self.extractExternalBlobNumber(from: blobEntry),
                      let externalBytes = readExternalBlobFile(databaseId: databaseId, blobNumber: blobNum) else {
                    return nil
                }
                return decodeBlinkEnvelopeToJSONData(externalBytes, blobEntry: nil, databaseId: databaseId)
            case 0x02:
                // Snappy-compressed Blink serialized script value
                guard let decompressed = SnappyDecoder.decompress(blinkData.subdata(in: 3..<blinkData.count)) else {
                    return nil
                }
                blinkData = decompressed
            default:
                break
            }
        }

        return Self.extractV8JSONStringData(from: blinkData)
    }

    private func readExternalBlobFile(databaseId: Int64, blobNumber: UInt64) -> Data? {
        let dirHex = String(format: "%02llx", (blobNumber >> 8) & 0xFF)
        let fileHex = String(format: "%llx", blobNumber)
        let url = blobDir
            .appendingPathComponent("\(databaseId)")
            .appendingPathComponent(dirHex)
            .appendingPathComponent(fileHex)
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Parses Chromium `BlobEntryKey` value: `[type=0x00, blobNumber varint, ...]`.
    private static func extractExternalBlobNumber(from blobEntry: Data) -> UInt64? {
        guard blobEntry.count >= 2, blobEntry[0] == 0x00 else { return nil }
        var off = 1
        return blobEntry.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return readVarint(base, count: blobEntry.count, offset: &off)
        }
    }

    /// Extracts a JSON string stored by V8 ValueSerializer (`0x22` OneByteString or `0x63` TwoByteString).
    public static func extractV8JSONStringData(from data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        // Direct UTF-8 JSON (e.g. in unit tests or uncompressed fallback)
        if data[0] == 0x7B {
            return data
        }

        return data.withUnsafeBytes { buf -> Data? in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let n = buf.count
            var i = 0

            // Skip optional Blink wire version envelope: 0xFF <ver> [0xFE <12 trailer header bytes>]
            if i + 2 <= n && base[i] == 0xFF {
                i += 2
                if i < n && base[i] == 0xFE {
                    i += 13 // 0xFE + 12 bytes of trailer metadata (offset u64 + size u32)
                }
            }

            // Skip optional V8 version header: 0xFF <v8_ver>
            if i + 2 <= n && base[i] == 0xFF {
                i += 2
            }

            // Skip V8 alignment padding bytes (0x00)
            while i < n && base[i] == 0x00 {
                i += 1
            }

            if i < n {
                let tag = base[i]
                if tag == 0x22 { // V8 kOneByteString
                    i += 1
                    if let byteLen = readVarint(base, count: n, offset: &i), i + Int(byteLen) <= n {
                        return Data(bytes: base.advanced(by: i), count: Int(byteLen))
                    }
                } else if tag == 0x63 { // V8 kTwoByteString (UTF-16LE)
                    i += 1
                    if let byteLen = readVarint(base, count: n, offset: &i), i + Int(byteLen) <= n {
                        let slice = Data(bytes: base.advanced(by: i), count: Int(byteLen))
                        if let str = String(data: slice, encoding: .utf16LittleEndian) {
                            return Data(str.utf8)
                        }
                    }
                }
            }

            // Defensive fallback: scan for UTF-16LE `{"` or UTF-8 `{"` inside small header shifts
            let headerLimit = min(n, 64)
            for pos in 0..<headerLimit {
                if pos + 4 <= n && base[pos] == 0x7B && base[pos + 1] == 0x00 && base[pos + 2] == 0x22 && base[pos + 3] == 0x00 {
                    let rem = (n - pos) & ~1
                    let slice = Data(bytes: base.advanced(by: pos), count: rem)
                    if let str = String(data: slice, encoding: .utf16LittleEndian) {
                        return Data(str.utf8)
                    }
                } else if pos + 2 <= n && base[pos] == 0x7B && base[pos + 1] == 0x22 {
                    return Data(bytes: base.advanced(by: pos), count: n - pos)
                }
            }
            return nil
        }
    }

    // MARK: - JSON Shell & ServerConfig Decoding

    public static func parseServerConfigLabel(from jsonData: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let config = obj["config"] as? [String: Any],
              let env = config["environment"] as? [String: Any],
              let label = (env["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty else {
            return nil
        }
        return label
    }

    public static func parseShellSnapshot(
        from jsonData: Data,
        expectedEnvironmentId: String? = nil,
        environmentLabel: String? = nil,
        now: Date = Date(),
        recentCompletedLimit: Int = 6
    ) -> (snapshot: DashboardSnapshot, fallbackLabel: String?)? {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let envId = (root["environmentId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !envId.isEmpty else {
            return nil
        }
        if let expected = expectedEnvironmentId, expected != envId {
            return nil
        }
        guard let snapObj = root["snapshot"] as? [String: Any],
              let rawThreads = snapObj["threads"] as? [[String: Any]] else {
            return nil
        }

        var projects: [String: String] = [:]
        var projectMonograms: [String: ProjectMonogram] = [:]
        var firstProjectTitle: String? = nil
        var matchingLabelMonogram: ProjectMonogram? = nil
        let normalizedEnvLabel = environmentLabel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let rawProjects = snapObj["projects"] as? [[String: Any]] {
            for p in rawProjects {
                if let deleted = p["deletedAt"] as? String, !deleted.isEmpty { continue }
                guard let pid = p["id"] as? String else { continue }
                let title = ((p["title"] as? String) ?? (p["name"] as? String) ?? "Project")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let finalProjTitle = title.isEmpty ? "Project" : title
                projects[pid] = finalProjTitle
                if firstProjectTitle == nil && !title.isEmpty && title.lowercased() != "no project" {
                    firstProjectTitle = title
                }
                if let icon = ProjectMonogram.parse(from: p["projectIcon"] as? [String: Any]) {
                    projectMonograms[pid] = icon
                    if let normalizedEnvLabel, !normalizedEnvLabel.isEmpty {
                        let lowerTitle = finalProjTitle.lowercased()
                        if lowerTitle == normalizedEnvLabel || normalizedEnvLabel.hasPrefix(lowerTitle) || lowerTitle.hasPrefix(normalizedEnvLabel) {
                            matchingLabelMonogram = icon
                        }
                    }
                }
            }
        }
        let fallbackEnvMonogram = matchingLabelMonogram ?? (projectMonograms.count == 1 ? projectMonograms.values.first : nil)

        var active: [T3ThreadSummary] = []
        var completedRecent: [T3ThreadSummary] = []
        var seenCompletedTitles = Set<String>()
        var completedTodayIds = Set<String>()
        let startOfToday = Calendar.current.startOfDay(for: now)

        // Pass 1: collect pending approval/user-only input requests from active subagent child threads
        var subagentRequestsByParent: [String: String] = [:]
        for t in rawThreads {
            if let deleted = t["deletedAt"] as? String, !deleted.isEmpty { continue }
            if let archived = t["archivedAt"] as? String, !archived.isEmpty { continue }
            guard let lineage = t["lineage"] as? [String: Any],
                  let parent = lineage["parentThreadId"] as? String, !parent.isEmpty else {
                continue
            }
            let rel = lineage["relationshipToParent"] as? String
            guard rel == nil || rel == "subagent" else { continue }
            guard let actStatus = t["activityRunStatus"] as? String, !actStatus.isEmpty else { continue }
            guard let req = t["pendingRuntimeRequest"] as? [String: Any],
                  let kind = req["kind"] as? String, !kind.isEmpty, kind != "auth_refresh" else {
                continue
            }
            if kind == "user_input", (req["userOnly"] as? Bool) != true {
                continue
            }
            if subagentRequestsByParent[parent] == nil || (subagentRequestsByParent[parent] == "user_input" && kind != "user_input") {
                subagentRequestsByParent[parent] = kind
            }
        }

        // Sort newest updatedAt first to mirror T3DatabaseReader order and dedup semantics
        let sortedThreads = rawThreads.sorted { lhs, rhs in
            let l = (lhs["updatedAt"] as? String) ?? ""
            let r = (rhs["updatedAt"] as? String) ?? ""
            return l > r
        }

        for t in sortedThreads {
            if let deleted = t["deletedAt"] as? String, !deleted.isEmpty { continue }
            if let archived = t["archivedAt"] as? String, !archived.isEmpty { continue }
            guard let threadId = t["id"] as? String, !threadId.isEmpty else { continue }

            // Skip subagent threads just like T3 Code sidebar and T3DatabaseReader
            if let lineage = t["lineage"] as? [String: Any],
               let parent = lineage["parentThreadId"] as? String, !parent.isEmpty {
                continue
            }

            if let snoozedIso = t["snoozedUntil"] as? String,
               let snoozedDate = T3DatabaseReader.parseISODate(snoozedIso),
               snoozedDate > now {
                continue
            }

            let projectId = (t["projectId"] as? String) ?? ""
            let rawTitle = (t["title"] as? String) ?? L10n.pick("Thread", pl: "Wątek")
            let updatedIso = t["updatedAt"] as? String
            let settledOverride = t["settledOverride"] as? String
            let settledAtIso = t["settledAt"] as? String
            let isSettled = (settledOverride == "settled") || (settledAtIso != nil && !(settledAtIso?.isEmpty ?? true))
            let stopRequested = (t["latestRunStopRequested"] as? Bool) ?? false

            let openReqKind: String? = {
                if let req = t["pendingRuntimeRequest"] as? [String: Any],
                   let kind = req["kind"] as? String, !kind.isEmpty, kind != "auth_refresh" {
                    return kind
                }
                return subagentRequestsByParent[threadId]
            }()

            let latestRunBackgroundWake = (t["latestRunBackgroundWake"] as? Bool) ?? false
            let blockedOnThreadWait = (t["blockedOnThreadWait"] as? Bool) ?? false

            let activityStatus = t["activityRunStatus"] as? String
            let threadStatus = t["status"] as? String
            let effectiveRunStatus: String? = {
                if let act = activityStatus, !act.isEmpty { return act }
                if let st = threadStatus, !st.isEmpty, st != "idle" { return st }
                return nil
            }()

            let isRunActivelyExecuting = effectiveRunStatus == "preparing" || effectiveRunStatus == "starting" || effectiveRunStatus == "running" || effectiveRunStatus == "queued"
            let bgTasks: [T3DatabaseReader.BackgroundTaskInfo] = isRunActivelyExecuting
                ? []
                : T3DatabaseReader.mergeBackgroundTasks(
                    providerTasks: T3DatabaseReader.extractBackgroundTasks(
                        from: t["pendingBackgroundTasks"],
                        latestRunBackgroundWake: latestRunBackgroundWake
                    ),
                    turnItemTasks: [],
                    pullRequestWatchTasks: T3DatabaseReader.extractPullRequestWatchTasks(from: t["pullRequests"])
                )
            let actionBgTasks = bgTasks.filter(\.needsUserAction)
            let holdingBgTasks = bgTasks.filter(\.holdsCompletion)
            let isUsageLimited = (t["lastErrorClass"] as? String) == "usage_limit"

            guard let badge = T3DatabaseReader.resolveBadge(
                runStatus: effectiveRunStatus,
                openRequestKind: openReqKind,
                hasAwaitedBackgroundTasks: !holdingBgTasks.isEmpty,
                isSettled: isSettled,
                stopRequested: stopRequested,
                blockedOnThreadWait: blockedOnThreadWait,
                hasUserActionBackgroundTasks: !actionBgTasks.isEmpty,
                isUsageLimited: isUsageLimited
            ) else {
                continue
            }

            let updatedAt = T3DatabaseReader.parseISODate(updatedIso) ?? now
            let runCompletedAt = T3DatabaseReader.parseISODate(t["latestRunCompletedAt"] as? String)

            if badge == .done {
                let doneDate = runCompletedAt ?? updatedAt
                if doneDate >= startOfToday {
                    completedTodayIds.insert(threadId)
                }
                if isSettled && completedRecent.count >= recentCompletedLimit && doneDate < startOfToday {
                    continue
                }
            }

            let modelSlug = ((t["modelSelection"] as? [String: Any])?["model"] as? String) ?? ""
            let modelLabel = T3DatabaseReader.humanizeModel(modelSlug)
            let projectTitle = projects[projectId] ?? L10n.pick("Project", pl: "Projekt")
            let projectMonogram = projectMonograms[projectId] ?? fallbackEnvMonogram

            let runStartedIso = (t["activityRunStartedAt"] as? String)
                ?? (t["latestRunStartedAt"] as? String)
                ?? (t["latestRunRequestedAt"] as? String)
            let runStartedAt = T3DatabaseReader.parseISODate(runStartedIso)

            let hasActiveGoal: Bool = {
                guard let goal = t["goal"] as? [String: Any] else { return false }
                return (goal["status"] as? String) == "active"
            }()

            var detail: String? = nil
            if let firstAction = actionBgTasks.first {
                detail = firstAction.description
            } else if let firstBg = holdingBgTasks.first ?? bgTasks.first {
                detail = firstBg.description
            } else if badge == .approval {
                detail = L10n.pick("Waiting for approval in T3 Code", pl: "Czeka na zatwierdzenie akcji w T3 Code")
            } else if badge == .action {
                detail = L10n.pick("Needs your action in T3 Code", pl: "Wymaga Twojej akcji w T3 Code")
            } else if badge == .input {
                detail = L10n.pick("Waiting for your reply in T3 Code", pl: "Czeka na Twoją odpowiedź w T3 Code")
            } else if badge == .limited {
                if let err = (t["lastError"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
                    let firstLine = err.components(separatedBy: .newlines).first ?? err
                    detail = String(firstLine.prefix(56))
                } else {
                    detail = L10n.pick("Usage limit reached", pl: "Osiągnięto limit użycia")
                }
            } else if badge == .failed {
                if let err = (t["lastError"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
                    let firstLine = err.components(separatedBy: .newlines).first ?? err
                    detail = String(firstLine.prefix(56))
                } else {
                    detail = L10n.pick("Last run failed", pl: "Ostatni bieg zakończył się błędem")
                }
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

        active.sort { lhs, rhs in
            if lhs.badge.sortRank != rhs.badge.sortRank {
                return lhs.badge.sortRank < rhs.badge.sortRank
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        let snapshot = DashboardSnapshot(
            capturedAt: now,
            environmentId: envId,
            activeThreads: active,
            recentCompletedThreads: completedRecent,
            completedTodayCount: completedTodayIds.count
        )
        return (snapshot, firstProjectTitle)
    }

    // MARK: - Low-level helpers

    @inline(__always)
    static func readVarint(_ base: UnsafePointer<UInt8>, count: Int, offset: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < count && shift < 64 {
            let b = base[offset]
            offset += 1
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }

    @inline(__always)
    private static func lexLess(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        let n = min(lhs.count, rhs.count)
        for i in 0..<n {
            if lhs[i] != rhs[i] {
                return lhs[i] < rhs[i]
            }
        }
        return lhs.count < rhs.count
    }
}

// MARK: - LevelDB WAL Log & WriteBatch Parser

enum LevelDBLogReader {
    struct WriteOp {
        let seq: UInt64
        let isPresent: Bool
        let key: Data
        let value: Data
    }

    static func readRecords(from data: Data) -> [Data] {
        let blockSize = 32_768
        var records: [Data] = []
        var current = Data()
        var inFragment = false

        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let total = raw.count
            var blockStart = 0
            while blockStart < total {
                let blockEnd = min(blockStart + blockSize, total)
                var off = blockStart
                while off + 7 <= blockEnd {
                    let length = Int(base[off + 4]) | (Int(base[off + 5]) << 8)
                    let rtype = base[off + 6]
                    off += 7
                    if rtype == 0 || off + length > blockEnd {
                        break
                    }
                    let chunkPtr = base.advanced(by: off)
                    off += length
                    switch rtype {
                    case 1: // FULL
                        records.append(Data(bytes: chunkPtr, count: length))
                        current.removeAll(keepingCapacity: true)
                        inFragment = false
                    case 2: // FIRST
                        current.removeAll(keepingCapacity: true)
                        current.append(chunkPtr, count: length)
                        inFragment = true
                    case 3: // MIDDLE
                        if inFragment {
                            current.append(chunkPtr, count: length)
                        }
                    case 4: // LAST
                        if inFragment {
                            current.append(chunkPtr, count: length)
                            records.append(current)
                            current.removeAll(keepingCapacity: true)
                            inFragment = false
                        }
                    default:
                        inFragment = false
                    }
                }
                blockStart += blockSize
            }
        }
        return records
    }

    static func iterateWriteBatch(
        _ record: Data,
        _ body: (UInt64, Bool, UnsafePointer<UInt8>, Int, UnsafePointer<UInt8>, Int) -> Void
    ) {
        guard record.count >= 12 else { return }

        record.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let n = raw.count
            var seqLE: UInt64 = 0
            var countLE: UInt32 = 0
            memcpy(&seqLE, base, 8)
            memcpy(&countLE, base.advanced(by: 8), 4)
            let baseSeq = UInt64(littleEndian: seqLE)
            let opCount = Int(UInt32(littleEndian: countLE))
            guard opCount > 0, opCount <= 100_000 else { return }

            var i = 12
            for k in 0..<opCount {
                guard i < n else { break }
                let tag = base[i]
                i += 1
                guard let klen = T3DesktopCacheReader.readVarint(base, count: n, offset: &i) else { break }
                let kl = Int(klen)
                guard i + kl <= n else { break }
                let keyPtr = base.advanced(by: i)
                i += kl

                if tag == 1 {
                    guard let vlen = T3DesktopCacheReader.readVarint(base, count: n, offset: &i) else { break }
                    let vl = Int(vlen)
                    guard i + vl <= n else { break }
                    let valPtr = base.advanced(by: i)
                    i += vl
                    body(baseSeq &+ UInt64(k), true, keyPtr, kl, valPtr, vl)
                } else if tag == 0 {
                    body(baseSeq &+ UInt64(k), false, keyPtr, kl, keyPtr, 0)
                } else {
                    break
                }
            }
        }
    }
}

// MARK: - Pure-Swift Bounds-Checked Snappy Decompressor

public enum SnappyDecoder {
    private static let maxUncompressedBytes = 32 * 1024 * 1024

    public static func decompress(_ input: Data) -> Data? {
        input.withUnsafeBytes { raw in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let srcCount = raw.count
            var i = 0
            guard let ulen64 = T3DesktopCacheReader.readVarint(src, count: srcCount, offset: &i),
                  ulen64 <= UInt64(maxUncompressedBytes) else {
                return nil
            }
            let ulen = Int(ulen64)
            if ulen == 0 { return Data() }

            var out = [UInt8](repeating: 0, count: ulen)
            var outPos = 0

            while i < srcCount && outPos < ulen {
                let tag = src[i]
                i += 1
                let tagType = tag & 0x03

                if tagType == 0 {
                    let lenCode = Int(tag >> 2)
                    let literalLen: Int
                    if lenCode < 60 {
                        literalLen = lenCode + 1
                    } else {
                        let extraBytes = lenCode - 59 // 1..4
                        guard i + extraBytes <= srcCount else { return nil }
                        var acc = 0
                        for b in 0..<extraBytes {
                            acc |= Int(src[i + b]) << (b * 8)
                        }
                        i += extraBytes
                        literalLen = acc + 1
                    }
                    guard literalLen > 0, i + literalLen <= srcCount, outPos + literalLen <= ulen else {
                        return nil
                    }
                    out.withUnsafeMutableBytes { dstBuf in
                        _ = memcpy(dstBuf.baseAddress!.advanced(by: outPos), src.advanced(by: i), literalLen)
                    }
                    i += literalLen
                    outPos += literalLen
                } else {
                    let copyLen: Int
                    let copyOffset: Int
                    switch tagType {
                    case 1:
                        guard i < srcCount else { return nil }
                        copyLen = Int((tag >> 2) & 0x07) + 4
                        copyOffset = (Int(tag & 0xE0) << 3) | Int(src[i])
                        i += 1
                    case 2:
                        guard i + 2 <= srcCount else { return nil }
                        copyLen = Int(tag >> 2) + 1
                        copyOffset = Int(src[i]) | (Int(src[i + 1]) << 8)
                        i += 2
                    default: // 3
                        guard i + 4 <= srcCount else { return nil }
                        copyLen = Int(tag >> 2) + 1
                        copyOffset = Int(src[i])
                            | (Int(src[i + 1]) << 8)
                            | (Int(src[i + 2]) << 16)
                            | (Int(src[i + 3]) << 24)
                        i += 4
                    }
                    guard copyOffset > 0, copyOffset <= outPos, outPos + copyLen <= ulen else {
                        return nil
                    }
                    let copyStart = outPos - copyOffset
                    if copyOffset >= copyLen {
                        out.withUnsafeMutableBytes { dstBuf in
                            let base = dstBuf.baseAddress!
                            _ = memcpy(base.advanced(by: outPos), base.advanced(by: copyStart), copyLen)
                        }
                        outPos += copyLen
                    } else {
                        // Overlapping RLE-style copy must advance byte-by-byte
                        for k in 0..<copyLen {
                            out[outPos + k] = out[copyStart + k]
                        }
                        outPos += copyLen
                    }
                }
            }

            guard outPos == ulen else { return nil }
            return Data(out)
        }
    }
}
