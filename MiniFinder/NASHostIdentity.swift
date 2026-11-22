import Foundation

// MARK: - Identité d’un serveur SMB

enum NASHostIdentity {
    nonisolated static func normalizedHost(_ value: String) -> String {
        var host = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let serviceSuffix = "._smb._tcp.local"
        if host.hasSuffix(serviceSuffix) {
            host = String(host.dropLast(serviceSuffix.count)) + ".local"
        }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    nonisolated static func normalizedName(_ value: String) -> String {
        var name = normalizedHost(value)
        if name.hasSuffix(".local") { name = String(name.dropLast(".local".count)) }
        return name
    }

    /// Résolution bloquante, réservée aux opérations exécutées en arrière-plan.
    nonisolated static func resolvedAddresses(for host: String) -> Set<String> {
        lookupAddresses(for: host, family: AF_UNSPEC)
    }

    /// Résout les alias dans la famille d’adresse utilisée pour joindre le NAS.
    nonisolated static func resolvedAddresses(for host: String, matching target: String,
                                              lookup: (String, Int32) -> Set<String> = lookupAddresses) -> Set<String> {
        let target = normalizedHost(target).split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        let family: Int32
        if inet_pton(AF_INET, target, &ipv4) == 1 {
            family = AF_INET
        } else if inet_pton(AF_INET6, target, &ipv6) == 1 {
            family = AF_INET6
        } else {
            family = AF_UNSPEC
        }
        return lookup(host, family)
    }

    nonisolated private static func lookupAddresses(for host: String, family: Int32) -> Set<String> {
        let host = normalizedHost(host)
        guard !host.isEmpty else { return [] }
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var addresses = Set<String>()
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let address = entry.pointee.ai_addr {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    addresses.insert(String(cString: buffer).lowercased())
                }
            }
            cursor = entry.pointee.ai_next
        }
        return addresses
    }
}
