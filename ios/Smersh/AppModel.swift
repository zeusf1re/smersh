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
    let recorder: AudioRecorder
    let historyStore: HistoryStore
    let modelManager: ModelManager

    @Published var pairedMac: PairedMac?
    @Published var phase: AppPhase = .idle
    @Published var transcript = ""
    @Published var lastError: String?
    /// 0...1 progress while transcribing locally, `nil` when indeterminate
    /// (for example on the Mac path).
    @Published var transcriptionProgress: Double?
    @Published var interruptionNotice: String?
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
    private let backgroundExecution = BackgroundExecutionManager()
    private var transcriptionTask: Task<Void, Never>?
    private var transcriptionGeneration = 0
    /// Incremented whenever a start attempt is superseded by `cancelRecording()`,
    /// `unpair()`, or an audio interruption. A start attempt whose generation no
    /// longer matches discards its result instead of entering `.recording`.
    private var recordingStartGeneration = 0
    /// Generation of the in-flight `recorder.start()`, if any. Guards against
    /// double-taps starting a second recorder during the async startup window.
    private var activeRecordingStartGeneration: Int?

    private var isStartingRecording: Bool { activeRecordingStartGeneration != nil }

    init(historyStore: HistoryStore = HistoryStore(),
         transcriptionService: TranscriptionService? = nil,
         modelManager: ModelManager? = nil,
         recorder: AudioRecorder? = nil,
         launchArguments: [String] = ProcessInfo.processInfo.arguments) {
        self.historyStore = historyStore
        self.recorder = recorder ?? AudioRecorder()
        if let transcriptionService {
            self.transcriptionService = transcriptionService
        } else {
#if DEBUG
            let useFakeEngine = launchArguments.contains("-uiTestUseFakeLocalEngine")
                || launchArguments.contains("-uiTestSlowFakeEngine")
            if useFakeEngine {
                // UI-test only: deterministic offline local engine (no WhisperKit,
                // no model download, no Mac probe/network). `-uiTestSlowFakeEngine`
                // delays the result so `.processing` and Cancel are observable.
                let slow = launchArguments.contains("-uiTestSlowFakeEngine")
                self.transcriptionService = TranscriptionService(
                    localEngine: FakeLocalEngine(delayNanoseconds: slow ? 8_000_000_000 : 0),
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
        self.recorder.onInterrupted = { [weak self] url in
            self?.handleRecordingInterruption(partialURL: url)
        }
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
        transcriptionGeneration &+= 1
        recordingStartGeneration &+= 1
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
        transcriptionProgress = nil
        interruptionNotice = nil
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
        guard !isStartingRecording else { return }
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
        guard activeRecordingStartGeneration == nil else { return }
        recordingStartGeneration &+= 1
        let generation = recordingStartGeneration
        activeRecordingStartGeneration = generation
        defer {
            if activeRecordingStartGeneration == generation {
                activeRecordingStartGeneration = nil
            }
        }
        if let pendingRecordingURL {
            try? FileManager.default.removeItem(at: pendingRecordingURL)
            self.pendingRecordingURL = nil
        }
        lastError = nil
        interruptionNotice = nil
        transcript = ""
        copiedRecently = false
        do {
            _ = try await recorder.start()
            guard generation == recordingStartGeneration else {
                // Cancelled/unpaired during the async start window: stop the
                // recorder immediately and do not enter `.recording`.
                recorder.cancel()
                return
            }
            phase = .recording
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch RecorderError.cancelled {
            guard generation == recordingStartGeneration else { return }
            phase = .idle
        } catch RecorderError.permissionDenied {
            guard generation == recordingStartGeneration else { return }
            phase = .error
            lastError = t("Нет доступа к микрофону. Разрешите его в настройках iPhone.")
        } catch {
            guard generation == recordingStartGeneration else { return }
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
        if isStartingRecording {
            // Cancel an in-flight start; the post-await check discards it.
            recordingStartGeneration &+= 1
        } else {
            guard phase == .recording else { return }
        }
        recorder.cancel()
        phase = .idle
        lastError = nil
    }

    /// Called by `AudioRecorder` when an audio interruption (phone call, Siri)
    /// stops an active recording. The UI leaves `.recording` immediately; a
    /// partial recording is kept and transcribed instead of being discarded.
    private func handleRecordingInterruption(partialURL: URL?) {
        recordingStartGeneration &+= 1
        interruptionNotice = t("Запись прервана (например, входящим звонком).")
        lastError = nil
        if let partialURL,
           FileManager.default.fileExists(atPath: partialURL.path) {
            pendingRecordingURL = partialURL
            pendingLanguage = transcriptionLanguage
            phase = .idle
            Task { await transcribePending() }
        } else {
            phase = .idle
        }
    }

    var canRetry: Bool {
        pendingRecordingURL != nil
    }

    func retryTranscription() {
        guard canRetry, phase == .error, !isProcessing else { return }
        Task { await transcribePending() }
    }

    func cancelTranscription() {
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        transcriptionProgress = nil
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
        transcriptionProgress = nil
        transcriptionGeneration &+= 1
        let generation = transcriptionGeneration
        let language = pendingLanguage
        let pairedMac = self.pairedMac
        let service = transcriptionService
        backgroundExecution.begin(title: BackgroundTaskConfiguration.continuedProcessingTitle,
                                  subtitle: t("Распознаю…"),
                                  progressFormat: t("Распознаю… %d%%"))
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var succeeded = false
            defer {
                self.backgroundExecution.end(success: succeeded)
                self.transcriptionProgress = nil
            }
            do {
                let output = try await service.transcribe(
                    fileURL: url,
                    language: language,
                    pairedMac: pairedMac,
                    progress: { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            self?.applyTranscriptionProgress(fraction, generation: generation)
                        }
                    }
                )
                if Task.isCancelled {
                    self.handleCancelledTranscription(for: url)
                    return
                }
                try? FileManager.default.removeItem(at: url)
                self.pendingRecordingURL = nil
                self.transcript = output.text
                self.addHistory(text: output.text, language: language, macName: output.engineName)
                self.phase = .done
                succeeded = true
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

    private func applyTranscriptionProgress(_ fraction: Double, generation: Int) {
        guard generation == transcriptionGeneration,
              isProcessing,
              phase == .processing,
              fraction.isFinite else { return }
        let clamped = min(1, max(0, fraction))
        let updated = max(transcriptionProgress ?? 0, clamped)
        transcriptionProgress = updated
        backgroundExecution.update(progress: updated)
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
        transcriptionProgress = nil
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
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        if let pendingRecordingURL {
            try? FileManager.default.removeItem(at: pendingRecordingURL)
        }
        pendingRecordingURL = nil
        phase = .idle
        transcript = ""
        lastError = nil
        transcriptionProgress = nil
        interruptionNotice = nil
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
