import AVFoundation
import Foundation
import UIKit

enum AppPhase: Equatable {
    case idle
    case recording
    case processing
    case done
    case error
    /// Local transcription was chosen but the model is not downloaded yet.
    /// `pendingRecordingURL` is preserved until the model is available.
    case needsModel
}

@MainActor
final class AppModel: ObservableObject {
    let recorder = AudioRecorder()
    let historyStore: HistoryStore
    let modelManager: ModelManager

    @Published var pairedMac: PairedMac?
    @Published var phase: AppPhase = .idle
    @Published var transcript = ""
    @Published var lastError: String?
    @Published var history: [HistoryItem] = []
    @Published var copiedRecently = false
    @Published var copiedHistoryID: UUID?
    @Published var pairingInProgress = false
    @Published var pairingError: String?
    @Published var connectionTestInProgress = false
    @Published var connectionTestMessage: String?
    @Published var connectionTestOK = false
    @Published var showSettings = false
    @Published var transcriptionLanguage: String {
        didSet {
            UserDefaults.standard.set(transcriptionLanguage, forKey: "transcriptionLanguage")
        }
    }
    @Published var uiLanguage: String {
        didSet {
            UserDefaults.standard.set(uiLanguage, forKey: "uiLanguage")
            modelManager.languageSetting = uiLanguage
        }
    }

    private(set) var pendingRecordingURL: URL?
    private var pendingLanguage = "ru"
    private var copyResetWork: DispatchWorkItem?

    private let defaults = UserDefaults.standard
    private let transcriptionService: TranscriptionService
    private var transcriptionTask: Task<Void, Never>?

    init(historyStore: HistoryStore = HistoryStore(),
         transcriptionService: TranscriptionService? = nil,
         modelManager: ModelManager? = nil,
         launchArguments: [String] = ProcessInfo.processInfo.arguments) {
        self.historyStore = historyStore
        if let transcriptionService {
            self.transcriptionService = transcriptionService
        } else {
#if DEBUG
            if launchArguments.contains("-uiTestUseFakeLocalEngine") {
                // UI-test only: deterministic offline local engine (no WhisperKit,
                // no model download, no Mac probe/network).
                self.transcriptionService = TranscriptionService(
                    localEngine: FakeLocalEngine(),
                    macProbe: { _ in .unreachable }
                )
            } else {
                self.transcriptionService = TranscriptionService()
            }
#else
            self.transcriptionService = TranscriptionService()
#endif
        }
        let defaults = UserDefaults.standard
        if launchArguments.contains("-uiTestReset") {
            KeychainStore.deleteToken()
            defaults.removeObject(forKey: "pairedName")
            defaults.removeObject(forKey: "pairedURL")
            defaults.removeObject(forKey: "transcriptionLanguage")
            defaults.removeObject(forKey: "uiLanguage")
            defaults.removeObject(forKey: ModelPresetStore.defaultsKey)
            try? FileManager.default.removeItem(at: historyStore.fileURL)
            // Start UI tests with no downloaded model so the settings screen
            // exercises the not-downloaded state deterministically.
            try? FileManager.default.removeItem(at: WhisperModelStorage.default.baseDirectory)
        }
        let resolvedModelManager = modelManager ?? ModelManager()
        self.modelManager = resolvedModelManager
        transcriptionLanguage = defaults.string(forKey: "transcriptionLanguage") ?? "ru"
        uiLanguage = defaults.string(forKey: "uiLanguage") ?? "system"
        resolvedModelManager.languageSetting = uiLanguage
        if let urlString = defaults.string(forKey: "pairedURL"),
           let url = MacLinkClient.normalizeBaseURL(urlString),
           let token = KeychainStore.readToken(), !token.isEmpty {
            pairedMac = PairedMac(name: defaults.string(forKey: "pairedName") ?? "Mac",
                                  baseURL: url, token: token)
        }
        history = historyStore.load()
    }

    func t(_ russian: String) -> String {
        Localizer.t(russian, uiLanguage)
    }

    // MARK: - Pairing (optional; unpaired means local iPhone mode)

    func pair(urlString: String, token: String, name: String) async {
        guard let baseURL = MacLinkClient.normalizeBaseURL(urlString) else {
            pairingError = t("Некорректный адрес Mac.")
            return
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            pairingError = t("Введите адрес и токен Mac.")
            return
        }
        pairingInProgress = true
        pairingError = nil
        let client = MacLinkClient(baseURL: baseURL, token: trimmedToken)
        do {
            let status = try await client.status()
            let macName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? status.name : name
            let paired = PairedMac(name: macName, baseURL: baseURL, token: trimmedToken)
            pairedMac = paired
            defaults.set(macName, forKey: "pairedName")
            defaults.set(baseURL.absoluteString, forKey: "pairedURL")
            KeychainStore.saveToken(trimmedToken)
            pairingInProgress = false
            pairingError = nil
            connectionTestMessage = nil
        } catch {
            pairingInProgress = false
            pairingError = MacLinkClient.message(for: error, setting: uiLanguage)
        }
    }

    func unpair() {
        transcriptionTask?.cancel()
        recorder.cancel()
        if let pendingRecordingURL {
            try? FileManager.default.removeItem(at: pendingRecordingURL)
        }
        pendingRecordingURL = nil
        KeychainStore.deleteToken()
        defaults.removeObject(forKey: "pairedName")
        defaults.removeObject(forKey: "pairedURL")
        pairedMac = nil
        phase = .idle
        transcript = ""
        lastError = nil
        copiedRecently = false
        connectionTestMessage = nil
        connectionTestOK = false
    }

    func testConnection() {
        guard let pairedMac, !connectionTestInProgress else { return }
        connectionTestInProgress = true
        connectionTestMessage = nil
        connectionTestOK = false
        let client = MacLinkClient(baseURL: pairedMac.baseURL, token: pairedMac.token)
        let language = uiLanguage
        Task {
            do {
                let status = try await client.status()
                connectionTestOK = true
                connectionTestMessage = Localizer.t("Связь работает", language) +
                    (status.name.isEmpty ? "" : " — \(status.name)")
            } catch {
                connectionTestOK = false
                connectionTestMessage = MacLinkClient.message(for: error, setting: language)
            }
            connectionTestInProgress = false
        }
    }

    // MARK: - Recording and transcription

    func toggleRecording() {
        switch phase {
        case .recording:
            Task { await finishRecording() }
        case .processing:
            break
        default:
            Task { await beginRecording() }
        }
    }

    private func beginRecording() async {
        if let pendingRecordingURL {
            try? FileManager.default.removeItem(at: pendingRecordingURL)
            self.pendingRecordingURL = nil
        }
        lastError = nil
        transcript = ""
        copiedRecently = false
        do {
            _ = try await recorder.start()
            phase = .recording
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch RecorderError.permissionDenied {
            phase = .error
            lastError = t("Нет доступа к микрофону. Разрешите его в настройках iPhone.")
        } catch {
            phase = .error
            lastError = t("Не удалось начать запись.")
        }
    }

    private func finishRecording() async {
        guard let url = recorder.stop() else {
            phase = .idle
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        pendingRecordingURL = url
        pendingLanguage = transcriptionLanguage
        await transcribePending()
    }

    func cancelRecording() {
        guard phase == .recording else { return }
        recorder.cancel()
        phase = .idle
        lastError = nil
    }

    var canRetry: Bool {
        pendingRecordingURL != nil
    }

    func retryTranscription() {
        guard canRetry, phase == .error, !isProcessing else { return }
        Task { await transcribePending() }
    }

    func cancelTranscription() {
        transcriptionTask?.cancel()
    }

    private(set) var isProcessing = false

    /// Stages a finished recording for transcription. Production sets this in
    /// `finishRecording`; exposed internally so routing can be unit-tested
    /// without the microphone.
    func stagePendingRecording(url: URL, language: String) {
        pendingRecordingURL = url
        pendingLanguage = language
    }

    func transcribePending() async {
        guard !isProcessing, let url = pendingRecordingURL else {
            return
        }
        isProcessing = true
        phase = .processing
        lastError = nil
        let language = pendingLanguage
        let pairedMac = self.pairedMac
        let service = transcriptionService
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let output = try await service.transcribe(fileURL: url,
                                                         language: language,
                                                         pairedMac: pairedMac)
                if Task.isCancelled {
                    self.handleCancelledTranscription(for: url)
                    return
                }
                try? FileManager.default.removeItem(at: url)
                self.pendingRecordingURL = nil
                self.transcript = output.text
                self.addHistory(text: output.text, language: language, macName: output.engineName)
                self.phase = .done
                self.copyTranscript(automatic: true)
            } catch TranscriptionServiceError.needsModel {
                if Task.isCancelled {
                    self.handleCancelledTranscription(for: url)
                } else {
                    // Keep the recording so it can be transcribed after download.
                    self.phase = .needsModel
                    self.lastError = nil
                }
            } catch {
                if Task.isCancelled {
                    self.handleCancelledTranscription(for: url)
                } else {
                    self.lastError = self.transcriptionErrorMessage(for: error)
                    self.phase = .error
                }
            }
        }
        transcriptionTask = task
        defer {
            transcriptionTask = nil
            isProcessing = false
        }
        await task.value
    }

    private func handleCancelledTranscription(for url: URL) {
        try? FileManager.default.removeItem(at: url)
        if pendingRecordingURL == url {
            pendingRecordingURL = nil
        }
        if phase == .processing {
            phase = .idle
        }
        lastError = nil
    }

    private func transcriptionErrorMessage(for error: Error) -> String {
        if let serviceError = error as? TranscriptionServiceError {
            return serviceError.message(setting: uiLanguage)
        }
        if let localError = error as? LocalWhisperError {
            switch localError {
            case .emptyTranscription:
                return t("Не удалось распознать речь.")
            case .modelUnavailable:
                return t("Модель распознавания недоступна. Загрузите её заново.")
            }
        }
        if error is CancellationError {
            return t("Распознавание отменено.")
        }
        return MacLinkClient.message(for: error, setting: uiLanguage)
    }

    // MARK: - Missing local model

    /// Re-syncs model download state with disk (e.g. on returning to the app).
    func refreshModelState() {
        modelManager.refreshState()
    }

    /// Downloads the current preset model, then transcribes the preserved
    /// recording. Keeps `pendingRecordingURL` if the download does not finish.
    @MainActor
    func downloadModelAndTranscribe() async {
        guard let pendingURL = pendingRecordingURL, !isProcessing,
              !modelManager.isDownloading else { return }
        await modelManager.download(modelManager.preset)
        // `unpair()`/`resetTranscript()` clear the pending recording while the
        // download is in flight; do not resurrect a stale error or phase.
        guard pendingRecordingURL == pendingURL else { return }
        if modelManager.state == .ready {
            await transcribePending()
        } else if let message = modelManager.errorMessage {
            lastError = message
            phase = .error
        } else if phase != .needsModel {
            phase = .needsModel
        }
    }

    func resetTranscript() {
        transcriptionTask?.cancel()
        if let pendingRecordingURL {
            try? FileManager.default.removeItem(at: pendingRecordingURL)
        }
        pendingRecordingURL = nil
        phase = .idle
        transcript = ""
        lastError = nil
        copiedRecently = false
    }

    // MARK: - Clipboard and history

    func copyTranscript(automatic: Bool = false) {
        guard !transcript.isEmpty else { return }
        UIPasteboard.general.string = transcript
        copiedRecently = true
        if automatic {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copiedRecently = false
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    func deleteHistory(_ item: HistoryItem) {
        history.removeAll { $0.id == item.id }
        historyStore.save(history)
    }

    func clearHistory() {
        history = []
        historyStore.save([])
    }

    func copyHistoryItem(_ item: HistoryItem) {
        UIPasteboard.general.string = item.text
        copiedHistoryID = item.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let id = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            if self?.copiedHistoryID == id {
                self?.copiedHistoryID = nil
            }
        }
    }

    private func addHistory(text: String, language: String, macName: String) {
        let item = HistoryItem(date: Date(), text: text, language: language, macName: macName)
        history.insert(item, at: 0)
        if history.count > 100 {
            history = Array(history.prefix(100))
        }
        historyStore.save(history)
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}
