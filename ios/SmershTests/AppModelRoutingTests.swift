import XCTest
@testable import Smersh

final class FakeTranscriptionEngine: TranscriptionEngine {
    let displayName: String
    let isReady: Bool
    private(set) var transcribeCallCount = 0
    private(set) var receivedFileURL: URL?
    private(set) var receivedLanguage: String?
    private let handler: (URL, String) async throws -> String

    init(displayName: String = "Fake Engine",
         isReady: Bool = true,
         handler: @escaping (URL, String) async throws -> String) {
        self.displayName = displayName
        self.isReady = isReady
        self.handler = handler
    }

    func transcribe(fileURL: URL, language: String) async throws -> String {
        transcribeCallCount += 1
        receivedFileURL = fileURL
        receivedLanguage = language
        return try await handler(fileURL, language)
    }
}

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
    func testTranscribePendingRoutesThroughInjectedEngineAndRecordsSuccess() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeTranscriptionEngine { _, _ in "Привет" }
        var factoryCalls = 0
        var factoryMac: PairedMac?
        let service = TranscriptionService(engineFactory: { pairedMac in
            factoryCalls += 1
            factoryMac = pairedMac
            return engine
        })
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
    func testTranscribePendingUnpairedKeepsNotPairedErrorAndSkipsEngine() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeTranscriptionEngine { _, _ in
            XCTFail("Engine must not be called when unpaired")
            return ""
        }
        var factoryCalls = 0
        let service = TranscriptionService(engineFactory: { _ in
            factoryCalls += 1
            return engine
        })
        let model = AppModel(historyStore: HistoryStore(directory: directory),
                             transcriptionService: service)
        model.uiLanguage = "ru"
        model.pairedMac = nil
        model.stagePendingRecording(url: fileURL, language: "ru")

        await model.transcribePending()

        XCTAssertEqual(factoryCalls, 0)
        XCTAssertEqual(engine.transcribeCallCount, 0)
        XCTAssertEqual(model.phase, .error)
        XCTAssertEqual(model.lastError, "Сначала подключите Mac.")
        XCTAssertEqual(model.pendingRecordingURL, fileURL)
        XCTAssertTrue(model.canRetry)
        XCTAssertFalse(model.isProcessing)
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
    }

    @MainActor
    func testTranscribePendingErrorPreservesPendingAudioAndResetsProcessing() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let engine = FakeTranscriptionEngine { _, _ in
            throw MacLinkError.server(500, "boom")
        }
        let service = TranscriptionService(engineFactory: { _ in engine })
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

    // MARK: - Cancellation

    @MainActor
    func testCancelTranscriptionResetsProcessingAndDeletesPendingAudio() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let started = expectation(description: "engine started")
        let engine = FakeTranscriptionEngine { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine })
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
        let engine = FakeTranscriptionEngine { _, _ in
            modelBox?.cancelTranscription()
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine })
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
        let engine = FakeTranscriptionEngine { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine })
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
        let engine = FakeTranscriptionEngine { _, _ in
            started.fulfill()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "late result"
        }
        let service = TranscriptionService(engineFactory: { _ in engine })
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
