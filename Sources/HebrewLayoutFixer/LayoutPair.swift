import Foundation

enum ConversionDirection {
    /// Typed in the first layout, meant for the second ("akuo" → "שלום"), and the other way round.
    case toSecond, toFirst
}

/// The two keyboard layouts being fixed. When one of them is Latin, it is `first`.
final class LayoutPair {
    let first: KeyboardLayout
    let second: KeyboardLayout
    private let toSecond: [String: String]
    private let toFirst: [String: String]
    lazy var dictionaries = Dictionaries(first: first, second: second)

    /// nil when the two share letters (English/French, Russian/Ukrainian): a word typed
    /// in the wrong one looks almost the same, so there is nothing reliable to fix.
    init?(_ a: KeyboardLayout, _ b: KeyboardLayout) {
        guard a.letters.isDisjoint(with: b.letters) else { return nil }
        let (first, second) = b.letters.contains("a") ? (b, a) : (a, b)
        self.first = first
        self.second = second

        var forward: [String: String] = [:], back: [String: String] = [:]
        func add(_ strokes: [KeyboardLayout.Stroke]) {
            let x = first.type(strokes), y = second.type(strokes)
            guard !x.isDead, !y.isDead, !x.text.isEmpty, !y.text.isEmpty,
                  // Two keys count as one only when they make one accented letter.
                  strokes.count == 1 || min(x.text.unicodeScalars.count, y.text.unicodeScalars.count) == 1 else { return }
            if forward[x.text] == nil { forward[x.text] = y.text }
            if back[y.text] == nil { back[y.text] = x.text }
        }
        let isLetter = { (text: String) in text.unicodeScalars.contains(where: \.isLetter) }
        for stroke in KeyboardLayout.strokes {
            let x = first.type([stroke]), y = second.type([stroke])
            if x.isDead || y.isDead {
                // An accent key: it counts together with the letter after it (Greek ";a" is "ά").
                for next in KeyboardLayout.strokes where isLetter(first.type([next]).text) { add([stroke, next]) }
            } else if !stroke.shift {
                if KeyboardLayout.mainKeys.contains(stroke.key) || isLetter(x.text) || isLetter(y.text) { add([stroke]) }
            } else if isLetter(x.text) {
                // A capital is the Shift letter where there is one (Russian П, Arabic أ), else the plain letter.
                let isOneLetter = isLetter(y.text) && y.text.precomposedStringWithCanonicalMapping.unicodeScalars.count == 1
                let plain = second.type([.init(key: stroke.key, shift: false)]).text
                forward[x.text] = forward[x.text] ?? (isOneLetter ? y.text : plain)
                if isOneLetter, back[y.text] == nil { back[y.text] = x.text }
            } else if second.language != "he", !"(){}[]<>".contains(y.text) {
                add([stroke]) // punctuation that sits on another key (Russian "." is Shift-7)
            }
        }
        // The plain apostrophe comes from the other Hebrew layout variant.
        if second.language == "he" {
            for geresh in ["'", "\u{05F3}"] where back[geresh] == nil { back[geresh] = "w" }
        }
        toSecond = forward
        toFirst = back
    }

    func layout(after direction: ConversionDirection) -> KeyboardLayout { direction == .toSecond ? second : first }

    // MARK: - Converting text

    func convert(_ text: String, _ direction: ConversionDirection) -> String { map(text, direction).text }

    /// `isComplete` = every character exists in the typed layout (or is the same in both).
    /// `splitting`: read "لا" as two keys (gh) rather than the single key that types both (b).
    func map(_ text: String, _ direction: ConversionDirection, splitting: Bool = false) -> (text: String, isComplete: Bool) {
        let table = direction == .toSecond ? toSecond : toFirst
        let scalars = Array(text.unicodeScalars)
        var result = "", isComplete = true, i = 0
        while i < scalars.count {
            if !splitting, i + 1 < scalars.count,
               let mapped = table[String(scalars[i]) + String(scalars[i + 1])] {
                result += mapped
                i += 2
                continue
            }
            let one = String(scalars[i])
            if let mapped = table[one] { result += mapped } else {
                result += one
                if !Self.passthrough.contains(one) { isComplete = false }
            }
            i += 1
        }
        return (result, isComplete)
    }

    /// Characters that may sit next to a word in any layout ("akuo?").
    static let passthrough: Set<String> = ["?", "!", ":", "-", "\""]

    func hasLetters(of layout: KeyboardLayout, in text: String) -> Bool { text.unicodeScalars.contains(where: layout.owns) }

    /// The direction that fixes most of the text. nil = no letters, or a tie.
    func detectDirection(for text: String) -> ConversionDirection? {
        let a = text.unicodeScalars.filter(first.owns).count, b = text.unicodeScalars.filter(second.owns).count
        return a == b ? nil : a > b ? .toSecond : .toFirst
    }

    // MARK: - Choosing the pair (main thread)

    private static let defaultsKey = "layoutPair"
    private(set) static var available: [LayoutPair] = []
    private(set) static var current: LayoutPair?

    var id: String { first.id + "|" + second.id }

    /// Language names in the menu's language: "עברית ⇄ אנגלית".
    var name: String {
        let names = [first, second].map { L10n.locale.localizedString(forIdentifier: $0.language) ?? $0.language }
        return names.joined(separator: " ⇄ ")
    }

    /// Reads the keyboards turned on in System Settings. The saved choice wins, then the first pair.
    static func reload() {
        let layouts = KeyboardLayout.installed()
        available = layouts.indices.flatMap { i in layouts[(i + 1)...].compactMap { LayoutPair(layouts[i], $0) } }
        let saved = UserDefaults.standard.string(forKey: defaultsKey)
        current = available.first { $0.id == saved } ?? available.first
        Log.write("LayoutPair: \(available.count) pair(s), using \(current?.id ?? "none"), dictionaries ok=\(current?.dictionaries.areReliable ?? false)")
    }

    static func choose(_ pair: LayoutPair) {
        UserDefaults.standard.set(pair.id, forKey: defaultsKey)
        current = pair
    }
}
