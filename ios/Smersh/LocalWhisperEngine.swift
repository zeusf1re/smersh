import AVFoundation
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

    func transcribe(fileURL: URL,
                    language: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try Task.checkCancellation()
        let preset = presetProvider()
        let kit = try await loadWhisperKit(for: preset)
        let duration = await Self.audioDurationSeconds(of: fileURL)
        let reporter = LocalProgressReporter(onProgress: progress)

        // Verified in WhisperKit 1.2.0: `TranscriptionProgress.timings` is
        // created inside `TextDecoder.decodeText` from a fresh
        // `TranscriptionTimings`, so its `inputAudioSeconds` stays at the
        // 0.001 default. With incremental loading + VAD each chunk is decoded
        // in its own single-window task, so `windowId` is usually 0 too.
        // Segment discovery carries file-relative timestamps (adjusted by the
        // chunk seek offset) and therefore gives the real file position.
        let previousSegmentCallback = kit.segmentDiscoveryCallback
        kit.segmentDiscoveryCallback = { segments in
            guard duration > 0 else { return }
            let end = segments.map(\.end).max() ?? 0
            guard end > 0 else { return }
            reporter.report(Double(end) / duration)
        }
        defer {
            kit.segmentDiscoveryCallback = previousSegmentCallback
        }

        let audioOptions = AudioInputOptions(audioLoadingMode: .incremental)
        let decodeOptions = DecodingOptions(task: .transcribe,
                                            language: Self.whisperLanguage(for: language),
                                            detectLanguage: Self.shouldDetectLanguage(for: language),
                                            skipSpecialTokens: true,
                                            chunkingStrategy: .vad)
        let results = try await kit.transcribe(
            audioPath: fileURL.path,
            audioInputOptions: audioOptions,
            decodeOptions: decodeOptions,
            callback: { progressInfo in
                let fraction = Self.progressFraction(windowId: progressInfo.windowId,
                                                     inputAudioSeconds: progressInfo.timings.inputAudioSeconds,
                                                     totalDuration: duration)
                reporter.report(fraction)
                return nil
            }
        )
        try Task.checkCancellation()
        let text = Self.joinedText(from: results.map { $0.text })
        guard !Self.isNoiseTranscript(text) else {
            throw LocalWhisperError.emptyTranscription
        }
        reporter.report(1.0)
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

    // MARK: - Progress and duration helpers (unit-tested)

    /// Maps WhisperKit's `TranscriptionProgress` fields to a 0...1 fraction.
    ///
    /// Verified against vendored WhisperKit 1.2.0: `TranscriptionProgress.timings`
    /// is the decoder-local `TranscriptionTimings` from `TextDecoder.decodeText`,
    /// where `inputAudioSeconds` keeps its 0.001 default — it is NOT a file
    /// position. `windowId` is the zero-based decoding window index
    /// (`totalDecodingWindows - totalDecodingFallbacks`). The estimate therefore
    /// uses `windowId` over the number of ~30 s WhisperKit windows in the file;
    /// `inputAudioSeconds` is only honoured when it looks like a real position
    /// (>= 1 s), as a forward-compatible fallback.
    nonisolated static func progressFraction(windowId: Int,
                                             inputAudioSeconds: TimeInterval,
                                             totalDuration: TimeInterval,
                                             windowSeconds: Double = 30) -> Double {
        guard totalDuration.isFinite, totalDuration > 0, windowSeconds > 0 else { return 0 }
        if inputAudioSeconds.isFinite, inputAudioSeconds >= 1 {
            return min(1, max(0, inputAudioSeconds / totalDuration))
        }
        let totalWindows = max(1, Int(ceil(totalDuration / windowSeconds)))
        let completedWindows = max(0, min(windowId + 1, totalWindows))
        return min(1, max(0, Double(completedWindows) / Double(totalWindows)))
    }

    /// Reads the audio file duration with AVFoundation; returns 0 when unknown
    /// so progress degrades gracefully instead of failing transcription.
    nonisolated static func audioDurationSeconds(of url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let seconds = duration.seconds
            return seconds.isFinite && seconds > 0 ? seconds : 0
        } catch {
            return 0
        }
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

    /// Mirrors the Mac server's noise filter (`LocalServer.isNoiseTranscript`)
    /// and adds a repeated-token heuristic for Whisper hallucinations on
    /// non-speech audio (e.g. "Ничего. Ничего. Ничего.").
    ///
    /// The heuristic treats >= 3 identical single-word repetitions as noise.
    /// This deliberately trades a known false positive: an emphatic utterance
    /// like "да да да" or "нет нет нет" is also filtered out. Accepted because
    /// such a bare single-word repetition is rare in dictation and the failure
    /// mode (silently showing hallucinated filler) is worse.
    nonisolated static func isNoiseTranscript(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return true
        }
        if trimmed.rangeOfCharacter(from: .alphanumerics) == nil {
            return true
        }
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return true
        }
        let lowered = trimmed.lowercased()
        let known: Set<String> = [
            "[blank_audio]", "(music)", "[music]", "[музыка]", "[аплодисменты]",
            "продолжение следует...", "продолжение следует",
            "субтитры создавал dimatorzok", "субтитры делал dimatorzok",
            "субтитры создал dimatorzok", "редактор субтитров а.синецкая",
            "корректор а.синецкая", "спасибо за просмотр!", "спасибо за просмотр",
            "подписывайтесь на канал", "amara.org", "www.amara.org",
        ]
        if known.contains(lowered) {
            return true
        }
        let words = lowered
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        if words.count >= 3, Set(words).count == 1 {
            return true
        }
        return false
    }
}

/// Thread-safe monotonic progress reporter. WhisperKit callbacks fire from
/// background/detached tasks and can arrive out of order; this drops
/// duplicates, backwards jumps, and tiny increments so the UI is not flooded.
private final class LocalProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastReported: Double = -1
    private let minimumDelta: Double
    private let onProgress: @Sendable (Double) -> Void

    init(minimumDelta: Double = 0.01,
         onProgress: @escaping @Sendable (Double) -> Void) {
        self.minimumDelta = minimumDelta
        self.onProgress = onProgress
    }

    func report(_ fraction: Double) {
        guard fraction.isFinite else { return }
        let clamped = min(1, max(0, fraction))
        lock.lock()
        let shouldEmit = clamped > lastReported
            && (clamped - lastReported >= minimumDelta || clamped >= 1)
        if shouldEmit {
            lastReported = clamped
        }
        lock.unlock()
        if shouldEmit {
            onProgress(clamped)
        }
    }
}
