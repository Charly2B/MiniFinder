import Foundation
import NetFS
import Combine
import Darwin

/// Connexion SMB sans dialogue système ; les opérations réseau restent en fond.
final class NASSession: ObservableObject {
    enum State {
        case idle
        case loading
        case needsLogin(error: String?)
        case ready(shares: [MountedShare])
        case error(String)
    }

    struct MountedShare: Identifiable, Hashable, Sendable {
        let id = UUID()
        let name: String
        var mountURL: URL?

        var isMounted: Bool {
            guard let mountURL else { return false }
            return SMBMountInventory.isMounted(at: mountURL, share: name)
        }
    }

    struct Credentials: Equatable, Sendable {
        let user: String
        let password: String
    }

    /// Frontières réseau et stockage : la session ne dépend pas de leur implémentation.
    nonisolated struct Operations {
        let loadCredentials: (String, String) -> Credentials?
        let saveCredentials: (String, String, Credentials) -> Bool
        let deleteCredentials: (String) -> Void
        let listShares: (String, Credentials) -> [String]
        let mountedURL: (String, String, String?) -> URL?
        let mount: (String, String, Credentials) -> URL?
        var alreadyMountedShares: (String) -> [MountedShare] = NASSession.alreadyMountedShares

        static var live: Operations {
            Operations(
                loadCredentials: { host, name in
                    guard let stored = NASCredentialStore.findByHost(host, expectedNASName: name)
                        ?? NASCredentialStore.load(nasName: name) else { return nil }
                    return Credentials(user: stored.user, password: stored.password)
                },
                saveCredentials: { name, host, credentials in
                    NASCredentialStore.save(nasName: name, host: host, user: credentials.user, password: credentials.password)
                },
                deleteCredentials: { NASCredentialStore.delete(nasName: $0) },
                listShares: { host, credentials in
                    // Une saisie de compte doit être validée même si un autre
                    // compte possède déjà un montage sur ce NAS.
                    NASSession.listShares(host: host, user: credentials.user, password: credentials.password)
                },
                mountedURL: { host, share, user in
                    NASSession.volumeURL(for: share, host: host, user: user)
                },
                mount: { host, share, credentials in
                    NASSession.mountSMB(host: host, share: share, user: credentials.user, password: credentials.password)
                }
            )
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var credentialSaveError: String?
    let nasName: String
    let host: String
    private let operations: Operations
    private var requestID = UUID()
    private var activeCredentials: Credentials?
    nonisolated private static let mountLock = NSLock()

    init(nasName: String, host: String, operations: Operations = .live) {
        self.nasName = nasName
        self.host = NASHostIdentity.normalizedHost(host)
        self.operations = operations
    }

    // MARK: - Chargement et cycle de vie

    func load() {
        let request = beginRequest()
        // Partages déjà montés : accessibles immédiatement, sans identifiants
        // ni appel réseau (c'était la cause d'un attente de plusieurs secondes).
        // Un compte déjà tenté doit être revalidé : les montages d’un autre
        // compte ne prouvent pas que ses identifiants ont été acceptés.
        let mounted = activeCredentials == nil ? operations.alreadyMountedShares(host) : []
        if !mounted.isEmpty {
            state = .ready(shares: mounted.map {
                MountedShare(name: $0.name, mountURL: $0.mountURL)
            })
            return
        }
        // Le petit stockage local reste sérialisé avec les sauvegardes sur le main actor.
        guard let credentials = activeCredentials ?? operations.loadCredentials(host, nasName) else {
            activeCredentials = nil
            state = .needsLogin(error: nil)
            return
        }
        activeCredentials = credentials
        let operations = operations
        DispatchQueue.global(qos: .userInitiated).async {
            let shares = operations.listShares(self.host, credentials).map {
                MountedShare(name: $0, mountURL: operations.mountedURL(self.host, $0, credentials.user))
            }
            DispatchQueue.main.async {
                guard self.requestID == request else { return }
                guard !shares.isEmpty else {
                    self.state = .needsLogin(error: "Identifiants incorrects ou NAS inaccessible.")
                    return
                }
                self.activeCredentials = credentials
                self.state = .ready(shares: shares)
            }
        }
    }

    func loginAndLoad(user: String, password: String, save: Bool) {
        let request = beginRequest()
        credentialSaveError = nil
        let credentials = Credentials(user: user, password: password)
        activeCredentials = credentials
        let operations = operations
        DispatchQueue.global(qos: .userInitiated).async {
            let shares = operations.listShares(self.host, credentials).map {
                MountedShare(name: $0, mountURL: operations.mountedURL(self.host, $0, user))
            }
            DispatchQueue.main.async {
                guard self.requestID == request else { return }
                guard !shares.isEmpty else {
                    self.state = .needsLogin(error: "Connexion échouée. Vérifiez les identifiants.")
                    return
                }
                self.activeCredentials = credentials
                if save, !operations.saveCredentials(self.nasName, self.host, credentials) {
                    self.credentialSaveError = "Connexion réussie, mais les identifiants n’ont pas pu être mémorisés."
                }
                self.state = .ready(shares: shares)
            }
        }
    }

    func retry() { load() }

    /// Quitter une vue invalide ses réponses en cours sans oublier le compte mémorisé.
    func invalidate() {
        requestID = UUID()
        activeCredentials = nil
        credentialSaveError = nil
        state = .idle
    }

    func logout() {
        invalidate()
        operations.deleteCredentials(nasName)
        state = .needsLogin(error: nil)
    }

    private func beginRequest() -> UUID {
        requestID = UUID()
        state = .loading
        return requestID
    }

    // MARK: - Montage d’un partage

    func mountShare(_ share: MountedShare, completion: @escaping (URL?) -> Void) {
        guard case .ready(let shares) = state, shares.contains(where: { $0.id == share.id }) else {
            completion(nil)
            return
        }
        requestID = UUID()
        let request = requestID
        let credentials = activeCredentials
        let operations = operations
        DispatchQueue.global(qos: .userInitiated).async {
            let url = operations.mountedURL(self.host, share.name, credentials?.user)
                ?? credentials.flatMap { operations.mount(self.host, share.name, $0) }
            DispatchQueue.main.async {
                guard self.requestID == request else { return }
                if let url {
                    self.updateMountURL(shareId: share.id, url: url)
                } else if credentials == nil {
                    self.state = .needsLogin(error: "Reconnectez-vous pour monter ce partage.")
                } else {
                    self.state = .error("Impossible de monter le partage « \(share.name) ». Vérifiez le compte ou la connexion.")
                }
                completion(url)
            }
        }
    }

    private func updateMountURL(shareId: UUID, url: URL) {
        guard case .ready(var shares) = state,
              let index = shares.firstIndex(where: { $0.id == shareId }) else { return }
        shares[index].mountURL = url
        state = .ready(shares: shares)
    }

    // MARK: - Liste SMB

    nonisolated static func listShares(host: String, user: String, password: String) -> [String] {
        for attempt in 0..<3 {
            let result = smbutil(host: host, user: user, password: password)
            if !result.isEmpty { return result }
            if attempt < 2 { Thread.sleep(forTimeInterval: Double(attempt + 1) * 0.8) }
        }
        return []
    }

    nonisolated private static func smbutil(host: String, user: String, password: String) -> [String] {
        guard let arguments = smbutilArguments(host: host, user: user, password: password) else { return [] }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        // Un seul pipe à vider ; stderr ne peut bloquer stdout.
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let timeout = DispatchWorkItem {
            guard task.isRunning else { return }
            task.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        guard task.terminationStatus == 0 else { return [] }
        return parseShareList(String(data: data, encoding: .utf8) ?? "")
    }

    nonisolated static func parseShareList(_ output: String) -> [String] {
        let lines = output.components(separatedBy: .newlines)
        let header = lines.first { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("share") && $0.contains("Type") }
        let typeColumn = header.flatMap { line in line.range(of: "Type").map { line[..<$0.lowerBound].utf8.count } }
        let fallback = try? NSRegularExpression(pattern: "^(.+?)\\s+(Disk)(?:\\s|$)", options: .caseInsensitive)
        return lines.compactMap { line -> String? in
            var name: String?
            if let typeColumn, line.utf8.count > typeColumn {
                let bytes = Array(line.utf8)
                let suffix = String(decoding: bytes.dropFirst(typeColumn), as: UTF8.self)
                if suffix.split(whereSeparator: \.isWhitespace).first?.lowercased() == "disk" {
                    name = String(decoding: bytes.prefix(typeColumn), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                }
            }
            if name == nil, let match = fallback?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                name = String(line[range]).trimmingCharacters(in: .whitespaces)
            }
            guard let name, !name.isEmpty, !name.hasSuffix("$") else { return nil }
            return name
        }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Montages système

    nonisolated static func volumeURL(for share: String, host: String, user: String? = nil) -> URL? {
        SMBMountInventory.volumeURL(host: host, share: share, user: user, entries: SMBMountInventory.entries())
    }

    nonisolated static func shareURL(host: String, share: String) -> URL? {
        guard !share.isEmpty, !share.contains("/"), var components = serverComponents(host: host) else { return nil }
        components.path = "/" + share
        return components.url
    }

    nonisolated static func smbutilArguments(host: String, user: String, password: String) -> [String]? {
        guard var components = serverComponents(host: host) else { return nil }
        components.user = user
        components.password = password
        guard let url = components.url else { return nil }
        return ["view", "-f", "-N", String(url.absoluteString.dropFirst("smb:".count))]
    }

    nonisolated private static func serverComponents(host: String) -> URLComponents? {
        let host = NASHostIdentity.normalizedHost(host)
        guard !host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host.contains(":") ? "[\(host)]" : host
        return components
    }

    /// Une seule création à la fois, avec relecture de l’inventaire après attente du verrou.
    nonisolated static func mountSMB(host: String, share: String, user: String, password: String) -> URL? {
        mountLock.lock()
        defer { mountLock.unlock() }
        if let existing = volumeURL(for: share, host: host, user: user) { return existing }
        guard let smbURL = shareURL(host: host, share: share) else { return nil }
        let openOptions = NSMutableDictionary()
        openOptions[kNAUIOptionKey] = kNAUIOptionNoUI
        openOptions[kNetFSNoUserPreferencesKey] = true
        openOptions[kNetFSForceNewSessionKey] = true
        let mountOptions = NSMutableDictionary()
        mountOptions[kNetFSNoUserPreferencesKey] = true
        mountOptions[kNetFSMountFlagsKey] = Int(MNT_DONTBROWSE)
        for attempt in 0..<2 {
            if attempt == 1 { mountOptions.removeObject(forKey: kNetFSMountFlagsKey) }
            var mountedPaths: Unmanaged<CFArray>?
            let status = NetFSMountURLSync(smbURL as CFURL, nil, user as CFString, password as CFString,
                                          openOptions, mountOptions, &mountedPaths)
            // Libère aussi un éventuel résultat associé à une erreur NetFS.
            _ = mountedPaths?.takeRetainedValue()
            if let mounted = volumeURL(for: share, host: host, user: user) { return mounted }
            if status == 0 { break }
        }
        for _ in 0..<10 {
            if let mounted = volumeURL(for: share, host: host, user: user) { return mounted }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    nonisolated static func allVolumesPaths() -> [String] {
        // Ne pas confondre un simple dossier résiduel de /Volumes avec un
        // volume monté. On lit la table réelle des montages macOS.
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard let buffer, count > 0 else { return ["/"] }
        defer { free(buffer) }
        let mounted = (0..<Int(count)).compactMap { index -> String? in
            let path = SMBMountInventory.string(mbuffer: buffer[index].f_mntonname)
            guard path.hasPrefix("/Volumes/"), path != "/Volumes/" else { return nil }
            guard !path.hasPrefix("/Volumes/.timemachine/") else { return nil }
            return path
        }
        return ["/"] + mounted
    }

    nonisolated static func alreadyMountedShares(for host: String) -> [MountedShare] {
        let host = NASHostIdentity.normalizedHost(host)
        let addresses = NASHostIdentity.resolvedAddresses(for: host)
        return SMBMountInventory.entries().filter { entry in
            entry.host == host || !addresses.isDisjoint(with: NASHostIdentity.resolvedAddresses(for: entry.host))
        }.map { MountedShare(name: $0.share, mountURL: $0.mountURL) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Un partage monté dans Finder reste utilisable sans secret mémorisé ici.
    nonisolated static func droppedShareURL(host: String, share: String, requestedUser: String?,
                                           credentials: Credentials?, operations: Operations = .live) -> URL? {
        let requestedUser = requestedUser.flatMap { $0.isEmpty ? nil : $0 }
        let user = requestedUser ?? credentials?.user
        if let mounted = operations.mountedURL(host, share, user) { return mounted }
        guard let credentials,
              requestedUser == nil || requestedUser?.caseInsensitiveCompare(credentials.user) == .orderedSame else { return nil }
        return operations.mount(host, share, credentials)
    }

    nonisolated static func doNetfsMount(host: String, share: String, requestedUser: String?,
                                        credentials: Credentials?, completion: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let url = droppedShareURL(host: host, share: share, requestedUser: requestedUser, credentials: credentials)
            DispatchQueue.main.async { completion(url) }
        }
    }
}
