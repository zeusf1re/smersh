import AppKit
import Carbon

final class HotkeyManager {
    static let shared = HotkeyManager()

    private static let signature: OSType = 0x534D5248

    private var handlerRef: EventHandlerRef?
    private var handlerInstalled = false
    private var suspended = false
    private var registered: [HotkeySlot: EventHotKeyRef] = [:]
    private var currentBindings: [HotkeySlot: HotkeyBinding] = [:]
    private var down: Set<HotkeySlot> = []

    private init() {}

    private static let callback: EventHandlerProcPtr = { _, event, userData in
        guard let userData else { return noErr }
        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        return manager.handle(event) ? noErr : OSStatus(eventNotHandledErr)
    }

    @MainActor
    func start() {
        AppModel.shared.hotkeyError = nil
        suspended = false
        guard installHandlerIfNeeded() else { return }
        let bindings = AppModel.shared.hotkeyBindings
        currentBindings = bindings
        if let failure = registerAll(bindings), let binding = bindings[failure.0] {
            AppModel.shared.hotkeyError = AppModel.shared.hotkeyErrorMessage(
                slot: failure.0, binding: binding, status: failure.1)
        }
    }

    @MainActor
    func stop() {
        if down.contains(.pushToTalk) {
            down.remove(.pushToTalk)
            DispatchQueue.main.async {
                AppModel.shared.handlePTTUp()
            }
        }
        unregisterAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
        handlerRef = nil
        handlerInstalled = false
        suspended = false
        currentBindings = [:]
    }

    /// Unregister temporarily while the settings recorder captures a new
    /// combination, so even an already registered shortcut reaches the app.
    @MainActor
    func suspend() {
        guard handlerInstalled, !suspended else { return }
        suspended = true
        let wasHoldingPTT = down.contains(.pushToTalk)
        unregisterAll()
        if wasHoldingPTT {
            down.remove(.pushToTalk)
            DispatchQueue.main.async {
                AppModel.shared.handlePTTUp()
            }
        }
    }

    @MainActor
    func resume() {
        guard handlerInstalled, suspended else { return }
        suspended = false
        if let failure = registerAll(currentBindings),
           let binding = currentBindings[failure.0] {
            AppModel.shared.hotkeyError = AppModel.shared.hotkeyErrorMessage(
                slot: failure.0, binding: binding, status: failure.1)
        }
    }

    /// Transactionally replace all bindings. On failure the previous bindings
    /// are restored and the failed slot plus OSStatus are returned.
    @MainActor
    func apply(_ bindings: [HotkeySlot: HotkeyBinding]) -> (HotkeySlot, OSStatus)? {
        guard handlerInstalled else {
            return nil
        }
        if suspended {
            currentBindings = bindings
            return nil
        }
        let previous = currentBindings
        let wasHoldingPTT = down.contains(.pushToTalk)
        unregisterAll()
        if let failure = registerAll(bindings) {
            unregisterAll()
            _ = registerAll(previous)
            if wasHoldingPTT {
                down.remove(.pushToTalk)
                DispatchQueue.main.async {
                    AppModel.shared.handlePTTUp()
                }
            }
            return failure
        }
        currentBindings = bindings
        return nil
    }

    @MainActor
    private func installHandlerIfNeeded() -> Bool {
        if handlerInstalled { return true }

        let spec = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = spec.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), HotkeyManager.callback,
                                buffer.count, buffer.baseAddress, userData, &handlerRef)
        }
        guard status == noErr else {
            AppModel.shared.hotkeyError = String(
                format: AppModel.shared.t("Не удалось установить обработчик хоткея (%d)"),
                status)
            return false
        }
        handlerInstalled = true
        return true
    }

    private func registerAll(_ bindings: [HotkeySlot: HotkeyBinding]) -> (HotkeySlot, OSStatus)? {
        var firstFailure: (HotkeySlot, OSStatus)?
        for slot in HotkeySlot.allCases {
            guard let binding = bindings[slot] else { continue }
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: HotkeyManager.signature, id: slot.id)
            let status = RegisterEventHotKey(binding.keyCode, binding.modifiers, hotKeyID,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[slot] = ref
            } else if firstFailure == nil {
                firstFailure = (slot, status == noErr ? OSStatus(-1) : status)
            }
        }
        return firstFailure
    }

    private func unregisterAll() {
        for ref in registered.values {
            UnregisterEventHotKey(ref)
        }
        registered.removeAll()
        down.removeAll()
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
              hotKeyID.signature == HotkeyManager.signature,
              let slot = HotkeySlot.allCases.first(where: { $0.id == hotKeyID.id }) else {
            return false
        }

        let kind = GetEventKind(event)
        if kind == UInt32(kEventHotKeyPressed) {
            if down.contains(slot) { return true }
            down.insert(slot)
            DispatchQueue.main.async {
                switch slot {
                case .toggle:
                    AppModel.shared.handleHotkey()
                case .selection:
                    SelectionPalette.shared.show()
                case .pushToTalk:
                    AppModel.shared.handlePTTDown()
                }
            }
        } else if kind == UInt32(kEventHotKeyReleased) {
            down.remove(slot)
            if slot == .pushToTalk {
                DispatchQueue.main.async {
                    AppModel.shared.handlePTTUp()
                }
            }
        }
        return true
    }
}
