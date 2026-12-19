import Foundation
import Network
import Darwin

struct LocalServerConfig: Equatable {
    var port: UInt16
    var token: String
    var version: String
    var name: String
    var defaultLang: String
    var cliURL: URL
}

@MainActor
final class LocalServer: ObservableObject {
    static let shared = LocalServer()

    enum State: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    @Published private(set) var state: State = .off
    @Published private(set) var addresses: [String] = []
    @Published private(set) var port: UInt16 = 8787
    @Published private(set) var busy = false

    private var core: LocalServerCore?
    private var config: LocalServerConfig?
    private var generation = UUID()

    private init() {}

    func configure(enabled: Bool, port: UInt16, token: String,
                   version: String, name: String, defaultLang: String,
                   cliURL: URL) {
        let safePort = port >= 1024 ? port : 8787
        self.port = safePort
        guard enabled else {
            stopCore()
            config = nil
            return
        }
        let newConfig = LocalServerConfig(port: safePort, token: token,
                                          version: version, name: name,
                                          defaultLang: defaultLang, cliURL: cliURL)
        let isFailed: Bool
        if case .failed = state { isFailed = true } else { isFailed = false }
        if !isFailed, let current = config, let existing = core,
           current.port == newConfig.port,
           current.token == newConfig.token,
           current.version == newConfig.version,
           current.name == newConfig.name,
           current.cliURL == newConfig.cliURL {
            config = newConfig
            existing.updateDefaultLanguage(defaultLang)
            if state == .running {
                refreshAddresses()
            }
            return
        }
        stopCore()
        config = newConfig
        startCore(newConfig)
    }

    func stop() {
        stopCore()
        config = nil
    }

    func refreshAddresses() {
        let found = localIPv4Addresses()
        addresses = found.map { "http://\($0):\(port)" }
    }

    private func startCore(_ cfg: LocalServerConfig) {
        state = .starting
        busy = false
        addresses = []
        let token = UUID()
        generation = token
        do {
            let core = try LocalServerCore(
                config: cfg,
                onState: { [weak self] coreState in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        switch coreState {
                        case .ready:
                            self.state = .running
                            self.refreshAddresses()
                        case .failed(let message):
                            self.state = .failed(message)
                            self.addresses = []
                        }
                    }
                },
                onBusy: { [weak self] busy in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        self.busy = busy
                    }
                }
            )
            self.core = core
            core.start()
        } catch {
            state = .failed(error.localizedDescription)
            addresses = []
        }
    }

    private func stopCore() {
        generation = UUID()
        core?.stop()
        core = nil
        busy = false
        state = .off
        addresses = []
    }
}

private enum CoreState {
    case ready
    case failed(String)
}

private struct TranscribeOutcome {
    let ok: Bool
    let text: String
    let error: String?
}

private enum ListenerState {
    case ready
    case failed(String)
}

private final class LocalServerCore {
    private var config: LocalServerConfig
    private let listener: NWListener
    private let listenerQueue: DispatchQueue
    private let transcribeQueue: DispatchQueue
    private let lock = NSLock()
    private let onState: (CoreState) -> Void
    private let onBusy: (Bool) -> Void
    private var connections: [UUID: HTTPConnection] = [:]
    private var pendingJobs = 0
    private var stopped = false

    init(config: LocalServerConfig,
         onState: @escaping (CoreState) -> Void,
         onBusy: @escaping (Bool) -> Void) throws {
        self.config = config
        self.onState = onState
        self.onBusy = onBusy
        listenerQueue = DispatchQueue(label: "com.smersh.server.listener", qos: .userInitiated)
        transcribeQueue = DispatchQueue(label: "com.smersh.server.transcribe", qos: .userInitiated)
        guard let nwPort = NWEndpoint.Port(rawValue: config.port) else {
            throw NSError(domain: "SmershLink", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid port"])
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: nwPort)
        let serviceName = "Smersh (\(config.name))"
        listener.service = NWListener.Service(name: serviceName,
                                               type: "_smersh._tcp",
                                               domain: nil,
                                               txtRecord: nil)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            self?.handleListenerState(state)
        }
    }

    func start() {
        listener.start(queue: listenerQueue)
    }

    func stop() {
        lock.lock()
        stopped = true
        let active = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        listener.cancel()
        for connection in active {
            connection.cancel()
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            onState(.ready)
        case .failed(let error):
            onState(.failed(error.localizedDescription))
        case .waiting(let error):
            onState(.failed(error.localizedDescription))
        case .cancelled:
            break
        case .setup:
            break
        @unknown default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else {
            connection.cancel()
            return
        }
        let id = UUID()
        let queue = DispatchQueue(label: "com.smersh.server.conn.\(id.uuidString)",
                                  qos: .userInitiated)
        let http = HTTPConnection(connection: connection, queue: queue, core: self, id: id)
        lock.lock()
        connections[id] = http
        lock.unlock()
        connection.start(queue: queue)
        http.start()
    }

    fileprivate func removeConnection(_ id: UUID) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }

    fileprivate func token() -> String {
        lock.lock()
        defer { lock.unlock() }
        return config.token
    }

    fileprivate func defaultLanguage() -> String {
        lock.lock()
        defer { lock.unlock() }
        return config.defaultLang
    }

    fileprivate func healthFields() -> (version: String, name: String) {
        lock.lock()
        defer { lock.unlock() }
        return (config.version, config.name)
    }

    fileprivate func isBusy() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingJobs > 0
    }

    func updateDefaultLanguage(_ lang: String) {
        lock.lock()
        config.defaultLang = lang
        lock.unlock()
    }

    fileprivate func updateBusy(_ delta: Int) {
        lock.lock()
        pendingJobs = max(0, pendingJobs + delta)
        let busy = pendingJobs > 0
        lock.unlock()
        onBusy(busy)
    }

    fileprivate func transcribe(inputURL: URL, language: String, format: String,
                                completion: @escaping (TranscribeOutcome) -> Void) {
        updateBusy(1)
        transcribeQueue.async { [weak self] in
            guard let self else { return }
            let outcome = self.runCLI(inputURL: inputURL, language: language, format: format)
            self.updateBusy(-1)
            completion(outcome)
        }
    }

    private func runCLI(inputURL: URL, language: String, format: String) -> TranscribeOutcome {
        let cliFormat = format == "json" ? "txt" : format
        let fileManager = FileManager.default
        let outputURL = fileManager.temporaryDirectory
            .appendingPathComponent("smersh-net-\(UUID().uuidString).out")
        fileManager.createFile(atPath: outputURL.path, contents: nil)
        guard let outputHandle = try? FileHandle(forWritingTo: outputURL) else {
            try? fileManager.removeItem(at: inputURL)
            return TranscribeOutcome(ok: false, text: "", error: "could not create temporary output")
        }

        let process = Process()
        process.executableURL = config.cliURL
        process.arguments = ["transcribe", inputURL.path,
                             "--lang", language,
                             "--format", cliFormat,
                             "--stdout"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputHandle
        process.standardError = FileHandle.nullDevice

        var runError: Error?
        do {
            try process.run()
        } catch {
            runError = error
        }
        if runError == nil {
            process.waitUntilExit()
        }
        try? outputHandle.closeFile()
        defer {
            try? fileManager.removeItem(at: outputURL)
            try? fileManager.removeItem(at: inputURL)
        }

        if let runError {
            return TranscribeOutcome(ok: false, text: "",
                                     error: "could not start transcriber: \(runError.localizedDescription)")
        }
        if process.terminationStatus != 0 {
            return TranscribeOutcome(ok: false, text: "", error: "transcription failed")
        }
        guard let data = try? Data(contentsOf: outputURL), !data.isEmpty else {
            return TranscribeOutcome(ok: false, text: "", error: "no speech recognized")
        }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return TranscribeOutcome(ok: false, text: "", error: "no speech recognized")
        }
        if Self.isNoiseTranscript(text) {
            return TranscribeOutcome(ok: false, text: "", error: "no speech recognized")
        }
        return TranscribeOutcome(ok: true, text: text, error: nil)
    }

    private static func isNoiseTranscript(_ text: String) -> Bool {
        if text.rangeOfCharacter(from: .alphanumerics) == nil {
            return true
        }
        if text.hasPrefix("[") && text.hasSuffix("]") {
            return true
        }
        let lowered = text.lowercased()
        let known: Set<String> = [
            "[blank_audio]", "(music)", "[music]", "[музыка]", "[аплодисменты]",
            "продолжение следует...", "продолжение следует",
            "субтитры создавал dimatorzok", "субтитры делал dimatorzok",
            "субтитры создал dimatorzok", "редактор субтитров а.синецкая",
            "корректор а.синецкая", "спасибо за просмотр!", "спасибо за просмотр",
            "подписывайтесь на канал", "amara.org", "www.amara.org",
        ]
        return known.contains(lowered)
    }
}

private final class HTTPConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var core: LocalServerCore?
    private let id: UUID

    private var headerBuffer = Data()
    private var headerParsed = false
    private var method = ""
    private var target = ""
    private var headers: [String: String] = [:]

    private var awaitingBody = false
    private var contentLength = 0
    private var bodyWritten = 0
    private var bodyURL: URL?
    private var bodyHandle: FileHandle?

    private var responded = false
    private var finished = false
    private var cancelled = false

    init(connection: NWConnection, queue: DispatchQueue,
         core: LocalServerCore, id: UUID) {
        self.connection = connection
        self.queue = queue
        self.core = core
        self.id = id
    }

    func start() {
        receive()
    }

    func cancel() {
        cancelled = true
        connection.cancel()
        queue.async { [weak self] in
            self?.cleanupBody(removeFile: true)
        }
    }

    private func receive() {
        guard !responded, !cancelled else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.failConnection(error.localizedDescription)
                return
            }
            if let data, !data.isEmpty {
                let keepReading = self.consume(data)
                if !keepReading {
                    return
                }
            }
            if isComplete {
                if !self.responded {
                    self.sendError(400, "incomplete request")
                }
                return
            }
            self.receive()
        }
    }

    private func failConnection(_ message: String) {
        if !responded {
            sendError(500, message)
        } else {
            cleanupBody(removeFile: true)
            connection.cancel()
        }
    }

    private func consume(_ data: Data) -> Bool {
        if !headerParsed {
            headerBuffer.append(data)
            let marker = Data([0x0D, 0x0A, 0x0D, 0x0A])
            guard let range = headerBuffer.range(of: marker) else {
                if headerBuffer.count > 64 * 1024 {
                    sendError(431, "request headers too large")
                    return false
                }
                return true
            }
            let headerData = headerBuffer.subdata(in: 0..<range.lowerBound)
            let leftover = headerBuffer.subdata(in: range.upperBound..<headerBuffer.count)
            headerBuffer.removeAll(keepingCapacity: false)
            guard parseHeaders(headerData) else { return false }
            headerParsed = true
            let routeResult = beginRequest()
            if !routeResult || responded {
                return false
            }
            if !leftover.isEmpty {
                return consumeBody(leftover)
            }
            return true
        }
        if awaitingBody {
            return consumeBody(data)
        }
        return !responded
    }

    private func parseHeaders(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            sendError(400, "invalid request headers")
            return false
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            sendError(400, "invalid request line")
            return false
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3 else {
            sendError(400, "invalid request line")
            return false
        }
        method = String(parts[0]).uppercased()
        target = String(parts[1])
        let version = String(parts[2])
        guard version.hasPrefix("HTTP/1.") else {
            sendError(505, "HTTP version not supported")
            return false
        }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }
        if let transfer = headers["transfer-encoding"], !transfer.isEmpty,
           transfer.lowercased() != "identity" {
            sendError(400, "chunked request bodies are not supported")
            return false
        }
        return true
    }

    private func parsedTarget() -> (path: String, query: [String: String])? {
        guard let components = URLComponents(string: target) else { return nil }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value {
                query[item.name] = value
            }
        }
        return (components.path, query)
    }

    private func authenticated() -> Bool {
        guard let core else { return false }
        let expected = core.token()
        guard !expected.isEmpty else { return false }
        if let auth = headers["authorization"] {
            let trimmed = auth.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let supplied = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
                return supplied == expected
            }
        }
        if let supplied = headers["x-smersh-token"]?.trimmingCharacters(in: .whitespaces) {
            return supplied == expected
        }
        return false
    }

    /// Returns true when a request body is expected next.
    private func beginRequest() -> Bool {
        guard let parsed = parsedTarget() else {
            sendError(400, "invalid request target")
            return false
        }
        let path = parsed.path
        let known = ["/health", "/v1/status", "/v1/transcribe"]
        if known.contains(path) {
            if path == "/health" && method != "GET" {
                sendError(405, "method not allowed")
                return false
            }
            if path == "/v1/status" && method != "GET" {
                sendError(405, "method not allowed")
                return false
            }
            if path == "/v1/transcribe" && method != "POST" {
                sendError(405, "method not allowed")
                return false
            }
        } else {
            sendError(404, "not found")
            return false
        }

        if path == "/health" {
            sendHealth()
            return false
        }
        guard authenticated() else {
            sendError(401, "unauthorized")
            return false
        }
        if path == "/v1/status" {
            sendStatus()
            return false
        }

        // POST /v1/transcribe
        guard let core else {
            sendError(500, "server unavailable")
            return false
        }
        guard let lengthText = headers["content-length"],
              let length = Int(lengthText), length > 0,
              length <= 1024 * 1024 * 1024 else {
            sendError(400, "valid Content-Length is required")
            return false
        }
        let language = (parsed.query["lang"] ?? core.defaultLanguage())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard validLanguage(language) else {
            sendError(400, "invalid lang")
            return false
        }
        let format = (parsed.query["format"] ?? "txt").lowercased()
        guard ["txt", "json", "srt", "vtt"].contains(format) else {
            sendError(400, "format must be txt, json, srt or vtt")
            return false
        }
        let ext = uploadExtension()
        guard ["wav", "mp3", "flac", "ogg", "m4a", "mp4", "mov", "m4v"].contains(ext) else {
            sendError(415, "unsupported audio or video format")
            return false
        }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("smersh-net-\(UUID().uuidString).\(ext)")
        guard FileManager.default.createFile(atPath: fileURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: fileURL) else {
            sendError(500, "could not create temporary file")
            return false
        }
        contentLength = length
        bodyWritten = 0
        awaitingBody = true
        bodyURL = fileURL
        bodyHandle = handle
        pendingFormat = format
        pendingLanguage = language
        return true
    }

    private var pendingFormat = "txt"
    private var pendingLanguage = "ru"

    private func uploadExtension() -> String {
        if let name = headers["x-filename"], !name.isEmpty {
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty {
                return ext
            }
        }
        let contentType = (headers["content-type"] ?? "")
            .split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        switch contentType {
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        default: return "m4a"
        }
    }

    private func validLanguage(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 16 else { return false }
        for scalar in value.unicodeScalars {
            let allowed = (scalar.value >= 48 && scalar.value <= 57) ||
                          (scalar.value >= 65 && scalar.value <= 90) ||
                          (scalar.value >= 97 && scalar.value <= 122) ||
                          scalar == "-" || scalar == "_"
            if !allowed { return false }
        }
        return true
    }

    private func consumeBody(_ data: Data) -> Bool {
        let remaining = contentLength - bodyWritten
        if remaining <= 0 {
            finishBody()
            return false
        }
        let chunk = data.prefix(min(remaining, data.count))
        guard !chunk.isEmpty else { return true }
        do {
            try bodyHandle?.write(contentsOf: Data(chunk))
        } catch {
            sendError(500, "could not write uploaded file")
            return false
        }
        bodyWritten += chunk.count
        if bodyWritten >= contentLength {
            finishBody()
            return false
        }
        return true
    }

    private func finishBody() {
        guard !responded else { return }
        bodyHandle?.closeFile()
        bodyHandle = nil
        guard let inputURL = bodyURL else {
            sendError(500, "missing upload")
            return
        }
        bodyURL = nil
        awaitingBody = false
        let format = pendingFormat
        let language = pendingLanguage
        guard let core else {
            try? FileManager.default.removeItem(at: inputURL)
            sendError(500, "server unavailable")
            return
        }
        core.transcribe(inputURL: inputURL, language: language, format: format) {
            [weak self] outcome in
            guard let self else { return }
            self.queue.async {
                if outcome.ok {
                    self.sendTranscription(outcome.text, format: format, language: language)
                } else {
                    self.sendJSONError(422, outcome.error ?? "transcription failed")
                }
            }
        }
    }

    private func cleanupBody(removeFile: Bool) {
        try? bodyHandle?.closeFile()
        bodyHandle = nil
        if removeFile, let url = bodyURL {
            try? FileManager.default.removeItem(at: url)
        }
        bodyURL = nil
    }

    private func sendHealth() {
        guard let core else { return }
        let fields = core.healthFields()
        let payload: [String: Any] = [
            "ok": true, "app": "Smersh", "api": 1,
            "version": fields.version, "name": fields.name,
        ]
        sendJSON(200, payload)
    }

    private func sendStatus() {
        guard let core else { return }
        let fields = core.healthFields()
        let payload: [String: Any] = [
            "ok": true, "busy": core.isBusy(),
            "version": fields.version, "name": fields.name,
            "formats": ["txt", "json", "srt", "vtt"],
        ]
        sendJSON(200, payload)
    }

    private func sendTranscription(_ text: String, format: String, language: String) {
        switch format {
        case "json":
            sendJSON(200, ["ok": true, "text": text, "language": language])
        case "srt":
            respond(200, "text/plain; charset=utf-8", Data(text.utf8))
        case "vtt":
            respond(200, "text/vtt; charset=utf-8", Data(text.utf8))
        default:
            respond(200, "text/plain; charset=utf-8", Data(text.utf8))
        }
    }

    private func sendJSON(_ status: Int, _ object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        respond(status, "application/json; charset=utf-8", data)
    }

    private func sendJSONError(_ status: Int, _ message: String) {
        sendJSON(status, ["ok": false, "error": message])
    }

    private func sendError(_ status: Int, _ message: String) {
        sendJSONError(status, message)
    }

    private func respond(_ status: Int, _ contentType: String, _ body: Data) {
        if responded { return }
        responded = true
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 415: reason = "Unsupported Media Type"
        case 422: reason = "Unprocessable Entity"
        case 431: reason = "Request Header Fields Too Large"
        case 500: reason = "Internal Server Error"
        case 505: reason = "HTTP Version Not Supported"
        default: reason = "Error"
        }
        let head = "HTTP/1.1 \(status) \(reason)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n" +
            "Cache-Control: no-store\r\n" +
            "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        let id = self.id
        let core = self.core
        connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            self?.connection.cancel()
            self?.cleanupBody(removeFile: true)
            core?.removeConnection(id)
        })
    }
}

private func localIPv4Addresses() -> [String] {
    var preferred: [String] = []
    var fallback: [String] = []
    var seen = Set<String>()
    var addressPointer: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addressPointer) == 0, let first = addressPointer else {
        return []
    }
    defer { freeifaddrs(addressPointer) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
        defer { cursor = current.pointee.ifa_next }
        let flags = Int32(current.pointee.ifa_flags)
        guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
              flags & IFF_LOOPBACK == 0,
              let address = current.pointee.ifa_addr,
              address.pointee.sa_family == sa_family_t(AF_INET) else {
            continue
        }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(address, socklen_t(address.pointee.sa_len),
                                 &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        guard result == 0 else { continue }
        let ip = String(cString: host)
        if ip.hasPrefix("169.254.") || ip.hasPrefix("127.") {
            continue
        }
        let name = String(cString: current.pointee.ifa_name)
        guard seen.insert(ip).inserted else { continue }
        if name.hasPrefix("en") {
            preferred.append(ip)
        } else if !name.hasPrefix("utun") && !name.hasPrefix("awdl") &&
                  !name.hasPrefix("llw") && !name.hasPrefix("anpi") {
            fallback.append(ip)
        }
    }
    return preferred.isEmpty ? fallback : preferred
}
