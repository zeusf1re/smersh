import Foundation
import WhisperKit

/// User-facing model tiers. Sizes are approximate decimal MB totals from the
/// published `argmaxinc/whisperkit-coreml` repository (model folder + tokenizer).
enum ModelPreset: String, CaseIterable, Identifiable, Sendable {
    case fast
    case balanced
    case quality

    var id: String { rawValue }

    /// Hugging Face folder name inside `argmaxinc/whisperkit-coreml`.
    var variant: String {
        switch self {
        case .fast:
            return "openai_whisper-base"
        case .balanced:
            return "openai_whisper-small"
        case .quality:
            return "openai_whisper-large-v3-v20240930_626MB"
        }
    }

    /// Tokenizer repository downloaded separately from the model folder.
    var tokenizerRepoID: String {
        switch self {
        case .fast:
            return "openai/whisper-base"
        case .balanced:
            return "openai/whisper-small"
        case .quality:
            return "openai/whisper-large-v3"
        }
    }

    /// Approximate model + tokenizer download size in bytes.
    var approximateDownloadBytes: Int64 {
        switch self {
        case .fast:
            return 147_000_000
        case .balanced:
            return 487_000_000
        case .quality:
            return 627_000_000
        }
    }

    /// Extra headroom required on top of the download size before starting.
    static let freeSpaceHeadroomBytes: Int64 = 100_000_000

    var requiredFreeBytes: Int64 {
        approximateDownloadBytes + Self.freeSpaceHeadroomBytes
    }
}

/// Persists the selected preset in UserDefaults so the local engine and the
/// model manager agree on the current variant.
enum ModelPresetStore {
    static let defaultsKey = "whisperModelPreset"

    static func load(from defaults: UserDefaults = .standard) -> ModelPreset {
        guard let raw = defaults.string(forKey: defaultsKey),
              let preset = ModelPreset(rawValue: raw) else {
            return .balanced
        }
        return preset
    }

    static func save(_ preset: ModelPreset, to defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: defaultsKey)
    }
}

/// On-disk layout of downloaded Whisper models under Application Support.
/// Layout matches what WhisperKit's Hub downloader and tokenizer lookup expect:
/// - models: `<base>/models/argmaxinc/whisperkit-coreml/<variant>/`
/// - tokenizer: `<base>/models/<org>/<repo>/`
struct WhisperModelStorage: Sendable {
    static let modelsRepoID = "argmaxinc/whisperkit-coreml"

    let baseDirectory: URL

    static var `default`: WhisperModelStorage {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
            .appendingPathComponent("Smersh", isDirectory: true)
            .appendingPathComponent("whisper", isDirectory: true)
        return WhisperModelStorage(baseDirectory: support)
    }

    var modelsRepoDirectory: URL {
        baseDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent("argmaxinc", isDirectory: true)
            .appendingPathComponent("whisperkit-coreml", isDirectory: true)
    }

    func modelDirectory(for variant: String) -> URL {
        modelsRepoDirectory.appendingPathComponent(variant, isDirectory: true)
    }

    func tokenizerDirectory(for preset: ModelPreset) -> URL {
        let components = preset.tokenizerRepoID.split(separator: "/").map(String.init)
        var url = baseDirectory.appendingPathComponent("models", isDirectory: true)
        for component in components {
            url.appendPathComponent(component, isDirectory: true)
        }
        return url
    }

    /// Creates the models directory (if needed) and excludes it from iCloud backup.
    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        markExcludedFromBackup(at: baseDirectory)
    }

    /// Re-applies iCloud backup exclusion to the base directory, model repo,
    /// and tokenizer folders. `isExcludedFromBackup` is not reliably inherited
    /// by files WhisperKit downloads later, so mark each directory and its
    /// contained items. Safe to call when nothing has been downloaded yet.
    func excludeFromBackup(preset: ModelPreset) {
        markExcludedFromBackup(at: baseDirectory)
        markExcludedFromBackup(at: modelsRepoDirectory)
        markExcludedFromBackup(at: tokenizerDirectory(for: preset))
    }

    private func markExcludedFromBackup(at root: URL) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory) else { return }
        var items: [URL] = [root]
        if isDirectory.boolValue,
           let enumerator = fm.enumerator(at: root,
                                          includingPropertiesForKeys: [.isExcludedFromBackupKey],
                                          options: []) {
            for case let url as URL in enumerator {
                items.append(url)
            }
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        for url in items {
            var mutableURL = url
            try? mutableURL.setResourceValues(values)
        }
    }

    /// Minimum size for required Core ML model files. Rejects empty or
    /// truncated downloads while staying small enough for real model metadata.
    static let minimumModelFileBytes: Int64 = 1_024

    /// Files that must be non-empty for a model folder to be usable offline.
    /// These are the Core ML components WhisperKit loads and their weights.
    static let requiredModelFiles: [String] = [
        "AudioEncoder.mlmodelc/weights/weight.bin",
        "AudioEncoder.mlmodelc/model.mil",
        "AudioEncoder.mlmodelc/coremldata.bin",
        "MelSpectrogram.mlmodelc/weights/weight.bin",
        "MelSpectrogram.mlmodelc/model.mil",
        "MelSpectrogram.mlmodelc/coremldata.bin",
        "TextDecoder.mlmodelc/weights/weight.bin",
        "TextDecoder.mlmodelc/model.mil",
        "TextDecoder.mlmodelc/coremldata.bin",
    ]

    static let requiredTokenizerFiles: [String] = [
        "tokenizer.json",
        "tokenizer_config.json",
    ]

    func isModelPresent(variant: String) -> Bool {
        let directory = modelDirectory(for: variant)
        return Self.requiredModelFiles.allSatisfy { relative in
            Self.isRegularFile(directory.appendingPathComponent(relative),
                               minimumBytes: Self.minimumModelFileBytes)
        }
    }

    func isTokenizerPresent(for preset: ModelPreset) -> Bool {
        let directory = tokenizerDirectory(for: preset)
        return Self.requiredTokenizerFiles.allSatisfy { name in
            Self.isRegularFile(directory.appendingPathComponent(name), minimumBytes: 1)
        }
    }

    /// Offline readiness check: model folder and tokenizer files are present
    /// and the Core ML files are large enough to be real (not truncated).
    func isReady(preset: ModelPreset) -> Bool {
        isModelPresent(variant: preset.variant) && isTokenizerPresent(for: preset)
    }

    private static func isRegularFile(_ url: URL, minimumBytes: Int64) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular,
              let size = attributes[.size] as? NSNumber else {
            return false
        }
        return size.int64Value >= minimumBytes
    }
}

enum ModelDownloadState: Equatable {
    case notDownloaded
    case downloading
    case ready
    case failed
}

protocol FreeSpaceProviding: Sendable {
    func availableCapacity(for directory: URL) throws -> Int64
}

enum FreeSpaceError: Error {
    case unavailable
}

struct VolumeFreeSpaceProvider: FreeSpaceProviding {
    func availableCapacity(for directory: URL) throws -> Int64 {
        let values = try directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let regular = values.volumeAvailableCapacity {
            return Int64(regular)
        }
        throw FreeSpaceError.unavailable
    }
}

protocol WhisperModelDownloading: Sendable {
    func downloadModel(variant: String,
                       downloadBase: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL
    func downloadTokenizer(repoID: String,
                           downloadBase: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

struct WhisperKitModelDownloader: WhisperModelDownloading {
    func downloadModel(variant: String,
                       downloadBase: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await WhisperKit.download(variant: variant,
                                      downloadBase: downloadBase,
                                      useBackgroundSession: false) { progressValue in
            progress(progressValue.fractionCompleted)
        }
    }

    func downloadTokenizer(repoID: String,
                           downloadBase: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let hub = HubApiWrapper(downloadBase: downloadBase)
        let repo = HubApiWrapper.Repo(id: repoID, type: .models)
        return try await hub.snapshot(from: repo,
                                      matching: ["config.json", "tokenizer_config.json", "tokenizer.json"]) { progressValue in
            progress(progressValue.fractionCompleted)
        }
    }
}

/// Single owner of Whisper model download state. M3 adds the full settings UI
/// (preset picker, delete) on top of this object.
@MainActor
final class ModelManager: ObservableObject {
    @Published private(set) var preset: ModelPreset
    @Published private(set) var state: ModelDownloadState
    @Published private(set) var progress: Double = 0
    @Published private(set) var errorMessage: String?

    /// UI language setting used to localize `errorMessage`.
    var languageSetting: String = "system"

    let storage: WhisperModelStorage
    private let defaults: UserDefaults
    private let freeSpaceProvider: any FreeSpaceProviding
    private let downloader: any WhisperModelDownloading
    private var downloadTask: Task<Void, Never>?

    init(storage: WhisperModelStorage = .default,
         defaults: UserDefaults = .standard,
         freeSpaceProvider: any FreeSpaceProviding = VolumeFreeSpaceProvider(),
         downloader: any WhisperModelDownloading = WhisperKitModelDownloader()) {
        self.storage = storage
        self.defaults = defaults
        self.freeSpaceProvider = freeSpaceProvider
        self.downloader = downloader
        let preset = ModelPresetStore.load(from: defaults)
        self.preset = preset
        self.state = storage.isReady(preset: preset) ? .ready : .notDownloaded
        self.progress = self.state == .ready ? 1 : 0
    }

    var isDownloading: Bool {
        state == .downloading
    }

    /// Readiness of the current preset, checked against disk without network.
    var isReady: Bool {
        state == .ready && storage.isReady(preset: preset)
    }

    /// Re-checks model presence on disk and re-applies backup exclusion
    /// (called when the app becomes active again).
    func refreshState() {
        guard state != .downloading else { return }
        storage.excludeFromBackup(preset: preset)
        if storage.isReady(preset: preset) {
            state = .ready
            progress = 1
            errorMessage = nil
        } else {
            state = .notDownloaded
            progress = 0
        }
    }

    private func t(_ russian: String) -> String {
        Localizer.t(russian, languageSetting)
    }

    /// Downloads the model and its tokenizer for `preset`. Sets `preset` as current.
    func download(_ preset: ModelPreset) async {
        guard state != .downloading else { return }
        self.preset = preset
        ModelPresetStore.save(preset, to: defaults)
        errorMessage = nil

        if storage.isReady(preset: preset) {
            storage.excludeFromBackup(preset: preset)
            state = .ready
            progress = 1
            return
        }

        do {
            try storage.prepare()
        } catch {
            state = .failed
            progress = 0
            errorMessage = t("Не удалось подготовить хранилище для модели.")
            return
        }

        let available: Int64
        do {
            available = try freeSpaceProvider.availableCapacity(for: storage.baseDirectory)
        } catch {
            state = .failed
            progress = 0
            errorMessage = t("Не удалось проверить свободное место на устройстве.")
            return
        }

        let required = preset.requiredFreeBytes
        guard available >= required else {
            state = .failed
            progress = 0
            errorMessage = Self.insufficientSpaceMessage(requiredBytes: required,
                                                         availableBytes: available,
                                                         setting: languageSetting)
            return
        }

        state = .downloading
        progress = 0

        let storage = self.storage
        let downloader = self.downloader
        let task = Task { @MainActor [weak self] in
            do {
                _ = try await downloader.downloadModel(variant: preset.variant,
                                                       downloadBase: storage.baseDirectory) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .downloading else { return }
                        self.progress = min(0.95, max(0, fraction) * 0.95)
                    }
                }
                try Task.checkCancellation()
                _ = try await downloader.downloadTokenizer(repoID: preset.tokenizerRepoID,
                                                           downloadBase: storage.baseDirectory) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .downloading else { return }
                        self.progress = min(1.0, 0.95 + max(0, fraction) * 0.05)
                    }
                }
                try Task.checkCancellation()
                storage.excludeFromBackup(preset: preset)
                guard let self else { return }
                self.downloadTask = nil
                if storage.isReady(preset: preset) {
                    self.progress = 1
                    self.state = .ready
                    self.errorMessage = nil
                } else {
                    self.progress = 0
                    self.state = .failed
                    self.errorMessage = self.t("Загрузка модели не завершилась. Попробуйте ещё раз.")
                }
            } catch is CancellationError {
                guard let self else { return }
                self.downloadTask = nil
                self.progress = storage.isReady(preset: preset) ? 1 : 0
                self.state = storage.isReady(preset: preset) ? .ready : .notDownloaded
                self.errorMessage = nil
            } catch {
                guard let self else { return }
                self.downloadTask = nil
                self.progress = 0
                self.state = .failed
                self.errorMessage = self.t("Не удалось загрузить модель. Проверьте подключение к интернету и свободное место.")
            }
        }
        downloadTask = task
        await task.value
    }

    /// Cancels an in-flight download. Partial files stay on disk so the next
    /// attempt can resume; readiness still requires every required file.
    func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    static func insufficientSpaceMessage(requiredBytes: Int64,
                                         availableBytes: Int64,
                                         setting: String) -> String {
        let format = Localizer.t("Недостаточно свободного места для загрузки модели: нужно ~%lld МБ, доступно ~%lld МБ.",
                                 setting)
        return String(format: format, requiredBytes / 1_000_000, availableBytes / 1_000_000)
    }
}
