import AppKit
import SwiftUI

@main
struct SmershApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(nsImage: MenuBarIcon.image(recording: model.state == .recording))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.start()
        HotkeyManager.shared.start()
        if AppModel.shared.runningFromDiskImage {
            let alert = NSAlert()
            alert.messageText = "Move Smersh to Applications"
            alert.informativeText = "Smersh is running from a disk image. Drag it to Applications and eject the image for reliable operation."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
        if !ProcessInfo.processInfo.arguments.contains("--background") {
            AppModel.shared.showWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.stop()
        AppModel.shared.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication,
                                      hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.showWindow()
        return true
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Text(model.statusText)
            .font(.headline)
        Text("⌥⌘R — начать или остановить")
            .font(.caption)
            .foregroundStyle(.secondary)

        if let error = model.hotkeyError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let error = model.lastError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Divider()

        if model.state == .stopped {
            Button("Запустить движок") { model.startDaemon() }
        } else {
            Button(model.isRecording ? "Остановить диктовку" : "Начать диктовку") {
                model.toggle()
            }
            .disabled(model.isTranscribing)
        }

        Toggle(isOn: Binding(
            get: { model.config.paste != 0 },
            set: { model.setInsertionMode($0) }
        )) {
            Text(model.config.paste != 0 ? "Автовставка" : "Только в буфер")
        }

        Button("Открыть Smersh") { model.showWindow() }
        Button("Перезапустить движок") { model.restartEngine() }
        Button("Скопировать диагностику") { model.copyDiagnostics() }
        Button("Открыть лог") { model.openLog() }

        Divider()

        Button("Выход") { NSApp.terminate(nil) }
    }
}

@MainActor
final class SmershWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SmershWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Smersh"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 600, height: 560)
        window.center()
        window.contentViewController = NSHostingController(
            rootView: SettingsView(model: AppModel.shared)
        )
        window.setContentSize(NSSize(width: 660, height: 760))
        window.setFrameAutosaveName("SmershMainWindow")
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let visible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
            if !visible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

enum MenuBarIcon {
    static func image(recording: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
                .paragraphStyle: style,
            ]
            let text = NSAttributedString(string: "#", attributes: attributes)
            let textSize = text.size()
            text.draw(in: NSRect(x: (rect.width - textSize.width) / 2,
                                 y: (rect.height - textSize.height) / 2 - 0.5,
                                 width: textSize.width,
                                 height: textSize.height))
            if recording {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 4.5, y: 0.5,
                                            width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
