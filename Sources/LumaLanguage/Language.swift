import Foundation

/// Pick the presentation language once per launch, like AppKit. Do not
/// translate storage keys, command names, profile data or hardware IDs.
public enum L10n {
    public static let language: String = {
        if let value = ProcessInfo.processInfo.environment["LUMADECK_LANGUAGE"], ["en", "ru"].contains(value) {
            return value
        }
        let preferred = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return resolve(preferred)
    }()

    public static func resolve(_ preferences: [String]) -> String {
        for tag in preferences {
            switch tag.lowercased().split(omittingEmptySubsequences: true, whereSeparator: { $0 == "-" || $0 == "_" })
                .first
            {
            case "en": return "en"
            case "ru": return "ru"
            default: continue
            }
        }
        return "en"
    }

    public static let isEnglish = language == "en"

    /// Lazy expressions allow idiomatic word order and independent
    /// interpolation without evaluating the unused branch.
    public static func text(_ russian: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        isEnglish ? english() : russian()
    }
}
