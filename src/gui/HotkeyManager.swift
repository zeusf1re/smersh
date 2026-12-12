import AppKit
import Carbon

final class HotkeyManager {
    static let shared = HotkeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var keyDown = false

    private init() {}

    private static let callback: EventHandlerProcPtr = { _, event, userData in
        guard let userData else { return noErr }
        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        manager.handle(event)
        return noErr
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
            InstallEventHandler(GetApplicationEventTarget(), HotkeyManager.callback,
                                buffer.count, buffer.baseAddress, userData, &handlerRef)
        }
        guard installStatus == noErr else {
            DispatchQueue.main.async {
                AppModel.shared.hotkeyError = String(
                    format: AppModel.shared.t("Не удалось установить обработчик хоткея (%d)"),
                    installStatus)
            }
            return
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x534D5248), id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_R),
                                         UInt32(cmdKey | optionKey),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if status != noErr {
            hotKeyRef = nil
            DispatchQueue.main.async {
                AppModel.shared.hotkeyError = String(
                    format: AppModel.shared.t("Хоткей ⌥⌘R занят другим приложением (%d)"),
                    status)
            }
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

    private func handle(_ event: EventRef?) {
        guard let event else { return }
        let kind = GetEventKind(event)
        if kind == UInt32(kEventHotKeyPressed) {
            guard !keyDown else { return }
            keyDown = true
            DispatchQueue.main.async {
                AppModel.shared.handleHotkey()
            }
        } else if kind == UInt32(kEventHotKeyReleased) {
            keyDown = false
        }
    }

}
