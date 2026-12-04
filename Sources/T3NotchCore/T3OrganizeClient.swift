import Foundation

public actor T3OrganizeClient {
    public enum Action: String, Sendable {
        case settle
        case unsettle
    }

    public enum RpcFrameDisposition: Equatable, Sendable {
        case keepWaiting
        case succeeded
        case failed(String)
    }

    public enum ClientError: Error, LocalizedError {
        case serverNotRunning
        case authFailed(String)
        case rpcFailed(String)

        public var errorDescription: String? {
            switch self {
            case .serverNotRunning:
                "Serwer T3 Code nie odpowiada."
            case .authFailed(let detail):
                "Błąd autoryzacji sesji T3 Code: \(detail)"
            case .rpcFailed(let detail):
                "Błąd wywołania Settle w T3 Code: \(detail)"
            }
        }
    }

    private struct IssuedAuth: Sendable {
        let sessionId: String
        let token: String
        let expiresAt: Date
    }

    private let userDataDir: URL
    private let t3BinaryURL: URL
    private var auth: IssuedAuth?
    private var nextRequestId: Int = 1

    public init(
        userDataDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata"),
        t3BinaryURL: URL? = nil
    ) {
        self.userDataDir = userDataDir
        if let t3BinaryURL {
            self.t3BinaryURL = t3BinaryURL
        } else if let envPath = ProcessInfo.processInfo.environment["T3CODE_CLI_PATH"], !envPath.isEmpty {
            self.t3BinaryURL = URL(fileURLWithPath: envPath)
        } else {
            self.t3BinaryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/bin/t3")
        }
    }

    public func organize(threadId: String, action: Action) async throws {
        try await organizeBatch(threadIds: [threadId], action: action)
    }

    public func organizeBatch(threadIds: [String], action: Action) async throws {
        guard !threadIds.isEmpty else { return }
        do {
            try await performBatchOnce(threadIds: threadIds, action: action)
        } catch {
            // Jednorazowe odnowienie tokenu (np. po restarcie serwera T3 Code)
            if let sid = auth?.sessionId {
                auth = nil
                Self.revokeAuthSessionSync(t3Bin: t3BinaryURL, sessionId: sid)
            }
            try await performBatchOnce(threadIds: threadIds, action: action)
        }
    }

    public func shutdown() async {
        if let sid = auth?.sessionId {
            auth = nil
            Self.revokeAuthSessionSync(t3Bin: t3BinaryURL, sessionId: sid)
        }
    }

    private func performBatchOnce(threadIds: [String], action: Action) async throws {
        let origin = try readServerOrigin()
        guard let wsURL = Self.wsEndpointURL(from: origin) else {
            throw ClientError.serverNotRunning
        }
        let issued = try ensureValidAuth()

        var requests: [(id: String, frameString: String)] = []
        requests.reserveCapacity(threadIds.count)
        for tid in threadIds {
            let reqId = String(nextRequestId)
            nextRequestId += 1
            let cmdId = "t3notch:\(action.rawValue):\(UUID().uuidString.lowercased())"
            let data = try Self.buildRpcRequestData(id: reqId, commandId: cmdId, threadId: tid, action: action)
            guard let jsonString = String(data: data, encoding: .utf8) else {
                throw ClientError.rpcFailed("Nie udało się zakodować ramki JSON")
            }
            requests.append((reqId, jsonString))
        }

        try await Self.executeOverWebSocket(wsURL: wsURL, token: issued.token, requests: requests)
    }

    private static func executeOverWebSocket(
        wsURL: URL,
        token: String,
        requests: [(id: String, frameString: String)]
    ) async throws {
        var urlRequest = URLRequest(url: wsURL)
        urlRequest.timeoutInterval = 4.0
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let wsTask = URLSession.shared.webSocketTask(with: urlRequest)
        wsTask.resume()
        defer {
            wsTask.cancel(with: .normalClosure, reason: nil)
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for item in requests {
                    try await wsTask.send(.string(item.frameString))
                    while true {
                        let msg = try await wsTask.receive()
                        let rawData: Data
                        switch msg {
                        case .string(let text):
                            rawData = Data(text.utf8)
                        case .data(let bytes):
                            rawData = bytes
                        @unknown default:
                            continue
                        }

                        switch Self.parseRpcFrame(data: rawData, expectedRequestId: item.id) {
                        case .keepWaiting:
                            continue
                        case .succeeded:
                            break
                        case .failed(let detail):
                            throw ClientError.rpcFailed(detail)
                        }
                        break
                    }
                }
            }

            group.addTask {
                try await Task.sleep(nanoseconds: 4_500_000_000)
                throw ClientError.rpcFailed("Przekroczono czas oczekiwania (4,5 s) na odpowiedź /ws")
            }

            guard let _ = try await group.next() else { return }
            group.cancelAll()
        }
    }

    public static func wsEndpointURL(from origin: String) -> URL? {
        guard var components = URLComponents(string: origin),
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "http":
            components.scheme = "ws"
        case "https":
            components.scheme = "wss"
        case "ws", "wss":
            break
        default:
            return nil
        }
        components.path = "/ws"
        components.queryItems = [
            URLQueryItem(name: "orchestrationProtocol", value: "2"),
        ]
        return components.url
    }

    public static func buildRpcRequestData(
        id: String,
        commandId: String,
        threadId: String,
        action: Action
    ) throws -> Data {
        var command: [String: Any] = [
            "commandId": commandId,
            "threadId": threadId,
        ]
        switch action {
        case .settle:
            command["type"] = "thread.settle"
        case .unsettle:
            command["type"] = "thread.unsettle"
            command["reason"] = "user"
        }

        let envelope: [String: Any] = [
            "_tag": "Request",
            "id": id,
            "tag": "orchestration.dispatchCommand",
            "payload": command,
            "headers": [[String]](),
        ]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    public static func parseRpcFrame(data: Data, expectedRequestId: String) -> RpcFrameDisposition {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return .keepWaiting
        }

        let objects: [[String: Any]]
        if let single = parsed as? [String: Any] {
            objects = [single]
        } else if let array = parsed as? [[String: Any]] {
            objects = array
        } else {
            return .keepWaiting
        }

        for obj in objects {
            guard let tag = obj["_tag"] as? String else { continue }
            switch tag {
            case "Exit":
                let reqId = Self.stringifyId(obj["requestId"])
                guard reqId == expectedRequestId else { continue }
                guard let exitObj = obj["exit"] as? [String: Any],
                      let exitTag = exitObj["_tag"] as? String else {
                    return .failed("Nieprawidłowa struktura Exit")
                }
                if exitTag == "Success" {
                    return .succeeded
                }
                return .failed(Self.extractFailureMessage(from: exitObj))
            case "Defect":
                if let defect = obj["defect"] {
                    return .failed("Defect: \(defect)")
                }
                return .failed("Błąd wewnętrzny serwera RPC")
            case "ClientProtocolError":
                return .failed("Błąd protokołu RPC klienta")
            default:
                continue
            }
        }
        return .keepWaiting
    }

    private static func stringifyId(_ raw: Any?) -> String? {
        if let str = raw as? String { return str }
        if let num = raw as? NSNumber { return num.stringValue }
        return nil
    }

    private static func extractFailureMessage(from exitObj: [String: Any]) -> String {
        if let cause = exitObj["cause"] as? [[String: Any]] {
            for entry in cause {
                if let err = entry["error"] as? [String: Any] {
                    if let msg = err["message"] as? String, !msg.isEmpty {
                        return msg
                    }
                    if let detail = err["detail"] as? String, !detail.isEmpty {
                        return detail
                    }
                    if let reason = err["reason"] as? String, !reason.isEmpty {
                        return reason
                    }
                }
                if let msg = entry["message"] as? String, !msg.isEmpty {
                    return msg
                }
            }
        }
        return "Komenda odrzucona przez serwer T3 Code"
    }

    private func readServerOrigin() throws -> String {
        let rtURL = userDataDir.appendingPathComponent("server-runtime.json")
        guard let data = try? Data(contentsOf: rtURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origin = dict["origin"] as? String, !origin.isEmpty else {
            throw ClientError.serverNotRunning
        }
        if let pid = (dict["pid"] as? NSNumber)?.int32Value, pid > 0, !StudioQueuesReader.isProcessAlive(pid) {
            throw ClientError.serverNotRunning
        }
        return origin
    }

    private func ensureValidAuth() throws -> IssuedAuth {
        let now = Date()
        if let current = auth, current.expiresAt.timeIntervalSince(now) > 60 {
            return current
        }
        let issued = try Self.issueAuthSessionSync(t3Bin: t3BinaryURL)
        self.auth = issued
        return issued
    }

    private static func issueAuthSessionSync(t3Bin: URL) throws -> IssuedAuth {
        let proc = Process()
        proc.executableURL = t3Bin
        proc.arguments = [
            "auth", "session", "issue",
            "--scope", "orchestration:read",
            "--scope", "orchestration:operate",
            "--ttl", "12h",
            "--label", "T3 Notch",
            "--json",
        ]
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        do {
            try proc.run()
        } catch {
            throw ClientError.authFailed(error.localizedDescription)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0,
              let dict = try? JSONSerialization.jsonObject(with: outData) as? [String: Any],
              let sid = dict["sessionId"] as? String,
              let token = dict["token"] as? String else {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "kod \(proc.terminationStatus)"
            throw ClientError.authFailed(errMsg)
        }

        let expires = T3DatabaseReader.parseISODate(dict["expiresAt"] as? String) ?? Date().addingTimeInterval(3600)
        return IssuedAuth(sessionId: sid, token: token, expiresAt: expires)
    }

    private static func revokeAuthSessionSync(t3Bin: URL, sessionId: String) {
        let proc = Process()
        proc.executableURL = t3Bin
        proc.arguments = ["auth", "session", "revoke", sessionId]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }
}
