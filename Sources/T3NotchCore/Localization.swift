import Foundation

public enum L10n {
    public static let isPolish: Bool = {
        if let override = ProcessInfo.processInfo.environment["T3NOTCH_LANG"]?.lowercased() {
            if override.hasPrefix("en") { return false }
            if override.hasPrefix("pl") { return true }
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("pl") ?? false
    }()

    public static func pick(_ en: String, pl: String) -> String {
        isPolish ? pl : en
    }
}
