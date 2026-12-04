import Cocoa
import Carbon.HIToolbox
import IOKit.hidsystem

/// Watches typing and, when the last three words were typed in the wrong layout
/// (each a real word once converted, at least two of them gibberish as typed),
/// retypes the whole run converted and switches the keyboard layout. A single
/// word is never enough on its own. ⌘Z right after an auto-fix reverts it.
///
/// Cost: two dictionary lookups (~0.1ms each, macOS's built-in spell checker)
/// per word, only when Space is pressed. Nothing is stored or logged except counts.
final class AutoSwitcher {
    static let shared = AutoSwitcher()

    private static let enabledKey = "autoSwitchEnabled"
    /// Marks events we post ourselves so the tap lets them through untouched.
    private static let syntheticMarker: Int64 = 0x484C_4658
    /// How many finished words back a run may reach.
    private static let maxRunWords = 8

    /// Apps where typing isn't prose (terminals, code editors) — auto mode stays off.
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "io.alacritty",
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "com.apple.dt.Xcode", "com.sublimetext.4", "dev.zed.Zed", "com.exafunction.windsurf",
    ]
    private static let excludedBundlePrefixes = ["com.jetbrains."]
    /// The keys LayoutMap covers (letters and the punctuation that is a Hebrew letter).
    private static let layoutKeyCodes: Set<Int> = [
        kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_R, kVK_ANSI_T, kVK_ANSI_Y, kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_P,
        kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
        kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_Semicolon, kVK_ANSI_Quote,
        kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_B, kVK_ANSI_N, kVK_ANSI_M,
        kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash,
    ]

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    struct Fix {
        let original: [String]
        let converted: [String]
        let direction: ConversionDirection
    }

    private var tap: CFMachPort?
    private var retryTimer: Timer?
    /// The word being typed right now.
    private var buffer = ""
    /// Words finished with a single Space since the caret last jumped (click, arrows, Return…).
    private var history: [String] = []
    private var lastFix: Fix?
    /// Exact runs the user reverted — not auto-fixed again this session. Whole runs, not
    /// single words: one revert must not switch off common words like "את" for good.
    private var ignored = Set<String>()
    private var loggedCapsMismatch = false

    // MARK: - Event tap lifecycle

    func start() {
        guard tap == nil else { return }
        if AXIsProcessTrusted(), installTap() { return }
        // Wait for the permission without calling tapCreate meanwhile: an event tap
        // requested while untrusted can make macOS show its permission prompt again.
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            if self?.installTap() == true { timer.invalidate() }
        }
    }

    private func installTap() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, _ in
                AutoSwitcher.shared.handle(type: type, event: event)
            },
            userInfo: nil
        ) else {
            Log.write("AutoSwitcher: tapCreate failed (permission not granted yet?)")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        Log.write("AutoSwitcher: event tap installed")
        return true
    }

    // MARK: - Event handling (runs on the main thread)

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            reset()
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return pass }
        guard type == .keyDown else { reset(); return pass } // mouse click = caret moved

        guard isEnabled, !isExcludedAppFrontmost() else { reset(); return pass }

        let flags = event.flags
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if keyCode == kVK_ANSI_Z, flags.contains(.maskCommand), !flags.contains(.maskShift), let fix = lastFix {
            revert(fix)
            return nil
        }
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            reset()
            return pass
        }

        switch keyCode {
        case kVK_Delete:
            lastFix = nil
            if buffer.isEmpty {
                reset() // deleting back into earlier text we no longer track exactly
            } else {
                buffer.removeLast()
            }
            return pass

        case kVK_Space:
            let word = buffer
            buffer = ""
            lastFix = nil
            guard !word.isEmpty else { reset(); return pass } // double space ends a run
            history.append(word)
            if history.count > Self.maxRunWords { history.removeFirst() }
            // With Caps Lock on, capitals are just how everything comes out — not English on purpose.
            guard let fix = Self.fix(for: history, capsLock: flags.contains(.maskAlphaShift)),
                  !ignored.contains(fix.original.joined(separator: " ")) else { return pass }
            apply(fix)
            return nil // the swallowed Space is retyped after the converted words

        default:
            lastFix = nil
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
            var typed = String(utf16CodeUnits: chars, count: length)
            // Caps Lock in the Hebrew layout types English letters; read what the layout really types.
            if flags.contains(.maskAlphaShift), let actual = Self.layoutText(keyCode: keyCode, flags: flags) {
                if actual != typed, !loggedCapsMismatch {
                    loggedCapsMismatch = true
                    Log.write("AutoSwitcher: Caps Lock — event text differs from the layout, using the layout")
                }
                typed = actual
            }
            // Shift + a letter key types nothing in the Hebrew layout: the field is unchanged, keep going.
            if typed.isEmpty, flags.contains(.maskShift), Self.layoutKeyCodes.contains(keyCode) { return pass }
            // Return, Tab, arrows, Escape etc. produce control characters or nothing.
            if typed.isEmpty || typed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                reset()
            } else if buffer.count < 40 {
                buffer += typed
            }
            return pass
        }
    }

    private func reset() {
        buffer = ""
        history = []
        lastFix = nil
    }

    private func apply(_ fix: Fix) {
        // Every word but the last is followed by a single Space already in the field.
        let typedCount = fix.original.reduce(0) { $0 + $1.count } + fix.original.count - 1
        replace(charCount: typedCount, with: fix.converted.joined(separator: " ") + " ")
        InputSourceManager.selectLayout(for: fix.direction)
        // Caps Lock is what typed English in the Hebrew layout — off, so typing goes on in Hebrew.
        let capsWasOn = fix.direction == .englishToHebrew && CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        if capsWasOn { Self.setCapsLock(false) }
        history = [] // the field now holds the corrected text
        lastFix = fix
        Log.write("AutoSwitcher: auto-fixed \(fix.original.count) word(s) (\(fix.direction))\(capsWasOn ? ", Caps Lock off" : "")")
    }

    /// What the current layout types for this key with Shift / Caps Lock as in `flags`.
    private static func layoutText(keyCode: Int, flags: CGEventFlags) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var modifiers = 0
        if flags.contains(.maskAlphaShift) { modifiers |= alphaLock }
        if flags.contains(.maskShift) { modifiers |= shiftKey }
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown), UInt32((modifiers >> 8) & 0xFF),
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, 4, &length, &chars)
            return status == noErr ? String(utf16CodeUnits: chars, count: length) : nil
        }
    }

    private static func setCapsLock(_ on: Bool) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            Log.write("AutoSwitcher: couldn't reach Caps Lock")
            return
        }
        IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), on)
        IOServiceClose(connect)
    }

    private func revert(_ fix: Fix) {
        lastFix = nil
        ignored.insert(fix.original.joined(separator: " "))
        let convertedCount = fix.converted.reduce(0) { $0 + $1.count } + fix.converted.count // incl. trailing Space
        replace(charCount: convertedCount, with: fix.original.joined(separator: " ") + " ")
        InputSourceManager.selectLayout(for: fix.direction == .englishToHebrew ? .hebrewToEnglish : .englishToHebrew)
        Log.write("AutoSwitcher: reverted by undo")
    }

    private func isExcludedAppFrontmost() -> Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return Self.excludedBundleIDs.contains(id) || Self.excludedBundlePrefixes.contains { id.hasPrefix($0) }
    }

    // MARK: - Run decision

    /// Words that must read as wrong-layout, in a row, before anything is touched.
    static let runLength = 3
    /// Of those, how many must be gibberish as typed (not merely real in both languages).
    static let minGibberish = 2

    /// Given the words finished so far (latest last), decides whether the trailing
    /// words were typed in the wrong layout and returns the run to convert.
    static func fix(for words: [String], capsLock: Bool = false) -> Fix? {
        let isShifted = { (word: String) in !capsLock && Self.isShifted(word) }
        guard let latest = words.last, !isShifted(latest) else { return nil }
        // Latest first; stop at the first word that can't be a wrong-layout word.
        // A word typed with Shift held stays as is (reading nil) and doesn't break the run.
        var run: [(word: String, reading: Reading?)] = []
        var direction: ConversionDirection?
        for word in words.reversed() {
            if isShifted(word) { run.insert((word, nil), at: 0); continue }
            // A word no dictionary knows (slang, a name, a typo) goes along with the words after it.
            guard let r = reading(for: word), direction.map({ $0 == r.direction }) ?? true,
                  r.targetIsWord || (direction != nil && r.couldBeHebrewSlang && (capsLock || word.first?.isUppercase != true))
            else { break }
            direction = r.direction
            run.insert((word, r), at: 0)
        }
        let lastWords = run.compactMap(\.reading).filter(\.targetIsWord).suffix(runLength)
        guard let direction, lastWords.count == runLength,
              lastWords.filter({ !$0.sourceIsWord }).count >= minGibberish else { return nil }

        // Earlier words join the run too, but a word that is real as typed only joins
        // if nothing came before it: in "יש deploy …" the "יש" is Hebrew, not "ha".
        if run.count < words.count {
            while run.compactMap(\.reading).filter(\.targetIsWord).count > runLength, let first = run.first,
                  first.reading?.sourceIsWord ?? true { run.removeFirst() }
        }
        while let first = run.first, first.reading == nil { run.removeFirst() } // nothing to retype there
        return Fix(original: run.map(\.word), converted: run.map { $0.reading?.converted ?? $0.word }, direction: direction)
    }

    /// Typed with Shift held: capitals only ("DEPLOY", "API", "S3"). That's English on
    /// purpose — in the Hebrew layout Shift types English capitals — so it's never converted.
    static func isShifted(_ word: String) -> Bool {
        let core = word.filter { !passthrough.contains($0) }
        return core.contains { $0.isASCII && $0.isUppercase }
            && core.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    // MARK: - Single-word reading

    struct Reading {
        let converted: String
        let direction: ConversionDirection
        /// The converted word is a real word in the other language.
        let targetIsWord: Bool
        /// The typed word is itself a real word in its own language.
        let sourceIsWord: Bool

        /// In neither dictionary, but spelled like Hebrew once converted.
        var couldBeHebrewSlang: Bool {
            direction == .englishToHebrew && !targetIsWord && !sourceIsWord && AutoSwitcher.isSpelledLikeHebrew(converted)
        }

        /// Above 0 = typed in the wrong layout, below 0 = fine as typed, 0 = can't tell.
        var score: Int {
            if targetIsWord != sourceIsWord { return targetIsWord ? 2 : -2 }
            if targetIsWord || couldBeHebrewSlang { return 0 }
            return direction == .englishToHebrew ? -2 : 0
        }
    }

    /// Final letters (ךםןףץ) only end a word, and כ/מ/נ never do. Rules out most English names.
    static func isSpelledLikeHebrew(_ word: String) -> Bool {
        let letters = word.filter(isHebrewLetter)
        guard let last = letters.last else { return false }
        return !letters.dropLast().contains { "ךםןףץ".contains($0) } && !"כמנ".contains(last)
    }

    /// Characters that are the same in both layouts and may end a word ("akuo?").
    private static let passthrough: Set<Character> = ["?", "!", ":", "-", "\""]

    /// How one word reads on its own. nil = can't be a wrong-layout word at all
    /// (mixed scripts, digits, too long).
    static func reading(for word: String) -> Reading? {
        guard word.count <= 30 else { return nil }
        let core = word.filter { !passthrough.contains($0) }
        guard !core.isEmpty else { return nil }

        let direction: ConversionDirection
        // A capital typed with Shift reads like its small letter; the dictionary still keeps names out.
        if core.allSatisfy({ $0.isASCII && LayoutMap.englishToHebrew[Character($0.lowercased())] != nil })
            && core.contains(where: { $0.isASCII && $0.isLetter }) {
            direction = .englishToHebrew
        } else if core.allSatisfy({ LayoutMap.hebrewToEnglish[$0] != nil }) && core.contains(where: isHebrewLetter) {
            direction = .hebrewToEnglish
        } else {
            return nil
        }

        let converted = LayoutMap.convert(word, direction: direction)
        let (sourceLang, targetLang) = direction == .englishToHebrew ? ("en", "he") : ("he", "en")
        // The source may shrink when trimmed: "ch," is "בית", the comma key being ת.
        let source = trimmed(word), target = trimmed(converted)
        // The Hebrew dictionary accepts almost anything with a geresh as an abbreviation.
        let geresh = direction == .englishToHebrew && target.contains("\u{05F3}")
        let targetIsWord = !target.isEmpty && !geresh && isWord(target, language: targetLang)
        // The spell checker lets any all-capitals word through (acronyms): "AKUO" is checked as "akuo".
        let sourceIsWord = !source.isEmpty && isWord(source.lowercased(), language: sourceLang)
            && !(direction == .englishToHebrew && isFalseEnglish(source.lowercased(), typed: word))
        return Reading(converted: converted, direction: direction, targetIsWord: targetIsWord, sourceIsWord: sourceIsWord)
    }

    static func isHebrewLetter(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) }
    }

    /// What the English dictionary accepts but is really a very common Hebrew word:
    /// "t," את, ",i" תן, "tbh" אני, "fi" כן, "chi" בין, "ku" לו.
    private static func isFalseEnglish(_ source: String, typed: String) -> Bool {
        (source.count == 1 && !["a", "i"].contains(source)) || typed.hasPrefix(",")
            || ["tbh", "fi", "chi", "ku"].contains(source)
    }

    private static func trimmed(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.letters.inverted)
    }

    private static func isWord(_ word: String, language: String) -> Bool {
        let range = NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: language, wrap: false,
            inSpellDocumentWithTag: 0, wordCount: nil
        )
        return range.location == NSNotFound
    }

    // MARK: - Synthetic typing

    private func replace(charCount: Int, with text: String) {
        let source = CGEventSource(stateID: .privateState)
        for _ in 0..<charCount {
            post(virtualKey: CGKeyCode(kVK_Delete), text: nil, source: source)
        }
        // keyboardSetUnicodeString is capped at 20 UTF-16 units per event.
        var units = Array(text.utf16)[...]
        while !units.isEmpty {
            let chunk = Array(units.prefix(20))
            units = units.dropFirst(chunk.count)
            post(virtualKey: 0, text: chunk, source: source)
        }
    }

    private func post(virtualKey: CGKeyCode, text: [UniChar]?, source: CGEventSource?) {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else { continue }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
            if let text { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event.post(tap: .cgSessionEventTap)
        }
    }
}
