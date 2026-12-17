import AppKit
import AVFoundation
import ApplicationServices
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

    var homeURL: URL { fileManager.homeDirectoryForCurrentUser }
    var configURL: URL { homeURL.appendingPathComponent(".config/smersh/config") }
    var stateDirURL: URL { homeURL.appendingPathComponent(".local/state/smersh") }
    var statusURL: URL { stateDirURL.appendingPathComponent("status.json") }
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
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.2"
    }

    func t(_ russian: String) -> String {
        L10n.t(russian, config.uiLang)
    }

    private init() {}

    func start() {
        readConfig()
        refreshPermissions()
        startDaemon()
        startTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.checkForUpdates(manual: false)
        }
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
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
            """
            try text.write(to: configURL, atomically: true, encoding: .utf8)
            if let pid = daemonPid, Darwin.kill(pid, 0) == 0 {
                Darwin.kill(pid, SIGHUP)
            }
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
                state = .stopped
            }
            return
        }
        if status.pid > 0, Darwin.kill(status.pid, 0) == 0 {
            if daemonPid != status.pid {
                daemonPid = status.pid
            }
            if let newState = DaemonState(rawValue: status.state) {
                state = newState
            }
        } else if daemonPid == status.pid || daemonPid == nil {
            daemonPid = nil
            daemonProcess = nil
            state = .stopped
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        micAuthorization = AVCaptureDevice.authorizationStatus(for: .audio)
        axTrusted = AXIsProcessTrusted()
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

    func showWindow() {
        SmershWindowController.shared.show()
    }

    func setInsertionMode(_ automatic: Bool) {
        config.paste = automatic ? 1 : 0
        applyConfig()
    }

    func requestMicrophoneIfNeeded() {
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
