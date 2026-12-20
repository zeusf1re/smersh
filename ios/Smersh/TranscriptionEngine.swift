import Foundation

/// Speech-to-text backend (Mac Wi-Fi link today, on-device engine later).
protocol TranscriptionEngine {
    /// Human-readable backend name, e.g. the paired Mac name.
    var displayName: String { get }
    /// Readiness without performing network requests or loading models.
    var isReady: Bool { get }
    /// Transcribes the audio file. `progress` receives 0...1 fractions and may
    /// be called from any thread; callers marshal updates to the main actor.
    func transcribe(fileURL: URL,
                    language: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String
}

extension TranscriptionEngine {
    /// Convenience for callers that do not display progress.
    func transcribe(fileURL: URL, language: String) async throws -> String {
        try await transcribe(fileURL: fileURL, language: language, progress: { _ in })
    }
}

/// Mac backend backed by the existing Wi-Fi link HTTP API.
struct MacEngine: TranscriptionEngine {
    let client: MacLinkClient
    let displayName: String

    var isReady: Bool { !client.token.isEmpty }

    init(client: MacLinkClient, displayName: String = "Mac") {
        self.client = client
        self.displayName = displayName
    }

    init(pairedMac: PairedMac, session: URLSession = MacLinkClient.defaultSession) {
        self.init(client: MacLinkClient(baseURL: pairedMac.baseURL,
                                        token: pairedMac.token,
                                        session: session),
                  displayName: pairedMac.name)
    }

    /// The Mac Wi-Fi link API exposes a single async upload response without
    /// server-side progress, so this engine reports no fine-grained progress
    /// (the UI stays indeterminate for the Mac path).
    func transcribe(fileURL: URL,
                    language: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try await client.transcribe(fileURL: fileURL,
                                    language: language,
                                    filename: "recording.m4a")
    }
}
