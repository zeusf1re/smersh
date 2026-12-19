import AppKit
import ApplicationServices
import CoreText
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

    func selectedText(target: NSRunningApplication?,
                      completion: @escaping (String?) -> Void) {
        if let text = selectedTextFromAccessibility() {
            completion(text)
            return
        }
        guard AXIsProcessTrusted() else {
            completion(nil)
            return
        }

        // Try the target app's own Copy menu item first. This avoids synthetic
        // Cmd+C in terminals, where the shortcut can mean something else.
        if let target {
            let saved = snapshot()
            let before = pasteboard.changeCount
            if pressCopyMenuItem(for: target) {
                pollClipboard(before: before, saved: saved,
                              deadline: Date().addingTimeInterval(0.45)) { [weak self] text in
                    if let text, !text.isEmpty {
                        completion(text)
                    } else {
                        self?.copyWithCommandC(completion: completion)
                    }
                }
                return
            }
        }
        copyWithCommandC(completion: completion)
    }

    private func copyWithCommandC(completion: @escaping (String?) -> Void) {
        let saved = snapshot()
        let before = pasteboard.changeCount
        sendKey(8, flags: .maskCommand) /* C */
        pollClipboard(before: before, saved: saved,
                      deadline: Date().addingTimeInterval(1.0), completion: completion)
    }

    private func copyMenuItemTitles() -> Set<String> {
        return [
            "copy", "copy text", "copy selection",
            "копировать", "копировать текст", "копировать выделенное",
        ]
    }

    private func pressCopyMenuItem(for target: NSRunningApplication) -> Bool {
        let app = AXUIElementCreateApplication(target.processIdentifier)
        var menuBarValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString,
                                            &menuBarValue) == .success,
              let menuBar = menuBarValue else {
            return false
        }
        var visited = 0
        return searchMenuForCopy(menuBar as! AXUIElement, depth: 0, visited: &visited)
    }

    private func searchMenuForCopy(_ element: AXUIElement, depth: Int,
                                   visited: inout Int) -> Bool {
        if depth > 6 || visited > 600 {
            return false
        }
        visited += 1

        var roleValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString,
                                         &roleValue) == .success,
           let role = roleValue as? String, role == kAXMenuItemRole as String {
            var titleValue: CFTypeRef?
            var enabledValue: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleValue)
            AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledValue)
            let title = (titleValue as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                .lowercased()
            let enabled = (enabledValue as? Bool) ?? true
            if enabled && copyMenuItemTitles().contains(title) {
                if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                    return true
                }
            }
        }

        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString,
                                            &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement] else {
            return false
        }
        for child in children {
            if searchMenuForCopy(child, depth: depth + 1, visited: &visited) {
                return true
            }
        }
        return false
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
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier {
            completion()
            return
        }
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
            self.selectedText(target: target) { text in
                guard let text, !text.isEmpty else {
                    self.handleCaptureFailure(action: action)
                    return
                }
                self.apply(action, to: text, target: target, clipboardOnly: false)
            }
        }
    }

    private func apply(_ action: SelectionAction, to text: String,
                       target: NSRunningApplication?, clipboardOnly: Bool) {
        switch action {
        case .readAloud:
            say(text)
        case .clean:
            let result = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            finish(result, clipboardOnly: clipboardOnly)
        case .uppercase:
            finish(text.uppercased(), clipboardOnly: clipboardOnly)
        case .lowercase:
            finish(text.lowercased(), clipboardOnly: clipboardOnly)
        case .markdown:
            finish("```\n\(text)\n```", clipboardOnly: clipboardOnly)
        case .copyPlain:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    private func finish(_ result: String, clipboardOnly: Bool) {
        if clipboardOnly {
            pasteboard.clearContents()
            pasteboard.setString(result, forType: .string)
            showAlert(AppModel.shared.t("Результат скопирован в буфер обмена."))
        } else {
            replaceSelection(with: result)
        }
    }

    private func handleCaptureFailure(action: SelectionAction) {
        let clipboardText = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = NSAlert()
        alert.messageText = AppModel.shared.t("Не удалось прочитать выделенный текст.")
        alert.informativeText = AppModel.shared.t("Приложение не передало выделение. Скопируйте его через ⌘C и повторите или примените действие к буферу обмена.")
        let useClipboard = clipboardText?.isEmpty == false
        if useClipboard {
            alert.addButton(withTitle: AppModel.shared.t("Использовать буфер"))
            alert.addButton(withTitle: AppModel.shared.t("Отмена"))
        } else {
            alert.messageText = AppModel.shared.t("Нет выделенного текста или приложение не передало его.")
            alert.informativeText = ""
            alert.addButton(withTitle: "OK")
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if useClipboard, response == .alertFirstButtonReturn,
           let text = clipboardText, !text.isEmpty {
            apply(action, to: text, target: nil, clipboardOnly: true)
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

    func showAccessibilityRequired() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = AppModel.shared.t("Для действий с выделением нужен Accessibility.")
        alert.addButton(withTitle: AppModel.shared.t("Открыть настройки"))
        alert.addButton(withTitle: AppModel.shared.t("Отмена"))
        if alert.runModal() == .alertFirstButtonReturn {
            AppModel.shared.openAccessibilitySettings()
        }
    }

    private func showAlert(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

final class PalettePanel: NSPanel {
    var onKey: ((UInt16, String?) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onKey?(53, nil)
            return
        }
        if let chars = event.charactersIgnoringModifiers, let number = Int(chars),
           number >= 1 && number <= 6 {
            onKey?(UInt16(number), chars)
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onKey?(53, nil)
    }
}

final class PaletteLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

final class PaletteNumberView: NSView {
    private let number: Int

    init(number: Int) {
        self.number = number
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let badge = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        badge.fill()

        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let text = NSAttributedString(string: "\(number)", attributes: attributes)
        let line = CTLineCreateWithAttributedString(text)
        // Center the actual glyph outline, not the font's full line box with
        // its descender space, so the numeral sits optically in the middle.
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.textPosition = CGPoint(
            x: (bounds.width - glyphBounds.width) / 2 - glyphBounds.minX,
            y: (bounds.height - glyphBounds.height) / 2 - glyphBounds.minY
        )
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

final class PaletteButton: NSButton {
    private let handler: (() -> Void)?
    private let numberView: PaletteNumberView
    private let titleLabel = PaletteLabel(labelWithString: "")
    private var pressed = false

    init(title: String, index: Int, handler: @escaping () -> Void) {
        self.handler = handler
        self.numberView = PaletteNumberView(number: index)
        super.init(frame: .zero)
        self.title = ""
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.focusRingType = .none
        self.refusesFirstResponder = true
        self.target = self
        self.action = #selector(fire)
        self.setButtonType(.momentaryChange)
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.layer?.masksToBounds = true

        numberView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(numberView)
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            numberView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            numberView.centerYAnchor.constraint(equalTo: centerYAnchor),
            numberView.widthAnchor.constraint(equalToConstant: 18),
            numberView.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: numberView.trailingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        pressed = flag
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = pressed
                ? NSColor.labelColor.withAlphaComponent(0.14).cgColor
                : NSColor.clear.cgColor
        }
    }

    @objc private func fire() {
        handler?()
    }
}

@MainActor
final class SelectionPalette: NSObject {
    static let shared = SelectionPalette()

    private var panel: PalettePanel?
    private var target: NSRunningApplication?
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private override init() {
        super.init()
    }

    private let actions: [(String, SelectionAction)] = [
        ("Прочитать вслух", .readAloud),
        ("Убрать лишние пробелы", .clean),
        ("ВЕРХНИЙ РЕГИСТР", .uppercase),
        ("нижний регистр", .lowercase),
        ("Обернуть в Markdown", .markdown),
        ("Скопировать как текст", .copyPlain),
    ]

    func show() {
        guard AXIsProcessTrusted() else {
            SelectionService.shared.showAccessibilityRequired()
            return
        }
        if panel != nil {
            close()
            return
        }
        target = NSWorkspace.shared.frontmostApplication
        createPanel()
        installMonitors()
        panel?.orderFrontRegardless()
        panel?.makeKey()
        panel?.makeFirstResponder(nil)
    }

    private func createPanel() {
        // Fit the widest localized action title with comfortable padding
        // instead of using a fixed wide panel.
        let titleFont = NSFont.systemFont(ofSize: 13, weight: .regular)
        let maxTitleWidth = actions
            .map { (AppModel.shared.t($0.0) as NSString)
                .size(withAttributes: [.font: titleFont]).width }
            .max() ?? 120
        let width = max(190, ceil(maxTitleWidth + 63))
        let rowHeight: CGFloat = 32
        let spacing: CGFloat = 2
        let padding: CGFloat = 8
        let height = padding * 2 + CGFloat(actions.count) * rowHeight +
                     CGFloat(actions.count - 1) * spacing

        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.animationBehavior = .none

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 11
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)

        for (index, entry) in actions.enumerated() {
            let button = PaletteButton(title: AppModel.shared.t(entry.0),
                                       index: index + 1) { [weak self] in
                self?.choose(entry.1)
            }
            button.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: width - padding * 2),
                button.heightAnchor.constraint(equalToConstant: rowHeight),
            ])
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),
            stack.topAnchor.constraint(equalTo: effect.topAnchor, constant: padding),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -padding),
        ])

        panel.contentView = effect
        panel.initialFirstResponder = nil
        panel.onKey = { [weak self] key, chars in
            if key == 53 {
                self?.close()
            } else if let chars, let number = Int(chars),
                      number >= 1 && number <= self?.actions.count ?? 0,
                      let action = self?.actions[number - 1].1 {
                self?.choose(action)
            }
        }
        self.panel = panel
        position(panel)
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let size = panel.frame.size
        var x = mouse.x + 4
        var y = mouse.y - size.height - 4
        if let frame = screen?.visibleFrame {
            if x + size.width > frame.maxX { x = frame.maxX - size.width - 8 }
            if x < frame.minX { x = frame.minX + 8 }
            if y < frame.minY { y = mouse.y + 8 }
            if y + size.height > frame.maxY { y = frame.maxY - size.height - 8 }
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.closeIfClickOutside() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            if let self, let panel = self.panel,
               !panel.frame.contains(NSEvent.mouseLocation) {
                self.close()
            }
            return event
        }
    }

    private func closeIfClickOutside() {
        guard let panel else { return }
        if !panel.frame.contains(NSEvent.mouseLocation) {
            close()
        }
    }

    private func choose(_ action: SelectionAction) {
        let target = self.target
        close()
        SelectionService.shared.perform(action, target: target)
    }

    private func close() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        globalMonitor = nil
        localMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        target = nil
    }
}
