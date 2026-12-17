import AppKit
import ApplicationServices
import Carbon
import Darwin

enum SelectionAction: String {
    case readAloud
    case clean
    case uppercase
    case lowercase
    case markdown
    case copyPlain
}

@MainActor
final class SelectionService {
    static let shared = SelectionService()

    private let pasteboard = NSPasteboard.general

    struct Snapshot {
        var items: [[NSPasteboard.PasteboardType: Data]]
    }

    private init() {}

    private func snapshot() -> Snapshot {
        var result: [[NSPasteboard.PasteboardType: Data]] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var data: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let value = item.data(forType: type) {
                    data[type] = value
                }
            }
            if !data.isEmpty {
                result.append(data)
            }
        }
        return Snapshot(items: result)
    }

    private func restore(_ snapshot: Snapshot) {
        pasteboard.clearContents()
        let items: [NSPasteboardItem] = snapshot.items.map { data in
            let item = NSPasteboardItem()
            for (type, value) in data {
                item.setData(value, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }

    private func sendKey(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        usleep(15_000)
        if let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }

    private func selectedTextFromAccessibility() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString,
                                            &focusedValue) == .success,
              let focused = focusedValue else {
            return nil
        }
        var element = focused as! AXUIElement
        // Web views and embedded editors often expose the selection on an
        // ancestor (web area) rather than on the focused element itself.
        for _ in 0..<8 {
            var selectedValue: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                             &selectedValue) == .success,
               let text = selectedValue as? String,
               !text.isEmpty {
                return text
            }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString,
                                                &parentValue) == .success,
                  let parent = parentValue else {
                break
            }
            element = parent as! AXUIElement
        }
        return nil
    }

    private func enableEnhancedAccessibility(for target: NSRunningApplication) {
        let app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    func selectedText(completion: @escaping (String?) -> Void) {
        if let text = selectedTextFromAccessibility() {
            completion(text)
            return
        }
        guard AXIsProcessTrusted() else {
            completion(nil)
            return
        }

        let saved = snapshot()
        let before = pasteboard.changeCount
        sendKey(8, flags: .maskCommand) /* C */
        let deadline = Date().addingTimeInterval(1.0)
        pollClipboard(before: before, saved: saved, deadline: deadline, completion: completion)
    }

    private func pollClipboard(before: Int, saved: Snapshot, deadline: Date,
                               completion: @escaping (String?) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            if self.pasteboard.changeCount != before {
                // Give Chromium/CEF a moment to finish writing the plain text.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    let text = self.pasteboard.string(forType: .string)
                    self.restore(saved)
                    completion(text?.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                return
            }
            if Date() < deadline {
                self.pollClipboard(before: before, saved: saved, deadline: deadline,
                                   completion: completion)
            } else {
                self.restore(saved)
                completion(nil)
            }
        }
    }

    private func activateAndWait(_ target: NSRunningApplication?, completion: @escaping () -> Void) {
        guard let target else {
            completion()
            return
        }
        enableEnhancedAccessibility(for: target)
        target.activate(options: [.activateIgnoringOtherApps])
        let deadline = Date().addingTimeInterval(0.8)
        func poll() {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier ||
               Date() >= deadline {
                completion()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: poll)
        }
        poll()
    }

    func perform(_ action: SelectionAction, target: NSRunningApplication?) {
        activateAndWait(target) {
            self.selectedText { text in
                guard let text, !text.isEmpty else {
                    self.showNoSelection()
                    return
                }
                switch action {
                case .readAloud:
                    self.say(text)
                case .clean:
                    self.replaceSelection(with: text.split(whereSeparator: { $0.isWhitespace })
                        .joined(separator: " "))
                case .uppercase:
                    self.replaceSelection(with: text.uppercased())
                case .lowercase:
                    self.replaceSelection(with: text.lowercased())
                case .markdown:
                    self.replaceSelection(with: "```\n\(text)\n```")
                case .copyPlain:
                    self.pasteboard.clearContents()
                    self.pasteboard.setString(text, forType: .string)
                }
            }
        }
    }

    private func replaceSelection(with text: String) {
        let saved = snapshot()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        sendKey(9, flags: .maskCommand) /* V */
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.restore(saved)
        }
    }

    private func say(_ text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        let pipe = Pipe()
        process.standardInput = pipe
        do {
            try process.run()
            pipe.fileHandleForWriting.write(text.data(using: .utf8) ?? Data())
            try? pipe.fileHandleForWriting.close()
        } catch {
            showAlert(AppModel.shared.t("Не удалось запустить озвучивание."))
        }
    }

    private func showNoSelection() {
        showAlert(AppModel.shared.t("Нет выделенного текста."))
    }

    func showAccessibilityRequired() {
        let alert = NSAlert()
        alert.messageText = AppModel.shared.t("Для действий с выделением нужен Accessibility.")
        alert.addButton(withTitle: AppModel.shared.t("Открыть настройки"))
        alert.addButton(withTitle: AppModel.shared.t("Отмена"))
        if alert.runModal() == .alertFirstButtonReturn {
            AppModel.shared.openAccessibilitySettings()
        }
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

@MainActor
final class SelectionPalette: NSObject {
    static let shared = SelectionPalette()

    private var target: NSRunningApplication?

    private override init() {
        super.init()
    }

    func show() {
        guard AXIsProcessTrusted() else {
            SelectionService.shared.showAccessibilityRequired()
            return
        }
        target = NSWorkspace.shared.frontmostApplication

        NSApp.activate(ignoringOtherApps: true)

        let menu = NSMenu()
        menu.addItem(item("Прочитать вслух", action: #selector(readAloud), key: "r"))
        menu.addItem(item("Убрать лишние пробелы", action: #selector(clean), key: "c"))
        menu.addItem(item("ВЕРХНИЙ РЕГИСТР", action: #selector(uppercase), key: "u"))
        menu.addItem(item("нижний регистр", action: #selector(lowercase), key: "l"))
        menu.addItem(item("Обернуть в Markdown", action: #selector(markdown), key: "m"))
        menu.addItem(item("Скопировать как текст", action: #selector(copyPlain), key: "p"))
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func item(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: AppModel.shared.t(title), action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func perform(_ action: SelectionAction) {
        SelectionService.shared.perform(action, target: target)
    }

    @objc private func readAloud() { perform(.readAloud) }
    @objc private func clean() { perform(.clean) }
    @objc private func uppercase() { perform(.uppercase) }
    @objc private func lowercase() { perform(.lowercase) }
    @objc private func markdown() { perform(.markdown) }
    @objc private func copyPlain() { perform(.copyPlain) }
}

final class SelectionHotkey {
    static let shared = SelectionHotkey()

    private static let signature: OSType = 0x534D5248
    private static let identifier: UInt32 = 2

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var keyDown = false

    private init() {}

    private static let callback: EventHandlerProcPtr = { _, event, userData in
        guard let userData else { return noErr }
        let manager = Unmanaged<SelectionHotkey>.fromOpaque(userData).takeUnretainedValue()
        return manager.handle(event) ? noErr : OSStatus(eventNotHandledErr)
    }

    func start() {
        guard hotKeyRef == nil else { return }

        let spec = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = spec.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), SelectionHotkey.callback,
                                buffer.count, buffer.baseAddress, userData, &handlerRef)
        }
        guard installStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: SelectionHotkey.signature,
                                     id: SelectionHotkey.identifier)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_A),
                                         UInt32(cmdKey | optionKey),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if status != noErr {
            hotKeyRef = nil
        }
    }

    func stop() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
        hotKeyRef = nil
        handlerRef = nil
        keyDown = false
    }

    private func handle(_ event: EventRef?) -> Bool {
        guard let event else { return false }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event,
                                       EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID),
                                       nil,
                                       MemoryLayout<EventHotKeyID>.size,
                                       nil,
                                       &hotKeyID)
        guard status == noErr,
              hotKeyID.signature == SelectionHotkey.signature,
              hotKeyID.id == SelectionHotkey.identifier else {
            return false
        }
        let kind = GetEventKind(event)
        if kind == UInt32(kEventHotKeyPressed) {
            guard !keyDown else { return true }
            keyDown = true
            DispatchQueue.main.async {
                SelectionPalette.shared.show()
            }
        } else if kind == UInt32(kEventHotKeyReleased) {
            keyDown = false
        }
        return true
    }
}
