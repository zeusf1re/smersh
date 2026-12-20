import XCTest
@testable import Smersh

final class SmershTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    // MARK: - HistoryStore

    func testHistoryStoreRoundTripAndLimit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-history-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)

        var items: [HistoryItem] = []
        for index in 0..<105 {
            items.append(HistoryItem(date: Date(timeIntervalSince1970: TimeInterval(index)),
                                     text: "Entry \(index)",
                                     language: "ru",
                                     macName: "Mac"))
        }
        store.save(items)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 100)
        XCTAssertEqual(loaded.first?.text, "Entry 104")
        XCTAssertEqual(loaded.last?.text, "Entry 5")
        XCTAssertEqual(loaded.first?.language, "ru")
    }

    func testHistoryStoreLoadsEmptyForMissingFile() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-history-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        XCTAssertTrue(store.load().isEmpty)
    }

    // MARK: - Localization

    func testLocalizerBasics() {
        XCTAssertEqual(Localizer.resolved("ru"), "ru")
        XCTAssertEqual(Localizer.resolved("en"), "en")
        XCTAssertEqual(Localizer.t("Готово", "ru"), "Готово")
        XCTAssertEqual(Localizer.t("Готово", "en"), "Done")
        XCTAssertEqual(Localizer.t("Неизвестная строка", "en"), "Неизвестная строка")
    }

    func testEnglishTableHasNoEmptyValues() {
        for (key, value) in Localizer.english {
            XCTAssertFalse(key.isEmpty)
            XCTAssertFalse(value.isEmpty, "Empty translation for \(key)")
        }
    }

    func testLocalizationIncludesProgressInterruptionAndBackgroundStrings() {
        XCTAssertEqual(Localizer.t("Распознаю… %d%%", "en"), "Transcribing… %d%%")
        XCTAssertEqual(Localizer.t("Распознаю… %d%%", "ru"), "Распознаю… %d%%")
        XCTAssertEqual(Localizer.t("Отмена", "en"), "Cancel")
        XCTAssertFalse(Localizer.t("Запись прервана (например, входящим звонком).", "en")
            .contains("Запись"))
        XCTAssertFalse(Localizer.t("Запись продолжается при заблокированном экране.", "en")
            .contains("Запись"))
    }

    func testPrivacyWordingIsSingleConsistentSentence() {
        let key = "Аудио распознаётся на этом iPhone, а при доступном Mac — на нём по Wi-Fi. Облако не используется."
        XCTAssertEqual(Localizer.t(key, "en"),
                       "Audio is transcribed on this iPhone, or on your Mac over Wi-Fi when available. No cloud is used.")
        XCTAssertFalse(Localizer.english.keys.contains { $0.contains("на вашем Mac") },
                       "Legacy Mac-first privacy wording must be removed")
        XCTAssertNil(Localizer.english["Аудио распознаётся на этом iPhone (или на вашем Mac в Wi-Fi), в облако ничего не отправляется."])
    }

    // MARK: - Background configuration

    func testInfoPlistDeclaresBackgroundAudioAndContinuedProcessing() throws {
        let backgroundModes = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
            "Info.plist must declare UIBackgroundModes"
        )
        XCTAssertTrue(backgroundModes.contains("audio"),
                      "Locked-screen recording requires UIBackgroundModes audio")

        let permittedIdentifiers = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
            "Info.plist must declare BGTaskSchedulerPermittedIdentifiers"
        )
        XCTAssertTrue(
            permittedIdentifiers.contains(BackgroundTaskConfiguration.continuedProcessingPermittedIdentifier),
            "Expected \(BackgroundTaskConfiguration.continuedProcessingPermittedIdentifier) in \(permittedIdentifiers)"
        )
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String)
    }

    func testBackgroundTaskConfigurationUsesBundlePrefixedWildcard() throws {
        let identifier = BackgroundTaskConfiguration.continuedProcessingIdentifier
        XCTAssertTrue(identifier.hasSuffix(".*"))
        XCTAssertTrue(identifier.hasPrefix("com.smersh.ios."))
        XCTAssertEqual(identifier, BackgroundTaskConfiguration.continuedProcessingPermittedIdentifier,
                       "register/submit identifier must match the Info.plist wildcard")
        let permittedIdentifiers = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        )
        XCTAssertTrue(permittedIdentifiers.contains(identifier),
                      "register(forTaskWithIdentifier:) requires an Info.plist entry")
    }

    func testLiveActivityProgressUpdatesCoalesceAtFivePercentDeltas() {
        XCTAssertEqual(ContinuedProcessingJob.minimumLiveActivityProgressDelta, 0.05, accuracy: 0.0001)
        XCTAssertFalse(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 0.01, lastReported: 0))
        XCTAssertFalse(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 0.049, lastReported: 0))
        XCTAssertTrue(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 0.05, lastReported: 0))
        XCTAssertFalse(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 0.07, lastReported: 0.05))
        XCTAssertTrue(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 0.10, lastReported: 0.05))
        XCTAssertTrue(ContinuedProcessingJob.shouldUpdateLiveActivity(progress: 1.0, lastReported: 0.97),
                      "Completion always updates the Live Activity")
    }

    func testContinuedProcessingRegistryTracksSingleInFlightJob() {
        let registry = ContinuedProcessingRegistry.shared
        let first = ContinuedProcessingJob(title: "Smersh",
                                           subtitle: "Распознаю…",
                                           progressFormat: "Распознаю… %d%%")
        let second = ContinuedProcessingJob(title: "Smersh",
                                            subtitle: "Распознаю…",
                                            progressFormat: "Распознаю… %d%%")
        registry.store(first)
        XCTAssertTrue(registry.currentJobForAttachment() === first)

        let replaced = registry.store(second)
        XCTAssertTrue(replaced === first, "Storing a new job returns the replaced job")
        XCTAssertTrue(registry.currentJobForAttachment() === second)

        registry.clear(first)
        XCTAssertTrue(registry.currentJobForAttachment() === second,
                      "A stale clear must not remove the current job")

        registry.clear(second)
        XCTAssertNil(registry.currentJobForAttachment())
    }

    // MARK: - URL normalization

    func testNormalizeBaseURL() {
        XCTAssertEqual(MacLinkClient.normalizeBaseURL("192.168.1.10:8787")?.absoluteString,
                       "http://192.168.1.10:8787")
        XCTAssertEqual(MacLinkClient.normalizeBaseURL("http://192.168.1.10:8787/")?.absoluteString,
                       "http://192.168.1.10:8787")
        XCTAssertEqual(MacLinkClient.normalizeBaseURL(" https://mac.local:8787/path/?x=1#frag ")?.absoluteString,
                       "https://mac.local:8787/path")
        XCTAssertNil(MacLinkClient.normalizeBaseURL(""))
        XCTAssertNil(MacLinkClient.normalizeBaseURL("ftp://192.168.1.10"))
        XCTAssertNil(MacLinkClient.normalizeBaseURL("http://"))
    }

    // MARK: - MacLinkClient

    func testStatusRequestAndDecoding() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let baseURL = URL(string: "http://192.168.1.10:8787")!
        var captured: URLRequest?
        MockURLProtocol.requestHandler = { request in
            captured = request
            let data = #"{"ok":true,"name":"Test Mac","version":"1.3.0","busy":false}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "application/json"])!, data)
        }
        let client = MacLinkClient(baseURL: baseURL, token: "secret-token", session: session)
        let status = try await client.status()
        XCTAssertEqual(status, MacServerStatus(name: "Test Mac", version: "1.3.0", busy: false))
        XCTAssertEqual(captured?.url?.path, "/v1/status")
        XCTAssertEqual(captured?.httpMethod, "GET")
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
    }

    func testStatusUnauthorizedMapping() async {
        let client = makeClient()
        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"unauthorized"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        do {
            _ = try await client.status()
            XCTFail("Expected unauthorized error")
        } catch let error as MacLinkError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTranscribeUploadsFileAndReturnsTrimmedText() async throws {
        let client = makeClient()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-test-\(UUID().uuidString).m4a")
        try Data("fake-audio".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        var captured: URLRequest?
        MockURLProtocol.requestHandler = { request in
            captured = request
            let data = "Hello world\n".data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "text/plain; charset=utf-8"])!, data)
        }
        let text = try await client.transcribe(fileURL: fileURL, language: "en",
                                                filename: "recording.m4a")
        XCTAssertEqual(text, "Hello world")
        let components = URLComponents(url: captured!.url!, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.path, "/v1/transcribe")
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "lang" })?.value, "en")
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "format" })?.value, "txt")
        XCTAssertEqual(captured?.httpMethod, "POST")
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "X-Filename"), "recording.m4a")
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "Content-Type"), "audio/mp4")
    }

    func testTranscribeServerFailure() async throws {
        let client = makeClient()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-test-\(UUID().uuidString).m4a")
        try Data("fake-audio".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"transcription failed"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        do {
            _ = try await client.transcribe(fileURL: fileURL, language: "ru",
                                            filename: "recording.m4a")
            XCTFail("Expected failure")
        } catch let error as MacLinkError {
            XCTAssertEqual(error, .transcriptionFailed("transcription failed"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTranscribeEmptyResponse() async throws {
        let client = makeClient()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-test-\(UUID().uuidString).m4a")
        try Data("fake-audio".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                             headerFields: nil)!, Data("  \n".utf8))
        }
        do {
            _ = try await client.transcribe(fileURL: fileURL, language: "ru",
                                            filename: "recording.m4a")
            XCTFail("Expected empty response")
        } catch let error as MacLinkError {
            XCTAssertEqual(error, .emptyResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testErrorMessageLocalization() {
        XCTAssertEqual(MacLinkClient.message(for: MacLinkError.invalidURL, setting: "ru"),
                       "Некорректный адрес Mac.")
        XCTAssertEqual(MacLinkClient.message(for: MacLinkError.unauthorized, setting: "en"),
                       "Invalid token. Check the token in Smersh Settings on your Mac.")
        XCTAssertTrue(MacLinkClient.message(for: MacLinkError.server(500, "boom"), setting: "en")
            .contains("500"))
    }

    private func makeClient() -> MacLinkClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return MacLinkClient(baseURL: URL(string: "http://192.168.1.10:8787")!,
                             token: "secret-token", session: session)
    }
}

final class MockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = MockURLProtocol.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
