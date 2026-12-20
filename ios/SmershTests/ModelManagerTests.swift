import XCTest
@testable import Smersh

final class ModelManagerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "smersh-model-manager-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Preset mapping

    func testPresetToVariantAndTokenizerMapping() {
        XCTAssertEqual(ModelPreset.allCases, [.fast, .balanced, .quality])
        XCTAssertEqual(ModelPreset.fast.variant, "openai_whisper-base")
        XCTAssertEqual(ModelPreset.balanced.variant, "openai_whisper-small")
        XCTAssertEqual(ModelPreset.quality.variant, "openai_whisper-large-v3-v20240930_626MB")

        XCTAssertEqual(ModelPreset.fast.tokenizerRepoID, "openai/whisper-base")
        XCTAssertEqual(ModelPreset.balanced.tokenizerRepoID, "openai/whisper-small")
        XCTAssertEqual(ModelPreset.quality.tokenizerRepoID, "openai/whisper-large-v3")

        XCTAssertLessThan(ModelPreset.fast.requiredFreeBytes, ModelPreset.balanced.requiredFreeBytes)
        XCTAssertLessThan(ModelPreset.balanced.requiredFreeBytes, ModelPreset.quality.requiredFreeBytes)
    }

    func testDefaultPresetIsBalancedAndPersisted() {
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)
        ModelPresetStore.save(.quality, to: defaults)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .quality)
        ModelPresetStore.save(.fast, to: defaults)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .fast)
    }

    func testStorageLayout() {
        let storage = WhisperModelStorage(baseDirectory: URL(fileURLWithPath: "/tmp/smersh-whisper"))
        XCTAssertEqual(storage.modelDirectory(for: "openai_whisper-base").path,
                       "/tmp/smersh-whisper/models/argmaxinc/whisperkit-coreml/openai_whisper-base")
        XCTAssertEqual(storage.tokenizerDirectory(for: .fast).path,
                       "/tmp/smersh-whisper/models/openai/whisper-base")
        XCTAssertEqual(storage.tokenizerDirectory(for: .quality).path,
                       "/tmp/smersh-whisper/models/openai/whisper-large-v3")
    }

    // MARK: - Free-space check

    @MainActor
    func testDownloadFailsFastWhenFreeSpaceIsInsufficient() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 100_000_000),
                                   downloader: downloader)
        manager.languageSetting = "ru"
        let requiredBefore = ModelPreset.balanced.requiredFreeBytes

        await manager.download(.balanced)

        XCTAssertEqual(manager.state, .failed)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertEqual(downloader.modelCalls, 0)
        XCTAssertEqual(downloader.tokenizerCalls, 0)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)
        let message = try XCTUnwrap(manager.errorMessage)
        XCTAssertTrue(message.contains("Недостаточно свободного места"), "Unexpected message: \(message)")
        XCTAssertTrue(message.contains("\(requiredBefore / 1_000_000)"), "Unexpected message: \(message)")
        XCTAssertTrue(message.contains("100"), "Unexpected message: \(message)")
        XCTAssertFalse(storage.isReady(preset: .balanced))
    }

    @MainActor
    func testInsufficientSpaceMessageIsLocalized() {
        let ru = ModelManager.insufficientSpaceMessage(requiredBytes: 587_000_000,
                                                       availableBytes: 100_000_000,
                                                       setting: "ru")
        XCTAssertTrue(ru.contains("Недостаточно свободного места"))
        XCTAssertTrue(ru.contains("587"))
        XCTAssertTrue(ru.contains("100"))

        let en = ModelManager.insufficientSpaceMessage(requiredBytes: 587_000_000,
                                                       availableBytes: 100_000_000,
                                                       setting: "en")
        XCTAssertTrue(en.contains("Not enough free space"))
        XCTAssertTrue(en.contains("587"))
        XCTAssertTrue(en.contains("100"))
    }

    // MARK: - Download state machine

    @MainActor
    func testDownloadBecomesReadyAndReloadsOfflineWithoutNetwork() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 2_000_000_000),
                                   downloader: downloader)

        await manager.download(.balanced)

        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.progress, 1)
        XCTAssertNil(manager.errorMessage)
        XCTAssertTrue(manager.isReady)
        XCTAssertEqual(manager.preset, .balanced)
        XCTAssertEqual(downloader.modelVariants, ["openai_whisper-small"])
        XCTAssertEqual(downloader.tokenizerRepos, ["openai/whisper-small"])
        XCTAssertTrue(storage.isReady(preset: .balanced))
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)

        let baseValues = try storage.baseDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(baseValues.isExcludedFromBackup, true)
        let modelDir = storage.modelDirectory(for: ModelPreset.balanced.variant)
        let modelDirValues = try modelDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(modelDirValues.isExcludedFromBackup, true)
        let tokenizerDir = storage.tokenizerDirectory(for: .balanced)
        let tokenizerDirValues = try tokenizerDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(tokenizerDirValues.isExcludedFromBackup, true)
        let nestedModelFile = modelDir.appendingPathComponent(WhisperModelStorage.requiredModelFiles[0])
        let nestedFileValues = try nestedModelFile.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(nestedFileValues.isExcludedFromBackup, true)
        let tokenizerFile = tokenizerDir.appendingPathComponent(WhisperModelStorage.requiredTokenizerFiles[0])
        let tokenizerFileValues = try tokenizerFile.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(tokenizerFileValues.isExcludedFromBackup, true)

        // A fresh manager (app relaunch, no network) sees the downloaded model.
        let offlineDownloader = FakeModelDownloader(storage: storage, createsFiles: false)
        let reloaded = ModelManager(storage: storage,
                                    defaults: defaults,
                                    freeSpaceProvider: FakeFreeSpaceProvider(capacity: 0),
                                    downloader: offlineDownloader)
        XCTAssertEqual(reloaded.state, .ready)
        XCTAssertTrue(reloaded.isReady)
        XCTAssertEqual(offlineDownloader.modelCalls, 0)
        XCTAssertEqual(offlineDownloader.tokenizerCalls, 0)
    }

    @MainActor
    func testRefreshStateSyncsDiskAndReappliesBackupExclusion() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let downloader = FakeModelDownloader(storage: storage, createsFiles: false)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 0),
                                   downloader: downloader)
        XCTAssertEqual(manager.state, .notDownloaded)

        // Files appear on disk outside ModelManager; refresh should mark ready
        // and exclude the model/tokenizer folders and files from backup.
        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.balanced.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage, repoID: ModelPreset.balanced.tokenizerRepoID)
        manager.refreshState()

        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.progress, 1)
        XCTAssertNil(manager.errorMessage)
        XCTAssertTrue(manager.isReady)

        let modelDir = storage.modelDirectory(for: ModelPreset.balanced.variant)
        let tokenizerDir = storage.tokenizerDirectory(for: .balanced)
        XCTAssertEqual(try modelDir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try tokenizerDir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let nestedFile = modelDir.appendingPathComponent(WhisperModelStorage.requiredModelFiles[0])
        XCTAssertEqual(try nestedFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // Removing a required model file makes the model unavailable again.
        try FileManager.default.removeItem(at: nestedFile)
        manager.refreshState()
        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertFalse(storage.isReady(preset: .balanced))
    }

    func testTruncatedModelFileIsRejectedByOfflineReadinessCheck() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.fast.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage, repoID: ModelPreset.fast.tokenizerRepoID)
        XCTAssertTrue(storage.isReady(preset: .fast))

        let truncated = storage.modelDirectory(for: ModelPreset.fast.variant)
            .appendingPathComponent(WhisperModelStorage.requiredModelFiles[0])
        try Data([1]).write(to: truncated)

        XCTAssertFalse(storage.isReady(preset: .fast),
                       "A 1-byte weight/model file must be treated as truncated")
    }

    @MainActor
    func testCancelDownloadReturnsToNotDownloaded() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let started = expectation(description: "model download started")
        let downloader = FakeModelDownloader(storage: storage,
                                             createsFiles: true,
                                             modelDelayNanoseconds: 10_000_000_000,
                                             onModelStart: { started.fulfill() })
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 2_000_000_000),
                                   downloader: downloader)

        let task = Task { await manager.download(.fast) }
        await fulfillment(of: [started], timeout: 2)
        manager.cancel()
        await task.value

        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertNil(manager.errorMessage)
        XCTAssertFalse(manager.isDownloading)
        XCTAssertFalse(storage.isReady(preset: .fast))
    }
}

struct FakeFreeSpaceProvider: FreeSpaceProviding {
    let capacity: Int64

    func availableCapacity(for directory: URL) throws -> Int64 {
        capacity
    }
}

final class FakeModelDownloader: WhisperModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedModelVariants: [String] = []
    private var recordedTokenizerRepos: [String] = []

    let storage: WhisperModelStorage?
    let createsFiles: Bool
    let modelDelayNanoseconds: UInt64?
    let onModelStart: (@Sendable () -> Void)?
    let modelError: Error?

    init(storage: WhisperModelStorage? = nil,
         createsFiles: Bool = false,
         modelDelayNanoseconds: UInt64? = nil,
         onModelStart: (@Sendable () -> Void)? = nil,
         modelError: Error? = nil) {
        self.storage = storage
        self.createsFiles = createsFiles
        self.modelDelayNanoseconds = modelDelayNanoseconds
        self.onModelStart = onModelStart
        self.modelError = modelError
    }

    var modelCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedModelVariants.count
    }

    var tokenizerCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedTokenizerRepos.count
    }

    var modelVariants: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedModelVariants
    }

    var tokenizerRepos: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTokenizerRepos
    }

    func downloadModel(variant: String,
                       downloadBase: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        lock.lock()
        recordedModelVariants.append(variant)
        lock.unlock()
        progress(0.5)
        onModelStart?()
        if let modelDelayNanoseconds {
            try await Task.sleep(nanoseconds: modelDelayNanoseconds)
        }
        if let modelError {
            throw modelError
        }
        if createsFiles, let storage {
            try writeRequiredModelFilesForTest(storage: storage, variant: variant)
        }
        return downloadBase
    }

    func downloadTokenizer(repoID: String,
                           downloadBase: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        lock.lock()
        recordedTokenizerRepos.append(repoID)
        lock.unlock()
        progress(1.0)
        if createsFiles, let storage {
            try writeRequiredTokenizerFilesForTest(storage: storage, repoID: repoID)
        }
        return downloadBase
    }
}

private func makeTempManagerDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("smersh-model-manager-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeRequiredModelFilesForTest(storage: WhisperModelStorage, variant: String) throws {
    let fm = FileManager.default
    let directory = storage.modelDirectory(for: variant)
    let payload = Data(repeating: 1, count: Int(WhisperModelStorage.minimumModelFileBytes))
    for relative in WhisperModelStorage.requiredModelFiles {
        let url = directory.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: url)
    }
}

func writeRequiredTokenizerFilesForTest(storage: WhisperModelStorage, repoID: String) throws {
    let fm = FileManager.default
    var directory = storage.baseDirectory.appendingPathComponent("models", isDirectory: true)
    for component in repoID.split(separator: "/") {
        directory.appendPathComponent(String(component), isDirectory: true)
    }
    for name in WhisperModelStorage.requiredTokenizerFiles {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent(name))
    }
}
