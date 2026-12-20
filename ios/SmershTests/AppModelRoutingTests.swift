import XCTest
@testable import Smersh

final class AppModelRoutingTests: XCTestCase {
    private let mac = PairedMac(name: "Test Mac",
                                baseURL: URL(string: "http://192.168.1.10:8787")!,
                                token: "secret-token")

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "pairedURL")
        defaults.removeObject(forKey: "pairedName")
    }

    override func tearDown() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "pairedURL")
        defaults.removeObject(forKey: "pairedName")
        super.tearDown()
    }

    // MARK: - Routing

    @MainActor
    func testFakeLocalEngineLaunchArgumentUsesOfflineEngine() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             launchArguments: ["-uiTestUseFakeLocalEngine"])
        model.uiLanguage = "ru"
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, FakeLocalEngine.defaultTranscript)
        XCTAssertEqual(model.history.first?.macName, "iPhone")
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.copiedRecently)
    }

    @MainActor
    func testTranscribePendingRoutesThroughInjectedEngineAndRecordsSuccess() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in "Привет" }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in
            XCTFail("Local engine must not be used when Mac is reachable and idle")
            return ""
        }
        var factoryCalls = 0
        var factoryMac: PairedMac?
        let service = TranscriptionService(engineFactory: { pairedMac in
            factoryCalls += 1
            factoryMac = pairedMac
            return engine
        }, localEngine: local, macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "en")

        await model.transcribePending()

        XCTAssertEqual(factoryCalls, 1)
        XCTAssertEqual(factoryMac, mac)
        XCTAssertEqual(engine.transcribeCallCount, 1)
        XCTAssertEqual(engine.receivedFileURL, fileURL)
        XCTAssertEqual(engine.receivedLanguage, "en")
        XCTAssertEqual(local.transcribeCallCount, 0)
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, "Привет")
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(model.history.first?.text, "Привет")
        XCTAssertEqual(model.history.first?.macName, "Test Mac")
        XCTAssertTrue(model.copiedRecently)
    }

    @MainActor
    func testTranscribePendingPairedBusyRoutesToLocalWhenModelReady() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            XCTFail("Mac engine must not be used when Mac is busy and local model is ready")
            return ""
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Локально" }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: true) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(macEngine.transcribeCallCount, 0)
        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, "Локально")
        XCTAssertEqual(model.history.first?.macName, "iPhone")
    }

    @MainActor
    func testTranscribePendingUnpairedWithoutModelNeedsModelAndPreservesRecording() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not be called without a model")
            return ""
        }
        var factoryCalls = 0
        let service = TranscriptionService(engineFactory: { _ in
            factoryCalls += 1
            return local
        }, localEngine: local, macProbe: { _ in
            XCTFail("Mac probe must not run when unpaired")
            return .unreachable
        })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(factoryCalls, 0)
        XCTAssertEqual(local.transcribeCallCount, 0)
        XCTAssertEqual(model.phase, .needsModel)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.pendingRecordingURL, fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.canRetry)
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertFalse(model.copiedRecently)
    }

    @MainActor
    func testTranscribePendingUnpairedWithModelUsesLocalEngine() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Локальный текст" }
        let service = TranscriptionService(engineFactory: { _ in
            XCTFail("Mac engine factory must not be called when unpaired")
            return local
        }, localEngine: local, macProbe: { _ in
            XCTFail("Mac probe must not run when unpaired")
            return .unreachable
        })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "en")

        await model.transcribePending()

        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(local.receivedLanguage, "en")
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, "Локальный текст")
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(model.history.first?.macName, "iPhone")
        XCTAssertTrue(model.copiedRecently)
    }

    @MainActor
    func testTranscribePendingErrorPreservesPendingAudioAndResetsProcessing() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            throw MacLinkError.server(500, "boom")
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: FakeEngine(isReady: false) { _, _ in "" },
                                           macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(model.phase, .error)
        XCTAssertEqual(model.lastError, "Сервер Mac вернул ошибку 500.")
        XCTAssertEqual(model.pendingRecordingURL, fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.canRetry)
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
    }

    @MainActor
    func testTranscribePendingLocalEmptyResultMapsToLocalizedError() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in
            throw LocalWhisperError.emptyTranscription
        }
        let service = TranscriptionService(engineFactory: { _ in
            XCTFail("Mac engine must not be used when unpaired")
            return local
        }, localEngine: local, macProbe: { _ in .unreachable })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(model.phase, .error)
        XCTAssertEqual(model.lastError, "Не удалось распознать речь.")
        XCTAssertEqual(model.pendingRecordingURL, fileURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.history.isEmpty)
    }

    @MainActor
    func testDownloadModelAndTranscribeCompletesAfterNeedsModel() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "smersh-appmodel-model-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper", isDirectory: true))
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in "Локальный текст" }
        let service = TranscriptionService(engineFactory: { _ in
            XCTFail("Mac engine must not be used when unpaired")
            return local
        }, localEngine: local, macProbe: { _ in
            XCTFail("Mac probe must not run when unpaired")
            return .unreachable
        })
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 2_000_000_000),
                                   downloader: downloader)
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service,
                             modelManager: manager)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()
        XCTAssertEqual(model.phase, .needsModel)
        XCTAssertEqual(model.pendingRecordingURL, fileURL)

        // The model becomes available after download; the preserved recording is transcribed.
        local.isReady = true
        await model.downloadModelAndTranscribe()

        XCTAssertEqual(downloader.modelCalls, 1)
        XCTAssertEqual(downloader.tokenizerCalls, 1)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, "Локальный текст")
        XCTAssertEqual(model.history.first?.text, "Локальный текст")
        XCTAssertEqual(model.history.first?.macName, "iPhone")
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.copiedRecently)
    }

    @MainActor
    func testDownloadModelAndTranscribeKeepsRecordingWhenDownloadFails() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "smersh-appmodel-model-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper", isDirectory: true))
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not run when the model is missing")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in local },
                                           localEngine: local,
                                           macProbe: { _ in .unreachable })
        let downloader = FakeModelDownloader(storage: storage, createsFiles: true)
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 100_000_000),
                                   downloader: downloader)
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service,
                             modelManager: manager)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()
        XCTAssertEqual(model.phase, .needsModel)

        await model.downloadModelAndTranscribe()

        XCTAssertEqual(downloader.modelCalls, 0)
        XCTAssertEqual(model.phase, .error)
        XCTAssertEqual(model.lastError, manager.errorMessage)
        XCTAssertNotNil(model.lastError)
        XCTAssertEqual(model.pendingRecordingURL, fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.canRetry)
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
    }

    @MainActor
    func testUnpairDuringModelDownloadDoesNotResurrectStaleError() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "smersh-appmodel-model-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper", isDirectory: true))
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not run")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in local },
                                           localEngine: local,
                                           macProbe: { _ in .unreachable })
        let started = expectation(description: "model download started")
        let downloader = FakeModelDownloader(storage: storage,
                                             createsFiles: false,
                                             modelDelayNanoseconds: 150_000_000,
                                             onModelStart: { started.fulfill() },
                                             modelError: FakeDownloadFailure())
        let manager = ModelManager(storage: storage,
                                   defaults: defaults,
                                   freeSpaceProvider: FakeFreeSpaceProvider(capacity: 2_000_000_000),
                                   downloader: downloader)
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service,
                             modelManager: manager)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")
        await model.transcribePending()
        XCTAssertEqual(model.phase, .needsModel)

        let downloadTask = Task { await model.downloadModelAndTranscribe() }
        await fulfillment(of: [started], timeout: 2)
        model.unpair()
        await downloadTask.value

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertEqual(manager.state, .failed)
    }

    // MARK: - Transcription progress

    @MainActor
    func testTranscriptionProgressIsMonotonicAndClamped() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeEngine(displayName: "iPhone",
                                isReady: true,
                                progressValues: [0.4, 0.9, 0.2, 1.5]) { _, _ in
            try await Task.sleep(nanoseconds: 400_000_000)
            return "Готово"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: engine,
                                           macProbe: { _ in .unreachable })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if model.transcriptionProgress == 1.0 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.phase, .processing)
        XCTAssertEqual(model.transcriptionProgress, 1.0,
                       "Progress must clamp to 1 and never go backwards")
        await runTask.value

        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.transcript, "Готово")
        XCTAssertNil(model.transcriptionProgress, "Progress must clear when transcription ends")
    }

    @MainActor
    func testTranscriptionProgressIgnoresBackwardsUpdates() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeEngine(displayName: "iPhone",
                                isReady: true,
                                progressValues: [0.6, 0.2, -3]) { _, _ in
            try await Task.sleep(nanoseconds: 400_000_000)
            return "Готово"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: engine,
                                           macProbe: { _ in .unreachable })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if model.transcriptionProgress == 0.6 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.transcriptionProgress ?? -1, 0.6, accuracy: 0.0001)
        await runTask.value
        XCTAssertNil(model.transcriptionProgress)
    }

    @MainActor
    func testCancelledTranscriptionClearsProgress() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let started = expectation(description: "engine started")
        let engine = FakeEngine(displayName: "iPhone",
                                isReady: true,
                                progressValues: [0.3]) { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: engine,
                                           macProbe: { _ in .unreachable })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        await fulfillment(of: [started], timeout: 2)
        model.cancelTranscription()
        await runTask.value

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.transcriptionProgress)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: - Cancellation

    @MainActor
    func testCancelTranscriptionResetsProcessingAndDeletesPendingAudio() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let started = expectation(description: "engine started")
        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: FakeEngine(isReady: false) { _, _ in "" },
                                           macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isProcessing)
        model.cancelTranscription()
        await runTask.value

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertFalse(model.copiedRecently)
    }

    @MainActor
    func testCancelRacingCompletionDoesNotRecordResult() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let mac = self.mac
        var modelBox: AppModel?
        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            modelBox?.cancelTranscription()
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: FakeEngine(isReady: false) { _, _ in "" },
                                           macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        modelBox = model
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertFalse(model.copiedRecently)
    }

    @MainActor
    func testUnpairCancelsInFlightTranscriptionAndCleansPendingAudio() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let started = expectation(description: "engine started")
        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: FakeEngine(isReady: false) { _, _ in "" },
                                           macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        await fulfillment(of: [started], timeout: 2)
        model.unpair()
        await runTask.value

        XCTAssertNil(model.pairedMac)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertFalse(model.copiedRecently)
    }

    @MainActor
    func testResetTranscriptCancelsInFlightTranscriptionAndCleansPendingAudio() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let started = expectation(description: "engine started")
        let engine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine },
                                           localEngine: FakeEngine(isReady: false) { _, _ in "" },
                                           macProbe: { _ in .reachable(busy: false) })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = mac
        model.stagePendingRecording(url: fileURL, language: "ru")

        let runTask = Task { await model.transcribePending() }
        await fulfillment(of: [started], timeout: 2)
        model.resetTranscript()
        await runTask.value

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertNil(model.pendingRecordingURL)
        XCTAssertFalse(model.isProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertFalse(model.copiedRecently)
    }

    // MARK: - Recording start re-entrancy

    @MainActor
    func testDoubleTapDuringStartDoesNotStartSecondRecorder() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = FakeRecordingRecorder()
        recorder.manualStart = true
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: makeUnreachableService(),
                             recorder: recorder)
        model.uiLanguage = "ru"

        model.toggleRecording()
        model.toggleRecording()
        await waitUntil { recorder.startCallCount >= 1 }
        XCTAssertEqual(recorder.startCallCount, 1,
                       "A second tap during startup must not start another recorder")
        XCTAssertNotEqual(model.phase, .recording)

        recorder.completeStart()
        await waitUntil { model.phase == .recording }
        XCTAssertEqual(model.phase, .recording)
        XCTAssertEqual(recorder.startCallCount, 1)
    }

    @MainActor
    func testCancelDuringStartDiscardsRecordingAndStaysIdle() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = FakeRecordingRecorder()
        recorder.manualStart = true
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: makeUnreachableService(),
                             recorder: recorder)
        model.uiLanguage = "ru"

        model.toggleRecording()
        await waitUntil { recorder.startCallCount == 1 }
        model.cancelRecording()
        XCTAssertEqual(recorder.cancelCallCount, 1)
        XCTAssertEqual(model.phase, .idle)

        recorder.completeStart()
        await waitUntil { recorder.cancelCallCount >= 2 }
        XCTAssertEqual(recorder.cancelCallCount, 2,
                       "Post-await cancellation must stop the recorder")
        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
    }

    @MainActor
    func testUnpairDuringStartCancelsRecorderAndStaysIdle() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = FakeRecordingRecorder()
        recorder.manualStart = true
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: makeUnreachableService(),
                             recorder: recorder)
        model.uiLanguage = "ru"
        model.pairedMac = mac

        model.toggleRecording()
        await waitUntil { recorder.startCallCount == 1 }
        model.unpair()
        XCTAssertNil(model.pairedMac)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(recorder.cancelCallCount, 1)

        recorder.completeStart()
        await waitUntil { recorder.cancelCallCount >= 2 }
        XCTAssertEqual(recorder.cancelCallCount, 2,
                       "Post-await cancellation must stop the recorder")
        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.lastError)
    }

    @MainActor
    func testNormalStartThenStopTranscribesPendingRecording() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = FakeRecordingRecorder()
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Готово" }
        let service = TranscriptionService(engineFactory: { _ in local },
                                           localEngine: local,
                                           macProbe: { _ in .unreachable })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service,
                             recorder: recorder)
        model.uiLanguage = "ru"

        model.toggleRecording()
        await waitUntil { model.phase == .recording }
        XCTAssertEqual(model.phase, .recording)
        XCTAssertEqual(recorder.startCallCount, 1)

        model.toggleRecording()
        await waitUntil { model.phase == .done }
        XCTAssertEqual(recorder.stopCallCount, 1)
        XCTAssertEqual(recorder.cancelCallCount, 0)
        XCTAssertEqual(model.transcript, "Готово")
    }

    private func makeUnreachableService() -> TranscriptionService {
        TranscriptionService(localEngine: FakeEngine(isReady: false) { _, _ in "" },
                             macProbe: { _ in .unreachable })
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("smersh-appmodel-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeTempAudioFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("smersh-appmodel-audio-\(UUID().uuidString).m4a")
    try Data("fake-audio".utf8).write(to: url)
    return url
}

private struct FakeDownloadFailure: Error {}

@MainActor
private final class FakeRecordingRecorder: AudioRecorder {
    var startCallCount = 0
    var cancelCallCount = 0
    var stopCallCount = 0
    var manualStart = false
    let recordingURL = URL(fileURLWithPath: "/tmp/smersh-fake-recording.m4a")
    private var startContinuation: CheckedContinuation<URL, Error>?

    override func start() async throws -> URL {
        startCallCount += 1
        if manualStart {
            return try await withCheckedThrowingContinuation { continuation in
                startContinuation = continuation
            }
        }
        return recordingURL
    }

    func completeStart() {
        startContinuation?.resume(returning: recordingURL)
        startContinuation = nil
    }

    override func cancel() {
        cancelCallCount += 1
    }

    override func stop() -> URL? {
        stopCallCount += 1
        return recordingURL
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}
