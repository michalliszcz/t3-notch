import CoreGraphics
import Foundation

public enum ThreadBadgeKind: String, Sendable, Equatable, CaseIterable, Codable {
    case preparing
    case working
    case waiting
    case approval
    case action
    case input
    case limited
    case failed
    case done

    public var labelPL: String {
        switch self {
        case .preparing: L10n.pick("Starting", pl: "Startuje")
        case .working: "Working"
        case .waiting: L10n.pick("Waiting", pl: "W tle")
        case .approval: L10n.pick("Approval", pl: "Akceptacja")
        case .action: L10n.pick("Needs you", pl: "Wymaga Ciebie")
        case .input: L10n.pick("Input", pl: "Pytanie")
        case .limited: L10n.pick("Limited", pl: "Limit")
        case .failed: L10n.pick("Failed", pl: "Błąd")
        case .done: L10n.pick("Done", pl: "Gotowe")
        }
    }

    public var isActivelyRunning: Bool {
        switch self {
        case .preparing, .working, .waiting:
            true
        case .approval, .action, .input, .limited, .failed, .done:
            false
        }
    }

    public var needsUserAttention: Bool {
        switch self {
        case .approval, .action, .input, .limited, .failed:
            true
        case .preparing, .working, .waiting, .done:
            false
        }
    }

    public var sortRank: Int {
        switch self {
        case .approval: 0
        case .action: 1
        case .input: 1
        case .limited: 2
        case .failed: 2
        case .working: 3
        case .preparing: 4
        case .waiting: 5
        case .done: 6
        }
    }
}

public struct ProjectMonogram: Sendable, Equatable, Codable {
    public let text: String
    public let color: String

    public init(text: String, color: String) {
        self.text = text
        self.color = color
    }

    /// Parses T3 Code's `projectIcon` JSON object (`{"kind":"monogram","text":"MB","color":"sky"}` or legacy `monogramText`).
    public static func parse(from dict: [String: Any]?) -> ProjectMonogram? {
        guard let dict, let kind = dict["kind"] as? String else { return nil }
        let color = ((dict["color"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "blue"

        if kind == "monogram" {
            guard let text = (dict["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return ProjectMonogram(text: text, color: color)
        }
        if kind == "lucide" {
            let legacy = ((dict["monogramText"] as? String) ?? (dict["monogram"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let legacy, !legacy.isEmpty {
                return ProjectMonogram(text: legacy, color: color)
            }
        }
        return nil
    }

    public static func parse(fromJSONString raw: String?) -> ProjectMonogram? {
        guard let raw, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return parse(from: dict)
    }
}

public struct T3ThreadSummary: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let environmentId: String
    public let title: String
    public let projectTitle: String
    public let modelLabel: String
    public let badge: ThreadBadgeKind
    public let startedAt: Date?
    public let updatedAt: Date
    public let activeDetail: String?
    public let backgroundTaskCount: Int
    public let isSettled: Bool
    public let deepLinkURL: URL?
    public let webLinkURL: URL?
    public let sourceHostLabel: String?
    public let hasActiveGoal: Bool
    public let projectMonogram: ProjectMonogram?

    public var badgeLabel: String {
        if badge == .working && hasActiveGoal {
            return "Goal"
        }
        return badge.labelPL
    }

    public init(
        id: String,
        environmentId: String,
        title: String,
        projectTitle: String,
        modelLabel: String,
        badge: ThreadBadgeKind,
        startedAt: Date?,
        updatedAt: Date,
        activeDetail: String?,
        backgroundTaskCount: Int,
        isSettled: Bool,
        deepLinkURL: URL? = nil,
        webLinkURL: URL? = nil,
        sourceHostLabel: String? = nil,
        hasActiveGoal: Bool = false,
        projectMonogram: ProjectMonogram? = nil
    ) {
        self.id = id
        self.environmentId = environmentId
        self.title = title
        self.projectTitle = projectTitle
        self.modelLabel = modelLabel
        self.badge = badge
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.activeDetail = activeDetail
        self.backgroundTaskCount = backgroundTaskCount
        self.isSettled = isSettled
        self.deepLinkURL = deepLinkURL ?? T3DeepLink.appURL(environmentId: environmentId, threadId: id)
        self.webLinkURL = webLinkURL ?? T3DeepLink.webURL(environmentId: environmentId, threadId: id)
        self.sourceHostLabel = sourceHostLabel
        self.hasActiveGoal = hasActiveGoal
        self.projectMonogram = projectMonogram
    }

    private enum CodingKeys: String, CodingKey {
        case id, environmentId, title, projectTitle, modelLabel, badge
        case startedAt, updatedAt, activeDetail, backgroundTaskCount, isSettled
        case deepLinkURL, webLinkURL, sourceHostLabel, hasActiveGoal, projectMonogram
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let environmentId = try c.decode(String.self, forKey: .environmentId)
        self.id = id
        self.environmentId = environmentId
        self.title = try c.decode(String.self, forKey: .title)
        self.projectTitle = try c.decode(String.self, forKey: .projectTitle)
        self.modelLabel = try c.decode(String.self, forKey: .modelLabel)
        self.badge = try c.decode(ThreadBadgeKind.self, forKey: .badge)
        self.startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.activeDetail = try c.decodeIfPresent(String.self, forKey: .activeDetail)
        self.backgroundTaskCount = try c.decode(Int.self, forKey: .backgroundTaskCount)
        self.isSettled = try c.decode(Bool.self, forKey: .isSettled)
        self.deepLinkURL = try c.decodeIfPresent(URL.self, forKey: .deepLinkURL) ?? T3DeepLink.appURL(environmentId: environmentId, threadId: id)
        self.webLinkURL = try c.decodeIfPresent(URL.self, forKey: .webLinkURL) ?? T3DeepLink.webURL(environmentId: environmentId, threadId: id)
        self.sourceHostLabel = try c.decodeIfPresent(String.self, forKey: .sourceHostLabel)
        self.hasActiveGoal = try c.decodeIfPresent(Bool.self, forKey: .hasActiveGoal) ?? false
        self.projectMonogram = try c.decodeIfPresent(ProjectMonogram.self, forKey: .projectMonogram)
    }

    public func withSourceHostLabel(_ label: String?) -> T3ThreadSummary {
        T3ThreadSummary(
            id: id,
            environmentId: environmentId,
            title: title,
            projectTitle: projectTitle,
            modelLabel: modelLabel,
            badge: badge,
            startedAt: startedAt,
            updatedAt: updatedAt,
            activeDetail: activeDetail,
            backgroundTaskCount: backgroundTaskCount,
            isSettled: isSettled,
            deepLinkURL: deepLinkURL,
            webLinkURL: webLinkURL,
            sourceHostLabel: label,
            hasActiveGoal: hasActiveGoal,
            projectMonogram: projectMonogram
        )
    }
}

public enum T3DeepLink {
    private static let unreserved: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    public static func encodeComponent(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: unreserved) ?? raw
    }

    public static func appURL(environmentId: String, threadId: String, scheme: String = "t3code") -> URL? {
        let env = encodeComponent(environmentId)
        let tid = encodeComponent(threadId)
        guard !env.isEmpty, !tid.isEmpty else { return nil }
        return URL(string: "\(scheme)://threads/\(env)/\(tid)")
    }

    public static func webURL(environmentId: String, threadId: String) -> URL? {
        let env = encodeComponent(environmentId)
        let tid = encodeComponent(threadId)
        guard !env.isEmpty, !tid.isEmpty else { return nil }
        return URL(string: "https://app.t3.codes/threads/\(env)/\(tid)")
    }
}

public struct ResolveTicket: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let project: String
    public let priority: Int
    public let threadId: String?
    public let createdAt: Date?
    public let pid: Int32?

    public init(
        id: String,
        project: String,
        priority: Int,
        threadId: String?,
        createdAt: Date?,
        pid: Int32?
    ) {
        self.id = id
        self.project = project
        self.priority = priority
        self.threadId = threadId
        self.createdAt = createdAt
        self.pid = pid
    }
}

public struct DeliveryExportStatus: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let phase: String
    public let resolveReleased: Bool
    public let threadId: String?
    public let startedAt: Date?

    public init(
        id: String,
        name: String,
        phase: String,
        resolveReleased: Bool,
        threadId: String?,
        startedAt: Date?
    ) {
        self.id = id
        self.name = name
        self.phase = phase
        self.resolveReleased = resolveReleased
        self.threadId = threadId
        self.startedAt = startedAt
    }

    public var phaseLabelPL: String {
        switch phase {
        case "deliver_1080p": L10n.pick("Rendering 1080p in Resolve", pl: "Render 1080p w Resolve")
        case "deliver_4k": L10n.pick("Rendering 4K in Resolve", pl: "Render 4K w Resolve")
        case "post_qa": L10n.pick("Web audio + QA (Resolve free)", pl: "Audio web + QA (Resolve wolny)")
        default: phase
        }
    }
}

public struct ResolveQueueSnapshot: Sendable, Equatable, Codable {
    public enum State: Sendable, Equatable, Codable {
        case free(lastProject: String?, releasedAt: String?)
        case reserved(owner: String, threadId: String?, project: String, remainingSeconds: Int)
        case busy(owner: String, threadId: String?, project: String, startedAt: Date?, pid: Int32?)
    }

    public let state: State
    public let tickets: [ResolveTicket]
    public let activeExports: [DeliveryExportStatus]

    public init(
        state: State = .free(lastProject: nil, releasedAt: nil),
        tickets: [ResolveTicket] = [],
        activeExports: [DeliveryExportStatus] = []
    ) {
        self.state = state
        self.tickets = tickets
        self.activeExports = activeExports
    }

    public var isBusyOrReserved: Bool {
        switch state {
        case .free: false
        case .reserved, .busy: true
        }
    }

    public var hasSecondLevelCountdown: Bool {
        if case .reserved = state { return true }
        return false
    }

    public var activeProjectLabel: String? {
        switch state {
        case .free: nil
        case .reserved(_, _, let project, _): project.isEmpty ? L10n.pick("Reserved", pl: "Rezerwacja") : project
        case .busy(_, _, let project, _, _): project.isEmpty ? "Aktywny projekt" : project
        }
    }

    public var activeThreadId: String? {
        switch state {
        case .free: nil
        case .reserved(_, let tid, _, _): tid
        case .busy(_, let tid, _, _, _): tid
        }
    }
}

public struct GPUJob: Sendable, Equatable, Codable {
    public let name: String
    public let startedAt: Date?
    public let threadId: String?
    public let pid: Int32?

    public init(name: String, startedAt: Date?, threadId: String?, pid: Int32?) {
        self.name = name
        self.startedAt = startedAt
        self.threadId = threadId
        self.pid = pid
    }
}

public struct GPUQueueSnapshot: Sendable, Equatable, Codable {
    public let activeJob: GPUJob?
    public let waitingTickets: [String]

    public init(activeJob: GPUJob? = nil, waitingTickets: [String] = []) {
        self.activeJob = activeJob
        self.waitingTickets = waitingTickets
    }

    public var isBusy: Bool {
        activeJob != nil
    }
}

public enum UploadPipelineStep: Int, Sendable, Equatable, CaseIterable {
    case prepare = 0
    case upload = 1
    case encode = 2
    case finalize = 3

    public var shortLabel: String {
        switch self {
        case .prepare: "Finder"
        case .upload: "Upload"
        case .encode: "Encode"
        case .finalize: L10n.pick("Finish", pl: "Finał")
        }
    }
}

public enum UploadStepAction: Sendable, Equatable {
    case revealFile(path: String)
    case openSafari(url: URL)
}

public struct UploadActivity: Sendable, Equatable, Identifiable, Codable {
    public static let completedRetentionSeconds: TimeInterval = 15 * 60

    public let id: String
    public let label: String
    public let pid: Int32
    public let parentPid: Int32?
    public let project: String?
    public let stage: String?
    public let detail: String?
    public let progress: Int?
    public let speedMbps: Double?
    public let sizeMB: Int?
    public let sentMB: Int?
    public let tier: String?
    public let bunnyGuid: String?
    public let bunnyLibraryId: String?
    public let bunnyUrl: String?
    public let bunnyStatus: Int?
    public let filePath: String?
    public let projectUrl: String?
    public let projectMode: String?
    public let retryNote: String?
    public let parallelNote: String?
    public let threadId: String?
    public let environmentId: String?
    public let startedAt: Date?
    public let stageStartedAt: Date?
    public let updatedAt: Date?
    public let progressChangedAt: Date?
    public let completedAt: Date?

    public init(
        id: String,
        label: String,
        pid: Int32,
        parentPid: Int32? = nil,
        project: String? = nil,
        stage: String? = nil,
        detail: String? = nil,
        progress: Int? = nil,
        speedMbps: Double? = nil,
        sizeMB: Int? = nil,
        sentMB: Int? = nil,
        tier: String? = nil,
        bunnyGuid: String? = nil,
        bunnyLibraryId: String? = nil,
        bunnyUrl: String? = nil,
        bunnyStatus: Int? = nil,
        filePath: String? = nil,
        projectUrl: String? = nil,
        projectMode: String? = nil,
        retryNote: String? = nil,
        parallelNote: String? = nil,
        threadId: String? = nil,
        environmentId: String? = nil,
        startedAt: Date? = nil,
        stageStartedAt: Date? = nil,
        updatedAt: Date? = nil,
        progressChangedAt: Date? = nil,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.pid = pid
        self.parentPid = parentPid
        self.project = project
        self.stage = stage
        self.detail = detail
        self.progress = progress.map { max(0, min(100, $0)) }
        self.speedMbps = speedMbps
        self.sizeMB = sizeMB
        self.sentMB = sentMB
        self.tier = tier
        self.bunnyGuid = bunnyGuid
        self.bunnyLibraryId = bunnyLibraryId
        self.bunnyUrl = bunnyUrl
        self.bunnyStatus = bunnyStatus
        self.filePath = filePath
        self.projectUrl = projectUrl
        self.projectMode = projectMode
        self.retryNote = retryNote
        self.parallelNote = parallelNote
        self.threadId = threadId
        self.environmentId = environmentId
        self.startedAt = startedAt
        self.stageStartedAt = stageStartedAt
        self.updatedAt = updatedAt
        self.progressChangedAt = progressChangedAt
        self.completedAt = completedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, pid, parentPid, project, stage, detail, progress
        case speedMbps, sizeMB, sentMB, tier, bunnyGuid, bunnyLibraryId, bunnyUrl, bunnyStatus
        case filePath, projectUrl, projectMode
        case retryNote, parallelNote, threadId, environmentId
        case startedAt, stageStartedAt, updatedAt, progressChangedAt, completedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.label = try c.decode(String.self, forKey: .label)
        self.pid = try c.decode(Int32.self, forKey: .pid)
        self.parentPid = try c.decodeIfPresent(Int32.self, forKey: .parentPid)
        self.project = try c.decodeIfPresent(String.self, forKey: .project)
        self.stage = try c.decodeIfPresent(String.self, forKey: .stage)
        self.detail = try c.decodeIfPresent(String.self, forKey: .detail)
        self.progress = try c.decodeIfPresent(Int.self, forKey: .progress).map { max(0, min(100, $0)) }
        self.speedMbps = try c.decodeIfPresent(Double.self, forKey: .speedMbps)
        self.sizeMB = try c.decodeIfPresent(Int.self, forKey: .sizeMB)
        self.sentMB = try c.decodeIfPresent(Int.self, forKey: .sentMB)
        self.tier = try c.decodeIfPresent(String.self, forKey: .tier)
        self.bunnyGuid = try c.decodeIfPresent(String.self, forKey: .bunnyGuid)
        self.bunnyLibraryId = try c.decodeIfPresent(String.self, forKey: .bunnyLibraryId)
        self.bunnyUrl = try c.decodeIfPresent(String.self, forKey: .bunnyUrl)
        self.bunnyStatus = try c.decodeIfPresent(Int.self, forKey: .bunnyStatus)
        self.filePath = try c.decodeIfPresent(String.self, forKey: .filePath)
        self.projectUrl = try c.decodeIfPresent(String.self, forKey: .projectUrl)
        self.projectMode = try c.decodeIfPresent(String.self, forKey: .projectMode)
        self.retryNote = try c.decodeIfPresent(String.self, forKey: .retryNote)
        self.parallelNote = try c.decodeIfPresent(String.self, forKey: .parallelNote)
        self.threadId = try c.decodeIfPresent(String.self, forKey: .threadId)
        self.environmentId = try c.decodeIfPresent(String.self, forKey: .environmentId)
        self.startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        self.stageStartedAt = try c.decodeIfPresent(Date.self, forKey: .stageStartedAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.progressChangedAt = try c.decodeIfPresent(Date.self, forKey: .progressChangedAt)
        self.completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
    }

    public func withEnvironmentId(_ envId: String?) -> UploadActivity {
        UploadActivity(
            id: id,
            label: label,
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
            environmentId: (envId?.isEmpty == false) ? envId : environmentId,
            startedAt: startedAt,
            stageStartedAt: stageStartedAt,
            updatedAt: updatedAt,
            progressChangedAt: progressChangedAt,
            completedAt: completedAt
        )
    }

    public func mergingParent(_ parent: UploadActivity) -> UploadActivity {
        let mergedParallel: String? = {
            if let existing = parallelNote, !existing.isEmpty { return existing }
            if parent.stage == "onedrive" {
                return parent.progress.map { "OneDrive \($0)%" } ?? "OneDrive"
            }
            return nil
        }()
        let earlierStart: Date? = {
            switch (startedAt, parent.startedAt) {
            case (let a?, let b?): min(a, b)
            case (let a?, nil): a
            case (nil, let b?): b
            case (nil, nil): nil
            }
        }()
        return UploadActivity(
            id: id,
            label: label,
            pid: pid,
            parentPid: parentPid ?? parent.pid,
            project: project ?? parent.project,
            stage: stage,
            detail: detail,
            progress: progress,
            speedMbps: speedMbps,
            sizeMB: sizeMB,
            sentMB: sentMB,
            tier: tier ?? parent.tier,
            bunnyGuid: bunnyGuid ?? parent.bunnyGuid,
            bunnyLibraryId: bunnyLibraryId ?? parent.bunnyLibraryId,
            bunnyUrl: bunnyUrl ?? parent.bunnyUrl,
            bunnyStatus: bunnyStatus ?? parent.bunnyStatus,
            filePath: filePath ?? parent.filePath,
            projectUrl: projectUrl ?? parent.projectUrl,
            projectMode: projectMode ?? parent.projectMode,
            retryNote: retryNote,
            parallelNote: mergedParallel,
            threadId: threadId ?? parent.threadId,
            environmentId: environmentId ?? parent.environmentId,
            startedAt: earlierStart,
            stageStartedAt: stageStartedAt,
            updatedAt: updatedAt,
            progressChangedAt: progressChangedAt,
            completedAt: completedAt ?? parent.completedAt
        )
    }

    public var isCompleted: Bool {
        stage?.lowercased() == "done" || completedAt != nil
    }

    public func isExpiredCompleted(at now: Date, ttl: TimeInterval = UploadActivity.completedRetentionSeconds) -> Bool {
        guard isCompleted else { return false }
        guard let ref = completedAt ?? updatedAt ?? startedAt else { return true }
        return now.timeIntervalSince(ref) > ttl
    }

    public var isShowcaseProject: Bool {
        projectMode?.lowercased() == "showcase"
    }

    public var destinationLabel: String {
        isShowcaseProject ? "Showcase" : L10n.pick("Project", pl: "Projekt")
    }

    public var resolvedBunnyURL: URL? {
        if let raw = bunnyUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = Self.safeHTTPURL(raw) {
            return url
        }
        guard let lib = bunnyLibraryId?.trimmingCharacters(in: .whitespacesAndNewlines), !lib.isEmpty,
              let guid = bunnyGuid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty else {
            return nil
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "dash.bunny.net"
        comps.path = "/stream/\(lib)/library/overview"
        comps.queryItems = [URLQueryItem(name: "vid", value: guid)]
        return comps.url
    }

    public var resolvedProjectURL: URL? {
        guard let raw = projectUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return Self.safeHTTPURL(raw)
    }

    private static func safeHTTPURL(_ raw: String) -> URL? {
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }
        return url
    }

    public func action(for step: UploadPipelineStep, allowLocalReveal: Bool = true) -> UploadStepAction? {
        let active = pipelineStep
        switch step {
        case .prepare:
            guard allowLocalReveal,
                  let path = filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty else {
                return nil
            }
            return .revealFile(path: path)
        case .upload:
            guard isCompleted || (active?.rawValue ?? -1) >= UploadPipelineStep.upload.rawValue,
                  let url = resolvedBunnyURL else {
                return nil
            }
            return .openSafari(url: url)
        case .encode:
            guard isCompleted || (active?.rawValue ?? -1) >= UploadPipelineStep.encode.rawValue,
                  let url = resolvedBunnyURL else {
                return nil
            }
            return .openSafari(url: url)
        case .finalize:
            guard isCompleted || active == .finalize,
                  let url = resolvedProjectURL else {
                return nil
            }
            return .openSafari(url: url)
        }
    }

    public func helpText(for step: UploadPipelineStep, allowLocalReveal: Bool = true) -> String? {
        guard let act = action(for: step, allowLocalReveal: allowLocalReveal) else { return nil }
        switch act {
        case .revealFile(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return L10n.pick("Reveal \(name) in Finder", pl: "Pokaż \(name) w Finderze")
        case .openSafari:
            switch step {
            case .upload, .encode:
                return L10n.pick("Open in Bunny Stream (Safari)", pl: "Otwórz plik w Bunny Stream (Safari)")
            case .finalize:
                return isShowcaseProject
                    ? L10n.pick("Open Showcase in Safari", pl: "Otwórz Showcase w Safari")
                    : L10n.pick("Open project in Safari", pl: "Otwórz projekt w Safari")
            case .prepare:
                return nil
            }
        }
    }

    public var pipelineStep: UploadPipelineStep? {
        guard let stage = stage?.lowercased(), !stage.isEmpty else { return nil }
        switch stage {
        case "qa", "transcode_1080p", "preparing":
            return .prepare
        case "bunny_upload", "uploading":
            return .upload
        case "bunny_encode", "encoding":
            return .encode
        case "thumbnail", "admin_attach", "onedrive", "finalizing", "done":
            return .finalize
        default:
            return nil
        }
    }

    public var stageLabel: String? {
        guard let stage = stage?.lowercased(), !stage.isEmpty else { return nil }
        switch stage {
        case "qa": return L10n.pick("QA gate", pl: "Bramka QA")
        case "transcode_1080p": return L10n.pick("1080p transcode", pl: "Transkod 1080p")
        case "bunny_upload", "uploading": return "Bunny upload"
        case "bunny_encode", "encoding": return L10n.pick("Bunny encoding", pl: "Bunny encode")
        case "thumbnail": return L10n.pick("Thumbnail", pl: "Miniatura")
        case "admin_attach": return L10n.pick("Attaching to admin", pl: "Wpinam w admin")
        case "onedrive": return "OneDrive"
        case "batch": return L10n.pick("Batch upload", pl: "Paczka wrzutowa")
        case "done": return L10n.pick("Uploaded", pl: "Wrzut gotowy")
        default: return stage
        }
    }

    public var tierLabel: String? {
        guard let tier = tier?.lowercased(), !tier.isEmpty else { return nil }
        switch tier {
        case "premium": return "Premium"
        case "standard": return "Standard"
        default: return tier
        }
    }

    public var bunnyStatusLabel: String? {
        guard let bunnyStatus else { return nil }
        switch bunnyStatus {
        case 0: return L10n.pick("status 0 (created)", pl: "status 0 (utworzony)")
        case 1: return L10n.pick("status 1 (uploaded)", pl: "status 1 (przesłany)")
        case 2: return L10n.pick("status 2 (queued)", pl: "status 2 (kolejka)")
        case 3: return L10n.pick("status 3 (encoding)", pl: "status 3 (transkod)")
        case 4: return L10n.pick("status 4 (ready)", pl: "status 4 (gotowy)")
        case 5: return L10n.pick("status 5 (error)", pl: "status 5 (błąd)")
        case 6: return L10n.pick("status 6 (failed)", pl: "status 6 (zerwany)")
        default: return "status \(bunnyStatus)"
        }
    }

    public func stallDuration(at now: Date) -> TimeInterval? {
        if isCompleted { return nil }
        if let retryNote, !retryNote.isEmpty {
            let ref = progressChangedAt ?? stageStartedAt ?? startedAt ?? now
            return max(0, now.timeIntervalSince(ref))
        }
        if let updatedAt, let stage, !stage.isEmpty,
           stage == "bunny_upload" || stage == "bunny_encode" {
            let hbGap = now.timeIntervalSince(updatedAt)
            if hbGap >= 90 {
                return hbGap
            }
        }
        guard let ref = progressChangedAt ?? stageStartedAt ?? startedAt else { return nil }
        let elapsed = now.timeIntervalSince(ref)
        guard elapsed > 0 else { return nil }

        let threshold: TimeInterval
        switch stage?.lowercased() {
        case "bunny_encode", "encoding":
            if tier?.lowercased() == "premium" {
                threshold = 90
            } else if (progress ?? 0) == 0 {
                threshold = 240
            } else {
                threshold = 360
            }
        case "bunny_upload", "uploading":
            threshold = 60
        case "onedrive":
            threshold = 120
        case "qa", "transcode_1080p", "thumbnail", "admin_attach":
            threshold = 300
        default:
            threshold = 600
        }
        return elapsed >= threshold ? elapsed : nil
    }

    public func isStalled(at now: Date) -> Bool {
        if isCompleted { return false }
        if let bunnyStatus, bunnyStatus == 5 || bunnyStatus == 6 {
            return true
        }
        return stallDuration(at: now) != nil
    }

    public func summaryDetail(at now: Date) -> String {
        if isCompleted {
            var doneParts: [String] = [L10n.pick("Ready", pl: "Gotowe")]
            if let project, !project.isEmpty {
                doneParts.append(project)
            }
            return doneParts.joined(separator: " · ")
        }
        let stalled = isStalled(at: now)
        let stallDur = stallDuration(at: now)
        var parts: [String] = []

        if let stageLabel {
            parts.append(stageLabel)
        } else if let detail, !detail.isEmpty {
            parts.append(detail)
        } else {
            parts.append(L10n.pick("Active · PID \(pid)", pl: "Aktywny · PID \(pid)"))
        }

        if let retryNote, !retryNote.isEmpty {
            parts.append(retryNote)
            return parts.joined(separator: " · ")
        }

        switch stage?.lowercased() {
        case "bunny_upload", "uploading":
            if let speedMbps, speedMbps >= 0.1 {
                parts.append(String(format: "%.0f Mbps", speedMbps))
            }
            if let sentMB, let sizeMB, sizeMB > 0 {
                parts.append("\(sentMB)/\(sizeMB) MB")
            } else if let sizeMB, sizeMB > 0 {
                parts.append("\(sizeMB) MB")
            }
        case "bunny_encode", "encoding":
            if let tierLabel {
                parts.append(tierLabel)
            }
            if let bunnyStatus, (stalled || (progress ?? 0) == 0) {
                parts.append("status \(bunnyStatus)")
            }
        default:
            if let detail, !detail.isEmpty, detail != stageLabel {
                parts.append(detail)
            } else if let sizeMB, sizeMB > 0 {
                parts.append("\(sizeMB) MB")
            }
        }

        if let parallelNote, !parallelNote.isEmpty {
            parts.append("+ \(parallelNote)")
        }

        if stalled, let stallDur, stallDur >= 60 {
            let mins = Int(stallDur) / 60
            parts.append(L10n.pick("stalled \(mins)m", pl: "stoi \(mins)m"))
        } else if stalled {
            parts.append(L10n.pick("stalled", pl: "stoi"))
        }

        return parts.joined(separator: " · ")
    }

    public func tooltipText(at now: Date) -> String {
        var lines: [String] = [label]
        if let project, !project.isEmpty {
            lines.append(L10n.pick("Project: \(project)", pl: "Projekt: \(project)"))
        }
        if let stageLabel {
            let pctPart = progress.map { " (\($0)%)" } ?? ""
            lines.append(L10n.pick("Stage: \(stageLabel)\(pctPart)", pl: "Etap: \(stageLabel)\(pctPart)"))
        }
        if let bunnyStatusLabel {
            lines.append("Bunny: \(bunnyStatusLabel)")
        }
        if let bunnyGuid, !bunnyGuid.isEmpty {
            lines.append("GUID: \(bunnyGuid)")
        }
        if let filePath, !filePath.isEmpty {
            lines.append(L10n.pick("File: \(URL(fileURLWithPath: filePath).lastPathComponent)", pl: "Plik: \(URL(fileURLWithPath: filePath).lastPathComponent)"))
        }
        if let projectURL = resolvedProjectURL {
            lines.append("\(destinationLabel): \(projectURL.absoluteString)")
        }
        if let elapsed = DurationFormatter.short(from: startedAt, now: now), !isCompleted {
            lines.append(L10n.pick("Elapsed: \(elapsed)", pl: "Czas: \(elapsed)"))
        }
        if !isCompleted {
            lines.append("PID: \(pid)")
        }
        return lines.joined(separator: "\n")
    }
}

public enum MachineGlanceMode: Sendable, Equatable {
    case needsYou(count: Int, primaryTitle: String)
    case working(activeCount: Int, summary: String)
    case allClear(completedTodayCount: Int)
}

public struct NotchEventAlert: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case threadCompleted
        case needsAction
        case needsInput
        case needsApproval
        case usageLimited
        case threadFailed

        public var headlinePL: String {
            switch self {
            case .threadCompleted: L10n.pick("Thread completed", pl: "Wątek ukończony")
            case .needsAction: L10n.pick("Needs your action", pl: "Wymaga Twojej akcji")
            case .needsInput: L10n.pick("Needs your input", pl: "Czeka na Twój input")
            case .needsApproval: L10n.pick("Needs approval", pl: "Czeka na zatwierdzenie")
            case .usageLimited: L10n.pick("Usage limit reached", pl: "Osiągnięto limit użycia")
            case .threadFailed: L10n.pick("Thread failed", pl: "Błąd w wątku")
            }
        }

        public var shortHeadlinePL: String {
            switch self {
            case .threadCompleted: L10n.pick("Completed", pl: "Ukończono")
            case .needsAction: L10n.pick("Needs you", pl: "Wymaga Ciebie")
            case .needsInput: L10n.pick("Needs input", pl: "Czeka na input")
            case .needsApproval: L10n.pick("Approval", pl: "Akceptacja")
            case .usageLimited: L10n.pick("Limited", pl: "Limit")
            case .threadFailed: L10n.pick("Failed", pl: "Błąd wątku")
            }
        }

        public var autoDismissSeconds: TimeInterval {
            switch self {
            case .threadCompleted: 10.0
            case .needsAction, .needsInput, .needsApproval, .usageLimited, .threadFailed: 20.0
            }
        }

        public var badgeKind: ThreadBadgeKind {
            switch self {
            case .threadCompleted: .done
            case .needsAction: .action
            case .needsInput: .input
            case .needsApproval: .approval
            case .usageLimited: .limited
            case .threadFailed: .failed
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let thread: T3ThreadSummary
    public let triggeredAt: Date

    public init(
        id: String = UUID().uuidString,
        kind: Kind,
        thread: T3ThreadSummary,
        triggeredAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.thread = thread
        self.triggeredAt = triggeredAt
    }
}

public enum NotchEventDetector {
    public static func detectTransition(
        previousBadges: [String: ThreadBadgeKind]?,
        currentSnapshot: DashboardSnapshot,
        now: Date = Date()
    ) -> (updatedBadges: [String: ThreadBadgeKind], alert: NotchEventAlert?) {
        var nextBadges: [String: ThreadBadgeKind] = [:]
        nextBadges.reserveCapacity(currentSnapshot.activeThreads.count + currentSnapshot.recentCompletedThreads.count)

        for thread in currentSnapshot.recentCompletedThreads {
            nextBadges[thread.id] = thread.badge
        }
        for thread in currentSnapshot.activeThreads {
            nextBadges[thread.id] = thread.badge
        }

        guard let prev = previousBadges else {
            return (nextBadges, nil)
        }

        // 1. Najwyższy priorytet: wątek właśnie przeszedł w stan wymagający akcji, inputu, akceptacji, osiągnął limit lub zgłosił błąd
        for thread in currentSnapshot.activeThreads {
            let oldBadge = prev[thread.id]
            guard oldBadge != thread.badge else { continue }
            switch thread.badge {
            case .action:
                return (nextBadges, NotchEventAlert(kind: .needsAction, thread: thread, triggeredAt: now))
            case .input:
                return (nextBadges, NotchEventAlert(kind: .needsInput, thread: thread, triggeredAt: now))
            case .approval:
                return (nextBadges, NotchEventAlert(kind: .needsApproval, thread: thread, triggeredAt: now))
            case .limited:
                return (nextBadges, NotchEventAlert(kind: .usageLimited, thread: thread, triggeredAt: now))
            case .failed:
                return (nextBadges, NotchEventAlert(kind: .threadFailed, thread: thread, triggeredAt: now))
            default:
                break
            }
        }

        // 2. Wątek właśnie zakończył pracę (thread completed: working/preparing/waiting -> done)
        let allCandidates = currentSnapshot.activeThreads + currentSnapshot.recentCompletedThreads
        for thread in allCandidates where thread.badge == .done {
            if let oldBadge = prev[thread.id] {
                if oldBadge.isActivelyRunning {
                    return (nextBadges, NotchEventAlert(kind: .threadCompleted, thread: thread, triggeredAt: now))
                }
            } else if now.timeIntervalSince(thread.updatedAt) <= 15.0 {
                return (nextBadges, NotchEventAlert(kind: .threadCompleted, thread: thread, triggeredAt: now))
            }
        }

        return (nextBadges, nil)
    }
}

public struct RemoteEnvironmentSnapshot: Sendable, Equatable {
    public let environmentId: String
    public let label: String
    public let snapshot: DashboardSnapshot

    public init(environmentId: String, label: String, snapshot: DashboardSnapshot) {
        self.environmentId = environmentId
        self.label = label
        self.snapshot = snapshot
    }
}

public struct DashboardSnapshot: Sendable, Equatable, Codable {
    public let capturedAt: Date
    public let environmentId: String
    public let resolveEnvironmentId: String?
    public let activeThreads: [T3ThreadSummary]
    public let recentCompletedThreads: [T3ThreadSummary]
    public let completedTodayCount: Int
    public let resolve: ResolveQueueSnapshot
    public let gpu: GPUQueueSnapshot
    public let uploads: [UploadActivity]

    public init(
        capturedAt: Date = Date(),
        environmentId: String = "",
        resolveEnvironmentId: String? = nil,
        activeThreads: [T3ThreadSummary] = [],
        recentCompletedThreads: [T3ThreadSummary] = [],
        completedTodayCount: Int = 0,
        resolve: ResolveQueueSnapshot = ResolveQueueSnapshot(),
        gpu: GPUQueueSnapshot = GPUQueueSnapshot(),
        uploads: [UploadActivity] = []
    ) {
        self.capturedAt = capturedAt
        self.environmentId = environmentId
        self.resolveEnvironmentId = resolveEnvironmentId
        self.activeThreads = activeThreads
        self.recentCompletedThreads = recentCompletedThreads
        self.completedTodayCount = completedTodayCount
        self.resolve = resolve
        self.gpu = gpu
        self.uploads = uploads
    }

    public var effectiveResolveEnvironmentId: String {
        if let rev = resolveEnvironmentId, !rev.isEmpty {
            return rev
        }
        return environmentId
    }

    /// Scala lokalny snapshot (np. MacBook Pro) z jednym zdalnym snapshotem Studio.
    public static func merged(
        local: DashboardSnapshot,
        remote: DashboardSnapshot?,
        remoteLabel: String = "Remote"
    ) -> DashboardSnapshot {
        guard let remote, !remote.environmentId.isEmpty else {
            return local
        }
        return merged(
            local: local,
            remotes: [RemoteEnvironmentSnapshot(environmentId: remote.environmentId, label: remoteLabel, snapshot: remote)]
        )
    }

    /// Scala lokalny snapshot z dowolną liczbą zdalnych environmentów (np. T3 Code Desktop cache + opcjonalny SSH host).
    /// Wcześniejsze pozycje w `remotes` mają pierwszeństwo dla tego samego `environmentId`.
    public static func merged(
        local: DashboardSnapshot,
        remotes: [RemoteEnvironmentSnapshot]
    ) -> DashboardSnapshot {
        var uniqueRemotes: [RemoteEnvironmentSnapshot] = []
        var seenEnvs = Set<String>()
        if !local.environmentId.isEmpty {
            seenEnvs.insert(local.environmentId)
        }
        for r in remotes {
            let envId = r.environmentId.isEmpty ? r.snapshot.environmentId : r.environmentId
            guard !envId.isEmpty, seenEnvs.insert(envId).inserted else { continue }
            uniqueRemotes.append(r)
        }
        guard !uniqueRemotes.isEmpty else { return local }

        var seenActive = Set<String>()
        var mergedActive: [T3ThreadSummary] = []
        mergedActive.reserveCapacity(local.activeThreads.count + uniqueRemotes.reduce(0) { $0 + $1.snapshot.activeThreads.count })

        for t in local.activeThreads {
            let key = "\(t.environmentId)|\(t.id)"
            if seenActive.insert(key).inserted {
                mergedActive.append(t)
            }
        }
        for remote in uniqueRemotes {
            for t in remote.snapshot.activeThreads {
                let key = "\(t.environmentId)|\(t.id)"
                if seenActive.insert(key).inserted {
                    mergedActive.append(t.withSourceHostLabel(remote.label))
                }
            }
        }
        mergedActive.sort { lhs, rhs in
            if lhs.badge.sortRank != rhs.badge.sortRank {
                return lhs.badge.sortRank < rhs.badge.sortRank
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        var seenSettled = Set<String>()
        var mergedSettled: [T3ThreadSummary] = []
        mergedSettled.reserveCapacity(local.recentCompletedThreads.count + uniqueRemotes.reduce(0) { $0 + $1.snapshot.recentCompletedThreads.count })
        for t in local.recentCompletedThreads {
            let key = "\(t.environmentId)|\(t.id)"
            if seenSettled.insert(key).inserted {
                mergedSettled.append(t)
            }
        }
        for remote in uniqueRemotes {
            for t in remote.snapshot.recentCompletedThreads {
                let key = "\(t.environmentId)|\(t.id)"
                if seenSettled.insert(key).inserted {
                    mergedSettled.append(t.withSourceHostLabel(remote.label))
                }
            }
        }
        mergedSettled.sort { $0.updatedAt > $1.updatedAt }
        if mergedSettled.count > 10 {
            mergedSettled = Array(mergedSettled.prefix(10))
        }

        // Zasoby Resolve i GPU: lokalne mają pierwszeństwo, w przeciwnym razie pierwszy zdalny host z aktywnym stanem/historią kolejek
        func hasResolveInfo(_ resolve: ResolveQueueSnapshot) -> Bool {
            if resolve.isBusyOrReserved || !resolve.tickets.isEmpty || !resolve.activeExports.isEmpty {
                return true
            }
            if case .free(let last, _) = resolve.state, let last, !last.isEmpty {
                return true
            }
            return false
        }

        var mergedResolve = local.resolve
        var mergedResolveEnv = local.effectiveResolveEnvironmentId
        if !hasResolveInfo(local.resolve),
           let remoteWithResolve = uniqueRemotes.first(where: { hasResolveInfo($0.snapshot.resolve) }) {
            mergedResolve = remoteWithResolve.snapshot.resolve
            mergedResolveEnv = remoteWithResolve.snapshot.effectiveResolveEnvironmentId
        }

        var mergedGPU = local.gpu
        if !local.gpu.isBusy && local.gpu.waitingTickets.isEmpty,
           let remoteWithGPU = uniqueRemotes.first(where: { $0.snapshot.gpu.isBusy || !$0.snapshot.gpu.waitingTickets.isEmpty }) {
            mergedGPU = remoteWithGPU.snapshot.gpu
        }

        var mergedUploads = local.uploads.map { up in
            up.environmentId == nil && !local.environmentId.isEmpty ? up.withEnvironmentId(local.environmentId) : up
        }
        var maxCaptured = local.capturedAt
        var totalCompletedToday = local.completedTodayCount
        for remote in uniqueRemotes {
            let remEnv = remote.environmentId.isEmpty ? remote.snapshot.environmentId : remote.environmentId
            mergedUploads.append(contentsOf: remote.snapshot.uploads.map { $0.withEnvironmentId(remEnv) })
            if remote.snapshot.capturedAt > maxCaptured {
                maxCaptured = remote.snapshot.capturedAt
            }
            totalCompletedToday += remote.snapshot.completedTodayCount
        }

        return DashboardSnapshot(
            capturedAt: maxCaptured,
            environmentId: local.environmentId.isEmpty ? (uniqueRemotes.first?.environmentId ?? "") : local.environmentId,
            resolveEnvironmentId: mergedResolveEnv,
            activeThreads: mergedActive,
            recentCompletedThreads: mergedSettled,
            completedTodayCount: totalCompletedToday,
            resolve: mergedResolve,
            gpu: mergedGPU,
            uploads: mergedUploads
        )
    }

    public func encodeNDJSONLine() -> Data? {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard var data = try? enc.encode(self) else { return nil }
        data.append(0x0A)
        return data
    }

    public static func decodeNDJSONLine(_ data: Data) -> DashboardSnapshot? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(DashboardSnapshot.self, from: data)
    }

    /// Porównuje zawartość widoczną w UI z pominięciem samego znacznika czasu `capturedAt`.
    public func hasSameVisibleContent(as other: DashboardSnapshot) -> Bool {
        environmentId == other.environmentId
            && resolveEnvironmentId == other.resolveEnvironmentId
            && activeThreads == other.activeThreads
            && recentCompletedThreads == other.recentCompletedThreads
            && completedTodayCount == other.completedTodayCount
            && resolve == other.resolve
            && gpu == other.gpu
            && uploads == other.uploads
    }

    /// Czy którykolwiek widoczny licznik pokazuje sekundy (<60s) i wymaga częstszego odświeżenia zegara.
    public func hasSubMinuteTimers(at now: Date) -> Bool {
        if resolve.hasSecondLevelCountdown { return true }
        if case .busy(_, _, _, let start?, _) = resolve.state, now.timeIntervalSince(start) < 60 {
            return true
        }
        if let gpuStart = gpu.activeJob?.startedAt, now.timeIntervalSince(gpuStart) < 60 {
            return true
        }
        for u in activeUploads {
            if let s = u.startedAt, now.timeIntervalSince(s) < 60 {
                return true
            }
        }
        for t in activeThreads {
            if let s = t.startedAt, now.timeIntervalSince(s) < 60 {
                return true
            }
        }
        return false
    }

    public var attentionThreads: [T3ThreadSummary] {
        activeThreads.filter(\.badge.needsUserAttention)
    }

    public var runningThreads: [T3ThreadSummary] {
        activeThreads.filter(\.badge.isActivelyRunning)
    }

    public var totalQueuedItemsCount: Int {
        resolve.tickets.count + gpu.waitingTickets.count
    }

    public var unsettledDoneThreads: [T3ThreadSummary] {
        activeThreads.filter { $0.badge == .done && !$0.isSettled }
    }

    /// Pokazuje sekcję lokalnych kolejek (Resolve / GPU / Uploads) wyłącznie na maszynach, które z nich korzystają.
    public var hasResourceQueuesToDisplay: Bool {
        if resolve.isBusyOrReserved || !resolve.tickets.isEmpty || !resolve.activeExports.isEmpty {
            return true
        }
        if case .free(let lastProject, _) = resolve.state, let lastProject, !lastProject.isEmpty {
            return true
        }
        return gpu.isBusy || !gpu.waitingTickets.isEmpty || !uploads.isEmpty
    }

    public var activeUploads: [UploadActivity] {
        uploads.filter { !$0.isCompleted }
    }

    public var completedUploads: [UploadActivity] {
        uploads.filter(\.isCompleted)
    }

    public var isCompletelyIdle: Bool {
        runningThreads.isEmpty
            && attentionThreads.isEmpty
            && !resolve.isBusyOrReserved
            && resolve.tickets.isEmpty
            && resolve.activeExports.isEmpty
            && !gpu.isBusy
            && gpu.waitingTickets.isEmpty
            && activeUploads.isEmpty
    }

    public var glanceMode: MachineGlanceMode {
        let attention = attentionThreads
        if let first = attention.first {
            return .needsYou(count: attention.count, primaryTitle: Self.compactTitle(first.title))
        }

        var parts: [String] = []
        let running = runningThreads
        let ongoingUploads = activeUploads
        if let first = running.first {
            parts.append(Self.compactTitle(first.title))
        }
        if let proj = resolve.activeProjectLabel, parts.isEmpty {
            parts.append("Resolve: \(Self.compactTitle(proj))")
        }
        if let job = gpu.activeJob, parts.isEmpty {
            parts.append("GPU: \(Self.compactTitle(job.name))")
        }
        if let exp = resolve.activeExports.first, parts.isEmpty {
            parts.append(L10n.pick("Export: \(Self.compactTitle(exp.name))", pl: "Eksport: \(Self.compactTitle(exp.name))"))
        }
        if let up = ongoingUploads.first, parts.isEmpty {
            parts.append(L10n.pick("Upload: \(Self.compactTitle(up.label))", pl: "Wrzut: \(Self.compactTitle(up.label))"))
        }

        let workUnits = running.count
            + (running.isEmpty && resolve.isBusyOrReserved ? 1 : 0)
            + (running.isEmpty && gpu.isBusy ? 1 : 0)
            + resolve.activeExports.count
            + ongoingUploads.count

        if workUnits > 0 || totalQueuedItemsCount > 0 {
            let summary = parts.first ?? (totalQueuedItemsCount > 0 ? L10n.pick("Queue (\(totalQueuedItemsCount))", pl: "Kolejka (\(totalQueuedItemsCount))") : L10n.pick("Running", pl: "W toku"))
            return .working(activeCount: max(1, running.count), summary: summary)
        }

        return .allClear(completedTodayCount: completedTodayCount)
    }

    public static func compactTitle(_ raw: String, maxLength: Int = 28) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: maxLength - 1)
        return String(trimmed[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }
}

public enum DurationFormatter {
    public static func short(from start: Date?, now: Date = Date()) -> String? {
        guard let start else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin == 0 ? "\(hours)h" : "\(hours)h \(remMin)m"
    }
}

public struct NotchDisplayGeometry: Sendable, Equatable {
    public let closedHeight: Double
    public let hardwareNotchWidth: Double

    public init(closedHeight: Double = 30, hardwareNotchWidth: Double = 0) {
        self.closedHeight = closedHeight
        self.hardwareNotchWidth = max(0, hardwareNotchWidth)
    }

    public var hasHardwareNotch: Bool {
        hardwareNotchWidth >= 60
    }

    public var expandedWidth: Double {
        hasHardwareNotch ? max(500, hardwareNotchWidth + 280) : 468
    }

    public var canvasWidth: Double {
        max(540, expandedWidth + 64)
    }

    public var compactLeftWingWidth: Double {
        26
    }

    public static func resolve(
        safeAreaTop: Double,
        menuBarHeight: Double,
        auxLeftMaxX: Double?,
        auxRightMinX: Double?
    ) -> NotchDisplayGeometry {
        if safeAreaTop > 0, let leftMax = auxLeftMaxX, let rightMin = auxRightMinX, rightMin > leftMax {
            let alignedHeight = menuBarHeight > safeAreaTop
                ? min(menuBarHeight, safeAreaTop + 0.5)
                : safeAreaTop
            return NotchDisplayGeometry(
                closedHeight: max(30, alignedHeight),
                hardwareNotchWidth: rightMin - leftMax
            )
        }
        let h = menuBarHeight > 0 ? min(36, max(28, menuBarHeight)) : 30
        return NotchDisplayGeometry(closedHeight: h, hardwareNotchWidth: 0)
    }
}

public enum NotchDrawerContent {
    /// Szuflada wysunięta samym alertem (bez hovera, kliknięcia i pinu) pokazuje tylko ten jeden wątek, bez listy.
    public static func showsAlertOnly(
        hasAlert: Bool,
        isHovered: Bool,
        isClickExpanded: Bool,
        isEventExpanded: Bool,
        isPinned: Bool
    ) -> Bool {
        hasAlert && isEventExpanded && !isHovered && !isClickExpanded && !isPinned
    }
}

public enum NotchFullscreenPolicy {
    /// Typ Space pełnoekranowego w SkyLight (`CGSSpaceGetType`); zwykły pulpit = 0.
    public static let fullscreenSpaceType: Int32 = 4

    /// W fullscreenie Notch jest niewidoczny, dopóki kursor fizycznie nad nim nie stoi albo nie wpadnie alert wątku.
    /// Celowo pozycja kursora, a nie flagi hover/klik szuflady: zawieszona flaga (Studio 04.12.2026) pokazywała Notch na filmie.
    public static func hidesNotch(isFullscreen: Bool, isPointerOverNotch: Bool, isEventExpanded: Bool) -> Bool {
        isFullscreen && !isPointerOverNotch && !isEventExpanded
    }

    /// Okno bez ramki na cały ekran (z paskiem menu), np. Cinema Viewer w Resolve. Zmaksymalizowane okno zaczyna się pod paskiem menu, więc się nie łapie.
    public static func coversWholeScreen(window: CGRect, screen: CGRect) -> Bool {
        window.insetBy(dx: -1, dy: -1).contains(screen)
    }
}

public enum NotchCardElevation {
    /// Szuflada wychodzi nad aktywne okno podczas aktywnej interakcji (hover, kliknięcie, świeży alert sesji),
    /// natomiast gdy widok jest wyłącznie przypięty w tle bez kursora na Notchu, schodzi pod aktywne okno.
    public static func shouldFloatAboveWindows(
        isHovered: Bool,
        isClickExpanded: Bool,
        isEventExpanded: Bool,
        isPinned: Bool
    ) -> Bool {
        if isHovered || isClickExpanded || isEventExpanded {
            return true
        }
        return !isPinned
    }
}

/// Pure gesture physics for left-swipe-to-settle on completed threads.
public enum SwipeToSettlePhysics {
    public static let commitThreshold: CGFloat = 76
    public static let maxUnresistedTravel: CGFloat = 116
    public static let minFlickDistance: CGFloat = 24
    public static let flickProjectedThreshold: CGFloat = 96
    public static let minFlickVelocity: Double = -180

    public static func isEligible(badge: ThreadBadgeKind, isSettledRow: Bool, canSettle: Bool) -> Bool {
        badge == .done && !isSettledRow && canSettle
    }

    /// Applies progressive boundary resistance past 0 (right edge) and past `-maxUnresistedTravel` (left overshoot).
    public static func rubberBand(_ rawOffset: CGFloat) -> CGFloat {
        if rawOffset > 0 {
            let dim: CGFloat = 32
            let c: CGFloat = 0.25
            return (rawOffset * dim * c) / (dim + c * rawOffset)
        }
        if rawOffset < -maxUnresistedTravel {
            let overshoot = -rawOffset - maxUnresistedTravel
            let dim: CGFloat = 140
            let c: CGFloat = 0.45
            return -maxUnresistedTravel - (overshoot * dim * c) / (dim + c * overshoot)
        }
        return rawOffset
    }

    /// 0...1 reveal progress toward the commit detent.
    public static func progress(offset: CGFloat) -> CGFloat {
        min(1, max(0, -offset / commitThreshold))
    }

    public static func isArmed(offset: CGFloat) -> Bool {
        offset <= -commitThreshold
    }

    /// Apple's exponential momentum projection from *Designing Fluid Interfaces* (WWDC 2018).
    public static func project(velocityPxPerSec: Double, decelerationRate: Double = 0.99) -> Double {
        (velocityPxPerSec / 1000.0) * decelerationRate / (1.0 - decelerationRate)
    }

    public static func shouldCommit(offset: CGFloat, velocityPxPerSec: Double, cancelled: Bool) -> Bool {
        guard !cancelled else { return false }
        if isArmed(offset: offset) {
            return true
        }
        if offset <= -minFlickDistance && velocityPxPerSec <= minFlickVelocity {
            let projected = Double(offset) + project(velocityPxPerSec: velocityPxPerSec)
            return projected <= -Double(flickProjectedThreshold)
        }
        return false
    }
}

/// Splits unsettled completed threads into fresh (< 24h, shown inline in Active)
/// and older (>= 24h, folded into a collapsible "Older done" section).
public enum CompletedFreshnessPolicy {
    public static let recentDoneWindowSeconds: TimeInterval = 24 * 60 * 60

    public static func isStaleUnsettledDone(
        _ thread: T3ThreadSummary,
        now: Date,
        window: TimeInterval = recentDoneWindowSeconds
    ) -> Bool {
        guard thread.badge == .done, !thread.isSettled else { return false }
        let completedAt = thread.startedAt ?? thread.updatedAt
        return now.timeIntervalSince(completedAt) >= window
    }

    public static func partitionActiveThreads(
        _ threads: [T3ThreadSummary],
        now: Date,
        window: TimeInterval = recentDoneWindowSeconds,
        keepInlineIds: Set<String> = []
    ) -> (primary: [T3ThreadSummary], olderDone: [T3ThreadSummary]) {
        var primary: [T3ThreadSummary] = []
        var olderDone: [T3ThreadSummary] = []
        primary.reserveCapacity(threads.count)
        for thread in threads {
            if !keepInlineIds.contains(thread.id) && isStaleUnsettledDone(thread, now: now, window: window) {
                olderDone.append(thread)
            } else {
                primary.append(thread)
            }
        }
        return (primary, olderDone)
    }
}

/// Stan bramki kursora i kliknięć używany poza wątkiem głównym, żeby unikać zbędnych hopów na MainActor.
public struct PointerGateState: Sendable, Equatable {
    public var combinedZone: CGRect
    public var activeZoneMinY: CGFloat
    public var mustTrackExit: Bool
    public var hasTransientExpansion: Bool
    public var isPinned: Bool

    public init(
        combinedZone: CGRect = .zero,
        activeZoneMinY: CGFloat = 0,
        mustTrackExit: Bool = false,
        hasTransientExpansion: Bool = false,
        isPinned: Bool = false
    ) {
        self.combinedZone = combinedZone
        self.activeZoneMinY = activeZoneMinY
        self.mustTrackExit = mustTrackExit
        self.hasTransientExpansion = hasTransientExpansion
        self.isPinned = isPinned
    }

    public func shouldTrackMove(at mouse: CGPoint) -> Bool {
        mustTrackExit || (mouse.y >= activeZoneMinY && combinedZone.contains(mouse))
    }

    public var shouldHandleExternalClick: Bool {
        hasTransientExpansion || isPinned
    }
}
