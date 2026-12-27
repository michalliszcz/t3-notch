import Darwin
import Foundation

public final class SnapshotCollector: Sendable {
    public let t3Reader: T3DatabaseReader
    public let queuesReader: StudioQueuesReader

    public init(
        t3Reader: T3DatabaseReader = T3DatabaseReader(),
        queuesReader: StudioQueuesReader = StudioQueuesReader()
    ) {
        self.t3Reader = t3Reader
        self.queuesReader = queuesReader
    }

    public func collect(now: Date = Date(), includeUploads: Bool = true, previousUploads: [UploadActivity] = []) -> DashboardSnapshot {
        let t3 = t3Reader.readThreads(now: now)
        let resolve = queuesReader.readResolveSnapshot(now: now)
        let gpu = queuesReader.readGPUSnapshot()
        let uploads = queuesReader.readActiveUploads(scanProcesses: includeUploads, previousUploads: previousUploads, now: now)

        return DashboardSnapshot(
            capturedAt: now,
            environmentId: t3.environmentId,
            activeThreads: t3.active,
            recentCompletedThreads: t3.recentCompleted,
            completedTodayCount: t3.completedTodayCount,
            resolve: resolve,
            gpu: gpu,
            uploads: uploads
        )
    }
}

/// Samoleczący się obserwator `kqueue` z leading+trailing throttlingiem (nie dławi CPU podczas streamingu tokenów do `-wal`).
@MainActor
public final class DirectoryWatcher {
    private let targetURLs: [URL]
    private let dynamicURLProvider: (@MainActor () -> [URL])?
    private var activeSources: [URL: DispatchSourceFileSystemObject] = [:]
    private var dynamicURLs: Set<URL> = []
    private var throttleTask: Task<Void, Never>?
    private var lastEmitTime: Date = .distantPast
    private let minInterval: TimeInterval = 0.35
    private let onChange: @MainActor () -> Void
    public private(set) var isPaused: Bool = false

    public var activeSourceCount: Int {
        activeSources.count
    }

    public init(
        urls: [URL],
        ensureDirectories: [URL] = [],
        dynamicURLProvider: (@MainActor () -> [URL])? = nil,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.targetURLs = urls
        self.dynamicURLProvider = dynamicURLProvider
        self.onChange = onChange
        for dir in ensureDirectories {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        rebindMissingSources()
    }

    public func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            throttleTask?.cancel()
            throttleTask = nil
            for (_, src) in activeSources {
                src.cancel()
            }
            activeSources.removeAll()
            dynamicURLs.removeAll()
        } else {
            rebindMissingSources()
        }
    }

    public func rebindMissingSources() {
        guard !isPaused else { return }
        for url in targetURLs where activeSources[url] == nil {
            bind(url: url)
        }
        if let provider = dynamicURLProvider {
            let nextDynamic = Set(provider())
            for stale in dynamicURLs.subtracting(nextDynamic) {
                if let removed = activeSources.removeValue(forKey: stale) {
                    removed.cancel()
                }
            }
            dynamicURLs = nextDynamic
            for url in nextDynamic where activeSources[url] == nil {
                bind(url: url)
            }
        }
    }

    private func bind(url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let mask: DispatchSource.FileSystemEvent = [.write, .extend, .attrib, .rename, .delete]
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: .main)
        src.setEventHandler { [weak self, weak src] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let flags = src?.data ?? []
                if flags.contains(.delete) || flags.contains(.rename) {
                    if let removed = self.activeSources.removeValue(forKey: url) {
                        removed.cancel()
                    }
                    self.bind(url: url)
                }
                self.scheduleThrottledEmit()
            }
        }
        src.setCancelHandler {
            close(fd)
        }
        src.resume()
        activeSources[url] = src
    }

    private func scheduleThrottledEmit() {
        guard !isPaused, throttleTask == nil else { return }
        let elapsed = Date().timeIntervalSince(lastEmitTime)
        let delaySec = elapsed >= minInterval ? 0.045 : max(0.05, minInterval - elapsed)
        let delayNs = UInt64(delaySec * 1_000_000_000)

        throttleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self, !self.isPaused else { return }
            self.throttleTask = nil
            self.lastEmitTime = Date()
            self.rebindMissingSources()
            self.onChange()
        }
    }

    public func stop() {
        isPaused = false
        throttleTask?.cancel()
        throttleTask = nil
        for (_, src) in activeSources {
            src.cancel()
        }
        activeSources.removeAll()
        dynamicURLs.removeAll()
    }
}
