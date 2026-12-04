import Foundation

/// The menu is in Hebrew on Macs that list Hebrew among their languages, in English elsewhere.
enum L10n {
    static let isHebrew = Locale.preferredLanguages.contains { $0.hasPrefix("he") }
    static let locale = Locale(identifier: isHebrew ? "he" : "en")
    static func text(_ hebrew: String, _ english: String) -> String { isHebrew ? hebrew : english }
}
