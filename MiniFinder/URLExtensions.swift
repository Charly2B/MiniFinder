import Foundation
import AppKit

extension URL {
    /// Normalise une URL locale.
    /// CRITIQUE : pour tout chemin sous /Volumes, retourne l'URL SANS aucune modification.
    /// Les volumes SMB sont des symlinks — toute transformation (standardize, resolve)
    /// produit un chemin invalide ou différent.
    var normalized: URL {
        guard isFileURL else { return self }
        let components = pathComponents
        // /Volumes/xxx → identité absolue, zéro transformation
        if components.count >= 2 && components[1] == "Volumes" {
            return self
        }
        return standardizedFileURL.resolvingSymlinksInPath()
    }

    var isDirectory: Bool {
        var d: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &d)
        return d.boolValue
    }

    var isPackage: Bool {
        // Volumes réseau : jamais des packages
        let components = pathComponents
        if components.count >= 2 && components[1] == "Volumes" { return false }
        return (try? resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }

    var isBrowsableDirectory: Bool {
        isDirectory && !isPackage
    }

    /// `true` si l'URL pointe vers une application (bundle .app).
    var isApplication: Bool {
        pathExtension.lowercased() == "app"
    }
}

// MARK: - Time Machine

/// Sauvegardes d'un disque Time Machine APFS. Elles ne sont pas des dossiers de
/// la racine du disque (qui ne contient qu'un `.previous` caché et un manifeste)
/// mais des instantanés APFS : `tmutil` les liste, et macOS n'en monte qu'une
/// partie sous /Volumes/.timemachine (racine, non inscriptible). Ceux qui manquent
/// sont montés en lecture seule dans les caches de l'utilisateur.
/// Protège les montages tant qu'un navigateur les utilise, y compris pendant
/// une sonde asynchrone. Une file unique sérialise réservations et opérations disque.
nonisolated final class SnapshotMountLifecycle: @unchecked Sendable {
    private let queue: DispatchQueue
    private var owners: Set<UUID> = []

    init(queue: DispatchQueue = DispatchQueue(label: "MiniFinder.TimeMachine.lifecycle", qos: .utility)) {
        self.queue = queue
    }

    /// L'UI programme la réservation avant de lancer sa sonde ; elle n'attend
    /// jamais une commande disque déjà en cours dans cette file.
    func setUsage(owner: UUID, usesSnapshots: Bool, cleanup: @escaping @Sendable () -> Void) {
        queue.async {
            if usesSnapshots { self.owners.insert(owner) } else { self.owners.remove(owner) }
            if self.owners.isEmpty { self.releaseUnused(cleanup: cleanup) }
        }
    }

    /// Appelé par la sonde en arrière-plan, après sa réservation programmée.
    func whileReserved(owner: UUID, operation: () -> Bool) -> Bool {
        queue.sync {
            guard owners.contains(owner) else { return false }
            return operation()
        }
    }

    func releaseUnused(wait: Bool = false, force: Bool = false, cleanup: @escaping @Sendable () -> Void) {
        let work: @Sendable () -> Void = {
            guard force || self.owners.isEmpty else { return }
            cleanup()
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }
}

nonisolated enum TimeMachineBackups {
    private static let lock = NSLock()

    /// Volume Time Machine de chaque sauvegarde vue dans cette session, pour
    /// pouvoir la monter à la demande sans relancer `tmutil`.
    private static var volumeByBackup: [String: URL] = [:]
    /// Instantanés montés PAR MiniFinder (jamais ceux montés par macOS ni une
    /// autre application). Seuls ceux-là seront démontés.
    private static var ours: Set<String> = []
    private static let lifecycle = SnapshotMountLifecycle()
    private static var didRecoverOrphans = false
    private static var quitObserver: NSObjectProtocol?

    /// Dossiers des sauvegardes, ou nil si `dir` n'est pas la racine d'un disque Time Machine.
    /// Aucun montage n'est effectué ici : les instantanés non montés sont
    /// représentés par leur futur point de montage et ne seront montés qu'à
    /// l'ouverture réelle (cf. `ensureMounted`).
    static func backups(in dir: URL) -> [URL]? {
        guard isDestinationRoot(dir),
              let output = toolOutput("/usr/bin/tmutil", ["listbackups", "-d", dir.path]) else { return nil }
        let paths = backupPaths(fromListOutput: output)
        guard !paths.isEmpty else { return nil }

        installQuitObserverIfNeeded()
        recoverOrphansIfNeeded()

        lock.lock()
        defer { lock.unlock() }
        return paths.compactMap { path in
            let name = (path as NSString).lastPathComponent
            volumeByBackup[name] = dir
            if FileManager.default.fileExists(atPath: path) {
                // Déjà monté par macOS (ou par nous lors d'une visite précédente).
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return mountPoint(for: name).appendingPathComponent(name, isDirectory: true)
        }
    }

    /// Lignes de `tmutil listbackups` qui sont des chemins (ignore les messages).
    static func backupPaths(fromListOutput output: String) -> [String] {
        output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
    }

    static func isDestinationRoot(_ dir: URL) -> Bool {
        let components = dir.pathComponents
        return components.count == 3 && components[1] == "Volumes"
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("backup_manifest.plist").path)
    }

    /// URL d'un instantané Time Machine (monté ou non).
    static func isSnapshotURL(_ url: URL) -> Bool {
        url.path.contains("/Caches/MiniFinder/TimeMachine/")
            || url.path.contains("/Volumes/.timemachine/")
    }

    /// Monte l'instantané seulement s'il ne l'est pas déjà. À appeler au moment
    /// où l'utilisateur ouvre réellement la sauvegarde.
    @discardableResult
    static func ensureMounted(_ url: URL, owner: UUID) -> Bool {
        lifecycle.whileReserved(owner: owner) { mountIfNeeded(url) }
    }

    private static func mountIfNeeded(_ url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return true }
        guard url.path.contains("/Caches/MiniFinder/TimeMachine/") else { return false }

        lock.lock()
        defer { lock.unlock() }
        if fm.fileExists(atPath: url.path) { return true }

        let name = url.lastPathComponent
        let volume = volumeByBackup[name] ?? destinationVolume()
        guard let volume else { return false }
        _ = mountSnapshot(named: name, ofVolumeAt: volume)
        return fm.fileExists(atPath: url.path)
    }

    static func setSnapshotUsage(owner: UUID, usesSnapshots: Bool) {
        lifecycle.setUsage(owner: owner, usesSnapshots: usesSnapshots, cleanup: { unmountAllOwned() })
    }

    /// Le départ d'un panneau ne libère jamais les instantanés de son voisin.
    /// La fermeture de l'application attend et libère toutes les réservations.
    static func releaseAll(wait: Bool = false) {
        lifecycle.releaseUnused(wait: wait, force: wait, cleanup: { unmountAllOwned() })
    }

    private static func unmountAllOwned() {
        lock.lock()
        defer { lock.unlock() }
        for name in ours where unmount(name: name) {
            ours.remove(name)
        }
    }

    // MARK: - Montage / démontage

    private static func mountPoint(for name: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MiniFinder/TimeMachine/\(name)", isDirectory: true)
    }

    private static func mountSnapshot(named name: String, ofVolumeAt volume: URL) -> URL? {
        let fm = FileManager.default
        let mountPoint = mountPoint(for: name)
        let backup = mountPoint.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: backup.path) {
            ours.insert(name)   // montage MiniFinder existant réutilisé
            return backup
        }

        var info = statfs()
        guard statfs(volume.path, &info) == 0 else { return nil }
        let device = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard device.hasPrefix("/dev/"),
              (try? fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)) != nil,
              toolOutput("/sbin/mount_apfs", ["-o", "ro,nobrowse", "-s", "com.apple.TimeMachine.\(name)",
                                              device, mountPoint.path]) != nil,
              fm.fileExists(atPath: backup.path) else {
            // Échec : ne pas laisser de point de montage vide dans le cache.
            if !isTimeMachineMount(at: mountPoint) { try? fm.removeItem(at: mountPoint) }
            return nil
        }
        ours.insert(name)
        return backup
    }

    /// Démontage NON forcé, uniquement si le point de montage est bien un
    /// instantané Time Machine monté par MiniFinder.
    @discardableResult
    private static func unmount(name: String) -> Bool {
        let mountPoint = mountPoint(for: name)
        guard isTimeMachineMount(at: mountPoint) else { return false }
        guard toolStatus("/usr/sbin/diskutil", ["unmount", mountPoint.path]) == 0 else { return false }
        try? FileManager.default.removeItem(at: mountPoint)
        return true
    }

    /// Vérifie via statfs que le point de montage porte bien un instantané
    /// `com.apple.TimeMachine.*` (jamais le volume de sauvegarde lui-même).
    private static func isTimeMachineMount(at url: URL) -> Bool {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        let source = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return source.hasPrefix("com.apple.TimeMachine.")
    }

    /// Récupération des montages laissés par une session précédente
    /// (fermeture brutale). Sûr au lancement : aucune navigation ne les utilise
    /// encore et seuls les points de montage du cache MiniFinder sont traités.
    static func recoverOrphansOnLaunch() {
        recoverOrphansIfNeeded()
    }

    /// Récupération prudente des anciens montages orphelins de MiniFinder :
    /// uniquement ceux du cache MiniFinder, vérifiés comme instantanés TM,
    /// démontés sans forcer. Exécutée une fois, en arrière-plan.
    private static func recoverOrphansIfNeeded() {
        lock.lock()
        let shouldRun = !didRecoverOrphans
        didRecoverOrphans = true
        lock.unlock()
        guard shouldRun else { return }

        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let root = mountPoint(for: "x").deletingLastPathComponent()
            guard let entries = try? fm.contentsOfDirectory(at: root,
                                                            includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles]) else { return }
            for entry in entries {
                lock.lock()
                let inUse = ours.contains(entry.lastPathComponent)
                lock.unlock()
                guard !inUse else { continue }

                if !isTimeMachineMount(at: entry) {
                    // Point de montage résiduel déjà démonté : on retire le
                    // dossier s'il est vide (ne laisse rien dans le cache).
                    let contents = (try? fm.contentsOfDirectory(atPath: entry.path)) ?? []
                    if contents.isEmpty { try? fm.removeItem(at: entry) }
                    continue
                }
                _ = toolStatus("/usr/sbin/diskutil", ["unmount", entry.path])
                // On ne supprime le dossier que si le démontage a réussi.
                if !isTimeMachineMount(at: entry) {
                    try? fm.removeItem(at: entry)
                }
            }
        }
    }

    private static func installQuitObserverIfNeeded() {
        guard quitObserver == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: nil) { _ in
                releaseAll(wait: true)
            }
    }

    /// Premier disque Time Machine visible, si le nom de la sauvegarde est
    /// inconnu (après un redémarrage, par exemple).
    private static func destinationVolume() -> URL? {
        let fm = FileManager.default
        guard let volumes = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"),
                                                        includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else { return nil }
        return volumes.first { isDestinationRoot($0) }
    }

    /// Sortie standard de l'outil, ou nil s'il échoue.
    private static func toolOutput(_ tool: String, _ arguments: [String]) -> String? {
        guard let data = toolData(tool, arguments) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Code de sortie de l'outil, ou -1.
    private static func toolStatus(_ tool: String, _ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return -1 }
        task.waitUntilExit()
        return task.terminationStatus
    }

    private static func toolData(_ tool: String, _ arguments: [String]) -> Data? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return data
    }
}

// MARK: - Utilitaires testables

/// Sécurité d'extraction d'archives (anti « Zip-Slip »).
enum ArchivePathSafety {
    /// `true` si l'entrée d'archive s'échappe du dossier (chemin absolu ou composant « .. »).
    static func isUnsafe(_ entry: String) -> Bool {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("/") { return true }
        return trimmed.components(separatedBy: "/").contains("..")
    }
}

/// Génération de noms uniques pour éviter les collisions de copie.
enum FileNaming {
    /// Nom dérivé : index 0 → "fichier", 1 → "fichier copy", n → "fichier copy n".
    static func candidate(base: String, ext: String, index: Int) -> String {
        let suffix = index == 0 ? "" : (index == 1 ? " copy" : " copy \(index)")
        let stem   = base + suffix
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }
}

extension URL {
    /// `true` si l'extension correspond à un format vidéo courant.
    nonisolated var isVideoFile: Bool {
        ["mkv","avi","mp4","m4v","mov","wmv","flv","ts","m2ts","mpg","mpeg","webm","rmvb","divx","xvid"]
            .contains(pathExtension.lowercased())
    }
}

/// Construit un nom média propre en PRÉSERVANT la saison/épisode des séries.
///  - série : « Titre (Année) - S01E01 » (année omise si inconnue)
///  - film  : « Titre (Année) »
enum MediaRenamer {
    static func proposedName(title: String, year: String?, episodeTag: String?) -> String {
        let hasYear = !(year ?? "").isEmpty
        let titleYear = hasYear ? "\(title) (\(year ?? ""))" : title
        let base = episodeTag.map { "\(titleYear) - \($0)" } ?? titleYear
        return sanitize(base)
    }

    /// Extrait « S01E01 » du nom de fichier (formats SxxExx, S1E9, 1x05…), normalisé en S%02dE%02d.
    nonisolated static func episodeTag(fromFileName name: String) -> String? {
        guard let match = episodeMatch(in: name),
              let seasonRange = Range(match.range(at: 1), in: name),
              let episodeRange = Range(match.range(at: 2), in: name),
              let season = Int(name[seasonRange]), let episode = Int(name[episodeRange]) else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    nonisolated static func episodeTitlePrefix(fromFileName name: String) -> String? {
        guard let match = episodeMatch(in: name), let range = Range(match.range, in: name) else { return nil }
        return String(name[..<range.lowerBound])
    }

    nonisolated private static func episodeMatch(in name: String) -> NSTextCheckingResult? {
        let patterns = [#"[Ss](\d{1,2})[ ._-]?[Ee](\d{1,2})"#, #"\b(\d{1,2})[xX](\d{1,2})\b"#]
        let full = NSRange(name.startIndex..., in: name)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: name, range: full) {
                return match
            }
        }
        return nil
    }

    /// Retire les caractères interdits dans un nom de fichier + normalise les espaces.
    private static func sanitize(_ value: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = String(value.unicodeScalars.filter { !illegal.contains($0) })
        return cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                      .trimmingCharacters(in: .whitespaces)
    }
}

/// Calcul de taille (récursif pour les dossiers, taille allouée des fichiers).
enum DiskUsage {
    static func size(of url: URL) -> Int64 {
        let sizeKeys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        if url.isDirectory {
            let keys = sizeKeys.union([.isRegularFileKey])
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
            var total: Int64 = 0
            for case let file as URL in enumerator {
                guard let v = try? file.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
                total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            }
            return total
        }
        let v = try? url.resourceValues(forKeys: sizeKeys)
        return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
    }
}

/// Compare récursivement deux dossiers par chemin relatif (différent = taille distincte).
enum FolderComparator {
    struct Result: Equatable {
        let onlyA: [String]
        let onlyB: [String]
        let different: [String]
    }

    static func compare(_ a: URL, _ b: URL) -> Result {
        let mapA = relativeFiles(a)
        let mapB = relativeFiles(b)
        let keysA = Set(mapA.keys)
        let keysB = Set(mapB.keys)
        let onlyA = keysA.subtracting(keysB).sorted()
        let onlyB = keysB.subtracting(keysA).sorted()
        let different = keysA.intersection(keysB).filter { mapA[$0] != mapB[$0] }.sorted()
        return Result(onlyA: onlyA, onlyB: onlyB, different: different)
    }

    /// [chemin relatif: taille] des fichiers réguliers (non cachés) sous `root`.
    private static func relativeFiles(_ root: URL) -> [String: Int64] {
        var map: [String: Int64] = [:]
        let base = root.path
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return map }
        for case let file as URL in enumerator {
            guard let v = try? file.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            let full = file.path
            let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : file.lastPathComponent
            map[rel] = Int64(v.fileSize ?? 0)
        }
        return map
    }
}

// MARK: - Saisons d'une série

/// Repérage des saisons (dossiers « Saison 01 », fichiers « S01E02 » / « 1x02 »)
/// et plan de rangement d'un dossier de série. Lecture disque : hors fil principal.
nonisolated enum SeasonFolders {
    struct Plan {
        /// Fichier en vrac → destination dans son dossier de saison.
        let moves: [(source: URL, destination: URL)]
        /// Dossiers de saison à créer (absents du dossier).
        let newFolders: [URL]
        let seasons: [Int]
    }

    /// « Saison 01 », « Season 2 », « S03 » → numéro de saison.
    static func seasonNumber(folderName name: String) -> Int? {
        let pattern = #"^(?:saison|season|s)[ ._-]*0*(\d{1,3})$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let r = Range(m.range(at: 1), in: name) else { return nil }
        return Int(name[r])
    }

    static func isSeasonFolder(_ url: URL) -> Bool {
        seasonNumber(folderName: url.lastPathComponent) != nil
    }

    static func seasonNumber(fileName: String) -> Int? {
        MediaRenamer.episodeTag(fromFileName: fileName).flatMap { Int($0.dropFirst().prefix(2)) }
    }

    /// Dossier d'une série ou d'un film (fiche + saisons dépliables), d'après son contenu
    /// direct et non son nom : dossiers de saison, épisodes « S01E02 » en vrac, ou un film
    /// (1 ou 2 vidéos sans numéro d'épisode). Un conteneur (« Series-2021 », « Films-4K »)
    /// n'en est pas un : ses sous-dossiers doivent s'ouvrir en colonne.
    static func isMediaFolder(_ folder: URL) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return false }
        var videos = 0
        var episodes = 0
        for entry in entries {
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if seasonNumber(folderName: entry.lastPathComponent) != nil { return true }
            } else if entry.isVideoFile {
                videos += 1
                if seasonNumber(fileName: entry.lastPathComponent) != nil { episodes += 1 }
            }
        }
        return episodes > 0 || (1...2).contains(videos)
    }

    static func folderName(season: Int) -> String {
        String(format: "Saison %02d", season)
    }

    /// Plan de rangement, seulement si la série compte au moins 2 saisons
    /// (vidéos en vrac + dossiers de saison existants) et qu'une vidéo est en vrac.
    /// Les sous-titres et autres fichiers portant un numéro d'épisode suivent leur saison.
    static func plan(for folder: URL) -> Plan? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        var existing: [Int: URL] = [:]
        var loose: [(URL, Int)] = []
        for entry in entries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                if let season = seasonNumber(folderName: entry.lastPathComponent), existing[season] == nil {
                    existing[season] = entry
                }
            } else if let season = seasonNumber(fileName: entry.lastPathComponent) {
                loose.append((entry, season))
            }
        }
        let looseVideoSeasons = Set(loose.filter { $0.0.isVideoFile }.map(\.1))
        let seasons = looseVideoSeasons.union(existing.keys)
        guard !looseVideoSeasons.isEmpty, seasons.count >= 2 else { return nil }
        var targets = existing
        var newFolders: [URL] = []
        for season in Set(loose.map(\.1)).sorted() where targets[season] == nil {
            let url = folder.appendingPathComponent(folderName(season: season), isDirectory: true)
            targets[season] = url
            newFolders.append(url)
        }
        let moves = loose.compactMap { file, season in
            targets[season].map { (source: file, destination: $0.appendingPathComponent(file.lastPathComponent)) }
        }
        return Plan(moves: moves, newFolders: newFolders, seasons: seasons.sorted())
    }
}
