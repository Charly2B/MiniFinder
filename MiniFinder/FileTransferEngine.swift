import Foundation
import Combine

@MainActor
final class FileTransferProgress: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var fraction: Double = 0.0      // 0...1
    @Published var title: String = ""
    @Published var bytesPerSecond: Double = 0  // B/s (approx)
    /// Taille totale connue du transfert (octets) — sert au temps restant.
    /// 0 = inconnue (extraction gz/bz2, compression de sous-processus).
    @Published var totalBytes: Int64 = 0
    private var startedAt = Date()

    func start(title: String) {
        self.title = title
        self.fraction = 0
        self.bytesPerSecond = 0
        self.totalBytes = 0
        self.startedAt = Date()
        self.isRunning = true
    }

    /// Temps restant estimé en secondes, nil tant qu'aucun pourcentage n'est connu.
    /// Octets restants / vitesse si le moteur les connaît, sinon extrapolation du
    /// temps écoulé (extraction : pas de vitesse, mais une fraction réelle).
    func remainingSeconds(now: Date = Date()) -> Double? {
        guard fraction > 0, fraction < 1 else { return nil }
        if totalBytes > 0, bytesPerSecond > 0 {
            return Double(totalBytes) * (1 - fraction) / bytesPerSecond
        }
        return now.timeIntervalSince(startedAt) * (1 - fraction) / fraction
    }

    /// Taille totale remontée par le moteur après son premier parcours.
    func reportTotal(_ total: Int64) {
        self.totalBytes = total
    }

    func update(fraction: Double, bytesPerSecond: Double) {
        self.fraction = min(1.0, max(0.0, fraction))
        self.bytesPerSecond = max(0, bytesPerSecond)
    }

    func finish() {
        self.fraction = 1.0
        self.bytesPerSecond = 0
        self.isRunning = false
    }
}

enum FileTransferError: Error, Equatable {
    case cannotCreateStreams
    case readFailed
    case writeFailed
    case cancelled
    case destinationInsideSource
    case itemChanged(String)
    case transferRecovery([String])
}

extension FileTransferError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .cannotCreateStreams:
            return "Impossible d'ouvrir le fichier source ou de créer le fichier de destination."
        case .readFailed:
            return "Erreur de lecture du fichier source."
        case .writeFailed:
            return "Erreur d'écriture (disque plein ou volume en lecture seule ?)."
        case .cancelled:
            return "Transfert annulé."
        case .destinationInsideSource:
            return "Impossible de copier ou déplacer un dossier à l'intérieur de lui-même."
        case .itemChanged(let name):
            return "« \(name) » a changé pendant le transfert. Relance l'opération."
        case .transferRecovery(let paths):
            return "Le transfert a échoué. Les éléments à récupérer sont conservés ici : \(paths.joined(separator: "\n"))"
        }
    }
}

/// Jeton d'annulation thread-safe pour un transfert en cours. Sert aussi
/// de garde de PAUSE : le thread de copie s'arrête aux points de reprise
/// sûrs (entre deux blocs / entre deux fichiers) tant que la pause est
/// active, et se réveille aussi bien sur `resume()` que sur `cancel()`.
final class TransferToken: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var paused    = false

    var isCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }
    var isPaused:    Bool { condition.lock(); defer { condition.unlock() }; return paused }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()       // réveille un thread bloqué en pause
        condition.unlock()
    }

    func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    /// Bloque le thread appelant tant que la pause est active (et que
    /// l'opération n'est pas annulée). Appelé par le moteur de transfert.
    func waitWhilePaused() {
        condition.lock()
        while paused, !cancelled {
            condition.wait()
        }
        condition.unlock()
    }
}

/// Anti-veille : pendant un transfert, une extraction, une duplication ou
/// une compression (potentiellement longs, notamment vers un NAS), le Mac
/// ne doit pas s'endormir et couper l'opération en pleine route.
/// Une activité revendiquée auprès de ProcessInfo permet à l'écran de se
/// mettre en veille mais empêche la veille système. Usage imbriqué sûr :
/// chaque `begin` possède un compteur, `end` ne rend la veille que quand
/// toutes les opérations sont terminées.
final class SleepBlocker: @unchecked Sendable {

    static let shared = SleepBlocker()
    private init() {}

    private let lock = NSLock()
    private var activity: NSObjectProtocol?
    private var count = 0

    func begin(_ reason: String) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "MiniFinder : \(reason)")
        }
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard count > 0 else { return }
        count -= 1
        if count == 0, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }
}

// MARK: - File d'attente des transferts

/// File FIFO des opérations lourdes (transferts, extractions, compressions).
/// Une seule opération lourde à la fois : les suivantes déposées pendant
/// qu'une autre tourne attendent et s'exécutent l'une après l'autre.
/// La vue lit `current` + `waiting` pour dessiner le panneau de transfert
/// (élément en cours avec progression, Pause/Stop, liste d'attente).
@MainActor
final class TransferQueue: ObservableObject {

    static let shared = TransferQueue()
    private init() {}

    struct Job: Identifiable {
        let id = UUID()
        let title: String
        /// Détail discrétique (nombre d'éléments, dossier de destination…).
        let detail: String
        /// Pause disponible : nécessite un moteur à points de reprise sûrs
        /// (transferts oui ; compression/extraction de sous-processus, non).
        let canPause: Bool
        /// Stop disponible : nécessite un jeton pris en compte par le travail.
        let canStop: Bool
        /// Toujours fourni (Stop) ; utilisé par Pause quand `canPause`.
        let token: TransferToken
    }

    /// Job en cours d'exécution (nil = machine à l'arrêt).
    @Published private(set) var current: Job?
    /// Pause active sur le job courant (pour le libellé du bouton).
    @Published private(set) var currentPaused = false
    /// Jobs déposés en attente (ordre FIFO).
    @Published private(set) var waiting: [Job] = []

    /// Corps des jobs en attente, indexés par id (le travail à exécuter quand
    /// leur tour viendra).
    private var waitingBodies: [UUID: () -> Void] = [:]

    /// Dépose un job : démarré immédiatement si rien ne tourne, sinon mis
    /// en file d'attente et exécuté quand le courant se termine. Le body
    /// s'exécute HORS thread principal (fonction bloquante du job).
    func enqueue(_ job: Job, body: @escaping () -> Void) {
        if current == nil {
            start(job, body: body)
        } else {
            waiting.append(job)
            waitingBodies[job.id] = body
        }
    }

    /// Le utilisateur retire un job de la file d'attente avant son tour.
    func removeWaiting(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        waitingBodies.removeValue(forKey: id)
    }

    /// À appeler par le job à sa fin (réussite, échec OU arrêt utilisateur),
    /// sur le thread principal : libère la file et démarre le job suivant.
    func finishedCurrent() {
        current = nil
        currentPaused = false
        guard let next = waiting.first else { return }
        let body = waitingBodies[next.id]
        removeWaiting(next.id)
        if let body {
            start(next, body: body)
        }
    }

    /// Pause : le moteur s'arrête au prochain point de reprise sûr. La veille
    /// reste bloquée tant que la pause dure (SleepBlocker.end()/begin() par
    /// la vue au moment de pause/reprise — compteur imperméable aux paires).
    func pauseCurrent() {
        guard let job = current, job.canPause else { return }
        job.token.pause()
        currentPaused = true
        SleepBlocker.shared.end()
    }

    func resumeCurrent() {
        guard let job = current, job.canPause else { return }
        job.token.resume()
        currentPaused = false
        SleepBlocker.shared.begin("Transfert en reprise")
    }

    /// Stop : rend le décompte à la fin du fichier déplacé en cours (n'interrompt
    /// jamais un fichier partiellement copié — le moteur efface le partiel).
    /// Les fichiers déjà terminés restent en place.
    func stopCurrent() {
        guard let job = current, job.canStop else { return }
        job.token.cancel()
    }

    private func start(_ job: Job, body: @escaping () -> Void) {
        current = job
        currentPaused = false
        DispatchQueue.global(qos: .userInitiated).async { body() }
    }
}

final class FileTransferEngine {

    private final class Counter { var value: Int64 = 0 }

    /// Normalise une URL source avant transfert.
    /// - Sous /Volumes : aucune transformation (chemin réseau = symlink).
    /// - Ailleurs : résout les symlinks des parents, garde le composant final.
    static func prepareSource(_ url: URL) -> URL {
        let comps = url.pathComponents
        if comps.count >= 2 && comps[1] == "Volumes" { return url }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(url.lastPathComponent,
                                             isDirectory: url.isDirectory)
    }

    static func entryExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// `true` si les deux chemins vivent sur le même volume (décide
    /// copie ou déplacement par défaut au drag & drop, façon Finder).
    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        do {
            let srcVolume = try FileManager.default.attributesOfFileSystem(forPath: a.path)
            let targetVolume = try FileManager.default.attributesOfFileSystem(forPath: b.path)
            guard let srcNumber = srcVolume[.systemNumber] as? NSNumber,
                  let targetNumber = targetVolume[.systemNumber] as? NSNumber else { return false }
            return srcNumber == targetNumber
        } catch {
            return false
        }
    }

    private struct SpeedSample {
        var lastReportTime: CFAbsoluteTime
        var lastReportBytes: Int64
        var smoothedBps: Double
    }

    static func transfer(items: [URL],
                         mode: FileClipboardMode,
                         into targetDir: URL,
                         uniqueDestination: @escaping (URL) -> URL,
                         progress: FileTransferProgress,
                         token: TransferToken,
                         completion: @escaping @MainActor (Result<Void, Error>) -> Void,
                         destinationOverrides: [URL?]? = nil,
                         replacementRecorded: ((URL) -> Void)? = nil,
                         destinationRecorded: ((URL, URL) -> Void)? = nil) {

        // Normalisation : résout UNIQUEMENT les symlinks des répertoires parents.
        // Le composant final est préservé tel quel — un lien symbolique reste un
        // lien symbolique (comportement Finder). Résoudre le composant final
        // suivrait la cible et copieraient son contenu, potentiellement en
        // dehors du dossier source.
        // Règle /Volumes : un chemin de volume réseau est un symlink — zéro
        // transformation (cf. URL.normalized).
        let items = items.map { Self.prepareSource($0) }
        let uniqueDestinationFn = uniqueDestination

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let totalBytes = try totalSize(of: items)
                let done = Counter()
                // Taille totale → ETA dans le panneau de transfert.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { progress.reportTotal(totalBytes) }
                }

                var sample = SpeedSample(
                    lastReportTime: CFAbsoluteTimeGetCurrent(),
                    lastReportBytes: 0,
                    smoothedBps: 0
                )

                // Throttle updates to avoid spikes (e.g. dt too small).
                let minReportInterval: CFAbsoluteTime = 0.25

                func reportIfNeeded(force: Bool = false) {
                    guard totalBytes > 0 else { return }

                    let now = CFAbsoluteTimeGetCurrent()
                    let dt = now - sample.lastReportTime
                    if !force, dt < minReportInterval { return }
                    if dt <= 0 { return }

                    let deltaBytes = done.value - sample.lastReportBytes
                    if deltaBytes < 0 { return }

                    let instant = Double(deltaBytes) / dt

                    // Smooth to stabilize. Smaller alpha => less jitter.
                    let alpha = 0.12
                    sample.smoothedBps = (sample.smoothedBps == 0) ? instant : (alpha * instant + (1 - alpha) * sample.smoothedBps)

                    sample.lastReportTime = now
                    sample.lastReportBytes = done.value

                    let frac = Double(done.value) / Double(totalBytes)
                    let speed = sample.smoothedBps

                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            progress.update(fraction: frac, bytesPerSecond: speed)
                        }
                    }
                }

                // Réutilisé par tous les fichiers du transfert, sans allocation pour un renommage local.
                var copyBuffer: [UInt8] = []
                for (index, src) in items.enumerated() {
                    if token.isCancelled { throw FileTransferError.cancelled }
                    // Pause : arrêt propre au point de reprise (entre fichiers).
                    token.waitWhilePaused()
                    if token.isCancelled { throw FileTransferError.cancelled }
                    // destinationOverrides[i] : nil = uniquification classique ;
                    // URL = destination imposée (conflit « Remplacer »).
                    let forced: URL? = destinationOverrides?[safe: index] ?? nil
                    let dst = forced ?? uniqueDestinationFn(src)
                    let replaced = try transferItem(from: src, to: dst, into: targetDir, mode: mode,
                                                    replace: forced != nil, done: done, token: token,
                                                    buffer: &copyBuffer, report: { reportIfNeeded() })
                    // Seules les opérations terminées alimentent l'annulation et l'actualisation.
                    if replaced { replacementRecorded?(dst) }
                    destinationRecorded?(src, dst)
                    reportIfNeeded(force: true)
                }

                DispatchQueue.main.async { MainActor.assumeIsolated { progress.finish() } }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { MainActor.assumeIsolated { progress.finish() } }
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func transferItem(from source: URL, to destination: URL, into target: URL,
                                     mode: FileClipboardMode, replace: Bool, done: Counter,
                                     token: TransferToken, buffer: inout [UInt8], report: () -> Void) throws -> Bool {
        let fm = FileManager.default
        // Vérifie le lien lui-même, même si sa cible a disparu.
        let attributes = try fm.attributesOfItem(atPath: source.path)
        let destinationAttributes = replace ? try? fm.attributesOfItem(atPath: destination.path) : nil
        let sameItem = destinationAttributes.map { existing in
            guard let volume = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { return false }
            return volume == existing[.systemNumber] as? NSNumber && inode == existing[.systemFileNumber] as? NSNumber
        } ?? false
        if source.path == destination.path || sameItem {
            throw FileTransferError.destinationInsideSource
        }
        if attributes[.type] as? FileAttributeType == .typeDirectory {
            let sourcePath = source.resolvingSymlinksInPath().path
            let targetPath = target.resolvingSymlinksInPath().path
            let prefix = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
            if targetPath == sourcePath || targetPath.hasPrefix(prefix) {
                throw FileTransferError.destinationInsideSource
            }
        }
        if destinationAttributes?[.type] as? FileAttributeType == .typeDirectory {
            let destinationPath = destination.resolvingSymlinksInPath().path
            let sourceParent = source.deletingLastPathComponent().resolvingSymlinksInPath().path
            if sourceParent == destinationPath || sourceParent.hasPrefix(destinationPath + "/") {
                throw FileTransferError.destinationInsideSource
            }
        }

        let movesDirectly = mode == .cut && sameVolume(source.deletingLastPathComponent(), target)
        let moveSize = movesDirectly ? try size(of: source) : 0
        if movesDirectly, !replace {
            if token.isCancelled { throw FileTransferError.cancelled }
            try validateUnchanged(source, attributes: attributes)
            try fm.moveItem(at: source, to: destination)
            done.value += moveSize
            return false
        }

        // Une copie incomplète reste isolée. L'existant n'est déplacé qu'une fois la copie prête.
        let transferID = UUID().uuidString
        let staged = target.appendingPathComponent(".MiniFinder-transfert-\(transferID)")
        defer { if !movesDirectly { try? fm.removeItem(at: staged) } }
        let ready = movesDirectly ? source : staged
        var copiedEntries: [(url: URL, attributes: [FileAttributeKey: Any])] = []
        if !movesDirectly {
            try copyRecursive(src: source, dst: ready, done: done, token: token, buffer: &buffer, report: report) { url, attributes in
                if mode == .cut { copiedEntries.append((url, attributes)) }
            }
        }
        if token.isCancelled { throw FileTransferError.cancelled }
        if mode == .cut { try validateUnchanged(source, attributes: attributes) }
        for entry in copiedEntries {
            if token.isCancelled { throw FileTransferError.cancelled }
            try validateUnchanged(entry.url, attributes: entry.attributes)
        }
        if let destinationAttributes { try validateUnchanged(destination, attributes: destinationAttributes) }

        let backup = target.appendingPathComponent(".MiniFinder-précédent-\(transferID)")
        var originals: [(stored: URL, location: URL)] = []
        do {
            if mode == .cut, !movesDirectly {
                // Le retrait de la source doit être possible avant de toucher à la destination.
                let sourceBackup = source.deletingLastPathComponent()
                    .appendingPathComponent(".MiniFinder-source-\(transferID)")
                try fm.moveItem(at: source, to: sourceBackup)
                originals.append((sourceBackup, source))
            }
            if destinationAttributes != nil {
                try fm.moveItem(at: destination, to: backup)
                originals.append((backup, destination))
            }
            try fm.moveItem(at: ready, to: destination)
        } catch {
            var recoveryPaths: [String] = []
            for original in originals.reversed() {
                do { try fm.moveItem(at: original.stored, to: original.location) }
                catch { recoveryPaths.append(original.stored.path) }
            }
            if !recoveryPaths.isEmpty { throw FileTransferError.transferRecovery(recoveryPaths) }
            throw error
        }
        for original in originals { try? fm.removeItem(at: original.stored) }
        if movesDirectly { done.value += moveSize }
        return destinationAttributes != nil
    }

    private static func validateUnchanged(_ url: URL, attributes: [FileAttributeKey: Any]) throws {
        let current = try FileManager.default.attributesOfItem(atPath: url.path)
        let keys: [FileAttributeKey] = [.type, .systemNumber, .systemFileNumber, .size, .modificationDate]
        guard keys.allSatisfy({ (current[$0] as? NSObject) == (attributes[$0] as? NSObject) }) else {
            throw FileTransferError.itemChanged(url.lastPathComponent)
        }
    }

    private static func totalSize(of urls: [URL]) throws -> Int64 {
        var total: Int64 = 0
        for url in urls { total += try size(of: url) }
        return total
    }

    private static func size(of url: URL) throws -> Int64 {
        let fm = FileManager.default
        if (try? fm.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType == .typeSymbolicLink {
            return 0
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            return Int64(values.fileSize ?? 0)
        }

        // PAS de .skipsHiddenFiles : les fichiers cachés sont copiés (et donc comptés) —
        // les ignorer en mode « couper » les ferait disparaître avec le dossier source.
        let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])
        var total: Int64 = 0
        while let u = enumerator?.nextObject() as? URL {
            let vals = try u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if vals.isDirectory == true { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }

    private static func copyRecursive(src: URL,
                                      dst: URL,
                                      done: Counter,
                                      token: TransferToken,
                                      buffer: inout [UInt8],
                                      report: () -> Void,
                                      recordSource: (URL, [FileAttributeKey: Any]) -> Void) throws {
        if token.isCancelled { throw FileTransferError.cancelled }
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: src.path)
        recordSource(src, attributes)
        let type = attributes[.type] as? FileAttributeType

        // Lien symbolique : recréé tel quel (sans le suivre), comme le Finder.
        if type == .typeSymbolicLink {
            let destination = try fm.destinationOfSymbolicLink(atPath: src.path)
            try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: destination)
            return
        }

        if type != .typeDirectory {
            try copyFileWithProgress(src: src, dst: dst, done: done, token: token, buffer: &buffer, report: report)
            copyBasicAttributes(from: src, to: dst)
            return
        }

        // Le dossier cible choisi doit encore exister au moment d'écrire.
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)

        // PAS de .skipsHiddenFiles : en mode « couper », un fichier caché non copié
        // serait perdu à la suppression du dossier source.
        let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: [.isDirectoryKey])
        for child in children {
            let childDst = dst.appendingPathComponent(child.lastPathComponent)
            try copyRecursive(src: child, dst: childDst, done: done, token: token,
                              buffer: &buffer, report: report, recordSource: recordSource)
        }
        copyBasicAttributes(from: src, to: dst)
    }

    /// Reporte dates et permissions POSIX de la source sur la copie (comme le Finder).
    private static func copyBasicAttributes(from src: URL, to dst: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: src.path) else { return }
        var keep: [FileAttributeKey: Any] = [:]
        for key: FileAttributeKey in [.creationDate, .modificationDate, .posixPermissions] {
            if let value = attrs[key] { keep[key] = value }
        }
        guard !keep.isEmpty else { return }
        try? FileManager.default.setAttributes(keep, ofItemAtPath: dst.path)
    }

    private static func copyFileWithProgress(src: URL,
                                            dst: URL,
                                            done: Counter,
                                            token: TransferToken,
                                            buffer: inout [UInt8],
                                            report: () -> Void) throws {
        guard let input = InputStream(url: src),
              let output = OutputStream(url: dst, append: false) else {
            throw FileTransferError.cannotCreateStreams
        }

        input.open()
        output.open()
        defer { input.close(); output.close() }

        if buffer.isEmpty {
            buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        }
        let bufferSize = buffer.count

        while true {
            // Pause : arrêt propre entre deux blocs (1 Mo de compartiment).
            token.waitWhilePaused()
            if token.isCancelled {
                throw FileTransferError.cancelled
            }
            let readCount = input.read(&buffer, maxLength: bufferSize)
            if readCount < 0 { throw FileTransferError.readFailed }
            if readCount == 0 { break }

            var writtenTotal = 0
            while writtenTotal < readCount {
                let written: Int = buffer.withUnsafeBytes { rawBuf -> Int in
                    guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                    return output.write(base.advanced(by: writtenTotal), maxLength: readCount - writtenTotal)
                }
                if written <= 0 { throw FileTransferError.writeFailed }
                writtenTotal += written
            }

            done.value += Int64(readCount)
            report()
        }
        if output.streamStatus == .error { throw FileTransferError.writeFailed }
    }
}
