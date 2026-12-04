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
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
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

        guard isEnabled, let pair = LayoutPair.current, pair.dictionaries.areReliable, !isExcludedAppFrontmost() else { reset(); return pass }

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
            guard let fix = pair.fix(for: history, capsLock: flags.contains(.maskAlphaShift)),
                  !ignored.contains(fix.original.joined(separator: " ")) else { return pass }
            apply(fix, pair)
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
            if typed.isEmpty, flags.contains(.maskShift), KeyboardLayout.mainKeys.contains(keyCode) { return pass }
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

    private func apply(_ fix: Fix, _ pair: LayoutPair) {
        // Every word but the last is followed by a single Space already in the field.
        let typedCount = fix.original.reduce(0) { $0 + $1.count } + fix.original.count - 1
        replace(charCount: typedCount, with: fix.converted.joined(separator: " ") + " ")
        pair.layout(after: fix.direction).select()
        // Caps Lock is what typed English in the Hebrew layout — off, so typing goes on in Hebrew.
        let capsWasOn = fix.direction == .toSecond && !pair.second.hasCapitals && CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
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
        LayoutPair.current?.layout(after: fix.direction == .toSecond ? .toFirst : .toSecond).select()
        Log.write("AutoSwitcher: reverted by undo")
    }

    private func isExcludedAppFrontmost() -> Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return Self.excludedBundleIDs.contains(id) || Self.excludedBundlePrefixes.contains { id.hasPrefix($0) }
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
