import Foundation
import CryptoKit
import Darwin

// MARK: - Stockage chiffré de credentials sur disque
//
// On évite ENTIÈREMENT le Keychain macOS (et ses prompts ACL liés à la
// signature du binaire qui change à chaque rebuild Xcode). Les credentials
// sont stockés chiffrés AES-256-GCM dans
// ~/Library/Application Support/MiniFinder/credentials.dat
//
// Clé dérivée de :
//   - UUID matériel du Mac (stable après renommage)
//   - uid du compte utilisateur
//   - salt fixe de l'app
// → Le fichier n'est déchiffrable QUE sur ce Mac sous ce compte. Combiné avec
//   FileVault et les permissions par défaut de ~/Library (mode 700), c'est
//   suffisant pour une app perso non sandboxée.
//
// Aucune dépendance externe. Pas de prompt système. Indépendant de la
// signature du binaire.

nonisolated struct EncryptedCredentialStore {
    static let shared = EncryptedCredentialStore()

    struct KeyContext {
        let hostName: String
        let userID: String
        let bundleIdentifier: String
        let machineIdentifier: String?

        init(hostName: String, userID: String, bundleIdentifier: String,
             machineIdentifier: String? = currentMachineIdentifier()) {
            self.hostName = hostName
            self.userID = userID
            self.bundleIdentifier = bundleIdentifier
            self.machineIdentifier = machineIdentifier
        }

        private static func currentMachineIdentifier() -> String? {
            var value: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            var timeout = timespec(tv_sec: 1, tv_nsec: 0)
            guard gethostuuid(&value, &timeout) == 0 else { return nil }
            return UUID(uuid: value).uuidString
        }

        static var current: KeyContext {
            KeyContext(hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                       userID: String(getuid()),
                       bundleIdentifier: Bundle.main.bundleIdentifier ?? "tt.MiniFinder")
        }
    }

    private let location: URL?
    private let context: KeyContext

    init(fileURL: URL? = nil, context: KeyContext = .current) {
        location = fileURL
        self.context = context
    }

    // MARK: - Thread-safety

    /// Sérialise les opérations lecture/écriture : save/load/delete manipulent
    /// le fichier entier (read-modify-write), ils ne doivent jamais se croiser
    /// (ex: credentials NAS + clé TMDB écrits en parallèle).
    private static let fileLock = NSLock()
    private static let formatHeader = Data("MiniFinder-Credentials-v2\n".utf8)

    // MARK: - API publique

    /// Stocke un secret (token, password, etc.) sous une clé.
    /// `key` est un identifiant lisible style "nas.syno-bureau-37" ou "tmdb.credential".
    /// `account` peut contenir le nom d'utilisateur associé (optionnel).
    @discardableResult
    static func save(key: String, account: String?, secret: String) -> Bool {
        shared.save(key: key, account: account, secret: secret)
    }

    @discardableResult
    func save(key: String, account: String?, secret: String) -> Bool {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        guard var db = loadDatabaseAllowed(forWriting: true) else {
            // Base illisible (fichier corrompu ou dérivé d'un autre contexte) :
            // on REFUSE d'écraser — on log et on ne perd pas les autres entrées
            // éventuelles. Cf. loadDatabaseAllowed.
            NSLog("[EncryptedCredentialStore] save annulé : base illisible")
            return false
        }
        db[key] = StoredEntry(account: account, secret: secret)
        return persist(db)
    }

    /// Récupère le secret + l'éventuel account associé.
    static func load(key: String) -> (account: String?, secret: String)? {
        shared.load(key: key)
    }

    func load(key: String) -> (account: String?, secret: String)? {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        guard let entry = loadDatabaseAllowed()?[key] else { return nil }
        return (entry.account, entry.secret)
    }

    /// Supprime l'entrée.
    @discardableResult
    static func delete(key: String) -> Bool {
        shared.delete(key: key)
    }

    @discardableResult
    func delete(key: String) -> Bool {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        guard var db = loadDatabaseAllowed(forWriting: true) else {
            NSLog("[EncryptedCredentialStore] delete annulé : base illisible")
            return false
        }
        db.removeValue(forKey: key)
        return persist(db)
    }

    // MARK: - Modèle persisté

    private struct StoredEntry: Codable {
        let account: String?
        let secret: String
    }

    // MARK: - Localisation du fichier

    private var fileURL: URL {
        if let location { return location }
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let dir = support.appendingPathComponent("MiniFinder", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        return dir.appendingPathComponent("credentials.dat")
    }

    // MARK: - Chargement / sauvegarde

    /// Charge la base. `nil` = fichier présent mais ILLISIBLE (corrompu, ou
    /// dérivé d'un autre contexte machine/compte). Dans ce cas on refuse
    /// d'écraser : le prochain `persist` ne détruirait pas les entrées
    /// potentiellement récupérables (ex: changement de nom du Mac).
    private func loadDatabaseAllowed(forWriting: Bool = false) -> [String: StoredEntry]? {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            return [:]   // jamais créé : base vide légitime, on peut écrire
        }
        do {
            let blob = try Data(contentsOf: fileURL)
            let isCurrent = blob.starts(with: Self.formatHeader)
            let key = try derivedKey(legacy: !isCurrent)
            let plaintext = try decrypt(isCurrent ? Data(blob.dropFirst(Self.formatHeader.count)) : blob, using: key)
            let db = try JSONDecoder().decode([String: StoredEntry].self, from: plaintext)
            if !isCurrent {
                // Sans identité matérielle, garder v1 lisible sans multiplier
                // des sauvegardes pour une migration qui ne peut pas aboutir.
                guard (try? derivedKey()) != nil else { return forWriting ? nil : db }
                // Conserver l’original chiffré avant toute migration ; aucune purge.
                let backup = fileURL.appendingPathExtension("v1-backup-\(UUID().uuidString)")
                do {
                    try FileManager.default.copyItem(at: fileURL, to: backup)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                    if !persist(db), forWriting { return nil }
                } catch {
                    NSLog("[EncryptedCredentialStore] Migration différée : sauvegarde impossible")
                    if forWriting { return nil }
                }
            }
            return db
        } catch {
            NSLog("[EncryptedCredentialStore] Base illisible ; fichier et sauvegardes conservés")
            return nil
        }
    }

    private func persist(_ db: [String: StoredEntry]) -> Bool {
        do {
            let plaintext = try JSONEncoder().encode(db)
            let key = try derivedKey()
            let cipher = try encrypt(plaintext, using: key)
            try (Self.formatHeader + cipher).write(to: fileURL, options: .atomic)
            // Force mode 600 (lecture/écriture par le user uniquement)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
            return true
        } catch {
            NSLog("[EncryptedCredentialStore] Échec persistance: %@", String(describing: error))
            return false
        }
    }

    // MARK: - Crypto (AES-256-GCM)

    private func encrypt(_ data: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(data, using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "EncryptedCredentialStore", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Sealing returned no combined data"])
        }
        return combined
    }

    private func decrypt(_ data: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(sealed, using: key)
    }

    // MARK: - Dérivation de clé locale

    /// Clé symétrique 256 bits dérivée du contexte machine + compte.
    /// Le nom du Mac et le bundle ne servent qu’à relire le format historique.
    private func derivedKey(legacy: Bool = false) throws -> SymmetricKey {
        guard legacy || context.machineIdentifier != nil else {
            throw NSError(domain: "EncryptedCredentialStore", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Identité locale du Mac indisponible"])
        }
        let identity = legacy ? context.hostName : (context.machineIdentifier ?? "")
        let bundle = legacy ? context.bundleIdentifier : "tt.MiniFinder"
        let version = legacy ? "v1" : "v2"
        let salt = "minifinder.\(version).encrypted-store.salt"
        let material = Data("\(identity)|\(context.userID)|\(bundle)|\(salt)".utf8)
        let inputKey = SymmetricKey(data: material)
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: Data(salt.utf8),
            info: Data("MiniFinder-CredentialKey-\(version)".utf8),
            outputByteCount: 32
        )
        return derived
    }
}
