import Darwin
import Foundation

/// Snapshot of the post-processing settings needed by a rewrite request.
struct TextRewriteConfig: Equatable {
    var enabled = false
    var provider = "rules"
    var model = "light"
    var lang = "ru"
    var ollamaModel = ""
    var timeoutSeconds = 15
}

enum TextRewriteError: Error, Equatable {
    case disabled
    case helperMissing
    case tempFailed
    case launchFailed
    case cancelled
    case timeout
    case helperFailed(Int32)
    case readFailed
    case emptyOutput
}

/// Maps the documented `smersh-llm` helper exit codes to localized messages.
enum TextRewriteHelperExit: Equatable {
    case invalidArguments
    case inputUnreadable
    case postprocessingFailed
    case outputWriteFailed
    case other(Int32)

    init(code: Int32) {
        switch code {
        case 2: self = .invalidArguments
        case 3: self = .inputUnreadable
        case 4: self = .postprocessingFailed
        case 5: self = .outputWriteFailed
        default: self = .other(code)
        }
    }
}

/// Thread-safe cancellation flag shared between the UI and a background run.
final class TextRewriteCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// Runs the local `smersh-llm` helper on selected text for the palette
/// "Rewrite selection" action. Foundation-only so it can be tested without
/// AppKit. Call synchronously from a background queue.
enum TextRewrite {
    static let graceSeconds = 1

    private final class ActiveRun: @unchecked Sendable {
        var cancelled = false
        var tempDir: URL?
        var launchedPid: pid_t = 0
        var groupLeader = false
        let done = DispatchSemaphore(value: 0)
    }

    private static let activeLock = NSLock()
    private static var activeRuns: [ActiveRun] = []

    static func run(input: String,
                    config: TextRewriteConfig,
                    helperPath: URL? = nil,
                    environment: [String: String] = .init(),
                    cancellation: TextRewriteCancellationToken? = nil) throws -> String {
        let run = ActiveRun()
        register(run)
        let fileManager = FileManager.default
        var createdTempDir: URL?
        defer {
            if let dir = createdTempDir {
                try? fileManager.removeItem(at: dir)
            }
            unregister(run)
            run.done.signal()
        }

        guard config.enabled else {
            throw TextRewriteError.disabled
        }
        if cancellation?.isCancelled == true || isCancelled(run) {
            throw TextRewriteError.cancelled
        }

        let env = effectiveEnvironment(environment)
        let base = tempBase(environment: env)
        sweepStaleTempDirs(in: base, fileManager: fileManager)
        if cancellation?.isCancelled == true || isCancelled(run) {
            throw TextRewriteError.cancelled
        }
        guard let helper = resolveHelper(helperPath: helperPath, environment: env) else {
            throw TextRewriteError.helperMissing
        }

        let tempDir = base.appendingPathComponent("smersh-rewrite-\(UUID().uuidString)",
                                                  isDirectory: true)
        do {
            try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try? fileManager.setAttributes([.posixPermissions: 0o700],
                                            ofItemAtPath: tempDir.path)
        } catch {
            throw TextRewriteError.tempFailed
        }
        createdTempDir = tempDir
        setTempDir(run, tempDir)
        if cancellation?.isCancelled == true || isCancelled(run) {
            throw TextRewriteError.cancelled
        }

        let inputURL = tempDir.appendingPathComponent("input.txt")
        let outputURL = tempDir.appendingPathComponent("output.txt")
        let inputData = Data(input.utf8)
        guard fileManager.createFile(atPath: inputURL.path, contents: inputData,
                                     attributes: [.posixPermissions: 0o600]),
              fileManager.createFile(atPath: outputURL.path, contents: Data(),
                                     attributes: [.posixPermissions: 0o600]) else {
            throw TextRewriteError.tempFailed
        }
        if cancellation?.isCancelled == true || isCancelled(run) {
            throw TextRewriteError.cancelled
        }

        let timeoutSeconds = max(1, min(config.timeoutSeconds, 120))
        let process = Process()
        process.executableURL = helper
        process.arguments = [
            "--provider", config.provider,
            "--model", config.model,
            "--lang", config.lang,
            "--ollama-model", config.ollamaModel,
            "--timeout", String(timeoutSeconds),
            "--input", inputURL.path,
            "--output", outputURL.path,
        ]
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw TextRewriteError.launchFailed
        }
        let pid = process.processIdentifier
        let groupLeader = pid > 0 && getpgid(pid) == pid
        recordLaunch(run, pid: pid, groupLeader: groupLeader)
        if cancellation?.isCancelled == true || isCancelled(run) {
            terminate(process, groupLeader: groupLeader)
            throw TextRewriteError.cancelled
        }

        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds + graceSeconds))
        while process.isRunning {
            if cancellation?.isCancelled == true || isCancelled(run) {
                terminate(process, groupLeader: groupLeader)
                throw TextRewriteError.cancelled
            }
            if Date() >= deadline {
                terminate(process, groupLeader: groupLeader)
                throw TextRewriteError.timeout
            }
            usleep(20_000)
        }
        process.waitUntilExit()
        // Always clean up the helper's process group after the leader exits
        // too: a grandchild that ignored SIGTERM can otherwise outlive it.
        if groupLeader {
            _ = kill(-pid, SIGKILL)
        }

        if cancellation?.isCancelled == true || isCancelled(run) {
            throw TextRewriteError.cancelled
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw TextRewriteError.helperFailed(process.terminationStatus)
        }

        guard fileManager.fileExists(atPath: outputURL.path) else {
            throw TextRewriteError.emptyOutput
        }
        let data: Data
        do {
            data = try Data(contentsOf: outputURL)
        } catch {
            throw TextRewriteError.readFailed
        }
        guard let raw = String(data: data, encoding: .utf8) else {
            throw TextRewriteError.readFailed
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TextRewriteError.emptyOutput
        }
        return trimmed
    }

    /// Synchronously cancels every active rewrite run: signals each helper's
    /// process group, waits for it to exit, and removes its temp directory.
    static func cancelActiveRuns() {
        let runs: [ActiveRun] = {
            activeLock.lock()
            defer { activeLock.unlock() }
            for run in activeRuns {
                run.cancelled = true
            }
            return activeRuns
        }()
        for run in runs {
            if run.done.wait(timeout: .now() + 2.0) == .timedOut {
                activeLock.lock()
                let pid = run.launchedPid
                let groupLeader = run.groupLeader
                activeLock.unlock()
                if pid > 0 {
                    signalProcess(pid: pid, groupLeader: groupLeader, signal: SIGKILL)
                }
                if let dir = currentTempDir(run) {
                    try? FileManager.default.removeItem(at: dir)
                }
                _ = run.done.wait(timeout: .now() + 1.0)
            }
            if let dir = currentTempDir(run) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private static func register(_ run: ActiveRun) {
        activeLock.lock()
        activeRuns.append(run)
        activeLock.unlock()
    }

    private static func unregister(_ run: ActiveRun) {
        activeLock.lock()
        activeRuns.removeAll { $0 === run }
        activeLock.unlock()
    }

    private static func isCancelled(_ run: ActiveRun) -> Bool {
        activeLock.lock()
        defer { activeLock.unlock() }
        return run.cancelled
    }

    private static func setTempDir(_ run: ActiveRun, _ dir: URL) {
        activeLock.lock()
        run.tempDir = dir
        activeLock.unlock()
    }

    private static func currentTempDir(_ run: ActiveRun) -> URL? {
        activeLock.lock()
        defer { activeLock.unlock() }
        return run.tempDir
    }

    private static func recordLaunch(_ run: ActiveRun, pid: pid_t, groupLeader: Bool) {
        activeLock.lock()
        run.launchedPid = pid
        run.groupLeader = groupLeader
        activeLock.unlock()
    }

    /// Best-effort sweep of stale `smersh-rewrite-*` temp directories under
    /// TMPDIR. Skips active rewrite runs and entries not owned by the current
    /// user. Safe to call at app start and before each rewrite.
    static func sweepStaleTempDirs(environment: [String: String] = [:]) {
        let env = effectiveEnvironment(environment)
        sweepStaleTempDirs(in: tempBase(environment: env),
                           fileManager: FileManager.default)
    }

    private static func sweepStaleTempDirs(in base: URL, fileManager: FileManager) {
        let activePaths: Set<String> = {
            activeLock.lock()
            defer { activeLock.unlock() }
            return Set(activeRuns.compactMap { $0.tempDir?.standardizedFileURL.path })
        }()
        let uid = getuid()
        guard let entries = try? fileManager.contentsOfDirectory(
            at: base, includingPropertiesForKeys: nil, options: []
        ) else { return }
        for entry in entries {
            guard entry.lastPathComponent.hasPrefix("smersh-rewrite-") else { continue }
            if activePaths.contains(entry.standardizedFileURL.path) { continue }
            var info = stat()
            guard lstat(entry.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == uid else { continue }
            try? fileManager.removeItem(at: entry)
        }
    }

    private static func effectiveEnvironment(_ overrides: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for (key, value) in overrides {
            env[key] = value
        }
        return env
    }

    private static func resolveHelper(helperPath: URL?,
                                      environment: [String: String]) -> URL? {
        let fileManager = FileManager.default
        if let helperPath {
            return fileManager.isExecutableFile(atPath: helperPath.path) ? helperPath : nil
        }
        if let envPath = environment["SMERSH_POST_HELPER"], !envPath.isEmpty {
            return fileManager.isExecutableFile(atPath: envPath)
                ? URL(fileURLWithPath: envPath) : nil
        }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/smersh-llm")
        return fileManager.isExecutableFile(atPath: bundled.path) ? bundled : nil
    }

    private static func tempBase(environment: [String: String]) -> URL {
        if let tmp = environment["TMPDIR"], !tmp.isEmpty {
            return URL(fileURLWithPath: tmp, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    private static func signalProcess(pid: pid_t, groupLeader: Bool, signal: Int32) {
        guard pid > 0 else { return }
        if groupLeader {
            _ = kill(-pid, signal)
        } else {
            _ = kill(pid, signal)
        }
    }

    private static func terminate(_ process: Process, groupLeader: Bool) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        // Foundation launches the helper as its own process-group leader on
        // macOS; signal the whole group so llama-completion/curl children do
        // not outlive a cancelled or timed-out rewrite.
        signalProcess(pid: pid, groupLeader: groupLeader, signal: SIGTERM)
        let graceDeadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < graceDeadline {
            usleep(10_000)
        }
        if process.isRunning {
            signalProcess(pid: pid, groupLeader: groupLeader, signal: SIGKILL)
        }
        process.waitUntilExit()
        if groupLeader {
            // Even when the leader is already gone, a descendant that ignored
            // SIGTERM may still be alive in the helper's process group.
            _ = kill(-pid, SIGKILL)
        }
    }
}
