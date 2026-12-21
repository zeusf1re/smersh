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

        print("ollama endpoint validation")
        checkEqual(OllamaEndpoint.validateBaseURL("http://127.0.0.1:11434"),
                   "http://127.0.0.1:11434",
                   "accepts default loopback IPv4 URL with port")
        checkEqual(OllamaEndpoint.validateBaseURL("http://127.0.0.1"),
                   "http://127.0.0.1",
                   "accepts loopback IPv4 URL without port")
        checkEqual(OllamaEndpoint.validateBaseURL("http://localhost:11434"),
                   "http://localhost:11434",
                   "accepts localhost URL")
        checkEqual(OllamaEndpoint.validateBaseURL("http://LOCALHOST:8080"),
                   "http://LOCALHOST:8080",
                   "accepts case-insensitive localhost")
        checkEqual(OllamaEndpoint.validateBaseURL("http://[::1]:11434"),
                   "http://[::1]:11434",
                   "accepts bracketed IPv6 loopback URL")
        checkEqual(OllamaEndpoint.validateBaseURL("http://[::1]"),
                   "http://[::1]",
                   "accepts bracketed IPv6 loopback without port")
        check(OllamaEndpoint.validateBaseURL("http://::1") == nil,
              "rejects bare unbracketed IPv6 loopback URL")
        check(OllamaEndpoint.validateBaseURL("http://::1:11434") == nil,
              "rejects bare unbracketed IPv6 loopback URL with port")
        let rejectedURLs = [
            "",
            "127.0.0.1:11434",
            "https://127.0.0.1:11434",
            "http://192.168.1.5:11434",
            "http://example.com:11434",
            "http://127.0.0.1:11434/api",
            "http://127.0.0.1:11434/",
            "http://127.0.0.1:11434?x=1",
            "http://127.0.0.1:11434#frag",
            "http://user@127.0.0.1:11434",
            "http://127.0.0.1:0",
            "http://127.0.0.1:65536",
            "http://127.0.0.1:abc",
            "http://127.0.0.1:",
            "http://[::2]:11434",
            "http://[::1]:99999",
            "http://::1",
            "http://::1:11434",
            "http://[::1",
            "http://127.000.0.1:11434",
            " http://127.0.0.1:11434",
            "http://127.0.0.1:11434 ",
            "HTTP://127.0.0.1:11434",
        ]
        for url in rejectedURLs {
            check(OllamaEndpoint.validateBaseURL(url) == nil,
                  "rejects non-loopback/invalid URL: \"\(url)\"")
        }

        print("ollama URL builders")
        checkEqual(OllamaEndpoint.baseURL(environment: [:]), OllamaEndpoint.defaultBaseURL,
                   "default base URL uses 127.0.0.1:11434")
        checkEqual(OllamaEndpoint.tagsURL(environment: [:])?.absoluteString,
                   "http://127.0.0.1:11434/api/tags",
                   "default tags URL")
        checkEqual(OllamaEndpoint.chatURL(environment: [:])?.absoluteString,
                   "http://127.0.0.1:11434/api/chat",
                   "default chat URL")
        checkEqual(
            OllamaEndpoint.tagsURL(environment: ["SMERSH_OLLAMA_URL": "http://localhost:12345"])?.absoluteString,
            "http://localhost:12345/api/tags",
            "SMERSH_OLLAMA_URL override honored for tags URL")
        checkEqual(OllamaEndpoint.baseURL(environment: ["SMERSH_OLLAMA_URL": ""]),
                   OllamaEndpoint.defaultBaseURL,
                   "empty SMERSH_OLLAMA_URL falls back to default")
        check(OllamaEndpoint.tagsURL(environment: ["SMERSH_OLLAMA_URL": "http://10.0.0.1:11434"]) == nil,
              "non-loopback SMERSH_OLLAMA_URL is rejected")
        check(OllamaEndpoint.tagsURL(environment: ["SMERSH_OLLAMA_URL": "https://127.0.0.1:11434"]) == nil,
              "https SMERSH_OLLAMA_URL is rejected")

        let acceptedBases = [
            "http://127.0.0.1:11434",
            "http://127.0.0.1",
            "http://localhost:11434",
            "http://localhost",
            "http://[::1]:11434",
            "http://[::1]",
        ]
        for base in acceptedBases {
            let env = ["SMERSH_OLLAMA_URL": base]
            checkEqual(OllamaEndpoint.tagsURL(environment: env)?.absoluteString,
                       base + "/api/tags",
                       "tagsURL built for accepted base \(base)")
            checkEqual(OllamaEndpoint.chatURL(environment: env)?.absoluteString,
                       base + "/api/chat",
                       "chatURL built for accepted base \(base)")
        }
        let rejectedOverrides = [
            "http://::1",
            "http://::1:11434",
            "https://127.0.0.1:11434",
            "http://10.0.0.1:11434",
            "http://127.0.0.1:11434/api",
            "http://user@127.0.0.1:11434",
        ]
        for base in rejectedOverrides {
            let env = ["SMERSH_OLLAMA_URL": base]
            check(OllamaEndpoint.tagsURL(environment: env) == nil,
                  "tagsURL nil for rejected base \"\(base)\"")
            check(OllamaEndpoint.chatURL(environment: env) == nil,
                  "chatURL nil for rejected base \"\(base)\"")
        }

        print("ollama tags parser")
        func parseJSON(_ json: String) -> OllamaTagsParseResult {
            OllamaTagsParser.parse(Data(json.utf8))
        }
        checkEqual(parseJSON("{\"models\":[{\"name\":\"qwen3:8b\"},{\"name\":\"llama3.2:latest\"}]}"),
                   .models(["qwen3:8b", "llama3.2:latest"]),
                   "parses model names in order")
        checkEqual(parseJSON("{\"models\":[]}"), .noModels,
                   "empty models array reports noModels")
        checkEqual(parseJSON("{\"models\":[{\"name\":\"  qwen3:8b  \"},{\"name\":\"qwen3:8b\"}]}"),
                   .models(["qwen3:8b"]),
                   "trims and deduplicates model names")
        checkEqual(parseJSON("{\"models\":[{\"name\":\"\"},{\"name\":\"   \"},{\"name\":42},{\"model\":\"x\"}]}"),
                   .noModels,
                   "filters invalid/empty/non-string model names")
        let longName = String(repeating: "a", count: 129)
        checkEqual(parseJSON("{\"models\":[{\"name\":\"\(longName)\"},{\"name\":\"ok:latest\"}]}"),
                   .models(["ok:latest"]),
                   "filters names longer than 128 bytes")
        checkEqual(parseJSON("{\"models\":[{\"name\":\"bad\\u0001name\"},{\"name\":\"good:7b\"}]}"),
                   .models(["good:7b"]),
                   "filters names with control characters")
        checkEqual(parseJSON("{\"models\":[{\"name\":\"hf.co/user/model:Q4\"},{\"name\":\"namespace/model:latest\"}]}"),
                   .models(["hf.co/user/model:Q4", "namespace/model:latest"]),
                   "keeps Ollama namespace and tag characters")
        checkEqual(parseJSON("not json"), .malformed, "malformed JSON is rejected")
        checkEqual(parseJSON(""), .malformed, "empty response is rejected")
        checkEqual(parseJSON("[]"), .malformed, "non-object top level is rejected")
        checkEqual(parseJSON("{\"models\":\"nope\"}"), .malformed,
                   "models field of wrong type is rejected")
        checkEqual(parseJSON("{\"error\":\"model not found\"}"), .malformed,
                   "error JSON is rejected")
        checkEqual(OllamaTagsParser.parse(Data([0xff, 0xfe])), .malformed,
                   "invalid UTF-8 data is rejected")
        checkEqual(OllamaModelName.normalized("  qwen3:8b \n"), "qwen3:8b",
                   "model name normalizer trims edge whitespace")
        check(OllamaModelName.normalized("") == nil, "empty model name rejected")
        check(OllamaModelName.normalized("   ") == nil, "whitespace-only model name rejected")
        check(OllamaModelName.normalized(String(repeating: "a", count: 128)) != nil,
              "128-byte model name accepted")
        check(OllamaModelName.normalized(String(repeating: "a", count: 129)) == nil,
              "129-byte model name rejected")
        check(OllamaModelName.normalized("bad\nname") == nil,
              "control character in model name rejected")
        checkEqual(OllamaTagsParser.maxModels, 512, "model list cap is 512 entries")
        var maxEntries: [String] = []
        maxEntries.reserveCapacity(512)
        for i in 0..<512 {
            maxEntries.append("{\"name\":\"m\(i):latest\"}")
        }
        let maxJSON = "{\"models\":[" + maxEntries.joined(separator: ",") + "]}"
        if case .models(let names) = OllamaTagsParser.parse(Data(maxJSON.utf8)) {
            checkEqual(names.count, 512, "512 model entries accepted")
        } else {
            check(false, "512 model entries should parse")
        }
        let overEntries = maxEntries + ["{\"name\":\"overflow:latest\"}"]
        let overJSON = "{\"models\":[" + overEntries.joined(separator: ",") + "]}"
        checkEqual(OllamaTagsParser.parse(Data(overJSON.utf8)), .malformed,
                   "more than 512 model entries is malformed")

        print("ollama redirect refusal")
        do {
            let request = OllamaTagsRequest { _ in }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            guard let originalURL = URL(string: "http://127.0.0.1:11434/api/tags"),
                  let response = HTTPURLResponse(url: originalURL,
                                                 statusCode: 302,
                                                 httpVersion: "HTTP/1.1",
                                                 headerFields: ["Location": "http://127.0.0.1:9999/other"]),
                  let redirectURL = URL(string: "http://127.0.0.1:9999/other") else {
                check(false, "could not build redirect fixtures")
                return
            }
            let task = session.dataTask(with: originalURL)
            var called = false
            var allowed: URLRequest? = URLRequest(url: redirectURL)
            request.urlSession(session, task: task,
                               willPerformHTTPRedirection: response,
                               newRequest: URLRequest(url: redirectURL)) { redirected in
                called = true
                allowed = redirected
            }
            check(called && allowed == nil,
                  "ollama /api/tags redirect is refused (completionHandler receives nil)")
        }

        print("ollama tags body cap")
        checkEqual(OllamaTagsBodyLimit.maxBytes, 1024 * 1024, "body cap is 1 MiB")
        check(!OllamaTagsBodyLimit.exceeds(contentLength: 1024 * 1024),
              "exactly 1 MiB Content-Length allowed")
        check(OllamaTagsBodyLimit.exceeds(contentLength: 1024 * 1024 + 1),
              "1 MiB + 1 Content-Length rejected")
        check(!OllamaTagsBodyLimit.exceeds(contentLength: nil),
              "unknown Content-Length is not pre-rejected")
        check(!OllamaTagsBodyLimit.exceeds(contentLength: -1),
              "negative Content-Length is not pre-rejected")
        var body = OllamaTagsBodyBuffer()
        let halfMiB = Data(repeating: 0x20, count: 512 * 1024)
        check(body.append(halfMiB), "first 512 KiB accepted")
        check(body.append(halfMiB), "second 512 KiB accepted (exactly 1 MiB)")
        check(!body.append(Data([0x20])), "extra byte over cap rejected")
        checkEqual(body.data.count, 1024 * 1024, "buffer keeps only accepted bytes")
        var smallBody = OllamaTagsBodyBuffer()
        check(smallBody.append(Data("{}".utf8)), "small body accepted")
        checkEqual(smallBody.data, Data("{}".utf8), "small body bytes preserved")

        print("ollama settings controller")
        func driven(_ outcome: OllamaTagsOutcome) -> OllamaTagsViewState {
            let controller = OllamaSettingsController(environment: [:]) { _, completion in
                completion(outcome)
                return nil
            }
            controller.refresh()
            return controller.status
        }
        checkEqual(driven(.models(["qwen3:8b"])), .models(["qwen3:8b"]),
                   "models outcome sets models state")
        checkEqual(driven(.noModels), .noModels, "noModels outcome sets noModels state")
        checkEqual(driven(.notRunning), .notRunning, "notRunning outcome sets notRunning state")
        checkEqual(driven(.malformed), .malformed, "malformed outcome sets malformed state")
        checkEqual(driven(.failed("HTTP 500")), .failed("HTTP 500"),
                   "failed outcome carries detail")

        var fetchURLs: [String] = []
        var pending: [(OllamaTagsOutcome) -> Void] = []
        var cancelCalls = 0
        var statuses: [OllamaTagsViewState] = []
        let controller = OllamaSettingsController(environment: [:]) { url, completion in
            fetchURLs.append(url.absoluteString)
            pending.append(completion)
            return { cancelCalls += 1 }
        }
        controller.onStatusChange = { statuses.append($0) }
        checkEqual(controller.status, .idle, "controller starts idle")
        controller.refresh()
        checkEqual(controller.status, .loading, "refresh enters loading")
        checkEqual(fetchURLs, ["http://127.0.0.1:11434/api/tags"],
                   "refresh queries loopback /api/tags")
        pending[0](.models(["qwen3:8b"]))
        checkEqual(controller.status, .models(["qwen3:8b"]), "completion updates status")
        checkEqual(statuses, [.loading, .models(["qwen3:8b"])],
                   "status transitions reported in order")

        var invalidFetchCalls = 0
        let invalidController = OllamaSettingsController(
            environment: ["SMERSH_OLLAMA_URL": "https://127.0.0.1:11434"]
        ) { _, completion in
            invalidFetchCalls += 1
            completion(.models(["x"]))
            return nil
        }
        invalidController.refresh()
        checkEqual(invalidController.status, .invalidURL, "invalid URL sets invalidURL")
        checkEqual(invalidFetchCalls, 0, "invalid URL does not fetch")

        var staleCompletions: [(OllamaTagsOutcome) -> Void] = []
        var staleCancels = 0
        let stale = OllamaSettingsController(environment: [:]) { _, completion in
            staleCompletions.append(completion)
            return { staleCancels += 1 }
        }
        stale.refresh()
        stale.refresh()
        checkEqual(staleCompletions.count, 2, "two refreshes start two fetches")
        checkEqual(staleCancels, 1, "second refresh cancels the first task")
        staleCompletions[0](.models(["old:latest"]))
        checkEqual(stale.status, .loading, "stale callback after refresh is ignored")
        staleCompletions[1](.models(["new:latest"]))
        checkEqual(stale.status, .models(["new:latest"]), "latest callback updates status")
        stale.cancel()
        checkEqual(stale.status, .idle, "cancel resets to idle")
        checkEqual(staleCancels, 2, "cancel invokes injected cancel closure")
        staleCompletions[1](.failed("late"))
        checkEqual(stale.status, .idle, "callback after cancel is ignored")

        print("ollama settings policy and model list")
        check(!OllamaSettingsPolicy.shouldInspect(enabled: false, provider: "ollama"),
              "disabled ollama does not inspect network")
        check(OllamaSettingsPolicy.shouldInspect(enabled: true, provider: "ollama"),
              "enabled ollama inspects network")
        check(!OllamaSettingsPolicy.shouldInspect(enabled: true, provider: "rules"),
              "enabled rules does not inspect ollama")
        check(!OllamaSettingsPolicy.shouldInspect(enabled: true, provider: "llama"),
              "enabled llama does not inspect ollama")
        check(!OllamaSettingsPolicy.shouldInspect(enabled: false, provider: "rules"),
              "disabled rules does not inspect ollama")
        checkEqual(OllamaModelList.options(discovered: ["a:1", "b:2"], saved: "saved:3"),
                   ["saved:3", "a:1", "b:2"], "missing saved model prepended to options")
        checkEqual(OllamaModelList.options(discovered: ["a:1", "b:2"], saved: "b:2"),
                   ["a:1", "b:2"], "saved model already discovered not duplicated")
        checkEqual(OllamaModelList.options(discovered: [], saved: ""), [],
                   "empty discovered/saved yields no options")
        checkEqual(OllamaModelList.options(discovered: [], saved: "saved:3"), ["saved:3"],
                   "saved-only option kept")
        check(!OllamaModelList.savedModelMissing(saved: "", status: .models(["a"])),
              "empty saved model is never missing")
        check(!OllamaModelList.savedModelMissing(saved: "a:1", status: .models(["a:1", "b:2"])),
              "saved model present in models is not missing")
        check(!OllamaModelList.savedModelMissing(saved: " a:1 ", status: .models(["a:1"])),
              "saved model matched after trimming")
        check(OllamaModelList.savedModelMissing(saved: "c:3", status: .models(["a:1"])),
              "saved model absent from models is missing")
        check(OllamaModelList.savedModelMissing(saved: "c:3", status: .noModels),
              "saved model missing when Ollama has no models")
        check(!OllamaModelList.savedModelMissing(saved: "c:3", status: .loading),
              "saved model not flagged missing while loading")
        check(!OllamaModelList.savedModelMissing(saved: "c:3", status: .idle),
              "saved model not flagged missing when idle/off")
        check(!OllamaModelList.savedModelMissing(saved: "c:3", status: .notRunning),
              "saved model not flagged missing when Ollama not running")
        check(!OllamaModelList.savedModelMissing(saved: "c:3", status: .failed("x")),
              "saved model not flagged missing on failure")
        checkEqual(OllamaModelList.options(discovered: ["a:1"], saved: ""), ["a:1"],
                   "empty saved model does not prepend an option")

        print("ollama rules fallback note policy")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: false, provider: "ollama",
                                                      savedModel: "", status: .idle),
              "disabled post-processing does not show ollama fallback note")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "rules",
                                                      savedModel: "", status: .idle),
              "rules provider does not show ollama fallback note")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "llama",
                                                      savedModel: "qwen3:8b", status: .models(["qwen3:8b"])),
              "llama provider does not show ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "", status: .models(["qwen3:8b"])),
              "no model selected shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "   ", status: .models(["qwen3:8b"])),
              "whitespace model selection shows ollama fallback note")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                      savedModel: "qwen3:8b", status: .models(["qwen3:8b", "llama3:latest"])),
              "available selected model hides ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "missing:7b", status: .models(["qwen3:8b"])),
              "missing selected model shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "qwen3:8b", status: .noModels),
              "noModels shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "qwen3:8b", status: .notRunning),
              "notRunning shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "qwen3:8b", status: .malformed),
              "malformed shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "qwen3:8b", status: .invalidURL),
              "invalidURL shows ollama fallback note")
        check(OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                     savedModel: "qwen3:8b", status: .failed("HTTP 500")),
              "failed shows ollama fallback note")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                      savedModel: "qwen3:8b", status: .loading),
              "loading with a saved model does not show fallback note yet")
        check(!OllamaSettingsPolicy.usesRulesFallback(enabled: true, provider: "ollama",
                                                      savedModel: "qwen3:8b", status: .idle),
              "idle with a saved model does not show fallback note yet")
    }
}
