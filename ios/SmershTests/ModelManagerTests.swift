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
        XCTAssertTrue(message.contains("~4.6 ГБ"), "Unexpected message: \(message)")
        XCTAssertTrue(message.contains("~100 МБ"), "Unexpected message: \(message)")
        XCTAssertEqual(requiredBefore, 4_587_000_000)
        XCTAssertFalse(storage.isReady(preset: .balanced))
    }

    @MainActor
    func testInsufficientSpaceMessageIsLocalized() {
        let ru = ModelManager.insufficientSpaceMessage(requiredBytes: 587_000_000,
                                                       availableBytes: 100_000_000,
                                                       setting: "ru")
        XCTAssertTrue(ru.contains("Недостаточно свободного места"), ru)
        XCTAssertTrue(ru.contains("~587 МБ"), ru)
        XCTAssertTrue(ru.contains("~100 МБ"), ru)

        let en = ModelManager.insufficientSpaceMessage(requiredBytes: 587_000_000,
                                                       availableBytes: 100_000_000,
                                                       setting: "en")
        XCTAssertTrue(en.contains("Not enough free space"), en)
        XCTAssertTrue(en.contains("~587 MB"), en)
        XCTAssertTrue(en.contains("~100 MB"), en)

        let ruGB = ModelManager.insufficientSpaceMessage(requiredBytes: 4_587_000_000,
                                                         availableBytes: 100_000_000,
                                                         setting: "ru")
        XCTAssertTrue(ruGB.contains("нужно ~4.6 ГБ"), ruGB)
        XCTAssertTrue(ruGB.contains("доступно ~100 МБ"), ruGB)

        let enGB = ModelManager.insufficientSpaceMessage(requiredBytes: 4_587_000_000,
                                                         availableBytes: 100_000_000,
                                                         setting: "en")
        XCTAssertTrue(enGB.contains("need ~4.6 GB"), enGB)
        XCTAssertTrue(enGB.contains("available ~100 MB"), enGB)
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
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                   downloader: downloader)

        await manager.download(.balanced)
        await manager.backupExclusionTask?.value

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
    func testRefreshStateSyncsDiskAndReappliesBackupExclusion() async throws {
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
        await manager.backupExclusionTask?.value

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
        await manager.backupExclusionTask?.value
        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertFalse(storage.isReady(preset: .balanced))
    }

    @MainActor
    func testRefreshStateKeepsVisibleDownloadFailureAndClearsWhenReady() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 100_000_000),
                                   downloader: FakeModelDownloader(storage: storage, createsFiles: true))
        manager.languageSetting = "en"

        await manager.download(.balanced)
        XCTAssertEqual(manager.state, .failed)
        let message = try XCTUnwrap(manager.errorMessage)
        XCTAssertTrue(message.contains("Not enough free space"), "Unexpected message: \(message)")

        // Leaving and re-entering Settings re-runs refreshState; the failure
        // and its message must stay visible instead of silently reverting.
        manager.refreshState()
        await manager.backupExclusionTask?.value
        XCTAssertEqual(manager.state, .failed)
        XCTAssertEqual(manager.errorMessage, message)
        XCTAssertEqual(manager.progress, 0)

        // Switching preset clears the stale error and returns to notDownloaded.
        manager.select(preset: .quality)
        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertNil(manager.errorMessage)
        manager.refreshState()
        await manager.backupExclusionTask?.value
        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertNil(manager.errorMessage)

        // Once the model is actually on disk, refresh clears the failure.
        manager.select(preset: .balanced)
        await manager.download(.balanced)
        XCTAssertEqual(manager.state, .failed)
        XCTAssertNotNil(manager.errorMessage)

        let readyStorage = WhisperModelStorage(baseDirectory: storage.baseDirectory)
        try writeRequiredModelFilesForTest(storage: readyStorage, variant: ModelPreset.balanced.variant)
        try writeRequiredTokenizerFilesForTest(storage: readyStorage,
                                             repoID: ModelPreset.balanced.tokenizerRepoID)
        manager.refreshState()
        await manager.backupExclusionTask?.value
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.progress, 1)
        XCTAssertNil(manager.errorMessage)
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

    func testReadinessAcceptsTinyCoreMLMetadataAndRejectsEmptyWeights() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.fast.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage, repoID: ModelPreset.fast.tokenizerRepoID)

        // Real `coremldata.bin` files are ~328–633 bytes, below the 1024-byte
        // threshold used for weights/model.mil, yet the model is complete.
        let modelDirectory = storage.modelDirectory(for: ModelPreset.fast.variant)
        for relative in WhisperModelStorage.requiredModelMetadataFiles {
            let url = modelDirectory.appendingPathComponent(relative)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try XCTUnwrap((attributes[.size] as? NSNumber)?.int64Value)
            XCTAssertGreaterThanOrEqual(size, WhisperModelStorage.minimumModelMetadataFileBytes)
            XCTAssertLessThan(size, WhisperModelStorage.minimumModelFileBytes)
        }
        XCTAssertTrue(storage.isModelPresent(variant: ModelPreset.fast.variant))
        XCTAssertTrue(storage.isReady(preset: .fast))

        // A missing or 0-byte weight.bin still rejects the model.
        let weightURL = modelDirectory.appendingPathComponent("AudioEncoder.mlmodelc/weights/weight.bin")
        try FileManager.default.removeItem(at: weightURL)
        XCTAssertFalse(storage.isReady(preset: .fast))

        try Data().write(to: weightURL)
        XCTAssertFalse(storage.isModelPresent(variant: ModelPreset.fast.variant))
        XCTAssertFalse(storage.isReady(preset: .fast))
    }

    @MainActor
    func testDeleteRemovesModelTokenizerAndCacheAndResetsState() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                   downloader: downloader)

        await manager.download(.balanced)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertTrue(storage.isReady(preset: .balanced))

        // Hub metadata sidecars for the current variant live in the repo `.cache`.
        let balancedCache = storage.modelCacheDirectory(for: ModelPreset.balanced.variant)
            .appendingPathComponent("AudioEncoder.mlmodelc/weights/weight.bin.metadata")
        try FileManager.default.createDirectory(at: balancedCache.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("meta".utf8).write(to: balancedCache)

        // A second downloaded variant must survive deleting the current one.
        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.quality.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage,
                                             repoID: ModelPreset.quality.tokenizerRepoID)
        let qualityCache = storage.modelCacheDirectory(for: ModelPreset.quality.variant)
            .appendingPathComponent("config.json.metadata")
        try FileManager.default.createDirectory(at: qualityCache.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("meta".utf8).write(to: qualityCache)

        let downloaderCallsBefore = downloader.modelCalls + downloader.tokenizerCalls

        manager.delete()

        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertNil(manager.errorMessage)
        XCTAssertFalse(manager.isDownloading)
        XCTAssertFalse(storage.isReady(preset: .balanced))
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: storage.modelDirectory(for: ModelPreset.balanced.variant).path))
        XCTAssertFalse(fm.fileExists(atPath: storage.tokenizerDirectory(for: .balanced).path))
        XCTAssertFalse(fm.fileExists(atPath: storage.modelCacheDirectory(for: ModelPreset.balanced.variant).path))
        XCTAssertEqual(downloader.modelCalls + downloader.tokenizerCalls, downloaderCallsBefore,
                       "Delete must be fully offline and never call the downloader")

        // Other variants and their metadata are untouched.
        XCTAssertTrue(storage.isReady(preset: .quality))
        XCTAssertTrue(fm.fileExists(atPath: qualityCache.path))

        // A fresh manager (app relaunch) also sees the model as gone.
        let reloaded = ModelManager(storage: storage,
                                    defaults: defaults,
                                    freeSpaceProvider: FakeFreeSpaceProvider(capacity: 0),
                                    downloader: FakeModelDownloader(storage: storage, createsFiles: false))
        XCTAssertEqual(reloaded.state, .notDownloaded)
        XCTAssertEqual(reloaded.preset, .balanced)
    }

    @MainActor
    func testDeleteWorksOfflineWhenFreeSpaceProviderFails() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.balanced.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage,
                                             repoID: ModelPreset.balanced.tokenizerRepoID)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: ThrowingFreeSpaceProvider(),
                                   downloader: FakeModelDownloader(storage: storage, createsFiles: false))
        manager.refreshState()
        XCTAssertEqual(manager.state, .ready)
        XCTAssertNil(manager.availableFreeSpaceBytes)

        manager.delete()

        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertNil(manager.errorMessage)
        XCTAssertFalse(storage.isReady(preset: .balanced))
    }

    @MainActor
    func testSelectPresetPersistsAfterValidationAndRefreshesState() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                   downloader: FakeModelDownloader(storage: storage, createsFiles: false))
        XCTAssertEqual(manager.preset, .balanced)
        XCTAssertEqual(manager.state, .notDownloaded)

        manager.select(preset: .quality)
        XCTAssertEqual(manager.preset, .quality)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .quality)
        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertNil(manager.errorMessage)

        try writeRequiredModelFilesForTest(storage: storage, variant: ModelPreset.fast.variant)
        try writeRequiredTokenizerFilesForTest(storage: storage, repoID: ModelPreset.fast.tokenizerRepoID)
        manager.select(preset: .fast)
        XCTAssertEqual(manager.preset, .fast)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .fast)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.progress, 1)
        XCTAssertTrue(manager.isReady)
    }

    @MainActor
    func testSelectAndDeleteAreIgnoredWhileDownloading() async throws {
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
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                   downloader: downloader)

        let task = Task { await manager.download(.fast) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(manager.state, .downloading)

        manager.select(preset: .quality)
        XCTAssertEqual(manager.preset, .fast, "Selection must be ignored while downloading")
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced,
                       "Preset must not be persisted before the download succeeds")

        manager.delete()
        XCTAssertEqual(manager.state, .downloading, "Delete must be ignored while downloading")

        manager.cancel()
        await task.value

        XCTAssertEqual(manager.state, .notDownloaded)
        XCTAssertEqual(manager.progress, 0)
        XCTAssertNil(manager.errorMessage)
        XCTAssertEqual(manager.preset, .balanced, "Cancelled download restores the previous preset")
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)
    }

    @MainActor
    func testDownloadPersistsPresetOnlyAfterSuccess() async throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))

        // Free-space validation failure must not change or persist the preset.
        let insufficient = ModelManager(storage: storage,
                                        defaults: defaults,
                                        freeSpaceProvider: FakeFreeSpaceProvider(capacity: 100_000_000),
                                        downloader: FakeModelDownloader(storage: storage, createsFiles: true))
        await insufficient.download(.quality)
        XCTAssertEqual(insufficient.state, .failed)
        XCTAssertEqual(insufficient.preset, .balanced)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)

        // Downloader failure must not change or persist the preset either.
        let failing = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                   downloader: FakeModelDownloader(storage: storage,
                                                                   createsFiles: false,
                                                                   modelError: ModelDownloadFailure()))
        await failing.download(.fast)
        XCTAssertEqual(failing.state, .failed)
        XCTAssertEqual(failing.preset, .balanced)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .balanced)

        // Success persists the downloaded preset.
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let succeeding = ModelManager(storage: storage,
                                      defaults: defaults,
                                      freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
                                      downloader: downloader)
        await succeeding.download(.fast)
        XCTAssertEqual(succeeding.state, .ready)
        XCTAssertEqual(succeeding.progress, 1)
        XCTAssertNil(succeeding.errorMessage)
        XCTAssertEqual(succeeding.preset, .fast)
        XCTAssertEqual(ModelPresetStore.load(from: defaults), .fast)
        XCTAssertEqual(downloader.modelVariants, [ModelPreset.fast.variant])
    }

    @MainActor
    func testFreeSpaceIsExposedAndRefreshedFromProvider() throws {
        let directory = try makeTempManagerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let provider = MutableFreeSpaceProvider(capacity: 123_000_000)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: provider,
                                   downloader: FakeModelDownloader(storage: storage, createsFiles: false))
        XCTAssertEqual(manager.availableFreeSpaceBytes, 123_000_000)
        manager.languageSetting = "en"
        XCTAssertEqual(manager.availableFreeSpaceText, "Available: 123 MB")

        provider.set(2_500_000_000)
        manager.refreshState()
        XCTAssertEqual(manager.availableFreeSpaceBytes, 2_500_000_000)
        XCTAssertEqual(manager.availableFreeSpaceText, "Available: 2.5 GB")
        manager.languageSetting = "ru"
        XCTAssertEqual(manager.availableFreeSpaceText, "Доступно: 2.5 ГБ")

        let unavailable = ModelManager(storage: storage,
                                       defaults: defaults,
                                       freeSpaceProvider: ThrowingFreeSpaceProvider(),
                                       downloader: FakeModelDownloader(storage: storage, createsFiles: false))
        XCTAssertNil(unavailable.availableFreeSpaceBytes)
        unavailable.languageSetting = "en"
        XCTAssertEqual(unavailable.availableFreeSpaceText, "Unavailable")
        unavailable.languageSetting = "ru"
        XCTAssertEqual(unavailable.availableFreeSpaceText, "Не удалось определить")
    }

    func testFreeSpaceFormattingIsLocalized() {
        XCTAssertEqual(ModelManager.formattedFreeSpace(2_500_000_000, setting: "en"),
                       "Available: 2.5 GB")
        XCTAssertEqual(ModelManager.formattedFreeSpace(2_500_000_000, setting: "ru"),
                       "Доступно: 2.5 ГБ")
        XCTAssertEqual(ModelManager.formattedFreeSpace(100_000_000, setting: "en"),
                       "Available: 100 MB")
        XCTAssertEqual(ModelManager.formattedFreeSpace(100_000_000, setting: "ru"),
                       "Доступно: 100 МБ")
        XCTAssertEqual(ModelManager.formattedFreeSpace(0, setting: "en"),
                       "Available: 0 MB")
    }

    func testStatusAndPresetLabelsAreLocalized() {
        XCTAssertEqual(ModelManager.statusText(state: .notDownloaded, progress: 0, setting: "en"),
                       "Model not downloaded")
        XCTAssertEqual(ModelManager.statusText(state: .downloading, progress: 0.427, setting: "en"),
                       "Downloading… 43%")
        XCTAssertEqual(ModelManager.statusText(state: .ready, progress: 1, setting: "en"),
                       "Model downloaded and ready")
        XCTAssertEqual(ModelManager.statusText(state: .failed, progress: 0, setting: "en"),
                       "Model download failed")
        XCTAssertEqual(ModelManager.statusText(state: .notDownloaded, progress: 0, setting: "ru"),
                       "Модель не скачана")
        XCTAssertEqual(ModelManager.statusText(state: .downloading, progress: 0.5, setting: "ru"),
                       "Загрузка… 50%")

        let balancedEN = ModelManager.presetLabel(.balanced, setting: "en")
        XCTAssertTrue(balancedEN.contains("Balanced"), balancedEN)
        XCTAssertTrue(balancedEN.contains("4.0 GB"), balancedEN)
        let balancedRU = ModelManager.presetLabel(.balanced, setting: "ru")
        XCTAssertTrue(balancedRU.contains("Сбалансированная"), balancedRU)
        XCTAssertTrue(balancedRU.contains("4.0 ГБ"), balancedRU)
        let fastEN = ModelManager.presetLabel(.fast, setting: "en")
        XCTAssertTrue(fastEN.contains("Fast"), fastEN)
        XCTAssertTrue(fastEN.contains("1.3 GB"), fastEN)
        let qualityEN = ModelManager.presetLabel(.quality, setting: "en")
        XCTAssertTrue(qualityEN.contains("Quality"), qualityEN)
        XCTAssertTrue(qualityEN.contains("5.3 GB"), qualityEN)
    }

    func testRequiredFreeBytesCoversDownloadOnDiskAndHeadroom() {
        for preset in ModelPreset.allCases {
            XCTAssertEqual(preset.requiredFreeBytes,
                           preset.approximateDownloadBytes
                             + preset.approximateOnDiskBytes
                             + ModelPreset.freeSpaceHeadroomBytes,
                           "\(preset.rawValue) requiredFreeBytes must include download, on-disk and headroom")
        }
        XCTAssertEqual(ModelPreset.fast.approximateOnDiskBytes, 1_300_000_000)
        XCTAssertEqual(ModelPreset.balanced.approximateOnDiskBytes, 4_000_000_000)
        XCTAssertEqual(ModelPreset.quality.approximateOnDiskBytes, 5_300_000_000)
        XCTAssertEqual(ModelPreset.balanced.approximateOnDiskMegabytes, 4_000)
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
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 8_000_000_000),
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

final class MutableFreeSpaceProvider: FreeSpaceProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var capacity: Int64

    init(capacity: Int64) {
        self.capacity = capacity
    }

    func set(_ newCapacity: Int64) {
        lock.lock()
        capacity = newCapacity
        lock.unlock()
    }

    func availableCapacity(for directory: URL) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return capacity
    }
}

struct ThrowingFreeSpaceProvider: FreeSpaceProviding {
    func availableCapacity(for directory: URL) throws -> Int64 {
        throw FreeSpaceError.unavailable
    }
}

private struct ModelDownloadFailure: Error {}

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
    let dataPayload = Data(repeating: 1, count: Int(WhisperModelStorage.minimumModelFileBytes))
    // Real coremldata.bin files are tiny (~328–633 bytes); use a realistic size
    // so readiness tests catch regressions that require 1024 bytes for them.
    let metadataPayload = Data(repeating: 2, count: 350)
    for relative in WhisperModelStorage.requiredModelDataFiles {
        let url = directory.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try dataPayload.write(to: url)
    }
    for relative in WhisperModelStorage.requiredModelMetadataFiles {
        let url = directory.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try metadataPayload.write(to: url)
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
