import Darwin
import Foundation

var testFailures = 0

func check(_ condition: Bool, _ name: String) {
    if condition {
        print("  ok   \(name)")
    } else {
        print("  FAIL \(name)")
        testFailures += 1
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    if actual == expected {
        print("  ok   \(name)")
    } else {
        print("  FAIL \(name): got \(actual), expected \(expected)")
        testFailures += 1
    }
}

final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class RewriteResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<String, Error>?

    func set(_ result: Result<String, Error>) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func get() -> Result<String, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@main
struct TextRewriteTests {
    static func main() {
        do {
            try runTests()
        } catch {
            print("  FAIL unexpected error: \(error)")
            exit(1)
        }
        if testFailures == 0 {
            print("TEXT REWRITE TESTS: PASS")
            exit(0)
        } else {
            print("TEXT REWRITE TESTS: FAIL (\(testFailures))")
            exit(1)
        }
    }

    static func runTests() throws {
        let fm = FileManager.default
        let envTmp = ProcessInfo.processInfo.environment["TMPDIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let base = envTmp.appendingPathComponent("smersh-text-rewrite-tests-\(UUID().uuidString)",
                                                  isDirectory: true)
        let tmp = base.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let stub = base.appendingPathComponent("stub-helper.sh")
        try writeStub(to: stub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        func makeEnv(_ name: String, _ extra: [String: String] = [:]) throws -> (URL, [String: String]) {
            let caseDir = base.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: caseDir, withIntermediateDirectories: true)
            var env: [String: String] = [
                "TMPDIR": tmp.path,
                "SMERSH_POST_HELPER": stub.path,
                "STUB_ARGV_LOG": caseDir.appendingPathComponent("argv.log").path,
                "STUB_INPUT_COPY": caseDir.appendingPathComponent("input.copy").path,
                "STUB_MODE_LOG": caseDir.appendingPathComponent("input.mode").path,
                "STUB_OUTPUT_MODE_LOG": caseDir.appendingPathComponent("output.mode").path,
                "STUB_PIDFILE": caseDir.appendingPathComponent("stub.pid").path,
            ]
            for (key, value) in extra {
                env[key] = value
            }
            return (caseDir, env)
        }

        func checkTmpEmpty(_ name: String) {
            let entries = (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
            check(entries.isEmpty, "\(name): temp directory cleaned")
        }

        func expectError(_ expected: TextRewriteError, _ name: String,
                         _ body: () throws -> String) {
            do {
                let value = try body()
                check(false, "\(name): expected \(expected), got output [\(value)]")
            } catch let error as TextRewriteError {
                checkEqual(error, expected, name)
            } catch {
                check(false, "\(name): unexpected error \(error)")
            }
        }

        print("success via helper environment")
        do {
            let (caseDir, env) = try makeEnv("success", [
                "STUB_OUTPUT": "  Исправленный текст  \n",
            ])
            let original = "Привет,  мир! Ёжик 🚀\nВторая строка"
            let config = TextRewriteConfig(enabled: true, provider: "ollama",
                                           model: "smart", lang: "en",
                                           ollamaModel: "qwen3:latest",
                                           timeoutSeconds: 7)
            let result = try TextRewrite.run(input: original, config: config, environment: env)
            checkEqual(result, "Исправленный текст", "success returns trimmed helper output")

            let args = readLines(caseDir.appendingPathComponent("argv.log"))
            checkEqual(args.count, 14, "stub received 14 helper arguments")
            if args.count == 14 {
                checkEqual(args[0], "--provider", "arg 0 is --provider")
                checkEqual(args[1], "ollama", "arg 1 is provider")
                checkEqual(args[2], "--model", "arg 2 is --model")
                checkEqual(args[3], "smart", "arg 3 is model")
                checkEqual(args[4], "--lang", "arg 4 is --lang")
                checkEqual(args[5], "en", "arg 5 is lang")
                checkEqual(args[6], "--ollama-model", "arg 6 is --ollama-model")
                checkEqual(args[7], "qwen3:latest", "arg 7 is ollama model")
                checkEqual(args[8], "--timeout", "arg 8 is --timeout")
                checkEqual(args[9], "7", "arg 9 is timeout seconds")
                checkEqual(args[10], "--input", "arg 10 is --input")
                checkEqual(args[12], "--output", "arg 12 is --output")

                let inputURL = URL(fileURLWithPath: args[11])
                let outputURL = URL(fileURLWithPath: args[13])
                let rewriteDir = inputURL.deletingLastPathComponent()
                checkEqual(rewriteDir.deletingLastPathComponent().standardizedFileURL.path,
                           tmp.standardizedFileURL.path,
                           "rewrite temp dir is inside TMPDIR")
                check(rewriteDir.lastPathComponent.hasPrefix("smersh-rewrite-"),
                      "input lives in unique rewrite temp dir")
                checkEqual(outputURL.deletingLastPathComponent().standardizedFileURL.path,
                           rewriteDir.standardizedFileURL.path,
                           "output is in the same temp dir")
                check(args[11] != args[13], "input and output paths differ")
                check(!fm.fileExists(atPath: args[11]),
                      "input temp path is removed after run")
                check(!fm.fileExists(atPath: args[13]),
                      "output temp path is removed after run")
            }

            let inputCopy = try Data(contentsOf: caseDir.appendingPathComponent("input.copy"))
            checkEqual(inputCopy, Data(original.utf8),
                       "input written as UTF-8 with spaces and Cyrillic")

            let inputMode = try readTrimmed(caseDir.appendingPathComponent("input.mode"))
            checkEqual(inputMode, "600", "input temp file mode is 0600")
            let outputMode = try readTrimmed(caseDir.appendingPathComponent("output.mode"))
            checkEqual(outputMode, "600", "output temp file mode is 0600")
            checkTmpEmpty("success")
        }

        print("explicit helper path overrides environment")
        do {
            let (_, env) = try makeEnv("explicit", [
                "SMERSH_POST_HELPER": base.appendingPathComponent("does-not-exist").path,
                "STUB_OUTPUT": "Явный путь",
            ])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru")
            let result = try TextRewrite.run(input: "тест", config: config,
                                             helperPath: stub, environment: env)
            checkEqual(result, "Явный путь", "explicit helper path is used")
            checkTmpEmpty("explicit")
        }

        print("disabled and missing helper errors")
        do {
            let (caseDir, env) = try makeEnv("disabled", ["STUB_OUTPUT": "ignored"])
            let config = TextRewriteConfig(enabled: false)
            expectError(.disabled, "disabled config throws .disabled") {
                try TextRewrite.run(input: "текст", config: config, environment: env)
            }
            check(!fm.fileExists(atPath: caseDir.appendingPathComponent("argv.log").path),
                  "disabled config never runs the helper")
            checkTmpEmpty("disabled")

            let (_, missingEnv) = try makeEnv("missing", [
                "SMERSH_POST_HELPER": base.appendingPathComponent("missing-helper").path,
            ])
            let enabled = TextRewriteConfig(enabled: true, provider: "rules",
                                            model: "light", lang: "ru")
            expectError(.helperMissing, "missing helper throws .helperMissing") {
                try TextRewrite.run(input: "текст", config: enabled, environment: missingEnv)
            }
            checkTmpEmpty("missing")
        }

        print("helper failures")
        do {
            let (_, nonzeroEnv) = try makeEnv("nonzero", [
                "STUB_EXIT": "7",
            ])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru")
            expectError(.helperFailed(7), "nonzero exit throws .helperFailed") {
                try TextRewrite.run(input: "текст", config: config, environment: nonzeroEnv)
            }
            checkTmpEmpty("nonzero")

            let (_, emptyEnv) = try makeEnv("empty", [
                "STUB_OUTPUT": "",
            ])
            expectError(.emptyOutput, "empty output throws .emptyOutput") {
                try TextRewrite.run(input: "текст", config: config, environment: emptyEnv)
            }
            checkTmpEmpty("empty")

            let (_, whitespaceEnv) = try makeEnv("whitespace", [
                "STUB_OUTPUT": "  \n\t ",
            ])
            expectError(.emptyOutput, "whitespace-only output throws .emptyOutput") {
                try TextRewrite.run(input: "текст", config: config, environment: whitespaceEnv)
            }
            checkTmpEmpty("whitespace")
        }

        print("helper exit code mapping")
        do {
            checkEqual(TextRewriteHelperExit(code: 2), .invalidArguments,
                       "exit 2 maps to invalid arguments")
            checkEqual(TextRewriteHelperExit(code: 3), .inputUnreadable,
                       "exit 3 maps to input unreadable")
            checkEqual(TextRewriteHelperExit(code: 4), .postprocessingFailed,
                       "exit 4 maps to post-processing failed")
            checkEqual(TextRewriteHelperExit(code: 5), .outputWriteFailed,
                       "exit 5 maps to output write failed")
            checkEqual(TextRewriteHelperExit(code: 7), .other(7),
                       "other exit codes keep the numeric code")

            let (_, env) = try makeEnv("exit4", ["STUB_EXIT": "4"])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru")
            expectError(.helperFailed(4), "exit 4 throws .helperFailed(4)") {
                try TextRewrite.run(input: "текст", config: config, environment: env)
            }
            checkTmpEmpty("exit4")
        }

        print("pre-cancelled token does not run the helper")
        do {
            let (caseDir, env) = try makeEnv("precancel", ["STUB_OUTPUT": "ignored"])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru")
            let token = TextRewriteCancellationToken()
            token.cancel()
            expectError(.cancelled, "pre-cancelled run throws .cancelled") {
                try TextRewrite.run(input: "текст", config: config, environment: env,
                                    cancellation: token)
            }
            check(!fm.fileExists(atPath: caseDir.appendingPathComponent("argv.log").path),
                  "pre-cancelled run never invokes the helper")
            checkTmpEmpty("precancel")
        }

        print("stale rewrite temp dirs are swept on rewrite start")
        do {
            let stale = tmp.appendingPathComponent(
                "smersh-rewrite-stale-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stale, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let staleInput = stale.appendingPathComponent("input.txt")
            check(fm.createFile(atPath: staleInput.path, contents: Data("секрет".utf8),
                                attributes: [.posixPermissions: 0o600]),
                  "stale temp dir fixture created")
            let other = tmp.appendingPathComponent(
                "smersh-keep-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: other, withIntermediateDirectories: true)

            let (_, env) = try makeEnv("sweep", ["STUB_OUTPUT": "Ок"])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru")
            let result = try TextRewrite.run(input: "текст", config: config, environment: env)
            checkEqual(result, "Ок", "rewrite still succeeds after sweep")
            check(!fm.fileExists(atPath: stale.path),
                  "stale smersh-rewrite-* dir removed on rewrite start")
            check(fm.fileExists(atPath: other.path), "unrelated temp dir is kept")
            try? fm.removeItem(at: other)
            checkTmpEmpty("sweep")
        }

        print("static app-start sweep removes stale rewrite temp dirs")
        do {
            let stale = tmp.appendingPathComponent(
                "smersh-rewrite-appstart-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stale, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let plainFile = tmp.appendingPathComponent(
                "smersh-rewrite-file-\(UUID().uuidString)")
            check(fm.createFile(atPath: plainFile.path, contents: Data("x".utf8),
                                attributes: [.posixPermissions: 0o600]),
                  "non-directory smersh-rewrite-* fixture created")
            let other = tmp.appendingPathComponent(
                "other-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: other, withIntermediateDirectories: true)

            TextRewrite.sweepStaleTempDirs(environment: ["TMPDIR": tmp.path])
            check(!fm.fileExists(atPath: stale.path),
                  "static sweep removes stale smersh-rewrite-* dir")
            check(fm.fileExists(atPath: plainFile.path),
                  "static sweep skips non-directory entries")
            check(fm.fileExists(atPath: other.path),
                  "static sweep keeps unrelated directories")
            try? fm.removeItem(at: plainFile)
            try? fm.removeItem(at: other)
            checkTmpEmpty("appstart-sweep")
        }

        print("timeout kills helper and cleans up")
        do {
            let (caseDir, env) = try makeEnv("timeout", [
                "STUB_SLEEP": "10",
            ])
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 1)
            let start = Date()
            expectError(.timeout, "slow helper throws .timeout") {
                try TextRewrite.run(input: "текст", config: config, environment: env)
            }
            let elapsed = Date().timeIntervalSince(start)
            check(elapsed >= 1.8 && elapsed < 5.0,
                  "timeout waited for timeoutSeconds + grace (elapsed \(String(format: "%.2f", elapsed)) s)")
            if let pidText = try? readTrimmed(caseDir.appendingPathComponent("stub.pid")),
               let pid = Int32(pidText) {
                check(kill(pid, 0) != 0, "timed-out helper process is dead")
            } else {
                check(false, "timeout stub recorded its pid")
            }
            checkTmpEmpty("timeout")
        }

        print("timeout kills lingering grandchild that ignores SIGTERM")
        do {
            let (caseDir, env) = try makeEnv("timeout-grandchild", [
                "STUB_SLEEP": "10",
            ])
            let gcFile = caseDir.appendingPathComponent("grandchild.pid")
            var extraEnv = env
            extraEnv["STUB_GRANDCHILD_PIDFILE"] = gcFile.path
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 1)
            expectError(.timeout, "timeout with grandchild throws .timeout") {
                try TextRewrite.run(input: "текст", config: config, environment: extraEnv)
            }
            checkProcessGone(caseDir.appendingPathComponent("stub.pid"),
                             "timed-out helper process is dead")
            checkProcessGone(gcFile,
                             "timeout kills grandchild that ignored SIGTERM")
            checkTmpEmpty("timeout-grandchild")
        }

        print("cancellation kills helper and cleans up")
        do {
            let (caseDir, env) = try makeEnv("cancel", [
                "STUB_SLEEP": "10",
            ])
            let pidFile = caseDir.appendingPathComponent("stub.pid")
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 30)
            let token = TextRewriteCancellationToken()
            let cancelledAfterStart = FlagBox()
            let cancelDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                cancelledAfterStart.set(waitForPid(pidFile, timeout: 3.0) != nil)
                token.cancel()
                cancelDone.signal()
            }
            let start = Date()
            expectError(.cancelled, "cancelled run throws .cancelled") {
                try TextRewrite.run(input: "текст", config: config, environment: env,
                                    cancellation: token)
            }
            let elapsed = Date().timeIntervalSince(start)
            _ = cancelDone.wait(timeout: .now() + 2.0)
            check(cancelledAfterStart.get(),
                  "cancel was triggered after the helper started")
            check(elapsed < 3.0,
                  "cancel stopped the run early (elapsed \(String(format: "%.2f", elapsed)) s)")
            if let pid = readPid(pidFile) {
                check(waitUntilGone(pid), "cancelled helper process is dead")
            } else {
                check(false, "cancel stub recorded its pid")
            }
            checkTmpEmpty("cancel")
        }

        print("cancellation kills lingering grandchild that ignores SIGTERM")
        do {
            let (caseDir, env) = try makeEnv("cancel-grandchild", [
                "STUB_SLEEP": "10",
            ])
            let pidFile = caseDir.appendingPathComponent("stub.pid")
            let gcFile = caseDir.appendingPathComponent("grandchild.pid")
            var extraEnv = env
            extraEnv["STUB_GRANDCHILD_PIDFILE"] = gcFile.path
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 30)
            let token = TextRewriteCancellationToken()
            let readyBeforeCancel = FlagBox()
            let cancelDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                let ready = waitForPid(pidFile, timeout: 3.0) != nil &&
                    waitForPid(gcFile, timeout: 3.0) != nil
                readyBeforeCancel.set(ready)
                token.cancel()
                cancelDone.signal()
            }
            let start = Date()
            expectError(.cancelled, "cancelled run with grandchild throws .cancelled") {
                try TextRewrite.run(input: "текст", config: config, environment: extraEnv,
                                    cancellation: token)
            }
            let elapsed = Date().timeIntervalSince(start)
            _ = cancelDone.wait(timeout: .now() + 2.0)
            check(readyBeforeCancel.get(),
                  "cancel-grandchild: helper and grandchild started before cancel")
            check(elapsed < 4.0,
                  "cancel-grandchild stopped early (elapsed \(String(format: "%.2f", elapsed)) s)")
            checkProcessGone(pidFile, "cancelled helper process is dead")
            checkProcessGone(gcFile,
                             "cancel kills grandchild that ignored SIGTERM")
            checkTmpEmpty("cancel-grandchild")
        }

        print("grandchild is killed after the helper exits normally")
        do {
            let (caseDir, env) = try makeEnv("linger-grandchild", [
                "STUB_OUTPUT": "Готово",
            ])
            let gcFile = caseDir.appendingPathComponent("grandchild.pid")
            var extraEnv = env
            extraEnv["STUB_GRANDCHILD_PIDFILE"] = gcFile.path
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 5)
            let result = try TextRewrite.run(input: "текст", config: config,
                                             environment: extraEnv)
            checkEqual(result, "Готово", "helper exit with lingering grandchild succeeds")
            checkProcessGone(gcFile,
                             "grandchild killed after helper exits normally")
            checkTmpEmpty("linger-grandchild")
        }

        print("synchronous cancelActiveRuns kills process group and cleans up")
        do {
            let (caseDir, env) = try makeEnv("sync-cancel", [
                "STUB_SLEEP": "10",
            ])
            let gcFile = caseDir.appendingPathComponent("grandchild.pid")
            var extraEnv = env
            extraEnv["STUB_GRANDCHILD_PIDFILE"] = gcFile.path
            let config = TextRewriteConfig(enabled: true, provider: "rules",
                                           model: "light", lang: "ru", timeoutSeconds: 30)
            let token = TextRewriteCancellationToken()
            let resultBox = RewriteResultBox()
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                let result: Result<String, Error>
                do {
                    result = .success(try TextRewrite.run(input: "текст", config: config,
                                                          environment: extraEnv,
                                                          cancellation: token))
                } catch {
                    result = .failure(error)
                }
                resultBox.set(result)
                finished.signal()
            }

            let pidFile = caseDir.appendingPathComponent("stub.pid")
            let readyDeadline = Date().addingTimeInterval(3.0)
            while Date() < readyDeadline &&
                    (readPid(pidFile) == nil || readPid(gcFile) == nil) {
                usleep(20_000)
            }
            let helperPid = readPid(pidFile)
            let grandchildPid = readPid(gcFile)
            check(helperPid != nil, "sync cancel: helper started")
            check(grandchildPid != nil, "sync cancel: grandchild started")
            if let helperPid, let grandchildPid {
                checkEqual(getpgid(helperPid), helperPid,
                           "sync cancel: helper is process-group leader")
                checkEqual(getpgid(grandchildPid), helperPid,
                           "sync cancel: grandchild shares helper process group")
            }

            let start = Date()
            TextRewrite.cancelActiveRuns()
            let elapsed = Date().timeIntervalSince(start)
            check(elapsed < 2.5,
                  "sync cancel returned synchronously (elapsed \(String(format: "%.2f", elapsed)) s)")
            checkProcessGone(pidFile, "sync cancel: helper dead immediately")
            checkProcessGone(gcFile, "sync cancel: grandchild dead")
            checkTmpEmpty("sync-cancel")

            _ = finished.wait(timeout: .now() + 2.0)
            if case .failure(let error)? = resultBox.get() {
                check((error as? TextRewriteError) == .cancelled,
                      "sync cancel: background run ends as .cancelled")
            } else {
                check(false, "sync cancel: background run reported failure")
            }
        }
    }

    private static func readPid(_ url: URL) -> pid_t? {
        guard let text = try? readTrimmed(url), let pid = Int32(text), pid > 0 else {
            return nil
        }
        return pid
    }

    private static func waitForPid(_ url: URL, timeout: TimeInterval = 3.0) -> pid_t? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let pid = readPid(url) {
                return pid
            }
            usleep(20_000)
        }
        return readPid(url)
    }

    private static func waitUntilGone(_ pid: pid_t, timeout: TimeInterval = 2.0) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if kill(pid, 0) != 0 {
                return true
            }
            usleep(20_000)
        }
        return kill(pid, 0) != 0
    }

    private static func checkProcessGone(_ pidFile: URL, _ name: String) {
        guard let pid = readPid(pidFile) else {
            check(false, "\(name) (pid file missing)")
            return
        }
        let gone = waitUntilGone(pid)
        check(gone, name)
        if !gone {
            _ = kill(pid, SIGKILL)
        }
    }

    private static func writeStub(to url: URL) throws {
        let script = #"""
        #!/bin/sh
        out=""
        in=""
        prev=""
        if [ -n "${STUB_ARGV_LOG:-}" ]; then
          : > "$STUB_ARGV_LOG"
        fi
        for a in "$@"; do
          if [ -n "${STUB_ARGV_LOG:-}" ]; then printf '%s\n' "$a" >> "$STUB_ARGV_LOG"; fi
          if [ "$prev" = "--input" ]; then in="$a"; fi
          if [ "$prev" = "--output" ]; then out="$a"; fi
          prev="$a"
        done
        if [ -n "${STUB_PIDFILE:-}" ]; then printf '%s\n' "$$" > "$STUB_PIDFILE"; fi
        if [ -n "${STUB_GRANDCHILD_PIDFILE:-}" ]; then
          ( trap '' TERM; exec /bin/sleep 30 ) &
          printf '%s\n' "$!" > "$STUB_GRANDCHILD_PIDFILE"
        fi
        if [ -n "${STUB_INPUT_COPY:-}" ]; then cp "$in" "$STUB_INPUT_COPY"; fi
        if [ -n "${STUB_MODE_LOG:-}" ]; then stat -f '%Lp' "$in" > "$STUB_MODE_LOG"; fi
        if [ -n "${STUB_SLEEP:-}" ]; then exec /bin/sleep "$STUB_SLEEP"; fi
        if [ -n "${STUB_EXIT:-}" ]; then exit "$STUB_EXIT"; fi
        if [ -n "${STUB_OUTPUT_FILE:-}" ]; then
          cp "$STUB_OUTPUT_FILE" "$out"
        else
          printf '%s' "${STUB_OUTPUT:-}" > "$out"
        fi
        if [ -n "${STUB_OUTPUT_MODE_LOG:-}" ]; then
          stat -f '%Lp' "$out" > "$STUB_OUTPUT_MODE_LOG"
        fi
        exit 0
        """#
        try script.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func readLines(_ url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func readTrimmed(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
