#if DEBUG
import Foundation

/// Deterministic offline engine used by UI tests when the app is launched
/// with `-uiTestUseFakeLocalEngine`. It never loads WhisperKit, never touches
/// the network, and returns a fixed transcript immediately.
struct FakeLocalEngine: TranscriptionEngine {
    static let defaultTranscript = "Smersh test transcript"

    let displayName = "iPhone"
    let transcript: String

    var isReady: Bool { true }

    init(transcript: String = FakeLocalEngine.defaultTranscript) {
        self.transcript = transcript
    }

    func transcribe(fileURL: URL, language: String) async throws -> String {
        try Task.checkCancellation()
        return transcript
    }
}
#endif
