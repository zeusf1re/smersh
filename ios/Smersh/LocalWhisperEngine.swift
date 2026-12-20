import Foundation
import WhisperKit

enum LocalWhisperError: Error, Equatable {
    case emptyTranscription
    case modelUnavailable
}

/// On-device WhisperKit engine. Models and tokenizer live under Application
/// Support (`WhisperModelStorage`); initialization passes explicit variant,
/// model folder and tokenizer folder so offline launch never fetches remote
/// configuration from Hugging Face.
///
/// The engine is an actor so the heavy model loading and transcription run off
/// the main actor and a single WhisperKit instance is reused across calls.
actor LocalWhisperEngine: TranscriptionEngine {
    nonisolated let displayName = "iPhone"

    nonisolated private let storage: WhisperModelStorage
    nonisolated private let presetProvider: @Sendable () -> ModelPreset

    private var whisperKit: WhisperKit?
    private var loadedVariant: String?

    nonisolated var isReady: Bool {
        storage.isReady(preset: presetProvider())
    }

    init(storage: WhisperModelStorage = .default,
         presetProvider: @escaping @Sendable () -> ModelPreset = { ModelPresetStore.load() }) {
        self.storage = storage
        self.presetProvider = presetProvider
    }

    func transcribe(fileURL: URL, language: String) async throws -> String {
        try Task.checkCancellation()
        let preset = presetProvider()
        let kit = try await loadWhisperKit(for: preset)
        let audioOptions = AudioInputOptions(audioLoadingMode: .incremental)
        let decodeOptions = DecodingOptions(task: .transcribe,
                                            language: Self.whisperLanguage(for: language),
                                            detectLanguage: Self.shouldDetectLanguage(for: language),
                                            skipSpecialTokens: true,
                                            chunkingStrategy: .vad)
        let results = try await kit.transcribe(audioPath: fileURL.path,
                                               audioInputOptions: audioOptions,
                                               decodeOptions: decodeOptions)
        try Task.checkCancellation()
        let text = Self.joinedText(from: results.map { $0.text })
        guard !text.isEmpty else {
            throw LocalWhisperError.emptyTranscription
        }
        return text
    }

    // MARK: - Model loading

    private func loadWhisperKit(for preset: ModelPreset) async throws -> WhisperKit {
        if let whisperKit, loadedVariant == preset.variant {
            return whisperKit
        }
        try Task.checkCancellation()

        guard storage.isReady(preset: preset) else {
            // Downloads are owned by ModelManager (free-space check, progress,
            // cancel); the service routes to `.needsModel` before reaching here.
            throw LocalWhisperError.modelUnavailable
        }

        let modelFolder = storage.modelDirectory(for: preset.variant)
        let config = WhisperKitConfig(model: preset.variant,
                                      downloadBase: storage.baseDirectory,
                                      modelFolder: modelFolder.path,
                                      tokenizerFolder: storage.baseDirectory,
                                      verbose: false,
                                      prewarm: false,
                                      load: true,
                                      download: false)
        let kit = try await WhisperKit(config)
        whisperKit = kit
        loadedVariant = preset.variant
        try Task.checkCancellation()
        return kit
    }

    // MARK: - Pure helpers (unit-tested)

    /// Maps the app's `transcriptionLanguage` values to WhisperKit's language
    /// code. `auto` (and anything unknown) lets WhisperKit detect the language.
    nonisolated static func whisperLanguage(for language: String) -> String? {
        switch language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ru":
            return "ru"
        case "en":
            return "en"
        default:
            return nil
        }
    }

    /// WhisperKit only detects language when `detectLanguage` is enabled;
    /// passing `nil` language alone keeps its English prefill default.
    nonisolated static func shouldDetectLanguage(for language: String) -> Bool {
        whisperLanguage(for: language) == nil
    }

    /// WhisperKit returns one result per window/VAD chunk. Join them in order
    /// with single spaces and trim the result.
    nonisolated static func joinedText(from texts: [String]) -> String {
        texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
