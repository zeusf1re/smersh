import AVFoundation
import XCTest
@testable import Smersh

final class TranscriptionServiceTests: XCTestCase {
    private let mac = PairedMac(name: "Test Mac",
                                baseURL: URL(string: "http://192.168.1.10:8787")!,
                                token: "secret-token")

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        HangingURLProtocol.onStart = nil
        super.tearDown()
    }

    // MARK: - Engine selection table

    func testSelectEnginePairedReachableIdleChoosesMac() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .reachable(busy: false),
                                                         localReady: false),
                       .mac(mac))
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .reachable(busy: false),
                                                         localReady: true),
                       .mac(mac))
    }

    func testSelectEnginePairedReachableBusyPrefersMacUnlessLocalReady() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .reachable(busy: true),
                                                         localReady: false),
                       .mac(mac))
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .reachable(busy: true),
                                                         localReady: true),
                       .local)
    }

    func testSelectEnginePairedUnreachableFallsBackToLocalOrNeedsModel() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .unreachable,
                                                         localReady: true),
                       .local)
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: mac,
                                                         probeResult: .unreachable,
                                                         localReady: false),
                       .needsModel)
    }

    func testSelectEngineUnpairedIgnoresProbeResult() {
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil,
                                                         probeResult: .reachable(busy: false),
                                                         localReady: true),
                       .local)
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil,
                                                         probeResult: .reachable(busy: true),
                                                         localReady: false),
                       .needsModel)
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil,
                                                         probeResult: .unreachable,
                                                         localReady: true),
                       .local)
        XCTAssertEqual(TranscriptionService.selectEngine(pairedMac: nil,
                                                         probeResult: .unreachable,
                                                         localReady: false),
                       .needsModel)
    }

    // MARK: - Service execution

    func testServiceUnpairedWithoutModelThrowsNeedsModel() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let local = FakeEngine(isReady: false) { _, _ in
            XCTFail("Local engine must not run without a model")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in
            XCTFail("Mac engine factory must not be called when unpaired")
            return local
        }, localEngine: local, macProbe: { _ in
            XCTFail("Probe must not run when unpaired")
            return .unreachable
        })

        do {
            _ = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: nil)
            XCTFail("Expected needsModel error")
        } catch let error as TranscriptionServiceError {
            XCTAssertEqual(error, .needsModel)
            XCTAssertEqual(error.message(setting: "ru"), "Модель распознавания не загружена.")
            XCTAssertEqual(error.message(setting: "en"), "Recognition model is not downloaded.")
        }
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testServiceUnpairedUsesLocalEngineWhenReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in " Привет " }
        let service = TranscriptionService(engineFactory: { _ in
            XCTFail("Mac engine factory must not be called when unpaired")
            return local
        }, localEngine: local, macProbe: { _ in
            XCTFail("Probe must not run when unpaired")
            return .unreachable
        })

        let output = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: nil)
        XCTAssertEqual(output.text, " Привет ")
        XCTAssertEqual(output.engineName, "iPhone")
        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(local.receivedFileURL, fileURL)
        XCTAssertEqual(local.receivedLanguage, "ru")
    }

    func testServicePairedReachableIdleUsesMacEvenWhenLocalReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in "Mac text" }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in
            XCTFail("Local engine must not run when Mac is reachable and idle")
            return ""
        }
        var factoryMac: PairedMac?
        let service = TranscriptionService(engineFactory: { mac in
            factoryMac = mac
            return macEngine
        }, localEngine: local, macProbe: { _ in .reachable(busy: false) })

        let output = try await service.transcribe(fileURL: fileURL, language: "en", pairedMac: mac)
        XCTAssertEqual(factoryMac, mac)
        XCTAssertEqual(output.text, "Mac text")
        XCTAssertEqual(output.engineName, "Test Mac")
        XCTAssertEqual(macEngine.transcribeCallCount, 1)
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testServicePairedReachableBusyUsesLocalWhenLocalReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            XCTFail("Mac engine must not run when Mac is busy and local model is ready")
            return ""
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Local text" }
        var factoryCalls = 0
        let service = TranscriptionService(engineFactory: { _ in
            factoryCalls += 1
            return macEngine
        }, localEngine: local, macProbe: { _ in .reachable(busy: true) })

        let output = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
        XCTAssertEqual(factoryCalls, 0)
        XCTAssertEqual(output.text, "Local text")
        XCTAssertEqual(output.engineName, "iPhone")
        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(macEngine.transcribeCallCount, 0)
    }

    func testServicePairedReachableBusyUsesMacWhenLocalNotReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in "Mac queued" }
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not run without a model")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: true) })

        let output = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
        XCTAssertEqual(output.text, "Mac queued")
        XCTAssertEqual(output.engineName, "Test Mac")
        XCTAssertEqual(macEngine.transcribeCallCount, 1)
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testServicePairedUnreachableFallsBackToLocalWhenReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(isReady: true) { _, _ in
            XCTFail("Mac engine must not run when Mac is unreachable")
            return ""
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Local fallback" }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .unreachable })

        let output = try await service.transcribe(fileURL: fileURL, language: "en", pairedMac: mac)
        XCTAssertEqual(output.text, "Local fallback")
        XCTAssertEqual(local.transcribeCallCount, 1)
        XCTAssertEqual(macEngine.transcribeCallCount, 0)
    }

    func testServicePairedUnreachableWithoutModelThrowsNeedsModel() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(isReady: true) { _, _ in
            XCTFail("Mac engine must not run when Mac is unreachable")
            return ""
        }
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not run without a model")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .unreachable })

        do {
            _ = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
            XCTFail("Expected needsModel error")
        } catch let error as TranscriptionServiceError {
            XCTAssertEqual(error, .needsModel)
        }
        XCTAssertEqual(macEngine.transcribeCallCount, 0)
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testServiceUnauthorizedProbeFallsBackToLocal() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"unauthorized"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Local after 401" }
        let probeSession = session
        var factoryCalls = 0
        let service = TranscriptionService(engineFactory: { _ in
            factoryCalls += 1
            return local
        }, localEngine: local, macProbe: { mac in
            await TranscriptionService.probeMac(mac, timeout: 3, session: probeSession)
        })

        let output = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
        XCTAssertEqual(output.text, "Local after 401")
        XCTAssertEqual(factoryCalls, 0)
        XCTAssertEqual(local.transcribeCallCount, 1)
    }

    // MARK: - Mac transcription failure fallback

    func testServiceMac422FallsBackToLocalWhenLocalReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            throw MacLinkError.transcriptionFailed("bad audio")
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Local result" }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: false) })

        let output = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
        XCTAssertEqual(output.text, "Local result")
        XCTAssertEqual(output.engineName, "iPhone")
        XCTAssertEqual(macEngine.transcribeCallCount, 1)
        XCTAssertEqual(local.transcribeCallCount, 1)
    }

    func testServiceMacEmptyResponseFallsBackToLocalWhenLocalReady() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            throw MacLinkError.emptyResponse
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in "Local after empty" }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: false) })

        let output = try await service.transcribe(fileURL: fileURL, language: "en", pairedMac: mac)
        XCTAssertEqual(output.text, "Local after empty")
        XCTAssertEqual(output.engineName, "iPhone")
        XCTAssertEqual(local.transcribeCallCount, 1)
    }

    func testServiceMacEmptyResponseWithoutLocalModelSurfacesMacError() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            throw MacLinkError.emptyResponse
        }
        let local = FakeEngine(displayName: "iPhone", isReady: false) { _, _ in
            XCTFail("Local engine must not run without a model")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: false) })

        do {
            _ = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
            XCTFail("Expected Mac empty response error")
        } catch let error as MacLinkError {
            XCTAssertEqual(error, .emptyResponse)
        }
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testServiceMacUnauthorizedDoesNotRetryLocally() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let macEngine = FakeEngine(displayName: "Test Mac", isReady: true) { _, _ in
            throw MacLinkError.unauthorized
        }
        let local = FakeEngine(displayName: "iPhone", isReady: true) { _, _ in
            XCTFail("Local engine must not run after a 401")
            return ""
        }
        let service = TranscriptionService(engineFactory: { _ in macEngine },
                                           localEngine: local,
                                           macProbe: { _ in .reachable(busy: false) })

        do {
            _ = try await service.transcribe(fileURL: fileURL, language: "ru", pairedMac: mac)
            XCTFail("Expected unauthorized error")
        } catch let error as MacLinkError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertEqual(local.transcribeCallCount, 0)
    }

    func testRecoverableMacFailureClassification() {
        XCTAssertTrue(TranscriptionService.isRecoverableMacFailure(MacLinkError.emptyResponse))
        XCTAssertTrue(TranscriptionService.isRecoverableMacFailure(MacLinkError.transcriptionFailed("x")))
        XCTAssertTrue(TranscriptionService.isRecoverableMacFailure(MacLinkError.connection("offline")))
        XCTAssertTrue(TranscriptionService.isRecoverableMacFailure(MacLinkError.server(503, "busy")))
        XCTAssertFalse(TranscriptionService.isRecoverableMacFailure(MacLinkError.server(422, "bad")))
        XCTAssertFalse(TranscriptionService.isRecoverableMacFailure(MacLinkError.unauthorized))
        XCTAssertFalse(TranscriptionService.isRecoverableMacFailure(MacLinkError.invalidURL))
        XCTAssertFalse(TranscriptionService.isRecoverableMacFailure(MacLinkError.invalidResponse))
        XCTAssertFalse(TranscriptionService.isRecoverableMacFailure(CancellationError()))
    }

    func testProbeTimeoutIsInjectable() {
        XCTAssertEqual(TranscriptionService(probeTimeout: 3.5).probeTimeout, 3.5)
        XCTAssertEqual(TranscriptionService().probeTimeout, 4.0)
    }

    // MARK: - Probe

    func testClientProbeUsesBoundedTimeoutOnStatusEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = MacLinkClient(baseURL: mac.baseURL, token: mac.token, session: session)

        var captured: URLRequest?
        MockURLProtocol.requestHandler = { request in
            captured = request
            let data = #"{"ok":true,"name":"Test Mac","version":"1.3.0","busy":true}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "application/json"])!, data)
        }
        let status = try await client.probe(timeout: 3)
        XCTAssertTrue(status.busy)
        XCTAssertEqual(captured?.url?.path, "/v1/status")
        XCTAssertEqual(captured?.httpMethod, "GET")
        XCTAssertEqual(captured?.timeoutInterval ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")

        // Existing status() default timeout must remain 12 s.
        captured = nil
        _ = try await client.status()
        XCTAssertEqual(captured?.timeoutInterval ?? 0, 12, accuracy: 0.001)
    }

    func testProbeMacMapsBusyAndUnreachable() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":true,"name":"Test Mac","version":"1.3.0","busy":true}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        let busy = await TranscriptionService.probeMac(mac, timeout: 3, session: session)
        XCTAssertEqual(busy, .reachable(busy: true))

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":true,"name":"Test Mac","version":"1.3.0","busy":false}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        let idle = await TranscriptionService.probeMac(mac, timeout: 3, session: session)
        XCTAssertEqual(idle, .reachable(busy: false))

        MockURLProtocol.requestHandler = { _ in throw URLError(.timedOut) }
        let timedOut = await TranscriptionService.probeMac(mac, timeout: 3, session: session)
        XCTAssertEqual(timedOut, .unreachable)

        MockURLProtocol.requestHandler = { request in
            let data = #"{"ok":false,"error":"unauthorized"}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
                                    headerFields: nil)!, data)
        }
        let unauthorized = await TranscriptionService.probeMac(mac, timeout: 3, session: session)
        XCTAssertEqual(unauthorized, .unreachable)
    }
}

// MARK: - Local engine pure helpers and readiness

final class LocalWhisperEngineTests: XCTestCase {
    func testWhisperLanguageMapping() {
        XCTAssertEqual(LocalWhisperEngine.whisperLanguage(for: "ru"), "ru")
        XCTAssertEqual(LocalWhisperEngine.whisperLanguage(for: "en"), "en")
        XCTAssertEqual(LocalWhisperEngine.whisperLanguage(for: " RU "), "ru")
        XCTAssertNil(LocalWhisperEngine.whisperLanguage(for: "auto"))
        XCTAssertNil(LocalWhisperEngine.whisperLanguage(for: ""))
        XCTAssertNil(LocalWhisperEngine.whisperLanguage(for: "de"))

        XCTAssertTrue(LocalWhisperEngine.shouldDetectLanguage(for: "auto"))
        XCTAssertTrue(LocalWhisperEngine.shouldDetectLanguage(for: ""))
        XCTAssertTrue(LocalWhisperEngine.shouldDetectLanguage(for: "de"))
        XCTAssertFalse(LocalWhisperEngine.shouldDetectLanguage(for: "ru"))
        XCTAssertFalse(LocalWhisperEngine.shouldDetectLanguage(for: "en"))
    }

    func testJoinedTextTrimsAndSkipsEmptyChunks() {
        XCTAssertEqual(LocalWhisperEngine.joinedText(from: ["  Привет ", "", "\nмир  "]), "Привет мир")
        XCTAssertEqual(LocalWhisperEngine.joinedText(from: ["one"]), "one")
        XCTAssertEqual(LocalWhisperEngine.joinedText(from: ["  ", "\n"]), "")
        XCTAssertEqual(LocalWhisperEngine.joinedText(from: []), "")
    }

    func testLocalEngineReadinessIsOfflinePresenceCheck() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WhisperModelStorage(baseDirectory: directory.appendingPathComponent("whisper"))
        let engine = LocalWhisperEngine(storage: storage, presetProvider: { .balanced })
        XCTAssertFalse(engine.isReady)

        try writeRequiredModelFiles(storage: storage, variant: ModelPreset.balanced.variant)
        XCTAssertFalse(engine.isReady, "Model without tokenizer must not be ready")

        try writeRequiredTokenizerFiles(storage: storage, repoID: ModelPreset.balanced.tokenizerRepoID)
        XCTAssertTrue(engine.isReady)

        // A different preset is not ready while only `balanced` is present.
        let qualityEngine = LocalWhisperEngine(storage: storage, presetProvider: { .quality })
        XCTAssertFalse(qualityEngine.isReady)
    }

    func testFakeLocalEngineIsReadyAndReturnsFixedTranscriptOffline() async throws {
        let engine = FakeLocalEngine()
        XCTAssertTrue(engine.isReady)
        XCTAssertEqual(engine.displayName, "iPhone")
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let text = try await engine.transcribe(fileURL: fileURL, language: "ru")
        XCTAssertEqual(text, FakeLocalEngine.defaultTranscript)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path),
                      "Fake engine must not modify or upload audio")
    }

    func testLocalEngineProgressFractionWindowMappingClampsToUnitRange() {
        // 60 s file → 2 windows of 30 s. Sentinel inputAudioSeconds (0.001) is
        // ignored and windowId drives the estimate.
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 60),
                       0.5, accuracy: 0.0001)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 1,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 60),
                       1.0, accuracy: 0.0001)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 99,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 60),
                       1.0, accuracy: 0.0001,
                       "windowId beyond the file must clamp to 1")
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 300),
                       0.1, accuracy: 0.0001)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: -3,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 60),
                       0, accuracy: 0.0001,
                       "negative windowId must clamp to 0")
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: 0),
                       0)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 0.001,
                                                           totalDuration: .nan),
                       0)

        // A plausible inputAudioSeconds (>= 1 s) is honoured and clamped.
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 45,
                                                           totalDuration: 60),
                       0.75, accuracy: 0.0001)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: 120,
                                                           totalDuration: 60),
                       1.0, accuracy: 0.0001)
        XCTAssertEqual(LocalWhisperEngine.progressFraction(windowId: 0,
                                                           inputAudioSeconds: -5,
                                                           totalDuration: 60),
                       0.5, accuracy: 0.0001,
                       "negative inputAudioSeconds falls back to windowId")
    }

    func testIsNoiseTranscriptFlagsEmptyAndMarkers() {
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript(""))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("   \n\t "))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("[музыка]"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("(music)"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("[аплодисменты]"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("[blank_audio]"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("!!! ... —"))
    }

    func testIsNoiseTranscriptFlagsKnownHallucinationPhrases() {
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Продолжение следует..."))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("продолжение следует"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Субтитры создавал Dimatorzok"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Субтитры делал Dimatorzok"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Субтитры создал Dimatorzok"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Редактор субтитров А.Синецкая"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Корректор А.Синецкая"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Спасибо за просмотр!"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Спасибо за просмотр"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Подписывайтесь на канал"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("www.amara.org"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("amara.org"))
    }

    func testIsNoiseTranscriptFlagsRepeatedSingleToken() {
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Ничего. Ничего. Ничего."))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("ничего ничего ничего"))
        XCTAssertTrue(LocalWhisperEngine.isNoiseTranscript("Ничего!\nНичего...\nничего,"))
    }

    func testIsNoiseTranscriptKeepsNormalSpeech() {
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("Привет, это тестовая запись."))
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("да"))
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("да да"),
                       "Only two repeats must not be treated as noise")
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("один два"))
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("Ничего, ничего, всё нормально"),
                       "Multiple distinct tokens must not be treated as noise")
        XCTAssertFalse(LocalWhisperEngine.isNoiseTranscript("Hello world, this is a test."))
    }

    func testFakeLocalEngineSlowModeEmitsProgressAndCanBeCancelled() async throws {
        let fileURL = try makeTempAudioFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let collector = ProgressCollector()
        let engine = FakeLocalEngine(delayNanoseconds: 20_000_000)
        let text = try await engine.transcribe(fileURL: fileURL, language: "ru") { value in
            collector.append(value)
        }
        XCTAssertEqual(text, FakeLocalEngine.defaultTranscript)
        XCTAssertEqual(collector.values, [0.5, 1.0])

        let slow = FakeLocalEngine(delayNanoseconds: 10_000_000_000)
        let task = Task { try await slow.transcribe(fileURL: fileURL, language: "ru") { _ in } }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
    }
}

final class ProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    func append(_ value: Double) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class RecorderInterruptionTests: XCTestCase {
    func testInterruptionBeganWhileRecordingStopsRecording() {
        let transition = RecorderInterruptionHandler.transition(state: .normal,
                                                               type: .began,
                                                               isRecording: true)
        XCTAssertEqual(transition,
                       RecordingInterruptionTransition(state: .interrupted, action: .stopRecording))
    }

    func testInterruptionBeganWhileIdleOnlyUpdatesState() {
        let transition = RecorderInterruptionHandler.transition(state: .normal,
                                                               type: .began,
                                                               isRecording: false)
        XCTAssertEqual(transition,
                       RecordingInterruptionTransition(state: .interrupted, action: .none))
    }

    func testInterruptionEndedRestoresSession() {
        let transition = RecorderInterruptionHandler.transition(state: .interrupted,
                                                               type: .ended,
                                                               isRecording: false)
        XCTAssertEqual(transition,
                       RecordingInterruptionTransition(state: .normal, action: .sessionRestored))
        let again = RecorderInterruptionHandler.transition(state: .normal,
                                                          type: .ended,
                                                          isRecording: false)
        XCTAssertEqual(again,
                       RecordingInterruptionTransition(state: .normal, action: .sessionRestored))
    }
}

// MARK: - Mac engine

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



private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("smersh-local-engine-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeRequiredModelFiles(storage: WhisperModelStorage, variant: String) throws {
    let fm = FileManager.default
    let directory = storage.modelDirectory(for: variant)
    let payload = Data(repeating: 1, count: Int(WhisperModelStorage.minimumModelFileBytes))
    for relative in WhisperModelStorage.requiredModelFiles {
        let url = directory.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: url)
    }
}

private func writeRequiredTokenizerFiles(storage: WhisperModelStorage, repoID: String) throws {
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

private func makeMockClient() -> MacLinkClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: configuration)
    return MacLinkClient(baseURL: URL(string: "http://192.168.1.10:8787")!,
                         token: "secret-token", session: session)
}

// MARK: - Test helpers shared in the unit-test target

final class FakeEngine: TranscriptionEngine {
    let displayName: String
    var isReady: Bool
    private(set) var transcribeCallCount = 0
    private(set) var receivedFileURL: URL?
    private(set) var receivedLanguage: String?
    private let progressValues: [Double]
    private let handler: (URL, String) async throws -> String

    init(displayName: String = "Fake Engine",
         isReady: Bool = true,
         progressValues: [Double] = [],
         handler: @escaping (URL, String) async throws -> String) {
        self.displayName = displayName
        self.isReady = isReady
        self.progressValues = progressValues
        self.handler = handler
    }

    func transcribe(fileURL: URL,
                    language: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        transcribeCallCount += 1
        receivedFileURL = fileURL
        receivedLanguage = language
        for value in progressValues {
            progress(value)
        }
        return try await handler(fileURL, language)
    }
}
