import Darwin
import Foundation
import XCTest
@testable import Smersh

/// Opt-in transcription benchmark harness for model calibration on device and
/// simulator. Disabled by default so `make ios-test` stays fast:
///
///     SMERSH_BENCHMARK=1 \
///     SMERSH_BENCHMARK_PRESETS=fast,balanced \
///     SMERSH_BENCHMARK_SKIP_DOWNLOAD=1 \
///     xcodebuild test ...
///
/// Results are written to
/// `<Application Support>/Smersh/benchmark/benchmark-<yyyyMMdd-HHmmss>.json`
/// inside the app container so a verifier can pull them from the device.
///
/// Metric notes:
/// - `duration_sec` and `reference` come from the bundled
///   `Fixtures/manifest.json`; `rtfEn`/`rtfRu` use those durations and
///   `cerEn`/`cerRu` are normalized character error rates (lowercase,
///   punctuation and whitespace stripped, Character Levenshtein distance /
///   reference length).
/// - `loadSec` is derived as `coldEnSec - warmEnSec`. It is approximate: the
///   cold run includes model load plus cold-only warmup work, while the warm
///   run reuses the cached engine, so the difference is an estimate rather
///   than an isolated load timer.
/// - `residentDeltaMB` is the resident growth from before the cold run until
///   after the warm RU run.
/// - `residentPeakMB` comes from `mach_task_basic_info.resident_size_max`
///   (process high-water mark). It is per-process, so it is only attributable
///   to one preset when ONE preset runs per test process; run one preset at a
///   time (e.g. `SMERSH_BENCHMARK_PRESETS=fast`) for memory comparisons.
///
/// The report is rewritten atomically after each preset completes so partial
/// results survive a timeout/kill, and finalized at the end in the same file.
/// Old `benchmark-*.json` files beyond the most recent 10 are pruned. The
/// benchmark directory and reports are excluded from iCloud backup. The
/// original `ModelPresetStore` selection is restored after the run.
final class TranscriptionBenchmarkTests: XCTestCase {
    private static let maxStoredReports = 10
    private static let benchmarkExecutionTimeAllowance: TimeInterval = 3600

    #if targetEnvironment(simulator)
    private static let deviceKind = "simulator"
    #else
    private static let deviceKind = "device"
    #endif

    @MainActor
    func testTranscriptionBenchmark() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["SMERSH_BENCHMARK"] != nil,
                          "set SMERSH_BENCHMARK to run the benchmark")
        self.executionTimeAllowance = Self.benchmarkExecutionTimeAllowance

        // ModelManager.download persists the downloaded preset; restore the
        // app default afterward regardless of success or failure.
        let originalPreset = ModelPresetStore.load()
        defer { ModelPresetStore.save(originalPreset) }

        let fixtureBundle = Bundle(for: Self.self)
        let enURL = try XCTUnwrap(fixtureBundle.url(forResource: "en_speech", withExtension: "wav"),
                                  "en_speech.wav is missing from the test bundle")
        let ruURL = try XCTUnwrap(fixtureBundle.url(forResource: "ru_speech", withExtension: "wav"),
                                  "ru_speech.wav is missing from the test bundle")
        let manifest = try Self.loadManifest(from: fixtureBundle)
        let enFixture = try Self.requiredFixture(named: "en_speech.wav",
                                                 language: "en",
                                                 from: manifest)
        let ruFixture = try Self.requiredFixture(named: "ru_speech.wav",
                                                 language: "ru",
                                                 from: manifest)
        let enBytes = try Self.fileSize(of: enURL)
        let ruBytes = try Self.fileSize(of: ruURL)
        print("[BENCHMARK] fixtures device=\(Self.deviceKind) en_speech.wav=\(enBytes)B ru_speech.wav=\(ruBytes)B enDurationSec=\(Self.format(enFixture.durationSec, decimals: 2)) ruDurationSec=\(Self.format(ruFixture.durationSec, decimals: 2))")

        let presets = try Self.selectedPresets(from: environment["SMERSH_BENCHMARK_PRESETS"])
        let skipDownload = environment["SMERSH_BENCHMARK_SKIP_DOWNLOAD"] != nil
        let storage = WhisperModelStorage.default
        let timestamp = Self.timestampString(Date())
        let runId = timestamp
        let reportDirectory = try Self.prepareReportDirectory()
        let reportURL = reportDirectory
            .appendingPathComponent("benchmark-\(timestamp).json", isDirectory: false)
        var results: [PresetBenchmarkResult] = []

        func persistReport() throws {
            let report = BenchmarkReport(runId: runId,
                                         device: Self.deviceKind,
                                         presets: results)
            try Self.writeReport(report, to: reportURL)
        }

        for preset in presets {
            var result = PresetBenchmarkResult(preset: preset.rawValue, variant: preset.variant)
            print("[BENCHMARK] preset=\(preset.rawValue) variant=\(preset.variant) skipDownload=\(skipDownload)")

            if !storage.isReady(preset: preset) && skipDownload {
                result.downloadSkipped = true
                result.thermalState = Self.thermalStateName(ProcessInfo.processInfo.thermalState)
                print("[BENCHMARK] preset=\(preset.rawValue) downloadSkipped=true thermalState=\(result.thermalState ?? "")")
            } else {
                do {
                    // Download / readiness: only download when the model is
                    // absent and the caller did not request an offline smoke run.
                    if !storage.isReady(preset: preset) {
                        let manager = ModelManager()
                        let clock = ContinuousClock()
                        let downloadStart = clock.now
                        await manager.download(preset)
                        let downloadSec = Self.seconds(downloadStart.duration(to: clock.now))
                        result.downloadSec = downloadSec
                        result.downloadBytes = preset.approximateDownloadBytes

                        if let message = manager.errorMessage {
                            throw BenchmarkError.message(message)
                        }
                        guard storage.isReady(preset: preset) else {
                            throw BenchmarkError.message("model \(preset.variant) is not ready after download")
                        }
                        // Let the post-download backup-exclusion walk finish so
                        // disk I/O does not contaminate the cold-load timing.
                        if let backupTask = manager.backupExclusionTask {
                            await backupTask.value
                        }
                        print("[BENCHMARK] preset=\(preset.rawValue) downloadSec=\(Self.format(downloadSec, decimals: 2)) downloadBytes=\(preset.approximateDownloadBytes)")
                    } else {
                        result.downloadSec = 0
                        result.downloadBytes = preset.approximateDownloadBytes
                        print("[BENCHMARK] preset=\(preset.rawValue) downloadSec=0 alreadyReady=true downloadBytes=\(preset.approximateDownloadBytes)")
                    }

                    // Measure resident memory right before the cold load; the
                    // delta after the warm RU run approximates peak model memory
                    // held by WhisperKit.
                    let memoryBefore = try Self.processMemory()

                    // Fresh engine instance => cold run (includes model load).
                    let engine = LocalWhisperEngine(storage: storage,
                                                    presetProvider: { preset })
                    let clock = ContinuousClock()

                    let coldStart = clock.now
                    _ = try await engine.transcribe(fileURL: enURL,
                                                    language: "en",
                                                    progress: { _ in })
                    let coldEnSec = Self.seconds(coldStart.duration(to: clock.now))
                    result.coldEnSec = coldEnSec

                    // SAME engine instance => warm run (model cached).
                    let warmEnStart = clock.now
                    let warmEnText = try await engine.transcribe(fileURL: enURL,
                                                                 language: "en",
                                                                 progress: { _ in })
                    let warmEnSec = Self.seconds(warmEnStart.duration(to: clock.now))
                    result.warmEnSec = warmEnSec
                    result.loadSec = coldEnSec - warmEnSec
                    result.rtfEn = warmEnSec / enFixture.durationSec
                    result.enText = Self.truncatedText(warmEnText)
                    result.cerEn = Self.characterErrorRate(hypothesis: warmEnText,
                                                           reference: enFixture.reference)

                    let warmRuStart = clock.now
                    let ruText = try await engine.transcribe(fileURL: ruURL,
                                                             language: "ru",
                                                             progress: { _ in })
                    let warmRuSec = Self.seconds(warmRuStart.duration(to: clock.now))
                    result.warmRuSec = warmRuSec
                    result.rtfRu = warmRuSec / ruFixture.durationSec
                    result.ruText = Self.truncatedText(ruText)
                    result.cerRu = Self.characterErrorRate(hypothesis: ruText,
                                                           reference: ruFixture.reference)

                    let memoryAfter = try Self.processMemory()
                    result.residentDeltaMB = (Double(memoryAfter.residentBytes) - Double(memoryBefore.residentBytes)) / 1_000_000.0
                    result.residentPeakMB = Double(memoryAfter.peakResidentBytes) / 1_000_000.0
                    result.thermalState = Self.thermalStateName(ProcessInfo.processInfo.thermalState)

                    print("[BENCHMARK] preset=\(preset.rawValue) coldEnSec=\(Self.format(result.coldEnSec, decimals: 2)) warmEnSec=\(Self.format(result.warmEnSec)) loadSec=\(Self.format(result.loadSec)) rtfEn=\(Self.format(result.rtfEn)) warmRuSec=\(Self.format(result.warmRuSec)) rtfRu=\(Self.format(result.rtfRu)) cerEn=\(Self.format(result.cerEn)) cerRu=\(Self.format(result.cerRu)) residentDeltaMB=\(Self.format(result.residentDeltaMB, decimals: 1)) residentPeakMB=\(Self.format(result.residentPeakMB, decimals: 1)) thermalState=\(result.thermalState ?? "")")
                } catch {
                    result.error = Self.describe(error)
                    result.thermalState = Self.thermalStateName(ProcessInfo.processInfo.thermalState)
                    print("[BENCHMARK] preset=\(preset.rawValue) error=\(result.error ?? "")")
                }
            }

            results.append(result)
            try persistReport()
        }

        try persistReport()
        let jsonIsValid = (try? Data(contentsOf: reportURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } != nil
        XCTAssertTrue(jsonIsValid, "benchmark report is not valid JSON at \(reportURL.path)")
        Self.pruneReports(in: reportDirectory, keeping: Self.maxStoredReports)
        print("[BENCHMARK] report=\(reportURL.path)")
    }

    // MARK: - Fixture manifest

    private struct BenchmarkFixture: Decodable {
        let lang: String
        let durationSec: Double
        let reference: String

        enum CodingKeys: String, CodingKey {
            case lang
            case durationSec = "duration_sec"
            case reference
        }
    }

    private static func loadManifest(from bundle: Bundle) throws -> [String: BenchmarkFixture] {
        guard let url = bundle.url(forResource: "manifest", withExtension: "json") else {
            throw BenchmarkError.message("manifest.json is missing from the test bundle")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw BenchmarkError.message("failed to read manifest.json: \(error)")
        }
        do {
            return try JSONDecoder().decode([String: BenchmarkFixture].self, from: data)
        } catch {
            throw BenchmarkError.message("failed to decode manifest.json: \(error)")
        }
    }

    private static func requiredFixture(named name: String,
                                        language: String,
                                        from manifest: [String: BenchmarkFixture]) throws -> BenchmarkFixture {
        guard let fixture = manifest[name] else {
            throw BenchmarkError.message("\(name) is missing from manifest.json")
        }
        guard fixture.lang == language else {
            throw BenchmarkError.message("\(name) has lang '\(fixture.lang)', expected '\(language)'")
        }
        guard fixture.durationSec.isFinite, fixture.durationSec > 0 else {
            throw BenchmarkError.message("\(name) has invalid duration_sec '\(fixture.durationSec)'")
        }
        guard !fixture.reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BenchmarkError.message("\(name) is missing a reference transcript in manifest.json")
        }
        return fixture
    }

    // MARK: - Environment parsing

    /// Parses `SMERSH_BENCHMARK_PRESETS` (comma-separated). Defaults to
    /// `fast,balanced`; `quality` (~627 MB) runs only when explicitly listed.
    static func selectedPresets(from raw: String?) throws -> [ModelPreset] {
        guard let raw,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [.fast, .balanced]
        }
        var seen = Set<ModelPreset>()
        var presets: [ModelPreset] = []
        for token in raw.split(separator: ",") {
            let name = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty else { continue }
            guard let preset = ModelPreset(rawValue: name) else {
                throw BenchmarkError.message("unknown preset '\(name)' in SMERSH_BENCHMARK_PRESETS (valid: fast,balanced,quality)")
            }
            if seen.insert(preset).inserted {
                presets.append(preset)
            }
        }
        guard !presets.isEmpty else {
            throw BenchmarkError.message("SMERSH_BENCHMARK_PRESETS contains no presets: '\(raw)'")
        }
        return presets
    }

    // MARK: - Measurement helpers

    /// Monotonic elapsed seconds from a `ContinuousClock` duration.
    static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private struct ProcessMemory {
        let residentBytes: UInt64
        let peakResidentBytes: UInt64
    }

    /// Process resident memory (`resident_size`) and the process high-water
    /// mark (`resident_size_max`) via `task_info`. Decimal MB is used when
    /// reporting, matching the repo's model size units.
    private static func processMemory() throws -> ProcessMemory {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                task_info(mach_task_self_,
                          task_flavor_t(MACH_TASK_BASIC_INFO),
                          integerPointer,
                          &count)
            }
        }
        guard result == KERN_SUCCESS else {
            throw BenchmarkError.message("task_info(MACH_TASK_BASIC_INFO) failed: kern_return \(result)")
        }
        return ProcessMemory(residentBytes: UInt64(info.resident_size),
                             peakResidentBytes: UInt64(info.resident_size_max))
    }

    // MARK: - Transcript quality

    /// Normalized character-level Levenshtein distance / reference length.
    /// Both strings are lowercased and punctuation and whitespace are removed.
    /// Returns `nil` when the normalized reference is empty.
    static func characterErrorRate(hypothesis: String, reference: String) -> Double? {
        let expected = normalizedErrorRateCharacters(reference)
        guard !expected.isEmpty else { return nil }
        let actual = normalizedErrorRateCharacters(hypothesis)
        let distance = levenshteinDistance(actual, expected)
        return Double(distance) / Double(expected.count)
    }

    private static func normalizedErrorRateCharacters(_ text: String) -> [Character] {
        let ignored = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        var characters: [Character] = []
        characters.reserveCapacity(text.count)
        for scalar in text.lowercased().unicodeScalars where !ignored.contains(scalar) {
            characters.append(contentsOf: String(scalar))
        }
        return characters
    }

    private static func levenshteinDistance<T: Equatable>(_ lhs: [T], _ rhs: [T]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var previous = Array(0...rhs.count)
        var current = [Int](repeating: 0, count: rhs.count + 1)
        for (i, left) in lhs.enumerated() {
            current[0] = i + 1
            for (j, right) in rhs.enumerated() {
                let cost = left == right ? 0 : 1
                current[j + 1] = min(previous[j + 1] + 1,
                                     current[j] + 1,
                                     previous[j] + cost)
            }
            swap(&previous, &current)
        }
        return previous[rhs.count]
    }

    private static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal:
            return "nominal"
        case .fair:
            return "fair"
        case .serious:
            return "serious"
        case .critical:
            return "critical"
        @unknown default:
            return "unknown"
        }
    }

    private static func fileSize(of url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else {
            throw BenchmarkError.message("missing size attribute for \(url.path)")
        }
        return size.uint64Value
    }

    private static func truncatedText(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
    }

    private static func describe(_ error: Error) -> String {
        if let benchmarkError = error as? BenchmarkError {
            return benchmarkError.description
        }
        if let localized = (error as? LocalizedError)?.errorDescription {
            return localized
        }
        return String(describing: error)
    }

    private static func format(_ value: Double?, decimals: Int = 3) -> String {
        guard let value, value.isFinite else { return "n/a" }
        return String(format: "%.\(decimals)f", value)
    }

    // MARK: - Report output

    private static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    private static func prepareReportDirectory() throws -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
            .appendingPathComponent("Smersh", isDirectory: true)
        let benchmarkDirectory = support.appendingPathComponent("benchmark", isDirectory: true)
        try FileManager.default.createDirectory(at: benchmarkDirectory,
                                                withIntermediateDirectories: true)
        markExcludedFromBackup(at: benchmarkDirectory)
        return benchmarkDirectory
    }

    private static func writeReport(_ report: BenchmarkReport,
                                    to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        markExcludedFromBackup(at: url)
    }

    private static func markExcludedFromBackup(at url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    /// Keeps the most recent `limit` `benchmark-*.json` reports in `directory`
    /// and removes older ones. Best-effort: failures never fail the benchmark.
    static func pruneReports(in directory: URL, keeping limit: Int) {
        guard limit >= 0 else { return }
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let reports = entries
            .filter { $0.lastPathComponent.hasPrefix("benchmark-") && $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
        for url in reports.dropFirst(limit) {
            try? fileManager.removeItem(at: url)
        }
    }
}

private enum BenchmarkError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let message):
            return message
        }
    }
}

private struct BenchmarkReport: Encodable {
    let runId: String
    let device: String
    let presets: [PresetBenchmarkResult]
}

private struct PresetBenchmarkResult: Encodable {
    let preset: String
    let variant: String
    var downloadSec: Double?
    var downloadBytes: Int64?
    var downloadSkipped: Bool
    var coldEnSec: Double?
    var warmEnSec: Double?
    var loadSec: Double?
    var rtfEn: Double?
    var warmRuSec: Double?
    var rtfRu: Double?
    var cerEn: Double?
    var cerRu: Double?
    var residentDeltaMB: Double?
    var residentPeakMB: Double?
    var thermalState: String?
    var enText: String?
    var ruText: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case preset
        case variant
        case downloadSec
        case downloadBytes
        case downloadSkipped
        case coldEnSec
        case warmEnSec
        case loadSec
        case rtfEn
        case warmRuSec
        case rtfRu
        case cerEn
        case cerRu
        case residentDeltaMB
        case residentPeakMB
        case thermalState
        case enText
        case ruText
        case error
    }

    init(preset: String, variant: String) {
        self.preset = preset
        self.variant = variant
        self.downloadSkipped = false
    }

    /// Emits every schema key, using `null` for metrics that were not
    /// measured (e.g. transcription skipped for a missing model).
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preset, forKey: .preset)
        try container.encode(variant, forKey: .variant)
        try encodeOptional(downloadSec, into: &container, forKey: .downloadSec)
        try encodeOptional(downloadBytes, into: &container, forKey: .downloadBytes)
        try container.encode(downloadSkipped, forKey: .downloadSkipped)
        try encodeOptional(coldEnSec, into: &container, forKey: .coldEnSec)
        try encodeOptional(warmEnSec, into: &container, forKey: .warmEnSec)
        try encodeOptional(loadSec, into: &container, forKey: .loadSec)
        try encodeOptional(rtfEn, into: &container, forKey: .rtfEn)
        try encodeOptional(warmRuSec, into: &container, forKey: .warmRuSec)
        try encodeOptional(rtfRu, into: &container, forKey: .rtfRu)
        try encodeOptional(cerEn, into: &container, forKey: .cerEn)
        try encodeOptional(cerRu, into: &container, forKey: .cerRu)
        try encodeOptional(residentDeltaMB, into: &container, forKey: .residentDeltaMB)
        try encodeOptional(residentPeakMB, into: &container, forKey: .residentPeakMB)
        try encodeOptional(thermalState, into: &container, forKey: .thermalState)
        try encodeOptional(enText, into: &container, forKey: .enText)
        try encodeOptional(ruText, into: &container, forKey: .ruText)
        try encodeOptional(error, into: &container, forKey: .error)
    }

    private func encodeOptional<T: Encodable>(_ value: T?,
                                              into container: inout KeyedEncodingContainer<CodingKeys>,
                                              forKey key: CodingKeys) throws {
        if let value {
            try container.encode(value, forKey: key)
        } else {
            try container.encodeNil(forKey: key)
        }
    }
}

/// Fast, non-gated support tests so environment parsing, timing conversion,
/// CER normalization and report rotation are covered without a model.
final class TranscriptionBenchmarkSupportTests: XCTestCase {
    func testSelectedPresetsDefaultsAndParsesValidLists() throws {
        XCTAssertEqual(try TranscriptionBenchmarkTests.selectedPresets(from: nil), [.fast, .balanced])
        XCTAssertEqual(try TranscriptionBenchmarkTests.selectedPresets(from: "   "), [.fast, .balanced])
        XCTAssertEqual(try TranscriptionBenchmarkTests.selectedPresets(from: "fast"), [.fast])
        XCTAssertEqual(try TranscriptionBenchmarkTests.selectedPresets(from: " QUALITY , balanced "),
                       [.quality, .balanced])
        XCTAssertEqual(try TranscriptionBenchmarkTests.selectedPresets(from: "fast,, balanced,FAST,quality"),
                       [.fast, .balanced, .quality])
    }

    func testSelectedPresetsRejectsUnknownAndEmptyLists() {
        XCTAssertThrowsError(try TranscriptionBenchmarkTests.selectedPresets(from: "fast,unknown")) { error in
            XCTAssertTrue(String(describing: error).contains("unknown preset 'unknown'"))
        }
        XCTAssertThrowsError(try TranscriptionBenchmarkTests.selectedPresets(from: " None ")) { error in
            XCTAssertTrue(String(describing: error).contains("unknown preset 'none'"))
        }
        XCTAssertThrowsError(try TranscriptionBenchmarkTests.selectedPresets(from: ",")) { error in
            XCTAssertTrue(String(describing: error).contains("contains no presets"))
        }
        XCTAssertThrowsError(try TranscriptionBenchmarkTests.selectedPresets(from: " , ")) { error in
            XCTAssertTrue(String(describing: error).contains("contains no presets"))
        }
    }

    func testSecondsConvertsDurationComponents() {
        XCTAssertEqual(TranscriptionBenchmarkTests.seconds(.zero), 0, accuracy: 1e-12)
        XCTAssertEqual(TranscriptionBenchmarkTests.seconds(Duration.nanoseconds(1_500_000_000)),
                       1.5,
                       accuracy: 1e-9)
        XCTAssertEqual(TranscriptionBenchmarkTests.seconds(Duration.seconds(2) + Duration.nanoseconds(500_000_000)),
                       2.5,
                       accuracy: 1e-9)
    }

    func testCharacterErrorRateNormalizesAndUsesLevenshteinDistance() throws {
        XCTAssertEqual(try XCTUnwrap(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "Hello, world!",
            reference: "hello world")),
            0,
            accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "abce",
            reference: "abcd")),
            0.25,
            accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "Привет, мир!",
            reference: "привет мир")),
            0,
            accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "kitten",
            reference: "sitting")),
            3.0 / 7.0,
            accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "",
            reference: "abc")),
            1.0,
            accuracy: 1e-12)
        XCTAssertNil(TranscriptionBenchmarkTests.characterErrorRate(
            hypothesis: "anything",
            reference: " ... "))
    }

    func testPruneReportsKeepsNewestTenAndOtherFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-benchmark-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for index in 0..<12 {
            let name = String(format: "benchmark-20240101-%06d.json", index)
            try Data("{}".utf8).write(to: directory.appendingPathComponent(name))
        }
        let otherURL = directory.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: otherURL)

        TranscriptionBenchmarkTests.pruneReports(in: directory, keeping: 10)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("benchmark-") && $0.hasSuffix(".json") }
            .sorted()
        XCTAssertEqual(remaining.count, 10)
        XCTAssertEqual(remaining.first, String(format: "benchmark-20240101-%06d.json", 2))
        XCTAssertEqual(remaining.last, String(format: "benchmark-20240101-%06d.json", 11))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherURL.path))
    }
}
