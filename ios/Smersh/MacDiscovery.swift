import Foundation

struct DiscoveredMac: Identifiable, Equatable {
    let id: String
    var name: String
    var urlString: String?
}

final class MacDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published private(set) var macs: [DiscoveredMac] = []
    @Published private(set) var isSearching = false
    @Published private(set) var didSearchFail = false

    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]

    override init() {
        super.init()
        browser.delegate = self
    }

    func start() {
        stop()
        macs = []
        didSearchFail = false
        isSearching = true
        browser.searchForServices(ofType: "_smersh._tcp.", inDomain: "local.")
    }

    func stop() {
        browser.stop()
        for service in services.values {
            service.stop()
        }
        services.removeAll()
        isSearching = false
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService,
                           moreComing: Bool) {
        services[service.name] = service
        if !macs.contains(where: { $0.id == service.name }) {
            macs.append(DiscoveredMac(id: service.name, name: service.name, urlString: nil))
            macs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService,
                           moreComing: Bool) {
        services.removeValue(forKey: service.name)
        macs.removeAll { $0.id == service.name }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser,
                           didNotSearch errorDict: [String: NSNumber]) {
        isSearching = false
        didSearchFail = true
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        isSearching = false
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0 else { return }
        var host = sender.hostName ?? ""
        if host.hasSuffix(".") {
            host.removeLast()
        }
        if host.isEmpty, let address = sender.addresses?.first,
           let ip = Self.ipAddress(from: address) {
            host = ip
        }
        guard !host.isEmpty else { return }
        let scheme = "http"
        let urlString = "\(scheme)://\(host):\(sender.port)"
        if let index = macs.firstIndex(where: { $0.id == sender.name }) {
            macs[index].urlString = urlString
        } else {
            macs.append(DiscoveredMac(id: sender.name, name: sender.name, urlString: urlString))
            macs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        // Keep the service listed; the user can still enter the URL manually.
    }

    private static func ipAddress(from data: Data) -> String? {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            let family = base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family
            guard family == sa_family_t(AF_INET) || family == sa_family_t(AF_INET6) else {
                return nil
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(base.assumingMemoryBound(to: sockaddr.self),
                                     socklen_t(data.count),
                                     &host, socklen_t(host.count),
                                     nil, 0, NI_NUMERICHOST)
            guard result == 0 else { return nil }
            return String(cString: host)
        }
    }
}
