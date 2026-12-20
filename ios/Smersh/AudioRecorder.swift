import AVFoundation
import Combine
import Foundation

enum RecorderError: Error {
    case permissionDenied
    case failedToStart
    case cancelled
    case session(Error)
}

enum RecorderInterruptionState: Equatable {
    case normal
    case interrupted
}

enum RecordingInterruptionAction: Equatable {
    case none
    case stopRecording
    case sessionRestored
}

struct RecordingInterruptionTransition: Equatable {
    let state: RecorderInterruptionState
    let action: RecordingInterruptionAction
}

/// Serializes `AVAudioSession` work and recorder startup off the main thread.
///
/// `AVAudioSession.setCategory`/`setActive` and `AVAudioRecorder` initialization
/// (which activates the session itself) warn ("can lead to UI unresponsiveness")
/// when called on the main thread. All of that work runs on one serial queue, so
/// a deactivation queued by `cleanup()` always completes before the next
/// `startRecorder(url:)`, without blocking the UI.
private enum AudioSessionQueue {
    private static let queue = DispatchQueue(label: "com.smersh.ios.audio-session",
                                             qos: .userInitiated)

    static func startRecorder(url: URL) async throws -> AVAudioRecorder {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AVAudioRecorder, Error>) in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.record, mode: .measurement, options: [])
                    try session.setActive(true)
                } catch {
                    continuation.resume(throwing: RecorderError.session(error))
                    return
                }

                let settings: [String: Any] = [
                    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                    AVSampleRateKey: 16000.0,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                    AVEncoderBitRateKey: 32000,
                ]
                do {
                    let recorder = try AVAudioRecorder(url: url, settings: settings)
                    recorder.isMeteringEnabled = true
                    guard recorder.prepareToRecord(), recorder.record() else {
                        deactivateOnQueue(session)
                        continuation.resume(throwing: RecorderError.failedToStart)
                        return
                    }
                    continuation.resume(returning: recorder)
                } catch {
                    deactivateOnQueue(session)
                    continuation.resume(throwing: RecorderError.session(error))
                }
            }
        }
    }

    static func deactivate() {
        queue.async {
            deactivateOnQueue(AVAudioSession.sharedInstance())
        }
    }

    private static func deactivateOnQueue(_ session: AVAudioSession) {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Pure state machine for `AVAudioSession.interruptionNotification`, split out
/// so transitions are unit-testable without a real audio session.
enum RecorderInterruptionHandler {
    static func transition(state: RecorderInterruptionState,
                           type: AVAudioSession.InterruptionType,
                           isRecording: Bool) -> RecordingInterruptionTransition {
        switch type {
        case .began:
            return RecordingInterruptionTransition(state: .interrupted,
                                                   action: isRecording ? .stopRecording : .none)
        case .ended:
            return RecordingInterruptionTransition(state: .normal,
                                                   action: .sessionRestored)
        @unknown default:
            return RecordingInterruptionTransition(state: state, action: .none)
        }
    }
}

@MainActor
class AudioRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    @Published private(set) var permissionDenied = false
    @Published private(set) var interruptionState: RecorderInterruptionState = .normal

    /// Invoked on the main actor when an audio interruption stops an active
    /// recording. The URL is the partial recording if one was produced.
    var onInterrupted: ((URL?) -> Void)?

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var currentURL: URL?
    private var interruptionObserver: NSObjectProtocol?
    /// Monotonic token used to detect cancellation during the async startup
    /// window (permission prompt and audio-session setup on `AudioSessionQueue`).
    private var startGeneration = 0
    /// Non-nil while `start()` is in flight, so `cancel()` can invalidate the
    /// start without queueing a deactivation that would run before the
    /// in-flight start block finishes.
    private var activeStartGeneration: Int?

    init() {
        // Observe with `object: nil`: the system may post the interruption
        // notification with a nil or different sender, and filtering by
        // `AVAudioSession.sharedInstance()` can silently skip the event.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                self?.handleInterruption(notification)
            }
        }
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start() async throws -> URL {
        startGeneration &+= 1
        let generation = startGeneration
        activeStartGeneration = generation
        defer {
            if activeStartGeneration == generation {
                activeStartGeneration = nil
            }
        }

        let granted = await requestPermission()
        guard generation == startGeneration else {
            throw RecorderError.cancelled
        }
        guard granted else {
            permissionDenied = true
            throw RecorderError.permissionDenied
        }
        permissionDenied = false

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-\(UUID().uuidString).m4a")
        // Configuration, activation and recorder startup all happen on
        // `AudioSessionQueue` off the main thread (see its documentation).
        let recorder = try await AudioSessionQueue.startRecorder(url: url)
        guard generation == startGeneration else {
            // Cancelled during the startup window: stop the recorder right away
            // and deactivate the session on the serial queue (after the start
            // block), so no recording is left active.
            recorder.stop()
            try? FileManager.default.removeItem(at: url)
            AudioSessionQueue.deactivate()
            throw RecorderError.cancelled
        }

        self.recorder = recorder
        currentURL = url
        elapsed = 0
        level = 0
        isRecording = true
        interruptionState = .normal
        startTimer()
        return url
    }

    func stop() -> URL? {
        guard let recorder = recorder else {
            return nil
        }
        recorder.stop()
        let url = currentURL
        cleanup()
        return url
    }

    func cancel() {
        startGeneration &+= 1
        if let recorder {
            recorder.stop()
        }
        if let currentURL {
            try? FileManager.default.removeItem(at: currentURL)
        }
        // When a start is in flight, its post-await check stops the recorder and
        // deactivates the session; deactivating here could run before that start
        // block and leave the session inactive mid-start.
        cleanup(deactivateSession: activeStartGeneration == nil)
    }

    private func cleanup(deactivateSession: Bool = true) {
        stopTimer()
        recorder = nil
        currentURL = nil
        isRecording = false
        elapsed = 0
        level = 0
        if deactivateSession {
            AudioSessionQueue.deactivate()
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        let transition = RecorderInterruptionHandler.transition(state: interruptionState,
                                                              type: type,
                                                              isRecording: isRecording)
        interruptionState = transition.state
        switch transition.action {
        case .stopRecording:
            // Stop and deactivate the session; the partial file is handed to
            // AppModel so the UI never stays stuck in `.recording`.
            let url = stop()
            onInterrupted?(url)
        case .sessionRestored:
            // Session is usable again; the next start() re-activates it.
            break
        case .none:
            break
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let recorder, isRecording else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        let power = recorder.averagePower(forChannel: 0)
        let normalized = max(0, min(1, (power + 55) / 55))
        level = normalized
    }
}
