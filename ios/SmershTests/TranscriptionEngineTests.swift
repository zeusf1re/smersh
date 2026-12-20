import XCTest
@testable import Smersh

final class TranscriptionServiceTests: XCTestCase {
    private let mac = PairedMac(name: "Test Mac",
                                baseURL: URL(string: "http://192.168.1.10:8787")!,
                                token: "secret-token")

    func testSelectEnginePairedAlwaysChoosesMac() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac, localReady: false),
                       .mac(mac))
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac, localReady: true),
                       .mac(mac))
    }

    func testSelectEngineUnpairedWithoutLocalEngineReturnsNoEngine() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil, localReady: false),
                       .noEngine)
    }

    func testSelectEngineUnpairedWithLocalEngineReturnsLocal() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil, localReady: true),
                       .local)
    }

    func testServiceUnpairedReturnsExistingNotPairedError() async throws {
        let service = TranscriptionService()
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        do {
            _ = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: nil)
            XCTFail("Expected not paired error")
        } catch let error as TranscriptionServiceError {
            XCTAssertEqual(error, .notPaired)
            XCTAssertEqual(error.message(setting: "ru"), "Сначала подключите Mac.")
            XCTAssertEqual(error.message(setting: "en"), "Connect your Mac first.")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testProbeTimeoutIsInjectable() {
        XCTAssertEqual(TranscriptionService(probeTimeout: 3.5).probeTimeout, 3.5)
        XCTAssertEqual(TranscriptionService().probeTimeout, 4.0)
    }
}

final class TranscriptionEngineTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        HangingURLProtocol.onStart = nil
        super.tearDown()
    }

    func testMacEngineForwardsRequestAndReturnsTrimmedText() async throws {
        let engine = MacEngine(client: makeMockClient(), displayName: "Test Mac")
        XCTAssertEqual(engine.displayName, "Test Mac")
        XCTAssertTrue(engine.isReady)
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        var captured: URLRequest?
        MockURLProtocol.requestHandler = { request in
            captured = request
            let data = "  Hello world \n".data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "text/plain; charset=utf-8"])!, data)
        }

        let text = try await engine.transcribe(fileURL: fileURL, language: "en")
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

    func testMacEnginePreservesErrorMapping() async throws {
        let engine = MacEngine(client: makeMockClient())
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"unauthorized"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        await assertMacEngineError(engine, fileURL: fileURL, expected: .unauthorized)

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"transcription failed"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        await assertMacEngineError(engine, fileURL: fileURL,
                                   expected: .transcriptionFailed("transcription failed"))

        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                             headerFields: nil)!, Data("  \n".utf8))
        }
        await assertMacEngineError(engine, fileURL: fileURL, expected: .emptyResponse)

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"boom"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        await assertMacEngineError(engine, fileURL: fileURL, expected: .server(503, "boom"))

        MockURLProtocol.requestHandler = { _ in throw URLError(.cannotConnectToHost) }
        do {
            _ = try await engine.transcribe(fileURL: fileURL, language: "ru")
            XCTFail("Expected connection error")
        } catch let error as MacLinkError {
            guard case .connection(let message) = error else {
                XCTFail("Unexpected MacLinkError: \(error)")
                return
            }
            XCTAssertFalse(message.isEmpty)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testMacEnginePropagatesTaskCancellationToUpload() async throws {
        let started = expectation(description: "upload started")
        HangingURLProtocol.onStart = { started.fulfill() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let engine = MacEngine(client: MacLinkClient(baseURL: URL(string: "http://192.168.1.10:8787")!,
                                                     token: "secret-token",
                                                     session: session))
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let task = Task { try await engine.transcribe(fileURL: fileURL, language: "en") }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()

        // Fallback timeout so a non-cancelling URLSession cannot hang the suite forever.
        let finished = expectation(description: "upload finished")
        var result: Result<String, Error>?
        Task { @MainActor in
            result = await task.result
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        guard let result else {
            task.cancel()
            XCTFail("Transcription task did not finish within timeout")
            return
        }
        switch result {
        case .success:
            XCTFail("Expected cancellation error")
        case .failure(let error):
            guard let linkError = error as? MacLinkError else {
                XCTFail("Expected MacLinkError.connection, got \(error)")
                return
            }
            guard case .connection = linkError else {
                XCTFail("Unexpected MacLinkError: \(linkError)")
                return
            }
        }
    }
}

final class HangingURLProtocol: URLProtocol {
    static var onStart: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        HangingURLProtocol.onStart?()
    }

    override func stopLoading() {}
}

private func assertMacEngineError(_ engine: MacEngine,
                                  fileURL: URL,
                                  expected: MacLinkError,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) async {
    do {
        _ = try await engine.transcribe(fileURL: fileURL, language: "ru")
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch let error as MacLinkError {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("Unexpected error: \(error)", file: file, line: line)
    }
}

private func makeTempAudioFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("smersh-engine-test-\(UUID().uuidString).m4a")
    try Data("fake-audio".utf8).write(to: url)
    return url
}

private func makeMockClient() -> MacLinkClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: configuration)
    return MacLinkClient(baseURL: URL(string: "http://192.168.1.10:8787")!,
                         token: "secret-token", session: session)
}
