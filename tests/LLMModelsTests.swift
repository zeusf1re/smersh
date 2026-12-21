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

@main
struct LLMModelsTests {
    static func main() {
        do {
            try runTests()
        } catch {
            print("  FAIL unexpected error: \(error)")
            exit(1)
        }
        if testFailures == 0 {
            print("MODEL MANAGER TESTS: PASS")
            exit(0)
        } else {
            print("MODEL MANAGER TESTS: FAIL (\(testFailures))")
            exit(1)
        }
    }

    static func runTests() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("smersh-llm-model-tests-\(UUID().uuidString)",
                                    isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        print("presets")
        let light = LLMModelCatalog.light
        let smart = LLMModelCatalog.smart
        checkEqual(LLMModelCatalog.all.map(\.id), ["light", "smart"],
                   "catalog contains light then smart only")
        checkEqual(LLMModelCatalog.preset(withID: "light"), light, "preset(withID:) resolves light")
        checkEqual(LLMModelCatalog.preset(withID: "smart"), smart, "preset(withID:) resolves smart")
        check(LLMModelCatalog.preset(withID: "unknown") == nil, "preset(withID:) rejects unknown")
        checkEqual(light.id, "light", "light id")
        checkEqual(light.filename, "Qwen3.5-2B-Q4_K_M.gguf", "light filename")
        checkEqual(light.downloadURL.absoluteString,
                   "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf",
                   "light download URL")
        checkEqual(light.expectedSize, 1_280_835_840, "light expected size")
        checkEqual(light.expectedSHA256,
                   "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
                   "light SHA-256")
        checkEqual(light.licenseName, "Apache-2.0", "light license")
        checkEqual(light.modelPageURL.absoluteString,
                   "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF",
                   "light model page URL")
        checkEqual(smart.id, "smart", "smart id")
        checkEqual(smart.filename, "Qwen3.5-9B-Q4_K_M.gguf", "smart filename")
        checkEqual(smart.downloadURL.absoluteString,
                   "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/main/Qwen3.5-9B-Q4_K_M.gguf",
                   "smart download URL")
        checkEqual(smart.expectedSize, 5_680_522_464, "smart expected size")
        checkEqual(smart.expectedSHA256,
                   "03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8",
                   "smart SHA-256")
        checkEqual(smart.licenseName, "Apache-2.0", "smart license")
        checkEqual(smart.modelPageURL.absoluteString,
                   "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF",
                   "smart model page URL")

        print("model directory resolution")
        let home = base.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let override = base.appendingPathComponent("custom-models", isDirectory: true)
        let expectedHomeDir = home.appendingPathComponent(".local/share/smersh/models/llm",
                                                         isDirectory: true)
        let fromOverride = LLMModelStore.modelDirectory(
            environment: ["SMERSH_LLM_MODEL_DIR": override.path, "HOME": home.path],
            fallbackHome: base
        )
        checkEqual(fromOverride.standardizedFileURL.path,
                   override.standardizedFileURL.path,
                   "SMERSH_LLM_MODEL_DIR overrides HOME")
        let fromHome = LLMModelStore.modelDirectory(
            environment: ["HOME": home.path],
            fallbackHome: override
        )
        checkEqual(fromHome.standardizedFileURL.path,
                   expectedHomeDir.standardizedFileURL.path,
                   "HOME env resolves ~/.local/share/smersh/models/llm")
        let fromFallback = LLMModelStore.modelDirectory(
            environment: [:],
            fallbackHome: home
        )
        checkEqual(fromFallback.standardizedFileURL.path,
                   expectedHomeDir.standardizedFileURL.path,
                   "empty env falls back to FileManager home")
        let emptyOverride = LLMModelStore.modelDirectory(
            environment: ["SMERSH_LLM_MODEL_DIR": "", "HOME": home.path],
            fallbackHome: override
        )
        checkEqual(emptyOverride.standardizedFileURL.path,
                   expectedHomeDir.standardizedFileURL.path,
                   "empty SMERSH_LLM_MODEL_DIR is ignored")
        checkEqual(LLMModelStore.fileURL(for: light, in: override).standardizedFileURL.path,
                   override.appendingPathComponent("Qwen3.5-2B-Q4_K_M.gguf")
                       .standardizedFileURL.path,
                   "fileURL appends preset filename")
        checkEqual(LLMModelStore.partURL(for: smart, in: override).standardizedFileURL.path,
                   override.appendingPathComponent("Qwen3.5-9B-Q4_K_M.gguf.part")
                       .standardizedFileURL.path,
                   "partURL appends .part to preset filename")

        print("installed detection")
        let modelsDir = base.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        check(!LLMModelStore.isInstalled(light, in: modelsDir),
              "missing model is not installed")
        let lightURL = LLMModelStore.fileURL(for: light, in: modelsDir)
        check(fm.createFile(atPath: lightURL.path, contents: Data("not a model".utf8)),
              "create wrong-size fixture")
        check(!LLMModelStore.isInstalled(light, in: modelsDir),
              "wrong-size file is not installed")
        try fm.removeItem(at: lightURL)
        check(fm.createFile(atPath: lightURL.path, contents: nil),
              "create sparse model fixture")
        let handle = try FileHandle(forWritingTo: lightURL)
        try handle.truncate(atOffset: UInt64(light.expectedSize))
        try handle.close()
        check(LLMModelStore.isInstalled(light, in: modelsDir),
              "exact-size sparse file counts as installed")
        check(LLMModelStore.fileHasExpectedSize(url: lightURL,
                                                expectedSize: light.expectedSize),
              "fileHasExpectedSize accepts exact size")
        check(!LLMModelStore.fileHasExpectedSize(url: lightURL,
                                                 expectedSize: light.expectedSize + 1),
              "fileHasExpectedSize rejects off-by-one size")
        try fm.removeItem(at: lightURL)
        check(!LLMModelStore.isInstalled(light, in: modelsDir),
              "removed model is not installed")

        print("hashing and verification")
        let abcURL = base.appendingPathComponent("abc.bin")
        try Data("abc".utf8).write(to: abcURL)
        let abcSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        checkEqual(try LLMModelStore.sha256Hex(of: abcURL), abcSHA,
                   "sha256Hex matches known SHA-256 of \"abc\"")
        let emptyURL = base.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)
        checkEqual(try LLMModelStore.sha256Hex(of: emptyURL),
                   "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                   "sha256Hex handles empty file")
        checkEqual(LLMModelStore.verifyFile(url: abcURL, expectedSize: 3,
                                            expectedSHA256: abcSHA),
                   .verified,
                   "verifyFile accepts matching size and hash")
        checkEqual(LLMModelStore.verifyFile(url: abcURL, expectedSize: 4,
                                            expectedSHA256: abcSHA),
                   .failed,
                   "verifyFile rejects size mismatch")
        checkEqual(LLMModelStore.verifyFile(url: abcURL, expectedSize: 3,
                                            expectedSHA256: String(repeating: "0", count: 64)),
                   .failed,
                   "verifyFile rejects hash mismatch")
        checkEqual(LLMModelStore.verifyFile(url: base.appendingPathComponent("missing.bin"),
                                            expectedSize: 3, expectedSHA256: abcSHA),
                   .failed,
                   "verifyFile rejects missing file")

        print("cancellable verification")
        let bigURL = base.appendingPathComponent("cancel.bin")
        let bigData = Data(repeating: 0x5a, count: 2 * 1024 * 1024 + 123)
        try bigData.write(to: bigURL)
        let bigSHA = try LLMModelStore.sha256Hex(of: bigURL)
        checkEqual(LLMModelStore.verifyFile(url: bigURL,
                                            expectedSize: Int64(bigData.count),
                                            expectedSHA256: bigSHA,
                                            shouldCancel: { true }),
                   .cancelled,
                   "verifyFile returns cancelled when already cancelled")
        var cancelChecks = 0
        let midStreamResult = LLMModelStore.verifyFile(
            url: bigURL,
            expectedSize: Int64(bigData.count),
            expectedSHA256: bigSHA,
            shouldCancel: {
                cancelChecks += 1
                return cancelChecks > 1
            }
        )
        checkEqual(midStreamResult, .cancelled,
                   "verifyFile returns cancelled when token trips mid-stream")
        check(cancelChecks >= 2, "verifyFile checks cancellation during streaming")
        var cancellationThrown = false
        do {
            _ = try LLMModelStore.sha256Hex(of: bigURL, shouldCancel: { true })
        } catch is CancellationError {
            cancellationThrown = true
        } catch {}
        check(cancellationThrown, "sha256Hex throws CancellationError when cancelled")
        checkEqual(LLMModelStore.verifyFile(url: bigURL,
                                            expectedSize: Int64(bigData.count),
                                            expectedSHA256: bigSHA,
                                            shouldCancel: { false }),
                   .verified,
                   "verifyFile still verifies when not cancelled")

        print("promotion")
        let partURL = base.appendingPathComponent("promote.gguf.part")
        let finalURL = base.appendingPathComponent("promote.gguf")
        try Data("abc".utf8).write(to: partURL)
        try LLMModelStore.promoteVerifiedFile(partURL: partURL, finalURL: finalURL)
        check(fm.fileExists(atPath: finalURL.path), "promote creates final file")
        check(!fm.fileExists(atPath: partURL.path), "promote removes part file")
        checkEqual(try String(contentsOf: finalURL, encoding: .utf8), "abc",
                   "promote preserves content")
        let attrs = try fm.attributesOfItem(atPath: finalURL.path)
        let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        checkEqual(permissions, 0o600, "promote sets 0600 permissions")

        print("backup exclusion")
        let backupDir = base.appendingPathComponent("backup-excluded", isDirectory: true)
        try LLMModelStore.ensureModelDirectory(at: backupDir)
        check(fm.fileExists(atPath: backupDir.path),
              "ensureModelDirectory creates the model directory")
        let backupValues = try? backupDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        if let excluded = backupValues?.isExcludedFromBackup {
            check(excluded, "model directory is excluded from backups")
        } else {
            print("  skip backup exclusion attribute unavailable in this environment")
        }

        print("free space math")
        checkEqual(LLMModelStore.freeSpaceHeadroomBytes, 209_715_200,
                   "headroom is 200 MiB")
        let lightRequired: Int64 = 1_280_835_840 + 209_715_200
        let smartRequired: Int64 = 5_680_522_464 + 209_715_200
        checkEqual(LLMModelStore.requiredFreeBytes(for: light), lightRequired,
                   "light required bytes include headroom")
        checkEqual(LLMModelStore.requiredFreeBytes(for: smart), smartRequired,
                   "smart required bytes include headroom")
        check(LLMModelStore.hasEnoughFreeSpace(for: light, availableBytes: lightRequired),
              "exact required free space is sufficient")
        check(!LLMModelStore.hasEnoughFreeSpace(for: light,
                                                availableBytes: lightRequired - 1),
              "one byte less than required is insufficient")
        check(!LLMModelStore.hasEnoughFreeSpace(for: smart, availableBytes: lightRequired),
              "light-sized free space is insufficient for smart")
        check(LLMModelStore.hasEnoughFreeSpace(for: smart, availableBytes: smartRequired),
              "smart exact required free space is sufficient")
        if let available = LLMModelStore.availableBytes(at: base) {
            check(available > 0, "availableBytes reports positive capacity")
        } else {
            check(false, "availableBytes reports capacity")
        }
        let ruLight = LLMModelStore.formatBytes(light.expectedSize, uiLang: "ru")
        let enLight = LLMModelStore.formatBytes(light.expectedSize, uiLang: "en")
        check(!ruLight.isEmpty && !enLight.isEmpty, "formatBytes returns formatted size")
        check(ruLight.contains("ГБ"), "ru formatBytes uses Cyrillic GB unit")
        check(enLight.contains("GB"), "en formatBytes uses Latin GB unit")
        check(ruLight.contains(","), "ru formatBytes uses comma decimal separator")
        check(enLight.contains("."), "en formatBytes uses dot decimal separator")
        check(ruLight != enLight, "ru and en formats differ")
        let ruHeadroom = LLMModelStore.formatBytes(LLMModelStore.freeSpaceHeadroomBytes,
                                                   uiLang: "ru")
        let enHeadroom = LLMModelStore.formatBytes(LLMModelStore.freeSpaceHeadroomBytes,
                                                   uiLang: "en")
        check(ruHeadroom.contains("МБ"), "ru formatBytes uses Cyrillic MB unit")
        check(enHeadroom.contains("MB"), "en formatBytes uses Latin MB unit")

        print("low RAM warning")
        check(LLMModelStore.needsLowRAMWarning(physicalMemoryBytes: 8 * 1024 * 1024 * 1024),
              "8 GiB triggers low RAM warning")
        check(LLMModelStore.needsLowRAMWarning(physicalMemoryBytes: 4 * 1024 * 1024 * 1024),
              "4 GiB triggers low RAM warning")
        check(!LLMModelStore.needsLowRAMWarning(physicalMemoryBytes: 16 * 1024 * 1024 * 1024),
              "16 GiB does not trigger low RAM warning")
    }
}
