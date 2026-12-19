import AVFoundation
import Combine
import Foundation

enum RecorderError: Error {
    case permissionDenied
    case failedToStart
    case session(Error)
}

@MainActor
final class AudioRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    @Published private(set) var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var currentURL: URL?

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
