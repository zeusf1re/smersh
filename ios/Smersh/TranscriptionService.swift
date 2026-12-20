import Foundation

enum EngineChoice: Equatable {
    case mac(PairedMac)
    case local
    case noEngine
}

enum TranscriptionServiceError: Error, Equatable {
    case notPaired

    func message(setting: String) -> String {
        switch self {
        case .notPaired:
            return Localizer.t("Сначала подключите Mac.", setting)
        }
    }
}

/// Owns engine selection and the future Mac-vs-local fallback policy.
struct TranscriptionService {
    typealias EngineFactory = (PairedMac) -> any TranscriptionEngine

    /// Timeout for the Mac reachability probe. M1 does not probe yet; injectable for M2.
    let probeTimeout: TimeInterval
    private let engineFactory: EngineFactory

    init(probeTimeout: TimeInterval = 4.0,
         engineFactory: @escaping EngineFactory = { MacEngine(pairedMac: $0) }) {
        self.probeTimeout = probeTimeout
        self.engineFactory = engineFactory
    }

    /// Pure engine selection table. M1 ships only the Mac engine, so `localReady`
    /// is always false in production and selection is paired Mac or no engine.
    static func selectEngine(pairedMac: PairedMac?, localReady: Bool) -> EngineChoice {
        if let pairedMac {
            return .mac(pairedMac)
        }
        if localReady {
            return .local
        }
        return .noEngine
    }

    func transcribe(fileURL: URL, language: String, pairedMac: PairedMac?) async throws -> String {
        let choice = Self.selectEngine(pairedMac: pairedMac, localReady: false)
        guard case .mac(let mac) = choice else {
            // No local engine exists in M1; an unpaired Mac means there is no backend.
            throw TranscriptionServiceError.notPaired
        }
        let engine = engineFactory(mac)
        return try await engine.transcribe(fileURL: fileURL, language: language)
    }
}
