import CryptoKit
import Darwin
import Foundation

struct LLMModelPreset: Equatable, Identifiable {
    let id: String
    let filename: String
    let downloadURL: URL
    let expectedSize: Int64
    let expectedSHA256: String
    let licenseName: String
    let repository: String
    let modelPageURL: URL
}

enum LLMModelCatalog {
    static let light = LLMModelPreset(
        id: "light",
        filename: "Qwen3.5-2B-Q4_K_M.gguf",
        downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf")!,
        expectedSize: 1_280_835_840,
        expectedSHA256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
        licenseName: "Apache-2.0",
        repository: "unsloth/Qwen3.5-2B-GGUF",
        modelPageURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF")!
    )

    static let smart = LLMModelPreset(
        id: "smart",
        filename: "Qwen3.5-9B-Q4_K_M.gguf",
        downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/main/Qwen3.5-9B-Q4_K_M.gguf")!,
        expectedSize: 5_680_522_464,
        expectedSHA256: "03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8",
        licenseName: "Apache-2.0",
        repository: "unsloth/Qwen3.5-9B-GGUF",
        modelPageURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF")!
    )

    static let all: [LLMModelPreset] = [light, smart]

    static func preset(withID id: String) -> LLMModelPreset? {
        all.first { $0.id == id }
    }
}

enum LLMModelStoreError: Error, Equatable {
    case renameFailed(Int32)
}

enum LLMHTTPError: Error, Equatable {
    case status(Int)
}

enum LLMModelVerifyResult: Equatable {
    case verified
    case failed
    case cancelled
}

final class LLMCancellationToken {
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

enum LLMModelStore {
    static let partialSuffix = ".part"
    static let freeSpaceHeadroomBytes: Int64 = 200 * 1024 * 1024
    static let lowRAMThresholdBytes: UInt64 = 8 * 1024 * 1024 * 1024

    private static let hashChunkSize = 1024 * 1024

    // Mirrors src/postprocess.c: $SMERSH_LLM_MODEL_DIR override, else
    // $HOME/.local/share/smersh/models/llm (HOME env first for testability).
    static func modelDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                               fallbackHome: URL? = nil) -> URL {
        if let override = environment["SMERSH_LLM_MODEL_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let envHome = environment["HOME"], !envHome.isEmpty {
            return URL(fileURLWithPath: envHome, isDirectory: true)
                .appendingPathComponent(".local/share/smersh/models/llm", isDirectory: true)
        }
        let home = fallbackHome ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".local/share/smersh/models/llm", isDirectory: true)
    }

    static func fileURL(for preset: LLMModelPreset, in directory: URL? = nil) -> URL {
        (directory ?? modelDirectory()).appendingPathComponent(preset.filename)
    }

    static func partURL(for preset: LLMModelPreset, in directory: URL? = nil) -> URL {
        (directory ?? modelDirectory()).appendingPathComponent(preset.filename + partialSuffix)
    }

    static func fileHasExpectedSize(url: URL, expectedSize: Int64) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType, type == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return false
        }
        return size == expectedSize
    }

    static func isInstalled(_ preset: LLMModelPreset, in directory: URL? = nil) -> Bool {
        fileHasExpectedSize(url: fileURL(for: preset, in: directory),
                            expectedSize: preset.expectedSize)
    }

    static func requiredFreeBytes(for preset: LLMModelPreset) -> Int64 {
        preset.expectedSize + freeSpaceHeadroomBytes
    }

    static func hasEnoughFreeSpace(for preset: LLMModelPreset, availableBytes: Int64) -> Bool {
        availableBytes >= requiredFreeBytes(for: preset)
    }

    static func needsLowRAMWarning(physicalMemoryBytes: UInt64) -> Bool {
        physicalMemoryBytes <= lowRAMThresholdBytes
    }

    static func availableBytes(at url: URL) -> Int64? {
        let fm = FileManager.default
        var probe = url
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path || parent.path.isEmpty { break }
            probe = parent
        }
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? probe.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let capacity = values.volumeAvailableCapacity {
            return Int64(capacity)
        }
        return nil
    }

    static func sha256Hex(of url: URL, shouldCancel: (() -> Bool)? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if shouldCancel?() == true { throw CancellationError() }
            let chunk = try handle.read(upToCount: hashChunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        if shouldCancel?() == true { throw CancellationError() }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifyFile(url: URL, expectedSize: Int64, expectedSHA256: String,
                           shouldCancel: (() -> Bool)? = nil) -> LLMModelVerifyResult {
        guard fileHasExpectedSize(url: url, expectedSize: expectedSize) else { return .failed }
        if shouldCancel?() == true { return .cancelled }
        do {
            let digest = try sha256Hex(of: url, shouldCancel: shouldCancel)
            return digest.caseInsensitiveCompare(expectedSHA256) == .orderedSame
                ? .verified : .failed
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    /// Best effort: mark the model directory as excluded from Time Machine /
    /// iCloud backups so multi-GB model files do not bloat backups. Ignore
    /// failures on filesystems that do not support the resource value.
    static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }

    static func ensureModelDirectory(at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeFromBackup(directory)
    }

    static func promoteVerifiedFile(partURL: URL, finalURL: URL) throws {
        let fm = FileManager.default
        try ensureModelDirectory(at: finalURL.deletingLastPathComponent())
        if rename(partURL.path, finalURL.path) != 0 {
            throw LLMModelStoreError.renameFailed(errno)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: finalURL.path)
    }

    static func locale(forUITag uiLang: String) -> Locale {
        switch L10n.resolved(uiLang) {
        case "ru":
            return Locale(identifier: "ru_RU")
        default:
            return Locale(identifier: "en_US")
        }
    }

    static func formatBytes(_ bytes: Int64, uiLang: String) -> String {
        formatBytes(bytes, locale: locale(forUITag: uiLang))
    }

    static func formatBytes(_ bytes: Int64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file,
                                         allowedUnits: [.gb, .mb],
                                         spellsOutZero: false,
                                         includesActualByteCount: false,
                                         locale: locale)
        return style.format(bytes)
    }
}
