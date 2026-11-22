import Foundation
import Darwin

/// Table locale des montages : aucun accès au contenu des disques ni au réseau.
enum SMBMountInventory {
    struct Entry: Hashable, Sendable {
        let host: String
        let share: String
        let user: String?
        let mountURL: URL

        nonisolated init?(source: String, mountPath: String, fileSystem: String) {
            guard fileSystem == "smbfs", source.hasPrefix("//"),
                  let components = URLComponents(string: "smb:" + source),
                  let host = components.host, !host.isEmpty else { return nil }
            let path = components.percentEncodedPath.split(separator: "/")
            guard path.count == 1,
                  let share = String(path[0]).removingPercentEncoding,
                  !share.isEmpty, !share.contains("/") else { return nil }
            self.host = NASHostIdentity.normalizedHost(host)
            self.share = share.precomposedStringWithCanonicalMapping
            self.user = components.percentEncodedUser?.removingPercentEncoding
            mountURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        }
    }

    nonisolated static func entries() -> [Entry] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard let buffer else { return [] }
        defer { free(buffer) }
        guard count > 0 else { return [] }
        return (0..<Int(count)).compactMap { index in
            let mount = buffer[index]
            return Entry(source: string(mbuffer: mount.f_mntfromname),
                         mountPath: string(mbuffer: mount.f_mntonname),
                         fileSystem: string(mbuffer: mount.f_fstypename))
        }
    }

    /// Les résolutions éventuelles sont réservées aux opérations de fond.
    nonisolated static func volumeURL(host: String, share: String, user: String?, entries: [Entry],
                          resolve: ((String) -> Set<String>)? = nil) -> URL? {
        let host = NASHostIdentity.normalizedHost(host)
        let candidates = entries.filter {
            canonical($0.share) == canonical(share)
                && (user == nil || $0.user.map(canonical) == user.map(canonical))
        }
        let matching = matchingEntries(host: host, entries: candidates, resolve: resolve)
        // Sans compte explicite, plusieurs sessions différentes sont ambiguës.
        if user == nil, Set(matching.map { $0.user.map(canonical) }).count > 1 { return nil }
        return matching.first?.mountURL
    }

    /// Identifie une session du même NAS ; ne choisit pas arbitrairement entre deux comptes.
    nonisolated static func existingSession(host: String, user: String?, entries: [Entry],
                                            resolve: ((String) -> Set<String>)? = nil) -> Entry? {
        let candidates = entries.filter {
            guard let account = $0.user, !account.isEmpty else { return false }
            return user == nil || canonical(account) == user.map(canonical)
        }
        let matching = matchingEntries(host: host, entries: candidates, resolve: resolve)
        if user == nil, Set(matching.compactMap { $0.user.map(canonical) }).count > 1 { return nil }
        return matching.first { $0.host == NASHostIdentity.normalizedHost(host) } ?? matching.first
    }

    /// Une seule résolution par alias et uniquement dans la famille de l’IP cible.
    nonisolated static func matchingEntries(host: String, entries: [Entry],
                                             resolve: ((String) -> Set<String>)? = nil) -> [Entry] {
        let host = NASHostIdentity.normalizedHost(host)
        let resolve = resolve ?? { NASHostIdentity.resolvedAddresses(for: $0, matching: host) }
        var addressesByHost: [String: Set<String>] = [:]
        func addresses(_ value: String) -> Set<String> {
            if let cached = addressesByHost[value] { return cached }
            let resolved = Set(resolve(value).map(NASHostIdentity.normalizedHost)).union([value])
            addressesByHost[value] = resolved
            return resolved
        }
        return entries.filter {
            $0.host == host || !addresses(host).isDisjoint(with: addresses($0.host))
        }
    }

    nonisolated static func isMounted(at url: URL, share: String) -> Bool {
        entries().contains { $0.mountURL.path == url.path && canonical($0.share) == canonical(share) }
    }

    nonisolated private static func canonical(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    nonisolated static func string<T>(mbuffer value: T) -> String {
        withUnsafeBytes(of: value) { bytes in
            guard let start = bytes.baseAddress else { return "" }
            return String(cString: start.assumingMemoryBound(to: CChar.self))
        }
    }
}
