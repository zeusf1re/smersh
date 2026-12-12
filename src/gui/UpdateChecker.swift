import Foundation
import AppKit

struct UpdateInfo: Equatable {
    var version: String
    var url: URL
    var notes: String
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(UpdateInfo)
    case failed(String)
}

extension AppModel {
    private static let lastCheckKey = "smersh.lastUpdateCheck"

    func checkForUpdates(manual: Bool) {
        if !manual, config.updateCheck == 0 { return }
        guard updateState != .checking else { return }

        if !manual,
           let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 60 * 60 {
            return
        }

        updateState = .checking
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/zeusf1re/smersh/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.updateState = manual ? .failed(error.localizedDescription) : .idle
                    return
                }
                guard let data,
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = object["tag_name"] as? String,
                      let urlString = object["html_url"] as? String,
                      let url = URL(string: urlString) else {
                    self.updateState = .failed(self.t("Не удалось проверить обновления."))
                    return
                }
                UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                if Self.isVersion(latest, newerThan: self.version) {
                    self.updateState = .available(UpdateInfo(
                        version: latest,
                        url: url,
                        notes: object["body"] as? String ?? ""))
                } else {
                    self.updateState = .upToDate
                }
            }
        }.resume()
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let left = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let right = current.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    func openUpdatePage() {
        guard case let .available(info) = updateState else { return }
        NSWorkspace.shared.open(info.url)
    }
}
