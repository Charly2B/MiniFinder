import Foundation

// MARK: - Stockage credentials NAS
//
// Réécrit le 16/05/2026 (v3) : abandon complet du Keychain macOS pour cause
// de prompt ACL ré-apparaissant à chaque rebuild Xcode (signature du binaire
// change → ACL invalidé). Désormais, stockage chiffré AES-256-GCM dans
// ~/Library/Application Support/MiniFinder/credentials.dat via
// EncryptedCredentialStore. Aucun prompt système possible.
//
// L'API publique reste identique : save / load / findByHost / delete.

nonisolated struct NASCredentialStore {
    static let shared = NASCredentialStore()

    private let database: EncryptedCredentialStore
    private let defaults: UserDefaults
    private static let indexLock = NSLock()

    init(database: EncryptedCredentialStore = .shared, defaults: UserDefaults = .standard) {
        self.database = database
        self.defaults = defaults
    }

    // MARK: - API publique

    @discardableResult
    static func save(nasName: String, host: String, user: String, password: String) -> Bool {
        shared.save(nasName: nasName, host: host, user: user, password: password)
    }

    @discardableResult
    func save(nasName: String, host: String, user: String, password: String) -> Bool {
        Self.indexLock.lock()
        defer { Self.indexLock.unlock() }
        guard database.save(
            key: storeKey(nasName: nasName),
            account: user,
            secret: password
        ) else { return false }
        setNASName(nasName, forHost: host)
        return true
    }

    static func load(nasName: String) -> (user: String, password: String)? {
        shared.load(nasName: nasName)
    }

    func load(nasName: String) -> (user: String, password: String)? {
        // L’ancienne normalisation de « NAS.local. » produisait la clé
        // nas.nas.local. Elle reste lisible jusqu’à la prochaine sauvegarde.
        for key in storeKeys(nasName: nasName) {
            guard let entry = database.load(key: key) else { continue }
            guard let user = entry.account, !user.isEmpty, !entry.secret.isEmpty else { return nil }
            return (user, entry.secret)
        }
        return nil
    }

    static func findByHost(_ host: String, expectedNASName: String? = nil) -> (user: String, password: String)? {
        shared.findByHost(host, expectedNASName: expectedNASName)
    }

    func findByHost(_ host: String, expectedNASName: String? = nil) -> (user: String, password: String)? {
        Self.indexLock.lock()
        defer { Self.indexLock.unlock() }
        guard let nasName = HostIndex(hostIndex()).name(forHost: host, expectedNASName: expectedNASName) else { return nil }
        return load(nasName: nasName)
    }

    static func delete(nasName: String) {
        shared.delete(nasName: nasName)
    }

    func delete(nasName: String) {
        Self.indexLock.lock()
        defer { Self.indexLock.unlock() }
        for key in storeKeys(nasName: nasName) {
            guard database.delete(key: key) else { return }
        }
        removeNASName(nasName)
    }

    // MARK: - Clé de stockage normalisée

    private func storeKey(nasName: String) -> String {
        // Bonjour peut retourner "Syno-Bureau-37" ou "Syno-Bureau-37.local"
        // selon la résolution. On normalise pour qu'une même machine produise
        // toujours la même clé peu importe le format reçu en entrée.
        "nas.\(NASHostIdentity.normalizedName(nasName))"
    }

    private func storeKeys(nasName: String) -> [String] {
        let canonical = storeKey(nasName: nasName)
        return [canonical, canonical + ".local"]
    }

    // MARK: - Mapping host → nasName (UserDefaults — non sensible)

    private let hostIndexKey = "minifinder.nas.hostIndex"

    private func hostIndex() -> [String: String] {
        defaults.dictionary(forKey: hostIndexKey) as? [String: String] ?? [:]
    }

    private func setNASName(_ nasName: String, forHost host: String) {
        var index = HostIndex(hostIndex())
        index.setNASName(nasName, forHost: host)
        defaults.set(index.entries, forKey: hostIndexKey)
    }

    private func removeNASName(_ nasName: String) {
        var index = HostIndex(hostIndex())
        index.removeNASName(nasName)
        defaults.set(index.entries, forKey: hostIndexKey)
    }

    /// Transformations de l’index non sensible, communes aux lectures et écritures.
    struct HostIndex {
        private(set) var entries: [String: String]

        init(_ entries: [String: String]) { self.entries = entries }

        func name(forHost host: String, expectedNASName: String? = nil) -> String? {
            let host = NASHostIdentity.normalizedHost(host)
            guard !host.isEmpty else { return nil }
            var matches = entries.filter { NASHostIdentity.normalizedHost($0.key) == host }
            if matches.isEmpty, host.hasSuffix(".local") {
                let name = NASHostIdentity.normalizedName(host)
                matches = entries.filter { NASHostIdentity.normalizedName($0.value) == name }
            }
            let identities = Set(matches.values.map(NASHostIdentity.normalizedName))
            // Une ancienne IP réattribuée ne doit pas désigner deux NAS.
            guard identities.count == 1, let identity = identities.first else { return nil }
            if let expectedNASName,
               NASHostIdentity.normalizedName(expectedNASName) != identity { return nil }
            return matches.sorted { $0.key < $1.key }.first?.value
        }

        mutating func setNASName(_ name: String, forHost host: String) {
            let host = NASHostIdentity.normalizedHost(host)
            let identity = NASHostIdentity.normalizedName(name)
            guard !host.isEmpty, !identity.isEmpty else { return }
            entries = entries.filter {
                NASHostIdentity.normalizedName($0.value) != identity
                    && NASHostIdentity.normalizedHost($0.key) != host
            }
            entries[host] = name
        }

        mutating func removeNASName(_ name: String) {
            let identity = NASHostIdentity.normalizedName(name)
            entries = entries.filter { NASHostIdentity.normalizedName($0.value) != identity }
        }
    }
}
