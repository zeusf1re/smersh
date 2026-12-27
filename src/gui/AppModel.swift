import AppKit
import AVFoundation
import ApplicationServices
import Carbon
import Darwin
import Foundation

@_silgen_name("proc_pidpath")
private func _smersh_proc_pidpath(_ pid: Int32, _ buffer: UnsafeMutableRawPointer!,
                                 _ buffersize: UInt32) -> Int32

enum DaemonState: String {
    case idle
    case recording
    case transcribing
    case stopped
}

struct DaemonStatus: Decodable {
    let state: String
    let pid: Int32
    let since: Int64?
}

struct SmershConfig: Equatable {
    var lang = "ru"
    var maxSeconds = 120
    var paste = 1
    var sounds = 1
    var threads = 4
    var uiLang = "system"
    var updateCheck = 1
    var toggleHotkey = HotkeyBinding.defaultToggle
    var selectionHotkey = HotkeyBinding.defaultSelection
    var pttHotkey = HotkeyBinding.defaultPushToTalk
    var history = 1
    var historyDays = 90
    var postEnabled = 0
    var postProvider = "rules"
    var postModel = "light"
    var postOllamaModel = ""
    var postTimeout = 15
    var netEnabled = 0
    var netPort = 8787
    var netToken = ""
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var state: DaemonState = .stopped
    @Published var config = SmershConfig()
    @Published var micAuthorization: AVAuthorizationStatus = .notDetermined
    @Published var axTrusted = false
    @Published var lastError: String?
    @Published var hotkeyError: String?
    @Published var updateState: UpdateState = .idle

    private(set) var daemonPid: Int32?
    private var daemonProcess: Process?
    private var timer: Timer?
    private var tick = 0
    private var configWork: DispatchWorkItem?

    private let fileManager = FileManager.default
    private var pttHeld = false

    var homeURL: URL { fileManager.homeDirectoryForCurrentUser }
    var configURL: URL { homeURL.appendingPathComponent(".config/smersh/config") }
    var stateDirURL: URL { homeURL.appendingPathComponent(".local/state/smersh") }
    var statusURL: URL { stateDirURL.appendingPathComponent("status.json") }
    var historyURL: URL {
        homeURL.appendingPathComponent(".local/share/smersh/history.jsonl")
    }
    var logURL: URL { stateDirURL.appendingPathComponent("smersh.log") }
    var daemonURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/smersh-daemon")
    }
    var modelURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/models/ggml-large-v3-turbo-q5_0.bin")
    }
    var whisperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli")
    }
    var cliURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/smersh-cli")
    }

    var runningFromDiskImage: Bool {
        Bundle.main.bundleURL.path.hasPrefix("/Volumes/")
    }

    var hasQuarantine: Bool {
        let path = Bundle.main.bundleURL.path
        return path.withCString { getxattr($0, "com.apple.quarantine", nil, 0, 0, 0) > 0 }
    }

    var daemonRunning: Bool {
        guard let pid = daemonPid else { return false }
        return Darwin.kill(pid, 0) == 0
    }

    var isRecording: Bool { state == .recording }
    var isTranscribing: Bool { state == .transcribing }

    var statusText: String {
        switch state {
        case .recording: return t("Идёт запись…")
        case .transcribing: return t("Распознаю…")
        case .idle: return t("Готов")
        case .stopped: return t("Движок остановлен")
        }
    }

    var statusSymbol: String {
        switch state {
        case .recording: return "record.circle"
        case .transcribing: return "waveform"
        case .idle: return "checkmark.circle"
        case .stopped: return "pause.circle"
        }
    }

    var micGranted: Bool { micAuthorization == .authorized }

    var micStatusText: String {
        switch micAuthorization {
        case .authorized: return t("Разрешён")
        case .denied: return t("Запрещён")
        case .restricted: return t("Ограничен")
        case .notDetermined: return t("Не запрошен")
        @unknown default: return t("Неизвестно")
        }
    }

    var axStatusText: String { axTrusted ? t("Разрешён") : t("Не выдан") }

    var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
    }

    // MARK: - Hotkeys

    var hotkeyBindings: [HotkeySlot: HotkeyBinding] {
        bindings(from: config)
    }

    func binding(for slot: HotkeySlot) -> HotkeyBinding {
        switch slot {
        case .toggle: return config.toggleHotkey
        case .selection: return config.selectionHotkey
        case .pushToTalk: return config.pttHotkey
        }
    }

    private func bindings(from cfg: SmershConfig) -> [HotkeySlot: HotkeyBinding] {
        [
            .toggle: cfg.toggleHotkey,
            .selection: cfg.selectionHotkey,
            .pushToTalk: cfg.pttHotkey,
        ]
    }

    func setBinding(_ binding: HotkeyBinding, for slot: HotkeySlot) {
        let core = HotkeyFormatter.commandFlag | HotkeyFormatter.optionFlag |
                   HotkeyFormatter.controlFlag
        guard binding.modifiers & core != 0 else {
            hotkeyError = t("Нужен хотя бы один из ⌘, ⌥ или ⌃.")
            return
        }
        var newConfig = config
        switch slot {
        case .toggle: newConfig.toggleHotkey = binding
        case .selection: newConfig.selectionHotkey = binding
        case .pushToTalk: newConfig.pttHotkey = binding
        }
        let newBindings = bindings(from: newConfig)
        for other in HotkeySlot.allCases where other != slot {
            if newBindings[other] == binding {
                hotkeyError = String(format: t("Сочетание %@ уже используется другим действием."),
                                     binding.display)
                return
            }
        }
        if let failure = HotkeyManager.shared.apply(newBindings) {
            let failed = newBindings[failure.0] ?? binding
            hotkeyError = String(format: t("Хоткей %@ занят другим приложением (%d)"),
                                 failed.display, failure.1)
            return
        }
        hotkeyError = nil
        config = newConfig
        applyConfig()
    }

    func resetBinding(for slot: HotkeySlot) {
        setBinding(slot.defaultBinding, for: slot)
    }

    func hotkeyErrorMessage(slot: HotkeySlot, binding: HotkeyBinding,
                            status: OSStatus) -> String {
        String(format: t("Хоткей %@ занят другим приложением (%d)"), binding.display, status)
    }

    func t(_ russian: String) -> String {
        L10n.t(russian, config.uiLang)
    }

    func formatBytes(_ bytes: Int64) -> String {
        LLMModelStore.formatBytes(bytes, uiLang: config.uiLang)
    }

    private init() {}

    func start() {
        readConfig()
        if config.netEnabled != 0 && config.netToken.isEmpty {
            config.netToken = Self.generateToken()
            saveConfig()
        }
        refreshPermissions()
        TextRewrite.sweepStaleTempDirs()
        startDaemon()
        updateLocalServer()
        startTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.checkForUpdates(manual: false)
        }
    }

    func shutdown() {
        SelectionService.shared.cancelActiveRewrite()
        timer?.invalidate()
        timer = nil
        pttHeld = false
        LocalServer.shared.stop()
        stopDaemon()
    }

    // MARK: - Config

    func readConfig() {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return }
        var cfg = SmershConfig()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "lang": cfg.lang = value
            case "max_seconds": cfg.maxSeconds = Int(value) ?? cfg.maxSeconds
            case "paste": cfg.paste = Int(value) ?? cfg.paste
            case "sounds": cfg.sounds = Int(value) ?? cfg.sounds
            case "threads": cfg.threads = Int(value) ?? cfg.threads
            case "ui_lang": cfg.uiLang = value
            case "update_check": cfg.updateCheck = Int(value) ?? cfg.updateCheck
            case "hotkey_key":
                if let code = UInt32(value) { cfg.toggleHotkey.keyCode = code }
            case "hotkey_mods":
                let mask = HotkeyBinding.parseModifiers(value)
                if mask != 0 { cfg.toggleHotkey.modifiers = mask }
            case "selection_key":
                if let code = UInt32(value) { cfg.selectionHotkey.keyCode = code }
            case "selection_mods":
                let mask = HotkeyBinding.parseModifiers(value)
                if mask != 0 { cfg.selectionHotkey.modifiers = mask }
            case "ptt_key":
                if let code = UInt32(value) { cfg.pttHotkey.keyCode = code }
            case "ptt_mods":
                let mask = HotkeyBinding.parseModifiers(value)
                if mask != 0 { cfg.pttHotkey.modifiers = mask }
            case "history": cfg.history = Int(value) ?? cfg.history
            case "history_days": cfg.historyDays = Int(value) ?? cfg.historyDays
            case "post_enabled": cfg.postEnabled = (Int(value) ?? cfg.postEnabled) != 0 ? 1 : 0
            case "post_provider":
                if ["rules", "llama", "ollama"].contains(value) { cfg.postProvider = value }
            case "post_model":
                if ["light", "smart"].contains(value) { cfg.postModel = value }
            case "post_ollama_model": cfg.postOllamaModel = value
            case "post_timeout":
                if let timeout = Int(value) {
                    cfg.postTimeout = min(max(timeout, 1), 120)
                }
            case "net_enabled": cfg.netEnabled = Int(value) ?? cfg.netEnabled
            case "net_port":
                if let port = Int(value), port >= 1024, port <= 65535 {
                    cfg.netPort = port
                }
            case "net_token": cfg.netToken = value
            default: break
            }
        }
        config = cfg
    }

    func applyConfig() {
        configWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveConfig()
        }
        configWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func saveConfig() {
        do {
            try fileManager.createDirectory(at: configURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            let text = """
            # Smersh config
            lang=\(config.lang)
            max_seconds=\(config.maxSeconds)
            paste=\(config.paste)
            sounds=\(config.sounds)
            threads=\(config.threads)
            ui_lang=\(config.uiLang)
            update_check=\(config.updateCheck)
            hotkey_key=\(config.toggleHotkey.keyCode)
            hotkey_mods=\(config.toggleHotkey.modifiersString)
            selection_key=\(config.selectionHotkey.keyCode)
            selection_mods=\(config.selectionHotkey.modifiersString)
            ptt_key=\(config.pttHotkey.keyCode)
            ptt_mods=\(config.pttHotkey.modifiersString)
            history=\(config.history)
            history_days=\(config.historyDays)
            post_enabled=\(config.postEnabled)
            post_provider=\(config.postProvider)
            post_model=\(config.postModel)
            post_ollama_model=\(config.postOllamaModel)
            post_timeout=\(config.postTimeout)
            net_enabled=\(config.netEnabled)
            net_port=\(config.netPort)
            net_token=\(config.netToken)
            """
            try text.write(to: configURL, atomically: true, encoding: .utf8)
            if let pid = daemonPid, Darwin.kill(pid, 0) == 0 {
                Darwin.kill(pid, SIGHUP)
            }
            updateLocalServer()
        } catch {
            lastError = String(format: t("Не удалось сохранить конфиг: %@"), error.localizedDescription)
        }
    }

    // MARK: - Daemon

    func startDaemon() {
        if let pid = daemonPid, Darwin.kill(pid, 0) == 0 {
            return
        }
        if let status = readStatus(), status.state != "stopped", status.pid > 0,
           Darwin.kill(status.pid, 0) == 0, isDaemon(pid: status.pid) {
            daemonPid = status.pid
            state = DaemonState(rawValue: status.state) ?? .idle
            return
        }
        try? fileManager.removeItem(at: statusURL)
        guard fileManager.isExecutableFile(atPath: daemonURL.path) else {
            lastError = String(format: t("Не найден движок: %@"), daemonURL.path)
            state = .stopped
            return
        }
        let process = Process()
        process.executableURL = daemonURL
        process.arguments = []
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            daemonProcess = process
            daemonPid = process.processIdentifier
            lastError = nil
            state = .idle
        } catch {
            lastError = String(format: t("Не удалось запустить движок: %@"), error.localizedDescription)
            state = .stopped
        }
    }

    func stopDaemon() {
        guard let pid = daemonPid else {
            state = .stopped
            return
        }
        if Darwin.kill(pid, 0) == 0 {
            Darwin.kill(pid, SIGTERM)
            for _ in 0..<40 {
                if Darwin.kill(pid, 0) != 0 { break }
                usleep(50_000)
            }
            if Darwin.kill(pid, 0) == 0 {
                Darwin.kill(pid, SIGKILL)
            }
        }
        daemonPid = nil
        daemonProcess = nil
        state = .stopped
    }

    func restartEngine() {
        stopDaemon()
        startDaemon()
    }

    func toggle() {
        guard state != .transcribing else { return }
        SelectionService.shared.cancelActiveRewrite()
        if daemonPid == nil || state == .stopped {
            startDaemon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.sendToggle()
            }
        } else {
            sendToggle()
        }
    }

    private func sendToggle() {
        guard let pid = daemonPid, Darwin.kill(pid, 0) == 0 else {
            lastError = t("Движок не запущен")
            return
        }
        Darwin.kill(pid, SIGUSR2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refreshStatus()
        }
    }

    func handleHotkey() {
        toggle()
    }

    func handlePTTDown() {
        guard !pttHeld else { return }
        pttHeld = true
        if state == .transcribing { return }
        SelectionService.shared.cancelActiveRewrite()
        guard let pid = daemonPid, state != .stopped, Darwin.kill(pid, 0) == 0 else {
            startDaemon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.pttHeld else { return }
                self.sendDaemonSignal(SIGWINCH)
            }
            return
        }
        sendDaemonSignal(SIGWINCH)
    }

    func handlePTTUp() {
        guard pttHeld else { return }
        pttHeld = false
        sendDaemonSignal(SIGURG)
    }

    private func sendDaemonSignal(_ signal: Int32) {
        guard let pid = daemonPid, Darwin.kill(pid, 0) == 0 else { return }
        Darwin.kill(pid, signal)
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tick &+= 1
                self.refreshStatus()
                if self.tick % 8 == 0 {
                    self.refreshPermissions()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func readStatus() -> DaemonStatus? {
        guard let data = try? Data(contentsOf: statusURL) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: data)
    }

    private func isDaemon(pid: Int32) -> Bool {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBytes { raw -> Int32 in
            _smersh_proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        guard length > 0 else { return false }
        return String(cString: buffer).hasSuffix("smersh-daemon")
    }

    private func refreshStatus() {
        guard let status = readStatus() else {
            if let pid = daemonPid, Darwin.kill(pid, 0) != 0 {
                daemonPid = nil
                daemonProcess = nil
                if state != .stopped {
                    state = .stopped
                }
            }
            return
        }
        if status.pid > 0, Darwin.kill(status.pid, 0) == 0 {
            if daemonPid != status.pid {
                daemonPid = status.pid
            }
            if let newState = DaemonState(rawValue: status.state), state != newState {
                state = newState
            }
        } else if daemonPid == status.pid || daemonPid == nil {
            daemonPid = nil
            daemonProcess = nil
            if state != .stopped {
                state = .stopped
            }
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if micAuthorization != mic {
            micAuthorization = mic
        }
        let trusted = AXIsProcessTrusted()
        if axTrusted != trusted {
            axTrusted = trusted
        }
    }

    func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refreshPermissions() }
            }
        case .denied, .restricted:
            openMicrophoneSettings()
        case .authorized:
            break
        @unknown default:
            openMicrophoneSettings()
        }
    }

    func requestAccessibility() {
        // Ad-hoc signatures change on every build, so macOS keeps an old,
        // stale entry in the Accessibility list. That entry has a dead icon
        // and its toggle does nothing, and requesting access again does not
        // refresh it. Remove the stale entry for this bundle id first.
        if !AXIsProcessTrusted() {
            resetStaleAccessibilityEntry()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [key: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self?.refreshPermissions()
            }
        }
    }

    private func resetStaleAccessibilityEntry() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func openAccessibilitySettings() {
        openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openMicrophoneSettings() {
        openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    private func openSettingsPane(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    func openLog() {
        do {
            try fileManager.createDirectory(at: stateDirURL, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: logURL.path) {
                fileManager.createFile(atPath: logURL.path, contents: nil)
            }
            NSWorkspace.shared.open(logURL)
        } catch {
            lastError = String(format: t("Не удалось открыть лог: %@"), error.localizedDescription)
        }
    }

    func showTranscribeWindow() {
        TranscribeWindowController.shared.show()
    }

    func showVocabularyWindow() {
        VocabularyWindowController.shared.show()
    }

    func showLLMModelsWindow() {
        LLMModelsWindowController.shared.show()
    }

    func showHistoryWindow() {
        HistoryWindowController.shared.show()
    }

    func showWindow() {
        SmershWindowController.shared.show()
    }

    func setInsertionMode(_ automatic: Bool) {
        config.paste = automatic ? 1 : 0
        applyConfig()
    }

    static func generateToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    func setLocalLinkEnabled(_ enabled: Bool) {
        config.netEnabled = enabled ? 1 : 0
        if enabled && config.netToken.isEmpty {
            config.netToken = Self.generateToken()
        }
        applyConfig()
    }

    func regenerateNetToken() {
        config.netToken = Self.generateToken()
        applyConfig()
    }

    private func updateLocalServer() {
        let port: UInt16
        if config.netPort >= 1024 && config.netPort <= 65535 {
            port = UInt16(config.netPort)
        } else {
            port = 8787
        }
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        LocalServer.shared.configure(enabled: config.netEnabled != 0,
                                     port: port,
                                     token: config.netToken,
                                     version: version,
                                     name: name,
                                     defaultLang: config.lang,
                                     cliURL: cliURL)
    }

    func requestMicrophoneIfNeeded() {
        if ProcessInfo.processInfo.environment["SMERSH_TEST_SKIP_MIC_PROMPT"] == "1" {
            return
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            requestMicrophone()
        }
    }

    func copyDiagnostics() {
        var lines: [String] = []
        lines.append("Smersh \(version)")
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        #if arch(arm64)
        lines.append("Architecture: arm64")
        #else
        lines.append("Architecture: x86_64")
        #endif
        lines.append("App: \(Bundle.main.bundleURL.path)")
        lines.append("Running from disk image: \(runningFromDiskImage)")
        lines.append("Quarantine attribute: \(hasQuarantine)")
        lines.append("Engine: \(daemonRunning ? "running (pid \(daemonPid ?? 0))" : "stopped")")
        lines.append("Microphone: \(micStatusText)")
        lines.append("Accessibility: \(axStatusText)")
        lines.append("Model present: \(fileManager.fileExists(atPath: modelURL.path))")
        lines.append("Whisper present: \(fileManager.fileExists(atPath: whisperURL.path))")
        lines.append("Insertion: \(config.paste != 0 ? "automatic" : "clipboard")")
        let postState = config.postEnabled != 0 ? "on" : "off"
        let ollamaModel = config.postOllamaModel.isEmpty ? "(none)" : config.postOllamaModel
        lines.append("Post-processing: \(postState) (provider=\(config.postProvider), model=\(config.postModel), ollama_model=\(ollamaModel), timeout=\(config.postTimeout)s)")
        let llmModelsDir = LLMModelStore.modelDirectory()
        let lightInstalled = LLMModelStore.isInstalled(LLMModelCatalog.light, in: llmModelsDir)
        let smartInstalled = LLMModelStore.isInstalled(LLMModelCatalog.smart, in: llmModelsDir)
        lines.append("LLM models dir: \(llmModelsDir.path)")
        lines.append("LLM models installed: light=\(lightInstalled ? "installed" : "missing"), smart=\(smartInstalled ? "installed" : "missing")")
        if let hotkeyError { lines.append("Hotkey error: \(hotkeyError)") }
        if let lastError { lines.append("Last error: \(lastError)") }
        lines.append("--- log tail ---")
        lines.append(logTail(lines: 40))

        let text = lines.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastError = t("Диагностика скопирована в буфер обмена.")
    }

    private func logTail(lines count: Int) -> String {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else {
            return "(log not found)"
        }
        let all = text.split(separator: "\n", omittingEmptySubsequences: false)
        return all.suffix(count).joined(separator: "\n")
    }
}
