import Foundation

/// Result of the short Mac reachability probe performed before transcription.
enum ProbeResult: Equatable {
    case reachable(busy: Bool)
    case unreachable
}

enum EngineChoice: Equatable {
    case mac(PairedMac)
    case local
    /// Local transcription was selected but the model is not downloaded yet.
    case needsModel
}

enum TranscriptionServiceError: Error, Equatable {
    case needsModel

    func message(setting: String) -> String {
        switch self {
        case .needsModel:
            return Localizer.t("Модель распознавания не загружена.", setting)
        }
    }
}

struct TranscriptionOutput: Equatable {
    let text: String
    let engineName: String
}

/// Owns engine selection, the Mac-vs-local fallback policy, and execution of
/// the chosen engine.
struct TranscriptionService {
    typealias EngineFactory = (PairedMac) -> any TranscriptionEngine
    typealias MacProbe = (PairedMac) async -> ProbeResult

    /// Timeout for the Mac reachability probe (injectable, ~3–5 s).
    let probeTimeout: TimeInterval
    private let engineFactory: EngineFactory
    private let localEngine: any TranscriptionEngine
    private let macProbe: MacProbe

    init(probeTimeout: TimeInterval = 4.0,
         engineFactory: @escaping EngineFactory = { MacEngine(pairedMac: $0) },
         localEngine: any TranscriptionEngine = LocalWhisperEngine(),
         macProbe: MacProbe? = nil) {
        self.probeTimeout = probeTimeout
        self.engineFactory = engineFactory
        self.localEngine = localEngine
        if let macProbe {
            self.macProbe = macProbe
        } else {
            let timeout = probeTimeout
            self.macProbe = { mac in
                await Self.probeMac(mac, timeout: timeout)
            }
        }
    }

    /// Deterministic fallback table (plan decision 3):
    /// - unpaired → local (probe result ignored)
    /// - paired + reachable + idle → Mac
    /// - paired + reachable + busy → Mac unless the local model is ready (then local)
    /// - paired + unreachable/timeout/401 → local
    /// - local selected but not ready → needsModel
    static func selectEngine(pairedMac: PairedMac?,
                             probeResult: ProbeResult,
                             localReady: Bool) -> EngineChoice {
        guard let pairedMac else {
            return localReady ? .local : .needsModel
        }
        switch probeResult {
        case .reachable(let busy):
            if busy && localReady {
                return .local
            }
            return .mac(pairedMac)
        case .unreachable:
            return localReady ? .local : .needsModel
        }
    }

    /// Runs the bounded status probe and maps any error (timeout, 401, bad
    /// response, connection refused) to `.unreachable`.
    static func probeMac(_ mac: PairedMac,
                         timeout: TimeInterval,
                         session: URLSession = MacLinkClient.defaultSession) async -> ProbeResult {
        let client = MacLinkClient(baseURL: mac.baseURL, token: mac.token, session: session)
        do {
            let status = try await client.probe(timeout: timeout)
            return .reachable(busy: status.busy)
        } catch {
            return .unreachable
        }
    }

    /// Recoverable Mac transcription failures that should retry on-device
    /// when the local model is ready. Auth failures (401) are never retried.
    static func isRecoverableMacFailure(_ error: Error) -> Bool {
        guard let macError = error as? MacLinkError else { return false }
        switch macError {
        case .emptyResponse, .transcriptionFailed, .connection:
            return true
        case .server(let status, _):
            return (500..<600).contains(status)
        case .unauthorized, .invalidURL, .invalidResponse:
            return false
        }
    }

    func transcribe(fileURL: URL,
                    language: String,
                    pairedMac: PairedMac?,
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> TranscriptionOutput {
        try Task.checkCancellation()
        let probeResult: ProbeResult
        if let pairedMac {
            probeResult = await macProbe(pairedMac)
        } else {
            probeResult = .unreachable
        }
        try Task.checkCancellation()

        let localReady = localEngine.isReady
        let choice = Self.selectEngine(pairedMac: pairedMac,
                                       probeResult: probeResult,
                                       localReady: localReady)
        switch choice {
        case .mac(let mac):
            let engine = engineFactory(mac)
            do {
                let text = try await engine.transcribe(fileURL: fileURL,
                                                       language: language,
                                                       progress: progress)
                return TranscriptionOutput(text: text, engineName: engine.displayName)
            } catch {
                try Task.checkCancellation()
                guard Self.isRecoverableMacFailure(error), localEngine.isReady else {
                    throw error
                }
                let text = try await localEngine.transcribe(fileURL: fileURL,
                                                            language: language,
                                                            progress: progress)
                return TranscriptionOutput(text: text, engineName: localEngine.displayName)
            }
        case .local:
            let text = try await localEngine.transcribe(fileURL: fileURL,
                                                        language: language,
                                                        progress: progress)
            return TranscriptionOutput(text: text, engineName: localEngine.displayName)
        case .needsModel:
            throw TranscriptionServiceError.needsModel
        }
    }
}
