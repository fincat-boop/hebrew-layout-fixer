import Cocoa

/// macOS's built-in spell checker for the pair's two languages. Main thread only.
final class Dictionaries {
    private let firstLanguage: String?, secondLanguage: String?
    private let samples: [(language: String?, words: [String])]
    private var isProven = false
    private var lastCheck = Date.distantPast

    init(first: KeyboardLayout, second: KeyboardLayout) {
        let available = NSSpellChecker.shared.availableLanguages
        func dictionary(for layout: KeyboardLayout) -> String? {
            available.first { $0 == layout.language } ?? available.first { $0.hasPrefix(layout.language + "_") }
        }
        firstLanguage = dictionary(for: first)
        secondLanguage = dictionary(for: second)
        samples = [(firstLanguage, Self.gibberish(first)), (secondLanguage, Self.gibberish(second))]
    }

    func isWord(_ word: String, in direction: ConversionDirection) -> Bool {
        Self.check(word, direction == .toSecond ? secondLanguage : firstLanguage)
    }

    /// A language whose dictionary isn't on this Mac accepts anything, so auto-fix would guess.
    /// Only a good answer is final: right after login the checker may not be up yet.
    var areReliable: Bool {
        if isProven { return true }
        guard Date().timeIntervalSince(lastCheck) > 60 else { return false }
        lastCheck = Date()
        isProven = samples.allSatisfy { language, words in
            words.filter { Self.check($0, language) }.count <= words.count / 3
        }
        return isProven
    }

    private static func check(_ word: String, _ language: String?) -> Bool {
        guard let language else { return true }
        return NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
        ).location == NSNotFound
    }

    /// Twelve made-up 7-letter words, the same ones every time.
    private static func gibberish(_ layout: KeyboardLayout) -> [String] {
        let letters = layout.letters.sorted { $0.value < $1.value }
        return (1...12).map { n in
            String(String.UnicodeScalarView((1...7).map { letters[(n * 7919 + $0 * $0 * 31 + n * $0 * 13) % letters.count] }))
        }
    }
}

/// How one word reads on its own.
struct Reading {
    let converted: String
    let direction: ConversionDirection
    /// The converted word is a real word in the other language.
    let targetIsWord: Bool
    /// The typed word is itself a real word in its own language.
    let sourceIsWord: Bool
    /// In neither dictionary, but looks like the second language typed on the first one's keys.
    let couldBeSlang: Bool

    /// Above 0 = typed in the wrong layout, below 0 = fine as typed, 0 = can't tell.
    var score: Int {
        if targetIsWord != sourceIsWord { return targetIsWord ? 2 : -2 }
        if targetIsWord || couldBeSlang { return 0 }
        return direction == .toSecond ? -2 : 0
    }
}

extension LayoutPair {
    /// nil = can't be a wrong-layout word at all (mixed scripts, digits, too long).
    func reading(for word: String) -> Reading? {
        guard word.count <= 30 else { return nil }
        let inFirst = hasLetters(of: first, in: word), inSecond = hasLetters(of: second, in: word)
        guard inFirst != inSecond else { return nil }
        let direction: ConversionDirection = inFirst ? .toSecond : .toFirst
        let back: ConversionDirection = inFirst ? .toFirst : .toSecond

        var (converted, isComplete) = map(word, direction)
        guard isComplete else { return nil }
        func isTarget(_ text: String) -> Bool {
            let target = Self.trimmed(text)
            // The Hebrew dictionary accepts almost anything with a geresh as an abbreviation.
            return !target.isEmpty && !(second.language == "he" && target.contains("\u{05F3}"))
                && dictionaries.isWord(Self.uncapitalized(target), in: direction)
        }
        var targetIsWord = isTarget(converted)
        if !targetIsWord {
            let split = map(word, direction, splitting: true).text
            if split != converted, isTarget(split) { (converted, targetIsWord) = (split, true) }
        }
        // The source may shrink when trimmed: "ch," is "בית", the comma key being ת.
        let source = Self.trimmed(word).lowercased()
        let sourceIsWord = !source.isEmpty && dictionaries.isWord(source, in: back)
            && !(direction == .toSecond && isFalseEnglish(source, typed: word))
        return Reading(converted: converted, direction: direction, targetIsWord: targetIsWord, sourceIsWord: sourceIsWord,
                       couldBeSlang: direction == .toSecond && !targetIsWord && !sourceIsWord && looksLikeSecond(source, converted))
    }

    /// Typed with Shift held: capitals only ("DEPLOY", "API", "S3"). Where the other language has
    /// no capitals (Hebrew, Arabic) that's English on purpose, so it's never converted.
    func isShifted(_ word: String) -> Bool {
        guard !second.hasCapitals else { return false }
        let core = word.filter { !Self.passthrough.contains(String($0)) }
        return core.contains { $0.isASCII && $0.isUppercase }
            && core.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    /// Rules out names ("spotify"), which no dictionary knows either.
    private func looksLikeSecond(_ source: String, _ converted: String) -> Bool {
        guard second.language == "he" else { return !source.contains { "aeiouy".contains($0) } }
        // Final letters (ךםןףץ) only end a word, and כ/מ/נ never do.
        let letters = converted.unicodeScalars.filter(second.owns).map(Character.init)
        guard let last = letters.last else { return false }
        return !letters.dropLast().contains { "ךםןףץ".contains($0) } && !"כמנ".contains(last)
    }

    /// What the English dictionary accepts but nobody types as a word: single letters, ",i".
    /// In Hebrew also very common words: "tbh" אני, "fi" כן, "chi" בין, "ku" לו.
    private func isFalseEnglish(_ source: String, typed: String) -> Bool {
        guard first.language == "en" else { return false }
        return (source.count == 1 && !["a", "i"].contains(source)) || typed.hasPrefix(",")
            || (second.language == "he" && ["tbh", "fi", "chi", "ku"].contains(source))
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet.letters.inverted) }

    /// The spell checker lets any all-capitals word through (acronyms): "ПРИВЕТ" is checked as "привет".
    private static func uncapitalized(_ s: String) -> String { s == s.uppercased() ? s.lowercased() : s }
}

// MARK: - Run decision

struct Fix {
    let original: [String]
    let converted: [String]
    let direction: ConversionDirection
}

extension LayoutPair {
    /// Words that must read as wrong-layout, in a row, before anything is touched.
    static let runLength = 3
    /// Of those, how many must be gibberish as typed (not merely real in both languages).
    static let minGibberish = 2

    /// Given the words finished so far (latest last), decides whether the trailing
    /// words were typed in the wrong layout and returns the run to convert.
    func fix(for words: [String], capsLock: Bool = false) -> Fix? {
        let isShifted = { (word: String) in !capsLock && self.isShifted(word) }
        guard let latest = words.last, !isShifted(latest) else { return nil }
        // Latest first; stop at the first word that can't be a wrong-layout word.
        // A word typed with Shift held stays as is (reading nil) and doesn't break the run.
        var run: [(word: String, reading: Reading?)] = []
        var direction: ConversionDirection?
        for word in words.reversed() {
            if isShifted(word) { run.insert((word, nil), at: 0); continue }
            // A word no dictionary knows (slang, a name, a typo) goes along with the words after it.
            guard let r = reading(for: word), direction.map({ $0 == r.direction }) ?? true,
                  r.targetIsWord || (direction != nil && r.couldBeSlang && (capsLock || word.first?.isUppercase != true))
            else { break }
            direction = r.direction
            run.insert((word, r), at: 0)
        }
        let lastWords = run.compactMap(\.reading).filter(\.targetIsWord).suffix(Self.runLength)
        guard let direction, lastWords.count == Self.runLength,
              lastWords.filter({ !$0.sourceIsWord }).count >= Self.minGibberish else { return nil }

        // Earlier words join the run too, but a word that is real as typed only joins
        // if nothing came before it: in "יש deploy …" the "יש" is Hebrew, not "ha".
        if run.count < words.count {
            while run.compactMap(\.reading).filter(\.targetIsWord).count > Self.runLength, let first = run.first,
                  first.reading?.sourceIsWord ?? true { run.removeFirst() }
        }
        while let first = run.first, first.reading == nil { run.removeFirst() } // nothing to retype there
        // With combining marks one Backspace may not equal one character: leave it to the manual fix.
        guard run.allSatisfy({ $0.word.count == $0.word.unicodeScalars.count }) else { return nil }
        return Fix(original: run.map(\.word), converted: run.map { $0.reading?.converted ?? $0.word }, direction: direction)
    }
}
