import Foundation

/// Finds phones with Wireless debugging on through macOS Bonjour.
///
/// adb has its own discovery (`adb mdns services`), but a long-running adb server can stop seeing
/// phones, for example after the Mac changes networks. `adb pair` and `adb connect` still work with
/// a plain address, so we look the address up ourselves. Main thread only.
final class PhoneFinder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    enum Kind: String, CaseIterable {
        case pairing = "_adb-tls-pairing._tcp."
        case connect = "_adb-tls-connect._tcp."
    }

    struct Found: Equatable {
        var name: String
        var address: String   // "ip:port"
    }

    private var browsers: [Kind: NetServiceBrowser] = [:]
    private var services: [NetService] = []

    func start() {
        guard browsers.isEmpty else { return }
        for kind in Kind.allCases {
            let b = NetServiceBrowser()
            b.delegate = self
            browsers[kind] = b
            b.searchForServices(ofType: kind.rawValue, inDomain: "local.")
        }
    }

    func stop() {
        for b in browsers.values { b.delegate = nil; b.stop() }
        browsers = [:]
        for s in services { s.delegate = nil; s.stop() }
        services = []
    }

    /// Phones whose address is known right now.
    func found(_ kind: Kind) -> [Found] {
        services.filter { $0.type == kind.rawValue }.compactMap { s in
            Self.ipv4(s).map { Found(name: s.name, address: "\($0):\(s.port)") }
        }
    }

    private static func ipv4(_ s: NetService) -> String? {
        guard s.port > 0 else { return nil }
        for data in s.addresses ?? [] {
            let ip: String? = data.withUnsafeBytes { raw in
                guard raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
                var sin = raw.loadUnaligned(as: sockaddr_in.self)
                guard sin.sin_family == sa_family_t(AF_INET) else { return nil }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(buf.count)) != nil else { return nil }
                return String(cString: buf)
            }
            if let ip { return ip }
        }
        return nil
    }

    // MARK: NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 10)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0 == service }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // Usually the Local Network permission. Forget the browsers so the next start() tries again.
        stop()
    }
}
