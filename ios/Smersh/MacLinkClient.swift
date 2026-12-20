import Foundation

struct MacServerStatus: Equatable {
    let name: String
    let version: String
    let busy: Bool
}

enum MacLinkError: Error, Equatable {
    case invalidURL
    case unauthorized
    case emptyResponse
    case connection(String)
    case server(Int, String)
    case transcriptionFailed(String)
    case invalidResponse
}

struct MacLinkClient {
    let baseURL: URL
    let token: String
    let session: URLSession

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 900
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    init(baseURL: URL, token: String, session: URLSession = MacLinkClient.defaultSession) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    static func normalizeBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        if components.path == "/" {
            components.path = ""
        } else if components.path.hasSuffix("/") {
            components.path = String(components.path.dropLast())
        }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func endpoint(_ path: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let basePath = components.path
        let prefix = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        components.path = prefix + path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

    func status() async throws -> MacServerStatus {
        try await fetchStatus(timeout: 12)
    }

    /// Short, bounded `GET /v1/status` used to decide between Mac and local
    /// transcription. Does not change the longer `status()`/`transcribe()` timeouts.
    func probe(timeout: TimeInterval) async throws -> MacServerStatus {
        try await fetchStatus(timeout: timeout)
    }

    private func fetchStatus(timeout: TimeInterval) async throws -> MacServerStatus {
        guard let url = endpoint("/v1/status") else { throw MacLinkError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw MacLinkError.connection(error.localizedDescription)
        } catch {
            throw MacLinkError.connection(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MacLinkError.invalidResponse
        }
        if http.statusCode == 401 {
            throw MacLinkError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.serverErrorMessage(from: data)
            throw MacLinkError.server(http.statusCode, message)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = object["ok"] as? Bool, ok else {
            throw MacLinkError.invalidResponse
        }
        return MacServerStatus(name: object["name"] as? String ?? "Mac",
                               version: object["version"] as? String ?? "",
                               busy: object["busy"] as? Bool ?? false)
    }

    func transcribe(fileURL: URL, language: String, filename: String) async throws -> String {
        var query: [URLQueryItem] = []
        let trimmedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLanguage.isEmpty {
            query.append(URLQueryItem(name: "lang", value: trimmedLanguage))
        }
        query.append(URLQueryItem(name: "format", value: "txt"))
        guard let url = endpoint("/v1/transcribe", queryItems: query) else {
            throw MacLinkError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 900
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(filename, forHTTPHeaderField: "X-Filename")
        let ext = (filename as NSString).pathExtension.lowercased()
        request.setValue(Self.contentType(for: ext), forHTTPHeaderField: "Content-Type")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, fromFile: fileURL)
        } catch let error as URLError {
            throw MacLinkError.connection(error.localizedDescription)
        } catch {
            throw MacLinkError.connection(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MacLinkError.invalidResponse
        }
        if http.statusCode == 401 {
            throw MacLinkError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.serverErrorMessage(from: data)
            if http.statusCode == 422 {
                throw MacLinkError.transcriptionFailed(message)
            }
            throw MacLinkError.server(http.statusCode, message)
        }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw MacLinkError.emptyResponse
        }
        return text
    }

    private static func contentType(for ext: String) -> String {
        switch ext {
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "ogg": return "audio/ogg"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "audio/mp4"
        }
    }

    private static func serverErrorMessage(from data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["error"] as? String else {
            return ""
        }
        return message
    }

    static func message(for error: Error, setting: String) -> String {
        func t(_ key: String) -> String { Localizer.t(key, setting) }
        if let error = error as? MacLinkError {
            switch error {
            case .invalidURL:
                return t("Некорректный адрес Mac.")
            case .unauthorized:
                return t("Неверный токен. Проверьте токен в настройках Smersh на Mac.")
            case .emptyResponse:
                return t("Пустой ответ от Mac.")
            case .connection:
                return t("Mac недоступен. Проверьте Wi-Fi и Wi-Fi link на Mac.")
            case .server(let code, _):
                return String(format: t("Сервер Mac вернул ошибку %d."), code)
            case .transcriptionFailed:
                return t("Распознавание на Mac не удалось.")
            case .invalidResponse:
                return t("Некорректный ответ Mac.")
            }
        }
        return error.localizedDescription
    }
}
