import Foundation
import Combine
import Network

struct DiscoveredNAS: Identifiable, Hashable {
    let id: String
    let name: String
    let hostName: String?
    let ipAddress: String?
    let port: Int?

    init(name: String, hostName: String?, ipAddress: String?, port: Int?, id: String? = nil) {
        self.id = id ?? NASHostIdentity.normalizedName(name)
        self.name = name
        self.hostName = hostName
        self.ipAddress = ipAddress
        self.port = port
    }

    /// IP si disponible, sinon nom d’hôte normalisé.
    var connectionHost: String {
        if let ipAddress, !ipAddress.isEmpty { return ipAddress }
        if let hostName, !hostName.isEmpty { return NASHostIdentity.normalizedHost(hostName) }
        return NASHostIdentity.normalizedHost(name + ".local")
    }

    /// Résolution bloquante, à appeler uniquement en arrière-plan.
    func resolvedIP() -> String {
        if let ipAddress, !ipAddress.isEmpty { return ipAddress }
        let addresses = NASHostIdentity.resolvedAddresses(for: connectionHost).sorted()
        return addresses.first(where: { !$0.contains(":") }) ?? addresses.first ?? connectionHost
    }
}

final class NetworkDiscovery: NSObject, ObservableObject {
    @Published private(set) var nas: [DiscoveredNAS] = []

    typealias HostResolver = (String, @escaping (String?) -> Void) -> Void

    private struct Registration {
        let service: NetService
        var resolutionID: UUID
    }

    private let makeBrowser: () -> NetServiceBrowser
    private let resolveHost: HostResolver
    private var browser: NetServiceBrowser?
    private var generation = UUID()
    private var registrations: [String: Registration] = [:]
    private var servicesByKey: [String: DiscoveredNAS] = [:]

    override init() {
        makeBrowser = { NetServiceBrowser() }
        resolveHost = Self.resolveHostAddress
        super.init()
    }

    init(makeBrowser: @escaping () -> NetServiceBrowser, resolveHost: @escaping HostResolver) {
        self.makeBrowser = makeBrowser
        self.resolveHost = resolveHost
        super.init()
    }

    func start() {
        guard browser == nil else { return }
        generation = UUID()
        let browser = makeBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType: "_smb._tcp.", inDomain: "local.")
    }

    func stop() {
        generation = UUID()
        let previousBrowser = browser
        browser = nil
        previousBrowser?.delegate = nil
        previousBrowser?.stop()
        for registration in registrations.values {
            registration.service.delegate = nil
            registration.service.stop()
        }
        registrations.removeAll()
        servicesByKey.removeAll()
        nas = []
    }

    nonisolated private static func resolveHostAddress(_ host: String, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .background).async {
            let addresses = NASHostIdentity.resolvedAddresses(for: host).sorted()
            completion(addresses.first(where: { !$0.contains(":") }) ?? addresses.first)
        }
    }

    /// L’identité Bonjour ne dépend pas du nom d’hôte ou de l’IP résolus.
    private func serviceKey(_ service: NetService) -> String {
        [service.name, service.type, service.domain]
            .map { $0.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .joined(separator: "|")
    }

    private func publishServices() {
        nas = servicesByKey.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func upsert(key: String, name: String, hostName: String?, ipAddress: String?, port: Int?) {
        servicesByKey[key] = DiscoveredNAS(name: name, hostName: hostName, ipAddress: ipAddress, port: port, id: key)
        publishServices()
    }

    private func extractIPv4(_ service: NetService) -> String? {
        guard let addresses = service.addresses else { return nil }
        for data in addresses {
            let ip = data.withUnsafeBytes { bytes -> String? in
                guard bytes.count >= MemoryLayout<sockaddr_in>.size,
                      let base = bytes.baseAddress,
                      base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family == AF_INET else { return nil }
                var address = base.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
                return String(cString: buffer)
            }
            if let ip { return ip }
        }
        return nil
    }
}

extension NetworkDiscovery: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowserWillSearch(_ browser: NetServiceBrowser) {}
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard self.browser === browser else { return }
        stop()
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        guard self.browser === browser else { return }
        stop()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        let key = serviceKey(service)
        if let old = registrations[key]?.service, old !== service {
            old.delegate = nil
            old.stop()
        }
        registrations[key] = Registration(service: service, resolutionID: UUID())
        service.delegate = self
        service.resolve(withTimeout: 5.0)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        let key = serviceKey(service)
        if let removed = registrations.removeValue(forKey: key)?.service {
            removed.delegate = nil
            removed.stop()
        }
        servicesByKey.removeValue(forKey: key)
        publishServices()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let key = serviceKey(sender)
        guard browser != nil, registrations[key]?.service === sender else { return }
        let resolutionID = UUID()
        registrations[key]?.resolutionID = resolutionID
        let generation = self.generation
        let name = sender.name
        let hostName = sender.hostName
        let port = sender.port == -1 ? nil : sender.port
        if let ip = extractIPv4(sender) {
            upsert(key: key, name: name, hostName: hostName, ipAddress: ip, port: port)
            return
        }
        let host = NASHostIdentity.normalizedHost(hostName ?? (name + ".local"))
        resolveHost(host) { [weak self] resolvedIP in
            DispatchQueue.main.async {
                guard let self,
                      self.browser != nil,
                      self.generation == generation,
                      self.registrations[key]?.resolutionID == resolutionID else { return }
                self.upsert(key: key, name: name, hostName: hostName, ipAddress: resolvedIP, port: port)
            }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let key = serviceKey(sender)
        guard browser != nil, registrations[key]?.service === sender else { return }
        registrations[key]?.resolutionID = UUID()
        servicesByKey.removeValue(forKey: key)
        publishServices()
    }
}
