import Foundation

/// State shown in Settings for the Ollama model picker.
enum OllamaTagsViewState: Equatable {
    case idle
    case loading
    case models([String])
    case noModels
    case notRunning
    case malformed
    case invalidURL
    case failed(String)
}

/// Result of querying Ollama's `/api/tags` endpoint.
enum OllamaTagsOutcome: Equatable {
    case models([String])
    case noModels
    case notRunning
    case malformed
    case failed(String)
}

/// Result of parsing an `/api/tags` response body.
enum OllamaTagsParseResult: Equatable {
    case models([String])
    case noModels
    case malformed
}

/// Pure model-name validation shared by the Settings picker and tests.
/// Mirrors validate_ollama_model() in src/postprocess.c: trim edge ASCII
/// whitespace, non-empty, <=128 UTF-8 bytes, no control characters.
enum OllamaModelName {
    static let maxBytes = 128

    static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: asciiWhitespace)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxBytes else { return nil }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        return trimmed
    }

    static func isValid(_ raw: String) -> Bool {
        normalized(raw) != nil
    }

    private static let asciiWhitespace = CharacterSet(charactersIn: " \t\r\n\u{0B}\u{0C}")
}

/// Pure loopback-only Ollama endpoint validation and URL builders.
/// Mirrors ollama_base_url_valid() in src/postprocess.c: `http://` plus
/// 127.0.0.1, localhost or bracketed `[::1]`, optional port, and no
/// path/query/fragment/userinfo. Bare/unbracketed IPv6 (including `::1`) is
/// rejected consistently with the helper.
enum OllamaEndpoint {
    static let defaultBaseURL = "http://127.0.0.1:11434"

    static func validateBaseURL(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        let prefix = Array("http://".utf8)
        guard bytes.count > prefix.count, bytes.count <= 512,
              Array(bytes.prefix(prefix.count)) == prefix else {
            return nil
        }
        let auth = Array(bytes[prefix.count...])
        guard !auth.isEmpty else { return nil }
        for byte in auth {
            if byte <= 0x20 || byte == 0x7F {
                return nil
            }
            switch byte {
            case UInt8(ascii: "/"), UInt8(ascii: "?"), UInt8(ascii: "#"),
                 UInt8(ascii: "@"), UInt8(ascii: "\\"):
                return nil
            default:
                break
            }
        }

        func isLocalhost(_ host: [UInt8]) -> Bool {
            host.count == 9 && String(decoding: host, as: UTF8.self).lowercased() == "localhost"
        }
        func isIPv4Loopback(_ host: [UInt8]) -> Bool {
            host == Array("127.0.0.1".utf8)
        }
        func isValidPort(_ port: [UInt8]) -> Bool {
            guard !port.isEmpty, port.count <= 5 else { return false }
            var value: UInt32 = 0
            for byte in port {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else {
                    return false
                }
                value = value * 10 + UInt32(byte - UInt8(ascii: "0"))
            }
            return value >= 1 && value <= 65535
        }

        if auth[0] == UInt8(ascii: "[") {
            guard let closeIndex = auth.firstIndex(of: UInt8(ascii: "]")) else {
                return nil
            }
            let host = Array(auth[1..<closeIndex])
            guard host == Array("::1".utf8) else { return nil }
            let rest = Array(auth[(closeIndex + 1)...])
            if rest.isEmpty { return raw }
            guard rest.count >= 2, rest[0] == UInt8(ascii: ":") else { return nil }
            return isValidPort(Array(rest.dropFirst())) ? raw : nil
        }

        let colonIndices = auth.enumerated()
            .filter { $0.element == UInt8(ascii: ":") }
            .map(\.offset)
        guard colonIndices.count <= 1 else { return nil }
        let host: [UInt8]
        let port: [UInt8]?
        if let colonIndex = colonIndices.first {
            host = Array(auth[..<colonIndex])
            port = Array(auth[(colonIndex + 1)...])
        } else {
            host = auth
            port = nil
        }
        guard isLocalhost(host) || isIPv4Loopback(host) else { return nil }
        if let port {
            return isValidPort(port) ? raw : nil
        }
        return raw
    }

    static func baseURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let override = environment["SMERSH_OLLAMA_URL"], !override.isEmpty {
            return validateBaseURL(override)
        }
        return defaultBaseURL
    }

    static func tagsURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let base = baseURL(environment: environment) else { return nil }
        return URL(string: base + "/api/tags")
    }

    static func chatURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let base = baseURL(environment: environment) else { return nil }
        return URL(string: base + "/api/chat")
    }
}

/// Pure parser for Ollama `/api/tags` JSON (`models[].name`).
enum OllamaTagsParser {
    static let maxModels = 512

    static func parse(_ data: Data) -> OllamaTagsParseResult {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = object as? [String: Any] else {
            return .malformed
        }
        if let error = root["error"], !(error is NSNull) {
            return .malformed
        }
        guard let rawModels = root["models"] as? [Any] else {
            return .malformed
        }
        guard rawModels.count <= maxModels else {
            return .malformed
        }
        var names: [String] = []
        var seen = Set<String>()
        for entry in rawModels {
            guard let dict = entry as? [String: Any],
                  let rawName = dict["name"] as? String,
                  let name = OllamaModelName.normalized(rawName) else {
                continue
            }
            if seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names.isEmpty ? .noModels : .models(names)
    }
}

/// Response body cap for `/api/tags`: Ollama's model list is tiny, and the
/// cap prevents unbounded local memory from a misbehaving listener.
enum OllamaTagsBodyLimit {
    static let maxBytes = 1024 * 1024

    static func exceeds(contentLength: Int64?) -> Bool {
        guard let contentLength else { return false }
        return contentLength > Int64(maxBytes)
    }
}

/// Bounded body accumulator for `/api/tags`.
struct OllamaTagsBodyBuffer {
    private(set) var data = Data()

    /// Appends a chunk; returns false when the cap would be exceeded.
    mutating func append(_ chunk: Data) -> Bool {
        if data.count + chunk.count > OllamaTagsBodyLimit.maxBytes {
            return false
        }
        data.append(chunk)
        return true
    }
}

/// Short-timeout loopback `/api/tags` fetch used by Settings. Discovery is
/// read-only: Smersh never pulls or deletes Ollama models.
enum OllamaTagsClient {
    static let defaultTimeout: TimeInterval = 2.0

    static func fetch(url: URL,
                      timeout: TimeInterval = defaultTimeout,
                      completion: @escaping (OllamaTagsOutcome) -> Void) -> URLSessionDataTask {
        let request = OllamaTagsRequest(completion: completion)
        return request.start(url: url, timeout: timeout)
    }
}

final class OllamaTagsRequest: NSObject, URLSessionDataDelegate {
    private let completion: (OllamaTagsOutcome) -> Void
    private var buffer = OllamaTagsBodyBuffer()
    private var response: HTTPURLResponse?
    private var oversized = false
    private var finished = false

    init(completion: @escaping (OllamaTagsOutcome) -> Void) {
        self.completion = completion
    }

    func start(url: URL, timeout: TimeInterval) -> URLSessionDataTask {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: url)
        task.resume()
        return task
    }

    /// Refuse redirects: `/api/tags` is a loopback GET and must never bounce
    /// to another URL. Returning nil in `completionHandler` tells URLSession
    /// not to follow the Location header.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            self.response = http
            if OllamaTagsBodyLimit.exceeds(contentLength: http.expectedContentLength) {
                oversized = true
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !oversized else { return }
        if !buffer.append(data) {
            oversized = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        finished = true
        defer { session.finishTasksAndInvalidate() }
        if oversized {
            completion(.malformed)
            return
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .timedOut, .networkConnectionLost,
                 .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed:
                completion(.notRunning)
            default:
                completion(.failed(urlError.localizedDescription))
            }
            return
        }
        if let error = error {
            completion(.failed(error.localizedDescription))
            return
        }
        guard let http = response else {
            completion(.malformed)
            return
        }
        guard http.statusCode == 200 else {
            completion(.failed("HTTP \(http.statusCode)"))
            return
        }
        switch OllamaTagsParser.parse(buffer.data) {
        case .models(let names):
            completion(.models(names))
        case .noModels:
            completion(.noModels)
        case .malformed:
            completion(.malformed)
        }
    }
}

/// Pure, Foundation-only state machine behind `OllamaSettingsModel`. Fetching
/// is injected so tests can drive every outcome deterministically without
/// network access; stale callbacks are suppressed by a per-request token.
final class OllamaSettingsController {
    typealias Fetch = (URL, @escaping (OllamaTagsOutcome) -> Void) -> (() -> Void)?

    private let environment: [String: String]
    private let fetch: Fetch
    private var token = UUID()
    private var cancelCurrent: (() -> Void)?
    var onStatusChange: ((OllamaTagsViewState) -> Void)?

    private(set) var status: OllamaTagsViewState = .idle {
        didSet {
            if oldValue != status {
                onStatusChange?(status)
            }
        }
    }

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         fetch: @escaping Fetch) {
        self.environment = environment
        self.fetch = fetch
    }

    func refresh() {
        cancel()
        let newToken = UUID()
        token = newToken
        guard let url = OllamaEndpoint.tagsURL(environment: environment) else {
            status = .invalidURL
            return
        }
        status = .loading
        cancelCurrent = fetch(url) { [weak self] outcome in
            guard let self, self.token == newToken else { return }
            switch outcome {
            case .models(let names):
                self.status = .models(names)
            case .noModels:
                self.status = .noModels
            case .notRunning:
                self.status = .notRunning
            case .malformed:
                self.status = .malformed
            case .failed(let detail):
                self.status = .failed(detail)
            }
        }
    }

    func cancel() {
        cancelCurrent?()
        cancelCurrent = nil
        token = UUID()
        status = .idle
    }

    /// Production fetch: URLSession result is delivered on the main queue.
    static func sessionFetch(url: URL,
                             completion: @escaping (OllamaTagsOutcome) -> Void) -> (() -> Void)? {
        let task = OllamaTagsClient.fetch(url: url, timeout: OllamaTagsClient.defaultTimeout) { outcome in
            DispatchQueue.main.async { completion(outcome) }
        }
        return { task.cancel() }
    }
}

/// Pure helpers for the Settings Ollama section: when to query (off by
/// default, so disabled settings never touch the network) and how saved and
/// discovered model names combine in the picker.
enum OllamaSettingsPolicy {
    static func shouldInspect(enabled: Bool, provider: String) -> Bool {
        enabled && provider == "ollama"
    }

    /// True when Ollama post-processing is enabled but rules-based cleanup is
    /// the effective fallback: no valid model is selected, or Ollama is not
    /// running/unavailable/failing/has no models, or the selected model is
    /// missing from the discovered list.
    static func usesRulesFallback(enabled: Bool,
                                  provider: String,
                                  savedModel: String,
                                  status: OllamaTagsViewState) -> Bool {
        guard enabled && provider == "ollama" else { return false }
        guard let saved = OllamaModelName.normalized(savedModel) else { return true }
        switch status {
        case .models(let names):
            return !names.contains(saved)
        case .noModels, .notRunning, .malformed, .invalidURL, .failed:
            return true
        case .idle, .loading:
            return false
        }
    }
}

enum OllamaModelList {
    static func options(discovered: [String], saved: String) -> [String] {
        var names = discovered
        if !saved.isEmpty && !names.contains(saved) {
            names.insert(saved, at: 0)
        }
        return names
    }

    static func savedModelMissing(saved: String, status: OllamaTagsViewState) -> Bool {
        guard !saved.isEmpty else { return false }
        switch status {
        case .models(let names):
            let normalized = OllamaModelName.normalized(saved)
            return !names.contains(saved) && !(normalized.map { names.contains($0) } ?? false)
        case .noModels:
            return true
        default:
            return false
        }
    }
}
