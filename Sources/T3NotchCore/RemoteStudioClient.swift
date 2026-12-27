import Darwin
import Foundation
import Network

public enum RemoteStudioConfig {
    public static let remoteAppBinary = "/Applications/T3 Notch.app/Contents/MacOS/T3Notch"

    /// Zdalny strumień SSH jest domyślnie WYŁĄCZONY.
    /// Użytkownik włącza go wyłącznie jawnie przez `T3NOTCH_REMOTE_HOST=<ssh-alias>` lub `defaults write dev.t3notch.app t3notch.remoteHost <ssh-alias>`.
    public static func detectRemoteHostAlias(
        env: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> String? {
        if let override = env["T3NOTCH_REMOTE_HOST"] {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed == "0" {
                return nil
            }
            return isSafeHostAlias(trimmed) ? trimmed : nil
        }
        if let saved = defaults.string(forKey: "t3notch.remoteHost") {
            let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && isSafeHostAlias(trimmed) {
                return trimmed
            }
        }
        return nil
    }

    public static func remoteDisplayLabel(
        hostAlias: String,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let custom = env["T3NOTCH_REMOTE_LABEL"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return hostAlias.prefix(1).uppercased() + hostAlias.dropFirst()
    }

    public static func isSafeHostAlias(_ alias: String) -> Bool {
        guard !alias.isEmpty, alias.count <= 128, !alias.hasPrefix("-") else { return false }
        for scalar in alias.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 48 && v <= 57) // 0-9
                || (v >= 65 && v <= 90)   // A-Z
                || (v >= 97 && v <= 122)  // a-z
                || v == 45 || v == 46 || v == 95 || v == 64 // - . _ @
            if !ok { return false }
        }
        return true
    }

    public static func isSafeThreadId(_ threadId: String) -> Bool {
        guard !threadId.isEmpty, threadId.count <= 256 else { return false }
        for scalar in threadId.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 48 && v <= 57)
                || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || v == 45 || v == 46 || v == 58 || v == 95
            if !ok { return false }
        }
        return true
    }
}

public enum RemoteStudioError: Error, LocalizedError {
    case invalidThreadId
    case sshFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidThreadId:
            L10n.pick("Invalid thread identifier for remote Settle.", pl: "Nieprawidłowy identyfikator wątku dla zdalnego Settle.")
        case .sshFailed(let detail):
            L10n.pick("Remote Settle over SSH failed: \(detail)", pl: "Zdalne wywołanie Settle po SSH nie powiodło się: \(detail)")
        }
    }
}

/// Optional one-shot SSH calls (`Settle` / `Un-settle` / `--snapshot-json`) to a user-configured remote macOS host.
public enum RemoteStudioClient {
    public static func runRemoteOrganize(
        host: String,
        threadIds: [String],
        action: T3OrganizeClient.Action
    ) async throws {
        guard !threadIds.isEmpty, RemoteStudioConfig.isSafeHostAlias(host) else { return }
        for tid in threadIds {
            guard RemoteStudioConfig.isSafeThreadId(tid) else {
                throw RemoteStudioError.invalidThreadId
            }
        }

        let flag = action == .settle ? "--settle-batch" : "--unsettle-batch"
        let quotedArgs = threadIds.map { "'\($0)'" }.joined(separator: " ")
        let remoteCmd = "\"\(RemoteStudioConfig.remoteAppBinary)\" \(flag) \(quotedArgs)"

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                autoreleasepool {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                    proc.arguments = [
                        "-o", "BatchMode=yes",
                        "-o", "ConnectTimeout=4",
                        "-o", "StrictHostKeyChecking=accept-new",
                        host,
                        remoteCmd,
                    ]
                    let errPipe = Pipe()
                    var childWriteEndClosed = false
                    defer {
                        if !childWriteEndClosed {
                            try? errPipe.fileHandleForWriting.close()
                        }
                        try? errPipe.fileHandleForReading.close()
                    }
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = errPipe
                    do {
                        try proc.run()
                    } catch {
                        cont.resume(throwing: RemoteStudioError.sshFailed(error.localizedDescription))
                        return
                    }
                    try? errPipe.fileHandleForWriting.close()
                    childWriteEndClosed = true
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
                        cont.resume(throwing: RemoteStudioError.sshFailed(msg))
                    }
                }
            }
        }
    }

    public static func fetchOneShotSnapshot(host: String) -> DashboardSnapshot? {
        guard RemoteStudioConfig.isSafeHostAlias(host) else { return nil }
        return autoreleasepool {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            proc.arguments = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=3",
                "-o", "StrictHostKeyChecking=accept-new",
                host,
                "\"\(RemoteStudioConfig.remoteAppBinary)\" --snapshot-json",
            ]
            let outPipe = Pipe()
            var childWriteEndClosed = false
            defer {
                if !childWriteEndClosed {
                    try? outPipe.fileHandleForWriting.close()
                }
                try? outPipe.fileHandleForReading.close()
            }
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
            } catch {
                return nil
            }
            try? outPipe.fileHandleForWriting.close()
            childWriteEndClosed = true
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, !data.isEmpty else { return nil }
            return DashboardSnapshot.decodeNDJSONLine(data)
        }
    }
}

/// Event-driven NDJSON stream (`T3Notch --watch-stream`) over SSH to an optional user-configured remote host.
public final class RemoteStudioStream: @unchecked Sendable {
    private let host: String
    private let initialBackoffSeconds: TimeInterval
    private let processBuilder: (@Sendable (String) -> Process)?
    private let onSnapshot: @Sendable (DashboardSnapshot) -> Void
    private let onConnectionStateChanged: @Sendable (Bool) -> Void

    private let lock = NSLock()
    private var isStarted = false
    private var isSuspended = false
    private var currentProcess: Process?
    private var currentStdinPipe: Pipe?
    private var generation: UInt64 = 0
    private let workerQueue = DispatchQueue(label: "dev.t3notch.app.remote-stream", qos: .utility)
    private let wakeSemaphore = DispatchSemaphore(value: 0)
    private var isWaitingForBackoff = false
    private var hasSeenInitialPath = false
    private var pathMonitor: NWPathMonitor?

    public static func nextBackoffSeconds(current: TimeInterval, receivedAny: Bool) -> TimeInterval {
        if receivedAny { return 5.0 }
        return min(300.0, max(5.0, current * 2.0))
    }

    public init(
        host: String,
        onSnapshot: @escaping @Sendable (DashboardSnapshot) -> Void,
        onConnectionStateChanged: @escaping @Sendable (Bool) -> Void
    ) {
        self.host = host
        self.initialBackoffSeconds = 5.0
        self.processBuilder = nil
        self.onSnapshot = onSnapshot
        self.onConnectionStateChanged = onConnectionStateChanged
    }

    internal init(
        host: String,
        initialBackoffSeconds: TimeInterval,
        processBuilder: (@Sendable (String) -> Process)? = nil,
        onSnapshot: @escaping @Sendable (DashboardSnapshot) -> Void,
        onConnectionStateChanged: @escaping @Sendable (Bool) -> Void
    ) {
        self.host = host
        self.initialBackoffSeconds = max(0.001, initialBackoffSeconds)
        self.processBuilder = processBuilder
        self.onSnapshot = onSnapshot
        self.onConnectionStateChanged = onConnectionStateChanged
    }

    public func start() {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        isSuspended = false
        hasSeenInitialPath = false
        generation &+= 1
        let gen = generation
        lock.unlock()

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            let isInitial = !self.hasSeenInitialPath
            self.hasSeenInitialPath = true
            self.lock.unlock()
            if !isInitial && path.status == .satisfied {
                self.signalWakeIfWaiting()
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.t3notch.app.remote-path", qos: .utility))
        lock.lock()
        pathMonitor = monitor
        lock.unlock()

        workerQueue.async { [weak self] in
            self?.runLoop(generation: gen)
        }
    }

    public func stop() {
        lock.lock()
        isStarted = false
        generation &+= 1
        let proc = currentProcess
        let stdinPipe = currentStdinPipe
        let monitor = pathMonitor
        let shouldSignal = isWaitingForBackoff
        if shouldSignal { isWaitingForBackoff = false }
        currentProcess = nil
        currentStdinPipe = nil
        pathMonitor = nil
        lock.unlock()

        monitor?.cancel()
        if shouldSignal { wakeSemaphore.signal() }
        try? stdinPipe?.fileHandleForWriting.close()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public func setSuspended(_ suspended: Bool) {
        lock.lock()
        guard isStarted, isSuspended != suspended else {
            lock.unlock()
            return
        }
        isSuspended = suspended
        generation &+= 1
        let gen = generation
        let proc = currentProcess
        let stdinPipe = currentStdinPipe
        var shouldSignal = false
        if suspended {
            currentProcess = nil
            currentStdinPipe = nil
            if isWaitingForBackoff {
                isWaitingForBackoff = false
                shouldSignal = true
            }
        }
        lock.unlock()

        if suspended {
            if shouldSignal { wakeSemaphore.signal() }
            try? stdinPipe?.fileHandleForWriting.close()
            if let proc, proc.isRunning {
                proc.terminate()
            }
            onConnectionStateChanged(false)
        } else {
            workerQueue.async { [weak self] in
                self?.runLoop(generation: gen)
            }
        }
    }

    private func signalWakeIfWaiting() {
        lock.lock()
        let shouldSignal = isWaitingForBackoff
        if shouldSignal { isWaitingForBackoff = false }
        lock.unlock()
        if shouldSignal { wakeSemaphore.signal() }
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isStarted && !isSuspended && generation == gen
    }

    private func runLoop(generation gen: UInt64) {
        var backoffSeconds: TimeInterval = initialBackoffSeconds

        while isCurrentGeneration(gen) {
            let shouldContinue: Bool = autoreleasepool {
                let receivedAny = runSingleSession(generation: gen)
                if !isCurrentGeneration(gen) { return false }

                onConnectionStateChanged(false)
                if processBuilder == nil {
                    backoffSeconds = Self.nextBackoffSeconds(current: backoffSeconds, receivedAny: receivedAny)
                } else {
                    backoffSeconds = initialBackoffSeconds
                }

                lock.lock()
                let canWait = isStarted && !isSuspended && generation == gen
                if canWait { isWaitingForBackoff = true }
                lock.unlock()
                if !canWait { return false }

                // Zero-wakeup sleep interrupted immediately by stop(), setSuspended(true), or subsequent NWPathMonitor changes.
                _ = wakeSemaphore.wait(timeout: .now() + backoffSeconds)

                lock.lock()
                isWaitingForBackoff = false
                lock.unlock()
                return true
            }
            if !shouldContinue { break }
        }
    }

    private func runSingleSession(generation gen: UInt64) -> Bool {
        guard RemoteStudioConfig.isSafeHostAlias(host) else { return false }
        let proc: Process
        if let processBuilder {
            proc = processBuilder(host)
        } else {
            let sshProc = Process()
            sshProc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            sshProc.arguments = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=5",
                "-o", "ServerAliveInterval=15",
                "-o", "ServerAliveCountMax=2",
                "-o", "StrictHostKeyChecking=accept-new",
                host,
                "\"\(RemoteStudioConfig.remoteAppBinary)\" --watch-stream",
            ]
            proc = sshProc
        }

        let inPipe = Pipe()
        let outPipe = Pipe()
        var childEndsClosed = false
        defer {
            if !childEndsClosed {
                try? inPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
            }
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
        }

        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        lock.lock()
        guard isStarted && !isSuspended && generation == gen else {
            lock.unlock()
            return false
        }
        currentProcess = proc
        currentStdinPipe = inPipe
        lock.unlock()

        do {
            try proc.run()
        } catch {
            clearActiveProcess(proc)
            return false
        }
        // Zamykamy końce należące do dziecka od razu po uruchomieniu procesu, aby nie utrzymywać otwartych PIPE FD po stronie rodzica.
        try? inPipe.fileHandleForReading.close()
        try? outPipe.fileHandleForWriting.close()
        childEndsClosed = true

        let readFD = outPipe.fileHandleForReading.fileDescriptor
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        var gotValidSnapshot = false

        while isCurrentGeneration(gen) {
            let n = Darwin.read(readFD, &chunk, chunk.count)
            if n <= 0 {
                break
            }
            buffer.append(chunk, count: n)

            while let nlIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nlIndex]
                buffer.removeSubrange(buffer.startIndex...nlIndex)
                guard !lineData.isEmpty else { continue }
                if let snap = DashboardSnapshot.decodeNDJSONLine(Data(lineData)) {
                    if !gotValidSnapshot {
                        gotValidSnapshot = true
                        onConnectionStateChanged(true)
                    }
                    onSnapshot(snap)
                }
            }
        }

        try? inPipe.fileHandleForWriting.close()
        if proc.isRunning {
            proc.terminate()
        }
        proc.waitUntilExit()
        clearActiveProcess(proc)
        return gotValidSnapshot
    }

    private func clearActiveProcess(_ proc: Process) {
        lock.lock()
        if currentProcess === proc {
            currentProcess = nil
            currentStdinPipe = nil
        }
        lock.unlock()
    }
}
