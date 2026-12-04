import Carbon.HIToolbox
import Foundation

/// One keyboard layout installed on this Mac, and what each of its keys types.
/// Create on the main thread: the TIS APIs require it.
struct KeyboardLayout {
    struct Stroke: Hashable { let key: Int; let shift: Bool }

    let id: String
    let language: String
    private let data: Data

    /// Every letter this layout can type, lowercase.
    let letters: Set<Unicode.Scalar>
    /// Hebrew and Arabic have no capital letters.
    let hasCapitals: Bool

    /// The letter and punctuation keys that move around between layouts.
    static let mainKeys: [Int] = [
        kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_R, kVK_ANSI_T, kVK_ANSI_Y, kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_P,
        kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
        kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_Semicolon, kVK_ANSI_Quote,
        kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_B, kVK_ANSI_N, kVK_ANSI_M,
        kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash,
    ]
    /// Letters in some layouts (ё on the backslash key, é on the 2 key).
    static let extraKeys: [Int] = [
        kVK_ANSI_Grave, kVK_ANSI_Backslash, kVK_ANSI_Minus, kVK_ANSI_Equal,
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0,
    ]
    static let strokes: [Stroke] = [false, true].flatMap { shift in (mainKeys + extraKeys).map { Stroke(key: $0, shift: shift) } }

    init?(source: TISInputSource) {
        func property<T>(_ key: CFString, as type: T.Type) -> T? {
            TISGetInputSourceProperty(source, key).flatMap { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? T }
        }
        guard let id = property(kTISPropertyInputSourceID, as: String.self),
              let data = property(kTISPropertyUnicodeKeyLayoutData, as: Data.self),
              let language = property(kTISPropertyInputSourceLanguages, as: [String].self)?.first else { return nil }
        self.id = id
        self.data = data
        self.language = language
        var letters = Set<Unicode.Scalar>()
        for key in Self.mainKeys + Self.extraKeys {
            let typed = Self.type([Stroke(key: key, shift: false)], data: data).text
            letters.formUnion(typed.lowercased().unicodeScalars.filter(\.isLetter))
        }
        guard !letters.isEmpty else { return nil }
        self.letters = letters
        hasCapitals = letters.contains { $0.properties.uppercaseMapping != String($0) }
    }

    func owns(_ scalar: Unicode.Scalar) -> Bool {
        letters.contains(scalar) || scalar.properties.lowercaseMapping.unicodeScalars.allSatisfy(letters.contains)
    }

    /// The text typed by these keys; `isDead` = nothing yet, waiting for the next key (an accent).
    func type(_ strokes: [Stroke]) -> (text: String, isDead: Bool) { Self.type(strokes, data: data) }

    private static func type(_ strokes: [Stroke], data: Data) -> (text: String, isDead: Bool) {
        var deadKeys: UInt32 = 0
        var text = ""
        data.withUnsafeBytes { raw in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for stroke in strokes {
                var length = 0
                var chars = [UniChar](repeating: 0, count: 8)
                UCKeyTranslate(layout, UInt16(stroke.key), UInt16(kUCKeyActionDown), stroke.shift ? UInt32(shiftKey >> 8) : 0,
                               UInt32(LMGetKbdType()), 0, &deadKeys, 8, &length, &chars)
                text += String(utf16CodeUnits: chars, count: length)
            }
        }
        return (text, text.isEmpty && deadKeys != 0)
    }

    // MARK: - Installed layouts

    /// Layouts the user turned on in System Settings (`all`: every layout macOS ships, for tests).
    static func installed(all: Bool = false) -> [KeyboardLayout] {
        let filter = [kTISPropertyInputSourceType: kTISTypeKeyboardLayout!] as CFDictionary
        let sources = TISCreateInputSourceList(filter, all)?.takeRetainedValue() as? [TISInputSource] ?? []
        return sources.compactMap(KeyboardLayout.init)
    }

    /// Makes this the active layout, so typing goes on in the right language.
    func select() {
        // Main queue only: from the background worker the TIS APIs crash (macOS 26).
        DispatchQueue.main.async {
            let filter = [kTISPropertyInputSourceID: id] as CFDictionary
            guard let source = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource])?.first else {
                Log.write("KeyboardLayout: \(id) is not enabled")
                return
            }
            Log.write("KeyboardLayout: selected \(id), status=\(TISSelectInputSource(source))")
        }
    }
}

extension Unicode.Scalar {
    /// A letter proper, without vowel points and other marks.
    var isLetter: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }
}
