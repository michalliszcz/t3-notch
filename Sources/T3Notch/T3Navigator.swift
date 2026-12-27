import AppKit
import Foundation
import T3NotchCore

@MainActor
enum T3Navigator {
    static let bundleIdentifier = "com.t3tools.t3code"
    static let candidateAppPaths = [
        "/Applications/T3 Code (Beta).app",
        "/Applications/T3 Code.app",
    ]

    static func findT3ApplicationURL() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return url
        }
        for path in candidateAppPaths where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func openThread(environmentId: String, threadId: String) {
        let env = environmentId.isEmpty ? "local" : environmentId
        guard let url = T3DeepLink.appURL(environmentId: env, threadId: threadId) else {
            activateT3Code()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let appURL = findT3ApplicationURL() {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
        }
    }

    static func openThread(_ thread: T3ThreadSummary) {
        openThread(environmentId: thread.environmentId, threadId: thread.id)
    }

    static func activateT3Code() {
        if let appURL = findT3ApplicationURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if error != nil {
                    Task { @MainActor in
                        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                            .first?.activate(options: [.activateAllWindows])
                    }
                }
            }
            return
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            running.activate(options: [.activateAllWindows])
        }
    }

    static func revealInFinder(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.isEmpty, FileManager.default.fileExists(atPath: expanded) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
            .first?.activate(options: [.activateAllWindows])
    }

    static func openInSafari(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
            ?? (FileManager.default.fileExists(atPath: "/Applications/Safari.app")
                ? URL(fileURLWithPath: "/Applications/Safari.app")
                : nil)
        if let safariURL {
            NSWorkspace.shared.open([url], withApplicationAt: safariURL, configuration: config) { app, _ in
                Task { @MainActor in
                    app?.activate(options: [.activateAllWindows])
                }
            }
        } else {
            NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
        }
    }

    static func performUploadAction(_ action: UploadStepAction) {
        switch action {
        case .revealFile(let path):
            revealInFinder(path: path)
        case .openSafari(let url):
            openInSafari(url)
        }
    }
}
