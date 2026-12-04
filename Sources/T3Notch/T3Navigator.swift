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
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            running.activate(options: [.activateAllWindows])
            return
        }
        if let appURL = findT3ApplicationURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
        }
    }
}
