#if DEBUG
import Foundation

/// Deterministic offline engine used by UI tests when the app is launched
/// with `-uiTestUseFakeLocalEngine`. It never loads WhisperKit, never touches
/// the network, and returns a fixed transcript immediately.
///
/// `-uiTestSlowFakeEngine` (together with the fake-engine flag) adds a short
/// delay and emits progress so UI tests can observe `.processing` and tap the
/// Cancel button.
struct FakeLocalEngine: TranscriptionEngine {
    static let defaultTranscript = "Smersh test transcript"

    let displayName = "iPhone"
    let transcript: String
    let delayNanoseconds: UInt64

    var isReady: Bool { true }

    init(transcript: String = FakeLocalEngine.defaultTranscript,
         delayNanoseconds: UInt64 = 0) {
        self.transcript = transcript
        self.delayNanoseconds = delayNanoseconds
    }

    func transcribe(fileURL: URL,
                    language: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try Task.checkCancellation()
        if delayNanoseconds > 0 {
            progress(0.5)
            try await Task.sleep(nanoseconds: delayNanoseconds)
            try Task.checkCancellation()
            progress(1.0)
        }
        return transcript
    }
}
#endif
