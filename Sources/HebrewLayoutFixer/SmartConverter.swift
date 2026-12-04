import Foundation

/// Converts only the words that were typed in the wrong layout, and leaves the rest
/// of the text alone. Used by the manual shortcut, where a field often holds both.
enum SmartConverter {
    struct Result {
        let text: String
        /// Direction of the last converted word. nil = nothing needed fixing.
        let direction: ConversionDirection?
    }

    /// `force`: the user selected this text, so if no word looks wrong, convert all of it.
    static func convert(_ text: String, force: Bool, reading: (String) -> AutoSwitcher.Reading?) -> Result {
        // Words and the whitespace between them, in order.
        var parts: [String] = []
        for char in text {
            if let last = parts.last?.last, last.isWhitespace == char.isWhitespace {
                parts[parts.count - 1].append(char)
            } else {
                parts.append(String(char))
            }
        }
        let wordIndexes = parts.indices.filter { !parts[$0].first!.isWhitespace }
        let hasHebrew = text.contains(where: AutoSwitcher.isHebrewLetter)

        var words: [(index: Int, reading: AutoSwitcher.Reading, score: Int)] = []
        var changed: ConversionDirection?
        for index in wordIndexes {
            let word = parts[index]
            if let fixed = fixMixed(word, reading: reading) {
                parts[index] = fixed
                changed = .englishToHebrew
                continue
            }
            // "API" inside Hebrew text is English on purpose; a dot inside a word is a URL.
            if hasHebrew && AutoSwitcher.isShifted(word) { continue }
            guard !isAddress(word), let r = reading(word) else { continue }
            words.append((index, r, r.score))
        }

        for unknownScore in [0, 1] where changed == nil {
            let scores = words.map { word -> Int in
                let lowercase = parts[word.index].first?.isUppercase != true
                return word.score == 0 && word.reading.couldBeHebrewSlang && lowercase ? unknownScore : word.score
            }
            for (word, convert) in zip(words, decide(words.map(\.reading.direction), scores)) where convert {
                parts[word.index] = word.reading.converted
                changed = word.reading.direction
            }
        }
        if changed == nil, force || wordIndexes.count == 1 || !words.contains(where: { $0.score < 0 }),
           let direction = LayoutMap.detectDirection(for: text) {
            return Result(text: LayoutMap.convert(text, direction: direction), direction: direction)
        }
        return Result(text: parts.joined(), direction: changed)
    }

    /// Picks keep/convert per word. Neighbours in the same script tend to share the
    /// decision, so an unknown word follows the words around it. Ties keep the text.
    private static func decide(_ directions: [ConversionDirection], _ scores: [Int]) -> [Bool] {
        var keep = 0, convert = 0
        var keepFrom: [Bool] = [], convertFrom: [Bool] = []
        for i in scores.indices {
            let penalty = i > 0 && directions[i] == directions[i - 1] ? 1 : 0
            let fromConvert = convert - penalty > keep
            let stayConvert = convert >= keep - penalty && (penalty > 0 || convert > keep)
            keepFrom.append(fromConvert)
            convertFrom.append(stayConvert)
            (keep, convert) = ((fromConvert ? convert - penalty : keep) - scores[i],
                               (stayConvert ? convert : keep - penalty) + scores[i])
        }
        var result = [Bool](repeating: false, count: scores.count)
        var state = convert > keep
        for i in scores.indices.reversed() {
            result[i] = state
            state = state ? convertFrom[i] : keepFrom[i]
        }
        return result
    }

    /// "kשלום"-style words: a letter typed just before the layout switched.
    private static func fixMixed(_ word: String, reading: (String) -> AutoSwitcher.Reading?) -> String? {
        guard word.contains(where: AutoSwitcher.isHebrewLetter),
              word.contains(where: { $0.isASCII && $0.isLetter }) else { return nil }
        let fixed = String(word.map { $0.isASCII && $0.isLetter ? LayoutMap.englishToHebrew[Character($0.lowercased())] ?? $0 : $0 })
        return reading(fixed)?.sourceIsWord == true ? fixed : nil
    }

    /// A dot or slash between letters ("example.co.il"): never Hebrew, where those keys are ץ and a period.
    private static func isAddress(_ word: String) -> Bool {
        word.range(of: "[A-Za-z0-9][./][A-Za-z0-9]", options: .regularExpression) != nil
    }
}
