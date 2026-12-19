import Foundation
import Security

struct PairedMac: Equatable {
    var name: String
    var baseURL: URL
    var token: String
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var date: Date = Date()
    var text: String
    var language: String
    var macName: String?
}

final class HistoryStore {
    let fileURL: URL
    private let limit = 100

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                         in: .userDomainMask).first!
            .appendingPathComponent("Smersh", isDirectory: true)
        fileURL = base.appendingPathComponent("history.json")
    }

    func load() -> [HistoryItem] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) else {
            return []
        }
        let sorted = decoded.sorted { $0.date > $1.date }
        return Array(sorted.prefix(limit))
    }

    func save(_ items: [HistoryItem]) {
        let trimmed = Array(items.sorted { $0.date > $1.date }.prefix(limit))
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

enum KeychainStore {
    private static let service = "com.smersh.ios"
    private static let account = "mac-token"

    static func saveToken(_ token: String) {
        deleteToken()
        guard !token.isEmpty, let data = token.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
