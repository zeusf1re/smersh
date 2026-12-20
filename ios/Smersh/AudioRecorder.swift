import AVFoundation
import Combine
import Foundation

enum RecorderError: Error {
    case permissionDenied
    case failedToStart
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
final class AudioRecorder: ObservableObject {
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
        let granted = await requestPermission()
        guard granted else {
            permissionDenied = true
            throw RecorderError.permissionDenied
        }
        permissionDenied = false

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
        } catch {
            throw RecorderError.session(error)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: 32000,
        ]
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                try? session.setActive(false)
                throw RecorderError.failedToStart
            }
        } catch let error as RecorderError {
            try? session.setActive(false)
            throw error
        } catch {
            try? session.setActive(false)
            throw RecorderError.session(error)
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
        if let recorder {
            recorder.stop()
        }
        if let currentURL {
            try? FileManager.default.removeItem(at: currentURL)
        }
        cleanup()
    }

    private func cleanup() {
        stopTimer()
        recorder = nil
        currentURL = nil
        isRecording = false
        elapsed = 0
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
