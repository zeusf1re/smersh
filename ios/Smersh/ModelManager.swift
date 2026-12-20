import Foundation
import WhisperKit

/// User-facing model tiers. Download sizes are approximate decimal MB totals
/// from the published `argmaxinc/whisperkit-coreml` repository (model folder +
/// tokenizer); on-disk values are conservative free-space budgets for the
/// decompressed Core ML bundles.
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

    /// Conservative on-disk footprint of the decompressed Core ML bundles
    /// (`.mlmodelc` + tokenizer) in bytes. On-device calibration on an
    /// iPhone 14 Pro (A16) measured ~7.5× the download size once Core ML
    /// unpacks the model: base ≈1.1 GB, small ≈3.6 GB, large-v3 ≈4.7 GB.
    /// The values below cover the measured decompressed `.mlmodelc` bundles
    /// plus tokenizer with a safety margin.
    var approximateOnDiskBytes: Int64 {
        switch self {
        case .fast:
            return 1_300_000_000
        case .balanced:
            return 4_000_000_000
        case .quality:
            return 5_300_000_000
        }
    }

    /// Russian source label for the preset picker (localized via `Localizer`).
    var russianTitle: String {
        switch self {
        case .fast:
            return "Быстрая"
        case .balanced:
            return "Сбалансированная"
        case .quality:
            return "Качественная"
        }
    }

    var approximateOnDiskMegabytes: Int64 {
        approximateOnDiskBytes / 1_000_000
    }

    /// Extra headroom required on top of the download and on-disk sizes
    /// before starting.
    static let freeSpaceHeadroomBytes: Int64 = 100_000_000

    /// Free space required before a download may start: the transient
    /// download plus the decompressed on-disk footprint plus headroom.
    var requiredFreeBytes: Int64 {
        approximateDownloadBytes + approximateOnDiskBytes + Self.freeSpaceHeadroomBytes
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

    /// Hub metadata cache for a model variant:
    /// `<base>/models/argmaxinc/whisperkit-coreml/.cache/huggingface/download/<variant>/`.
    /// WhisperKit stores per-file `.metadata` sidecars and `.incomplete` downloads here.
    func modelCacheDirectory(for variant: String) -> URL {
        modelsRepoDirectory
            .appendingPathComponent(".cache", isDirectory: true)
            .appendingPathComponent("huggingface", isDirectory: true)
            .appendingPathComponent("download", isDirectory: true)
            .appendingPathComponent(variant, isDirectory: true)
    }

    /// Removes the variant's model folder, tokenizer folder (which contains the
    /// tokenizer's own `.cache`) and the Hub `.cache` metadata for the variant.
    /// Offline-safe: only local file operations, never touches the network.
    func removeModelFiles(preset: ModelPreset) throws {
        let fm = FileManager.default
        let urls = [
            modelDirectory(for: preset.variant),
            tokenizerDirectory(for: preset),
            modelCacheDirectory(for: preset.variant),
        ]
        for url in urls where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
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

    /// Excludes the whole model storage tree (models, tokenizers and their
    /// Hub metadata) from iCloud backup with a single walk rooted at
    /// `baseDirectory`. `isExcludedFromBackup` is not reliably inherited by
    /// files WhisperKit downloads later, so every contained item is marked.
    /// Safe to call when nothing has been downloaded yet. May touch hundreds
    /// of files for large models, so prefer calling it off the main actor.
    func excludeFromBackup() {
        markExcludedFromBackup(at: baseDirectory)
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

    /// Minimum size for Core ML weight and program files. Rejects empty or
    /// truncated downloads.
    static let minimumModelFileBytes: Int64 = 1_024

    /// `coremldata.bin` files are tiny metadata blobs (~328–633 bytes in the
    /// published `argmaxinc/whisperkit-coreml` models), so only non-empty
    /// presence is required instead of the weight-file threshold.
    static let minimumModelMetadataFileBytes: Int64 = 1

    /// Core ML weight and program files that must be non-trivially sized.
    static let requiredModelDataFiles: [String] = [
        "AudioEncoder.mlmodelc/weights/weight.bin",
        "AudioEncoder.mlmodelc/model.mil",
        "MelSpectrogram.mlmodelc/weights/weight.bin",
        "MelSpectrogram.mlmodelc/model.mil",
        "TextDecoder.mlmodelc/weights/weight.bin",
        "TextDecoder.mlmodelc/model.mil",
    ]

    /// Core ML metadata files that must exist and be non-empty.
    static let requiredModelMetadataFiles: [String] = [
        "AudioEncoder.mlmodelc/coremldata.bin",
        "MelSpectrogram.mlmodelc/coremldata.bin",
        "TextDecoder.mlmodelc/coremldata.bin",
    ]

    /// All files required for a model folder to be usable offline.
    static let requiredModelFiles: [String] = requiredModelDataFiles + requiredModelMetadataFiles

    static let requiredTokenizerFiles: [String] = [
        "tokenizer.json",
        "tokenizer_config.json",
    ]

    func isModelPresent(variant: String) -> Bool {
        let directory = modelDirectory(for: variant)
        let dataFilesPresent = Self.requiredModelDataFiles.allSatisfy { relative in
            Self.isRegularFile(directory.appendingPathComponent(relative),
                               minimumBytes: Self.minimumModelFileBytes)
        }
        guard dataFilesPresent else { return false }
        return Self.requiredModelMetadataFiles.allSatisfy { relative in
            Self.isRegularFile(directory.appendingPathComponent(relative),
                               minimumBytes: Self.minimumModelMetadataFileBytes)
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
        // The model directory may not exist yet before the first download; walk
        // up to the nearest existing ancestor so free-space display works on
        // the settings screen before any download starts.
        var existing = directory
        let fm = FileManager.default
        while !fm.fileExists(atPath: existing.path), existing.path != "/" {
            existing = existing.deletingLastPathComponent()
        }
        let values = try existing.resourceValues(forKeys: [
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

/// Single owner of Whisper model download state, preset selection and local
/// deletion. Exposes read-only state/progress/free space for the settings UI.
@MainActor
final class ModelManager: ObservableObject {
    @Published private(set) var preset: ModelPreset
    @Published private(set) var state: ModelDownloadState
    @Published private(set) var progress: Double = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var availableFreeSpaceBytes: Int64?

    /// UI language setting used to localize `errorMessage` and status text.
    var languageSetting: String = "system"

    let storage: WhisperModelStorage
    private let defaults: UserDefaults
    private let freeSpaceProvider: any FreeSpaceProviding
    private let downloader: any WhisperModelDownloading
    private var downloadTask: Task<Void, Never>?
    /// Latest background backup-exclusion walk. Kept so callers/tests can
    /// await completion without blocking the main actor.
    private(set) var backupExclusionTask: Task<Void, Never>?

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
        refreshFreeSpace()
    }

    var isDownloading: Bool {
        state == .downloading
    }

    /// Readiness of the current preset, checked against disk without network.
    var isReady: Bool {
        state == .ready && storage.isReady(preset: preset)
    }

    /// Human-readable status for the settings screen.
    var statusText: String {
        Self.statusText(state: state, progress: progress, setting: languageSetting)
    }

    /// Formatted free-space string for the settings screen.
    var availableFreeSpaceText: String {
        guard let availableFreeSpaceBytes else {
            return t("Не удалось определить")
        }
        return Self.formattedFreeSpace(availableFreeSpaceBytes, setting: languageSetting)
    }

    /// Re-checks model presence on disk, updates free space and re-applies
    /// backup exclusion (called when the app becomes active again or the
    /// settings screen appears).
    func refreshState() {
        refreshFreeSpace()
        guard state != .downloading else { return }
        scheduleBackupExclusion()
        if storage.isReady(preset: preset) {
            state = .ready
            progress = 1
            errorMessage = nil
        } else if state == .failed, errorMessage != nil {
            // Keep a visible failure (e.g. not enough free space) across
            // Settings re-appear until the next presets/download action.
            progress = 0
        } else {
            state = .notDownloaded
            progress = 0
            errorMessage = nil
        }
    }

    /// Runs the recursive backup-exclusion walk off the main actor. The walk
    /// can touch hundreds of files for 487/627 MB models, so doing it on the
    /// main actor would hitch the UI on Settings appear / app activation.
    private func scheduleBackupExclusion() {
        let storage = self.storage
        let previous = backupExclusionTask
        backupExclusionTask = Task.detached(priority: .utility) {
            await previous?.value
            storage.excludeFromBackup()
        }
    }

    /// Re-reads free space from the injectable provider. Offline and read-only.
    func refreshFreeSpace() {
        availableFreeSpaceBytes = try? freeSpaceProvider.availableCapacity(for: storage.baseDirectory)
    }

    private func t(_ russian: String) -> String {
        Localizer.t(russian, languageSetting)
    }

    /// Switches the active preset. The choice is persisted only after the
    /// switch is validated (no download in flight) and local readiness has
    /// been re-checked.
    func select(preset newPreset: ModelPreset) {
        guard state != .downloading else { return }
        if newPreset == preset {
            refreshState()
            return
        }
        let ready = storage.isReady(preset: newPreset)
        errorMessage = nil
        if ready {
            scheduleBackupExclusion()
            state = .ready
            progress = 1
        } else {
            state = .notDownloaded
            progress = 0
        }
        self.preset = newPreset
        ModelPresetStore.save(newPreset, to: defaults)
        refreshFreeSpace()
    }

    /// Deletes the current preset's model folder, tokenizer folder and Hub
    /// `.cache` metadata, then resets download state. Fully offline.
    func delete() {
        guard state != .downloading else { return }
        do {
            try storage.removeModelFiles(preset: preset)
            progress = 0
            errorMessage = nil
            state = .notDownloaded
        } catch {
            // Never claim the model is gone if files remain on disk.
            let ready = storage.isReady(preset: preset)
            progress = ready ? 1 : 0
            state = ready ? .ready : .notDownloaded
            errorMessage = t("Не удалось удалить модель.")
        }
        refreshFreeSpace()
    }

    /// Downloads the model and its tokenizer for `preset`. The preset is
    /// persisted only after the download succeeds; validation failures leave
    /// the previous selection intact.
    func download(_ preset: ModelPreset) async {
        guard state != .downloading else { return }
        let previousPreset = self.preset
        errorMessage = nil

        if storage.isReady(preset: preset) {
            scheduleBackupExclusion()
            self.preset = preset
            ModelPresetStore.save(preset, to: defaults)
            state = .ready
            progress = 1
            refreshFreeSpace()
            return
        }

        do {
            try storage.prepare()
        } catch {
            self.preset = previousPreset
            state = .failed
            progress = 0
            errorMessage = t("Не удалось подготовить хранилище для модели.")
            refreshFreeSpace()
            return
        }

        let available: Int64
        do {
            available = try freeSpaceProvider.availableCapacity(for: storage.baseDirectory)
        } catch {
            availableFreeSpaceBytes = nil
            self.preset = previousPreset
            state = .failed
            progress = 0
            errorMessage = t("Не удалось проверить свободное место на устройстве.")
            return
        }
        availableFreeSpaceBytes = available

        let required = preset.requiredFreeBytes
        guard available >= required else {
            self.preset = previousPreset
            state = .failed
            progress = 0
            errorMessage = Self.insufficientSpaceMessage(requiredBytes: required,
                                                         availableBytes: available,
                                                         setting: languageSetting)
            return
        }

        // Validation passed: this preset is now the active download target,
        // but it is persisted only once all required files are on disk.
        self.preset = preset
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
                guard let self else {
                    Task.detached(priority: .utility) { storage.excludeFromBackup() }
                    return
                }
                self.scheduleBackupExclusion()
                self.downloadTask = nil
                if storage.isReady(preset: preset) {
                    self.preset = preset
                    ModelPresetStore.save(preset, to: self.defaults)
                    self.progress = 1
                    self.state = .ready
                    self.errorMessage = nil
                    self.refreshFreeSpace()
                } else {
                    self.preset = previousPreset
                    self.progress = 0
                    self.state = .failed
                    self.errorMessage = self.t("Загрузка модели не завершилась. Попробуйте ещё раз.")
                    self.refreshFreeSpace()
                }
            } catch is CancellationError {
                guard let self else { return }
                self.downloadTask = nil
                self.preset = previousPreset
                let ready = storage.isReady(preset: previousPreset)
                self.progress = ready ? 1 : 0
                self.state = ready ? .ready : .notDownloaded
                self.errorMessage = nil
                self.refreshFreeSpace()
            } catch {
                guard let self else { return }
                self.downloadTask = nil
                self.preset = previousPreset
                self.progress = 0
                self.state = .failed
                self.errorMessage = self.t("Не удалось загрузить модель. Проверьте подключение к интернету и свободное место.")
                self.refreshFreeSpace()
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
        let format = Localizer.t("Недостаточно свободного места для загрузки модели: нужно %@, доступно %@.",
                                 setting)
        return String(format: format,
                      formattedApproximateBytes(requiredBytes, setting: setting),
                      formattedApproximateBytes(availableBytes, setting: setting))
    }

    /// Human-readable approximate byte size: GB with one decimal for sizes of
    /// 1 GB and above, MB otherwise, localized.
    nonisolated static func formattedApproximateBytes(_ bytes: Int64, setting: String) -> String {
        if bytes >= 1_000_000_000 {
            let gigabytes = Double(bytes) / 1_000_000_000
            return String(format: Localizer.t("~%.1f ГБ", setting), gigabytes)
        }
        return String(format: Localizer.t("~%lld МБ", setting), max(0, bytes) / 1_000_000)
    }

    /// Human-readable on-disk footprint budget of a preset (GB with one
    /// decimal for sizes of 1 GB and above, MB otherwise), localized.
    nonisolated static func formattedOnDiskSize(_ preset: ModelPreset, setting: String) -> String {
        formattedApproximateBytes(preset.approximateOnDiskBytes, setting: setting)
    }

    nonisolated static func presetLabel(_ preset: ModelPreset, setting: String) -> String {
        let title = Localizer.t(preset.russianTitle, setting)
        let size = formattedOnDiskSize(preset, setting: setting)
        return "\(title) — \(size)"
    }

    func presetLabel(_ preset: ModelPreset) -> String {
        Self.presetLabel(preset, setting: languageSetting)
    }

    nonisolated static func statusText(state: ModelDownloadState,
                                       progress: Double,
                                       setting: String) -> String {
        switch state {
        case .notDownloaded:
            return Localizer.t("Модель не скачана", setting)
        case .downloading:
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            return String(format: Localizer.t("Загрузка… %ld%%", setting), percent)
        case .ready:
            return Localizer.t("Модель загружена и готова", setting)
        case .failed:
            return Localizer.t("Ошибка загрузки модели", setting)
        }
    }

    nonisolated static func formattedFreeSpace(_ bytes: Int64, setting: String) -> String {
        let value: String
        if bytes >= 1_000_000_000 {
            let gigabytes = Double(bytes) / 1_000_000_000
            value = String(format: "%.1f %@", gigabytes, Localizer.t("ГБ", setting))
        } else {
            let megabytes = max(0, bytes) / 1_000_000
            value = String(format: "%lld %@", megabytes, Localizer.t("МБ", setting))
        }
        return String(format: Localizer.t("Доступно: %@", setting), value)
    }
}
