import BackgroundTasks
import Foundation
import UIKit

/// Background-task identifiers shared by the app and unit tests.
enum BackgroundTaskConfiguration {
    /// Wildcard identifier for the iOS 26+ `BGContinuedProcessingTask`.
    ///
    /// The SDK requires wildcard notation ending in `.*` prefixed with the
    /// bundle ID (see `BGContinuedProcessingTaskRequest`). The system appends
    /// a generated instance id, for example
    /// `com.smersh.ios.transcription.HD830D`. The wildcard itself must be in
    /// `BGTaskSchedulerPermittedIdentifiers` and is used both to register the
    /// launch handler and to create the `BGContinuedProcessingTaskRequest`.
    static let continuedProcessingIdentifier = "com.smersh.ios.transcription.*"
    /// Wildcard entry written to `BGTaskSchedulerPermittedIdentifiers`.
    static let continuedProcessingPermittedIdentifier = continuedProcessingIdentifier
    /// Name of the UIKit short-lived background task.
    static let applicationTaskName = "SmershTranscription"
    /// Title shown in the iOS 26+ background task Live Activity.
    static let continuedProcessingTitle = "Smersh"
}

/// Registers the `BGContinuedProcessingTask` launch handler. Call once during
/// app launch (see `SmershIOSApp.init`).
///
/// `BGContinuedProcessingTask` registrations are technically exempt from the
/// "register before launch finishes" rule, but registering once at launch
/// avoids duplicate registration (which the system treats as fatal) and
/// matches the app's single-transcription-at-a-time model.
///
/// `register(forTaskWithIdentifier:...)` returns `false` when the identifier
/// is not listed in `BGTaskSchedulerPermittedIdentifiers`. Continued
/// processing lists the wildcard, so the handler is registered with the same
/// wildcard. The launch handler then receives a task whose identifier is a
/// system-generated concrete instance under the wildcard, so it attaches to
/// the single in-flight job rather than matching by identifier.
enum BackgroundTasksSetup {
    private static var didRegister = false

    static func registerLaunchHandlers() {
        guard !didRegister else { return }
        didRegister = true
        guard #available(iOS 26.0, *) else { return }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundTaskConfiguration.continuedProcessingIdentifier,
            using: nil
        ) { task in
            guard let continued = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            guard let job = ContinuedProcessingRegistry.shared.currentJobForAttachment() else {
                // No in-flight transcription to attach (for example the
                // handler fired after completion/expiry or after relaunch).
                // Complete the system task so it is not left pending.
                continued.setTaskCompleted(success: false)
                return
            }
            job.attach(continued)
        }
        if !registered {
            Self.logRegistrationFailure()
        }
    }

    private static func logRegistrationFailure() {
#if DEBUG
        print("Smersh: failed to register \(BackgroundTaskConfiguration.continuedProcessingIdentifier); check BGTaskSchedulerPermittedIdentifiers")
#endif
    }
}

/// Holds the single in-flight continued-processing job.
///
/// At most one transcription runs at a time. The system invokes the launch
/// handler with a concrete system-generated identifier under the wildcard, so
/// the handler attaches to the current job instead of looking one up by
/// identifier. The launch handler runs on a background queue while the app
/// submits from the main actor, so access is lock-protected.
final class ContinuedProcessingRegistry: @unchecked Sendable {
    static let shared = ContinuedProcessingRegistry()

    private let lock = NSLock()
    private var currentJob: ContinuedProcessingJob?

    private init() {}

    /// Stores `job` as the single in-flight job and returns the job it
    /// replaced, if any.
    @discardableResult
    func store(_ job: ContinuedProcessingJob) -> ContinuedProcessingJob? {
        lock.lock()
        let previous = currentJob
        currentJob = job
        lock.unlock()
        return previous
    }

    /// Returns the current in-flight job for the launch handler to attach.
    func currentJobForAttachment() -> ContinuedProcessingJob? {
        lock.lock()
        defer { lock.unlock() }
        return currentJob
    }

    /// Clears the stored job only if it is still `job`.
    func clear(_ job: ContinuedProcessingJob) {
        lock.lock()
        if currentJob === job {
            currentJob = nil
        }
        lock.unlock()
    }
}

/// One in-flight iOS 26+ continued-processing task. The system may invoke the
/// launch handler after the request is submitted (or even after the job has
/// already finished), so attachment and completion are synchronized.
final class ContinuedProcessingJob: @unchecked Sendable {
    /// Minimum progress delta between Live Activity updates. Pushing every
    /// ~1% tick can exhaust the iOS 26+ Live Activity update budget; the
    /// in-app progress indicator keeps its finer granularity.
    static let minimumLiveActivityProgressDelta: Double = 0.05

    let title: String
    private let subtitleBase: String
    private let progressFormat: String

    private let lock = NSLock()
    private var task: AnyObject?
    private var isFinished = false
    private var completionSuccess = false
    private var latestProgress: Double = 0
    private var lastReportedProgress: Double = 0

    init(title: String, subtitle: String, progressFormat: String) {
        self.title = title
        self.subtitleBase = subtitle
        self.progressFormat = progressFormat
    }

    /// Whether a Live Activity progress update should be pushed for `progress`
    /// given the last reported value. Jumps of at least 5% (and completion)
    /// update the Live Activity; smaller deltas are coalesced.
    static func shouldUpdateLiveActivity(progress: Double, lastReported: Double) -> Bool {
        progress >= 1 || progress - lastReported >= minimumLiveActivityProgressDelta
    }

    @available(iOS 26.0, *)
    func attach(_ task: BGContinuedProcessingTask) {
        lock.lock()
        if isFinished {
            let success = completionSuccess
            lock.unlock()
            task.setTaskCompleted(success: success)
            return
        }
        self.task = task
        task.expirationHandler = { [weak self] in
            self?.expire()
        }
        let progress = latestProgress
        lastReportedProgress = progress
        let subtitle = Self.subtitle(base: subtitleBase,
                                     format: progressFormat,
                                     progress: progress)
        lock.unlock()

        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = Int64((progress * 100).rounded())
        task.updateTitle(title, subtitle: subtitle)
    }

    @available(iOS 26.0, *)
    func update(progress: Double) {
        guard progress.isFinite else { return }
        let clamped = min(1, max(0, progress))
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        latestProgress = max(latestProgress, clamped)
        let current = latestProgress
        guard Self.shouldUpdateLiveActivity(progress: current,
                                            lastReported: lastReportedProgress) else {
            lock.unlock()
            return
        }
        lastReportedProgress = current
        let task = self.task as? BGContinuedProcessingTask
        let subtitle = Self.subtitle(base: subtitleBase,
                                     format: progressFormat,
                                     progress: current)
        lock.unlock()

        guard let task else { return }
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = Int64((current * 100).rounded())
        task.updateTitle(title, subtitle: subtitle)
    }

    @available(iOS 26.0, *)
    func finish(success: Bool) {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        completionSuccess = success
        let attached = task as? BGContinuedProcessingTask
        task = nil
        lock.unlock()

        // Always drop the registry reference on completion so no job leaks; a
        // launch handler that fires later completes its task as failed.
        ContinuedProcessingRegistry.shared.clear(self)
        attached?.setTaskCompleted(success: success)
    }

    @available(iOS 26.0, *)
    private func expire() {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        completionSuccess = false
        let attached = task as? BGContinuedProcessingTask
        task = nil
        lock.unlock()

        ContinuedProcessingRegistry.shared.clear(self)
        attached?.setTaskCompleted(success: false)
        // Expiration (system time limit or the person cancelling the Live
        // Activity) only ends background execution. The recording and its
        // pending file in temporary storage stay intact so the app can retry
        // or finish while it remains alive.
    }

    private static func subtitle(base: String,
                                 format: String,
                                 progress: Double) -> String {
        guard progress > 0 else { return base }
        let percent = Int((min(1, max(0, progress)) * 100).rounded())
        return String(format: format, percent)
    }
}

/// Keeps a transcription alive while the app is backgrounded.
///
/// - iOS 26+ (the target iPhone runs iOS 27.2.1): `beginBackgroundTask` gives a
///   short ~30 s grace period and a `BGContinuedProcessingTask` keeps the work
///   running after the recording stops and the screen locks.
/// - iOS 17–25 limitation: only `beginBackgroundTask` is available, so a long
///   locked-screen transcription may be suspended after roughly 30 seconds.
///   Recordings are stored in `FileManager.default.temporaryDirectory` (which
///   iOS may purge) and `pendingRecordingURL` is held only in memory, so the
///   in-memory retry works only while the app stays alive; it is not
///   guaranteed to survive app termination.
@MainActor
final class BackgroundExecutionManager {
    private var applicationTaskID: UIBackgroundTaskIdentifier = .invalid
    private var continuedJob: ContinuedProcessingJob?

    /// Starts background protection for one transcription.
    func begin(title: String, subtitle: String, progressFormat: String) {
        endApplicationTask()
        applicationTaskID = UIApplication.shared.beginBackgroundTask(
            withName: BackgroundTaskConfiguration.applicationTaskName
        ) { [weak self] in
            self?.handleApplicationTaskExpiration()
        }

        if #available(iOS 26.0, *) {
            // There is at most one in-flight transcription; finish any
            // previous job before replacing it.
            continuedJob?.finish(success: false)
            continuedJob = nil

            let job = ContinuedProcessingJob(
                title: title,
                subtitle: subtitle,
                progressFormat: progressFormat
            )
            continuedJob = job
            if let replaced = ContinuedProcessingRegistry.shared.store(job) {
                replaced.finish(success: false)
            }

            // The request identifier must be the wildcard from
            // `BGTaskSchedulerPermittedIdentifiers`; the system launches the
            // handler with a generated concrete instance id under it.
            let request = BGContinuedProcessingTaskRequest(
                identifier: BackgroundTaskConfiguration.continuedProcessingIdentifier,
                title: title,
                subtitle: subtitle
            )
            // Explicit `.queue`: the ObjC enum has Fail = 0 even though the
            // property documents Queue as its default.
            request.strategy = .queue
            // Background GPU requires an entitlement we do not have; plain
            // CPU background work is permitted.
            request.requiredResources = []
            do {
                // `submit(_:)` is the only entry point available on iOS 26
                // (the iOS 27 replacement is unavailable there); deprecated
                // in iOS 27 but still functional.
                try BGTaskScheduler.shared.submit(request)
            } catch {
                // Best-effort: simulator, disabled Background App Refresh, or
                // system refusal. The UIKit background task above still runs
                // and transcription itself is not failed.
                Self.logSubmissionFailure(error)
                job.finish(success: false)
                continuedJob = nil
            }
        }
    }

    /// Forwards monotonic 0...1 progress to the continued-processing task.
    func update(progress: Double) {
        guard #available(iOS 26.0, *) else { return }
        continuedJob?.update(progress: progress)
    }

    /// Ends background protection once the transcription reaches a terminal
    /// state.
    func end(success: Bool) {
        if #available(iOS 26.0, *), let job = continuedJob {
            job.finish(success: success)
            continuedJob = nil
        }
        endApplicationTask()
    }

    /// UIKit requires the expiration handler to end the background task;
    /// failing to do so terminates the app.
    private func handleApplicationTaskExpiration() {
        endApplicationTask()
    }

    private func endApplicationTask() {
        guard applicationTaskID != .invalid else { return }
        let id = applicationTaskID
        applicationTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private static func logSubmissionFailure(_ error: Error) {
#if DEBUG
        print("Smersh: continued processing task not submitted: \(error.localizedDescription)")
#endif
    }
}
