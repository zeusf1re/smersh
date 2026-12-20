import Foundation

/// Speech-to-text backend (Mac Wi-Fi link today, on-device engine later).
protocol TranscriptionEngine {
    /// Human-readable backend name, e.g. the paired Mac name.
    var displayName: String { get }
    /// Readiness without performing network requests or loading models.
    var isReady: Bool { get }
    func transcribe(fileURL: URL, language: String) async throws -> String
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

    func transcribe(fileURL: URL, language: String) async throws -> String {
        try await client.transcribe(fileURL: fileURL,
                                    language: language,
                                    filename: "recording.m4a")
    }
}
