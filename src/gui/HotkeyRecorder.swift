import AppKit
import Carbon

struct HotkeyBinding: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultToggle = HotkeyBinding(keyCode: UInt32(kVK_ANSI_R),
                                             modifiers: UInt32(cmdKey | optionKey))
    static let defaultSelection = HotkeyBinding(keyCode: UInt32(kVK_ANSI_A),
                                                modifiers: UInt32(cmdKey | optionKey))
    static let defaultPushToTalk = HotkeyBinding(keyCode: UInt32(kVK_ANSI_E),
                                                 modifiers: UInt32(cmdKey | optionKey))

    var display: String {
        HotkeyFormatter.display(self)
    }

    var modifiersString: String {
        HotkeyFormatter.modifiersString(modifiers)
    }

    static func parseModifiers(_ value: String) -> UInt32 {
        var mask: UInt32 = 0
        for part in value.lowercased().split(separator: "+") {
            switch part.trimmingCharacters(in: .whitespaces) {
            case "cmd", "command": mask |= UInt32(cmdKey)
            case "opt", "option", "alt": mask |= UInt32(optionKey)
            case "ctrl", "control": mask |= UInt32(controlKey)
            case "shift": mask |= UInt32(shiftKey)
            default: break
            }
        }
        return mask
    }
}

enum HotkeySlot: String, CaseIterable {
    case toggle
    case selection
    case pushToTalk

    var id: UInt32 {
        switch self {
        case .toggle: return 1
        case .selection: return 2
        case .pushToTalk: return 3
        }
    }

    var defaultBinding: HotkeyBinding {
        switch self {
        case .toggle: return .defaultToggle
        case .selection: return .defaultSelection
        case .pushToTalk: return .defaultPushToTalk
        }
    }
}

enum HotkeyFormatter {
    static let commandFlag = UInt32(cmdKey)
    static let optionFlag = UInt32(optionKey)
    static let controlFlag = UInt32(controlKey)
    static let shiftFlag = UInt32(shiftKey)

    static func modifiersString(_ mask: UInt32) -> String {
        var parts: [String] = []
        if mask & commandFlag != 0 { parts.append("cmd") }
        if mask & optionFlag != 0 { parts.append("opt") }
        if mask & controlFlag != 0 { parts.append("ctrl") }
        if mask & shiftFlag != 0 { parts.append("shift") }
        return parts.joined(separator: "+")
    }

    static func display(_ binding: HotkeyBinding) -> String {
        var text = ""
        if binding.modifiers & controlFlag != 0 { text += "⌃" }
        if binding.modifiers & optionFlag != 0 { text += "⌥" }
        if binding.modifiers & shiftFlag != 0 { text += "⇧" }
        if binding.modifiers & commandFlag != 0 { text += "⌘" }
        return text + keyName(for: binding.keyCode)
    }

    static func keyName(for keyCode: UInt32) -> String {
        let names: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: "Space", kVK_Tab: "Tab", kVK_Return: "Return",
            kVK_Escape: "Esc", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
            kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
            kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
            kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        // Carbon hotkeys are physical key codes. Show Latin ANSI names rather
        // than the current Cyrillic layout (R must display as R, not К).
        if let known = names[Int(keyCode)] {
            return known
        }
        if let translated = translatedKeyName(for: keyCode), !translated.isEmpty {
            return translated
        }
        return "Key\(keyCode)"
    }

    private static func translatedKeyName(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return nil
            }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay),
                                        0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeyState, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let text = String(utf16CodeUnits: chars, count: length)
            return text.uppercased()
        }
    }
}

@MainActor
final class HotkeyRecorder: ObservableObject {
    @Published var recording: HotkeySlot?

    private var monitor: Any?

    func begin(_ slot: HotkeySlot) {
        if recording == slot {
            cancel()
            return
        }
        cancel()
        HotkeyManager.shared.suspend()
        recording = slot
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated { self.handle(event) }
            return consumed ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let slot = recording else { return false }
        if event.keyCode == UInt16(kVK_Escape) {
            cancel()
            return true
        }
        let modifierKeys: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        if modifierKeys.contains(event.keyCode) {
            return true
        }

        var mask: UInt32 = 0
        let flags = event.modifierFlags
        if flags.contains(.command) { mask |= HotkeyFormatter.commandFlag }
        if flags.contains(.option) { mask |= HotkeyFormatter.optionFlag }
        if flags.contains(.control) { mask |= HotkeyFormatter.controlFlag }
        if flags.contains(.shift) { mask |= HotkeyFormatter.shiftFlag }
        guard mask & (HotkeyFormatter.commandFlag |
                      HotkeyFormatter.optionFlag |
                      HotkeyFormatter.controlFlag) != 0 else {
            NSSound.beep()
            return true
        }

        let binding = HotkeyBinding(keyCode: UInt32(event.keyCode), modifiers: mask)
        cancel()
        AppModel.shared.setBinding(binding, for: slot)
        return true
    }

    func cancel() {
        let wasRecording = recording != nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recording = nil
        if wasRecording {
            HotkeyManager.shared.resume()
        }
    }
}
