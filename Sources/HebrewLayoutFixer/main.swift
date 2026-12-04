import Cocoa
import ApplicationServices
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.write("applicationDidFinishLaunching: pid=\(ProcessInfo.processInfo.processIdentifier)")
        NSApp.setActivationPolicy(.accessory) // no Dock icon, menu-bar only

        LayoutPair.reload()
        // A keyboard was added or removed in System Settings.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object: nil, queue: .main
        ) { _ in LayoutPair.reload() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "textformat.abc", accessibilityDescription: L10n.text("מתקן שפה", "Layout Fixer"))
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item

        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        Log.write("applicationDidFinishLaunching: AXIsProcessTrustedWithOptions(prompt)=\(trusted)")

        HotKeyManager.shared.register()
        AutoSwitcher.shared.start()
    }

    // MARK: - Menu (rebuilt each time it opens)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = action != nil
            return item
        }

        if let pair = LayoutPair.current {
            _ = add(L10n.text("תיקון טקסט מסומן / כל השדה", "Fix selected text / whole field") + "  (\(HotKeyManager.shared.shortcutDescription))")
            if pair.dictionaries.areReliable {
                add(L10n.text("החלפה אוטומטית בזמן הקלדה", "Fix automatically while typing"), #selector(toggleAutoSwitch)).state =
                    AutoSwitcher.shared.isEnabled ? .on : .off
            } else {
                _ = add(L10n.text("החלפה אוטומטית: אין מילון לשפה הזו במק", "Automatic fixing: no dictionary for this language on this Mac"))
            }
            menu.addItem(.separator())
            _ = add(L10n.text("שפות", "Languages"))
            for (index, option) in LayoutPair.available.enumerated() {
                let item = add(option.name, #selector(choosePair(_:)))
                item.tag = index
                item.state = option.id == pair.id ? .on : .off
                item.indentationLevel = 1
                item.toolTip = "\(option.first.id)\n\(option.second.id)"
            }
        } else {
            _ = add(L10n.text("צריך שתי מקלדות עם אותיות שונות, למשל עברית ואנגלית", "Needs two keyboards with different alphabets, like English and Russian"))
            _ = add(L10n.text("הוספת מקלדת…", "Add a keyboard…"), #selector(openKeyboardSettings))
        }
        menu.addItem(.separator())
        _ = add(L10n.text("אישור הרשאת נגישות…", "Allow Accessibility access…"), #selector(requestAccessibility))
        menu.addItem(.separator())
        _ = add(L10n.text("יציאה", "Quit"), #selector(quit), key: "q")
    }

    @objc private func toggleAutoSwitch() { AutoSwitcher.shared.isEnabled.toggle() }

    @objc private func choosePair(_ sender: NSMenuItem) {
        guard LayoutPair.available.indices.contains(sender.tag) else { return }
        LayoutPair.choose(LayoutPair.available[sender.tag])
    }

    @objc private func openKeyboardSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    @objc private func requestAccessibility() { PermissionPrompt.showAccessibilityAlert() }

    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
