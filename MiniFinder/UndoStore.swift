import Foundation
import Combine
import AppKit

/// Paire de chemins d'une opération annulable (source → destination finale).
/// Pour .trash : source = emplacement d'origine, destination = item dans la Corbeille.
/// Pour .rename : source = ancien nom, destination = nouveau nom.
struct PathPair: Codable, Equatable {
    let source: URL
    let destination: URL
}

enum UndoKind: String, Codable {
    case move     // ⌘X/⌘V, drag ⌘
    case copy     // ⌘C/⌘V, drag (exemplaire créé)
    case trash    // mise à la Corbeille
    case rename   // renommage
}

/// Opération annulable, sérialisable (persistance 24 h).
struct UndoOperation: Codable, Equatable {
    let kind: UndoKind
    let items: [PathPair]
}

/// Pile d'annulation/retablissement de MiniFinder : enregistre les dernières
/// opérations de fichiers pour les annuler avec ⌘Z et les rejouer avec ⌘⇧Z,
/// à la façon du Finder.
///
/// Les opérations sont décrites par des données (UndoOperation) et non des
/// fermetures : elles sont jouées ici (I/O en arrière-plan) — ce qui permet
/// de les PERSISTER sur disque et de les annuler même après relance, comme
/// FileOctopus (les 20 dernières, 24 heures).
@MainActor
final class UndoStore: ObservableObject {

    private struct Entry {
        let label: String
        let operation: UndoOperation
    }

    enum Direction { case undo, redo }

    /// Appelé sur le thread principal quand une annulation/rétablissement
    /// vient de finir — la vue rafraîchit ses colonnes.
    var onCompleted: ((UndoOperation, Direction) -> Void)?

    /// Étiquette de la dernière opération enregistrée (menu « Annuler … »).
    @Published private(set) var lastActionLabel: String?

    private static let limit = 20
    private static let retentionInterval: TimeInterval = 24 * 3600
    private static let activeStores = NSHashTable<UndoStore>.weakObjects()

    private var entries: [Entry] = []     // dernier élément = opération la plus récente
    private var redoEntries: [Entry] = [] // vidée à la prochaine opération

    var canUndo: Bool { !entries.isEmpty }
    var canRedo: Bool { !redoEntries.isEmpty }

    /// Label de la dernière opération annulée, pour « Rétablir … ».
    var lastRedoLabel: String? { redoEntries.last?.label }

    init() {
        entries = Self.loadHistory()
        lastActionLabel = entries.last?.label
        Self.activeStores.add(self)
    }

    /// Un ancien chemin ne doit plus désigner le nouvel élément après un remplacement.
    static func invalidateReplacements(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let paths = Set(urls.map { FileTransferEngine.prepareSource($0).path })
        func contains(_ parent: String, _ child: String) -> Bool {
            parent == child || child.hasPrefix(parent == "/" ? "/" : parent + "/")
        }
        func touchesReplacement(_ url: URL) -> Bool {
            let path = FileTransferEngine.prepareSource(url).path
            return paths.contains { contains($0, path) || contains(path, $0) }
        }
        func keepingValidItems(_ operation: UndoOperation) -> UndoOperation? {
            let items = operation.items.filter { !touchesReplacement($0.source) && !touchesReplacement($0.destination) }
            guard !items.isEmpty else { return nil }
            return UndoOperation(kind: operation.kind, items: items)
        }
        func validEntry(_ entry: Entry) -> Entry? {
            guard let operation = keepingValidItems(entry.operation) else { return nil }
            return Entry(label: entry.label, operation: operation)
        }

        for store in activeStores.allObjects {
            store.entries = store.entries.compactMap(validEntry)
            store.redoEntries = store.redoEntries.compactMap(validEntry)
            store.lastActionLabel = store.entries.last?.label
        }
        let file = historyFileURL
        guard let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode([StoredEntry].self, from: data) else { return }
        let valid = stored.compactMap { entry -> StoredEntry? in
            guard let operation = keepingValidItems(entry.operation) else { return nil }
            return StoredEntry(date: entry.date, label: entry.label, operation: operation)
        }
        if let updated = try? JSONEncoder().encode(valid) {
            try? updated.write(to: file, options: .atomic)
        }
    }

    // MARK: - API publique

    /// Enregistre une opération annulable (à appeler sur le thread principal,
    /// APRÈS la réussite de l'opération). Une nouvelle opération vide la pile
    /// de rétablissement (sémantique universelle des éditeurs), et la
    /// persistance couvre relance et crash.
    func record(label: String, operation: UndoOperation) {
        let entry = Entry(label: label, operation: operation)
        entries.append(entry)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        redoEntries.removeAll()
        lastActionLabel = label
        Self.appendHistory(entry)
    }

    /// Annule la dernière opération. Beep si plus rien ne peut être annulé.
    func undo() {
        guard TransferQueue.shared.current == nil else { NSSound.beep(); return }
        guard let entry = entries.popLast() else {
            NSSound.beep()
            return
        }
        redoEntries.append(entry)
        lastActionLabel = entries.last?.label
        perform(entry, direction: .undo)
    }

    /// Rétablit la dernière opération annulée. Beep si rien à rétablir.
    func redo() {
        guard TransferQueue.shared.current == nil else { NSSound.beep(); return }
        guard let entry = redoEntries.popLast() else {
            NSSound.beep()
            return
        }
        entries.append(entry)
        lastActionLabel = entries.last?.label
        perform(entry, direction: .redo)
    }

    /// Vide la pile ET l'historique persisté (ex. nettoyage volontaire).
    func clear() {
        entries.removeAll()
        redoEntries.removeAll()
        lastActionLabel = nil
        Self.clearHistory()
    }

    // MARK: - Exécution (I/O en arrière-plan)

    private func perform(_ entry: Entry, direction: Direction) {
        let operation = entry.operation
        let title = direction == .undo ? "Annuler" : "Rétablir"
        let job = TransferQueue.Job(title: title, detail: entry.label, canPause: false, canStop: false, token: TransferToken())
        TransferQueue.shared.enqueue(job) { [weak self] in
            Self.apply(operation, direction: direction)
            DispatchQueue.main.async {
                self?.onCompleted?(operation, direction)
                TransferQueue.shared.finishedCurrent()
            }
        }
    }

    /// Joue chaque paire de l'opération dans le sens demandé. Best-effort :
    /// un item disparu entre-temps est simplement sauté (comportement
    /// FileOctopus : « ne jamais deviner » — on ne remplace rien).
    private static func apply(_ operation: UndoOperation, direction: Direction) {
        for pair in operation.items {
            switch (operation.kind, direction) {
            case (.move, .undo), (.trash, .undo), (.rename, .undo):
                // Annulation : ramène l'item vers son emplacement/nom d'origine.
                restoreItem(from: pair.destination, to: pair.source)
            case (.move, .redo), (.rename, .redo):
                moveItemSafely(from: pair.source, to: pair.destination)
            case (.copy, .redo):
                copyItemSafely(from: pair.source, to: pair.destination)
            case (.copy, .undo):
                // Une annulation de copie SUPPRIME l'exemplaire (origines intactes).
                try? FileManager.default.removeItem(at: pair.destination)
            case (.trash, .redo):
                #if os(macOS)
                // ⌘⇧Z d'une mise à la Corbeille : re-corbeille depuis l'origine.
                if FileManager.default.fileExists(atPath: pair.source.path) {
                    var resultingURL: NSURL?
                    try? FileManager.default.trashItem(at: pair.source, resultingItemURL: &resultingURL)
                }
                #endif
            }
        }
    }

    /// Ramène un item à l'emplacement d'origine (uniquifié si occupé entre-temps).
    private static func restoreItem(from item: URL, to origin: URL) {
        guard FileManager.default.fileExists(atPath: item.path) else { return }
        var target = origin
        if FileManager.default.fileExists(atPath: target.path) {
            target = uniqueDestination(forInDirectory: origin)
        }
        try? FileManager.default.moveItem(at: item, to: target)
    }

    private static func moveItemSafely(from: URL, to: URL) {
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        let target = uniqueDestination(forInDirectory: to)
        try? FileManager.default.moveItem(at: from, to: target)
    }

    private static func copyItemSafely(from: URL, to: URL) {
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        let target = uniqueDestination(forInDirectory: to)
        try? FileManager.default.copyItem(at: from, to: target)
    }

    /// Premier nom libre dans le dossier parent de `item`, à la façon du
    /// Finder : « nom », puis « nom 2 », « nom 3 »… (nom autonome local pour
    /// ne pas dépendre du FileNaming de la vue).
    private static func uniqueDestination(forInDirectory item: URL) -> URL {
        let parent = item.deletingLastPathComponent()
        let base  = item.deletingPathExtension().lastPathComponent
        let ext   = item.pathExtension
        var candidate = parent.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        var i = 0
        while FileManager.default.fileExists(atPath: candidate.path) {
            i += 1
            candidate = parent.appendingPathComponent(
                ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
        }
        return candidate
    }

    // MARK: - Persistance (20 opérations, 24 h)

    /// Historique persisté : uniquement noms/chemins — jamais de contenu
    /// (privacy : tout reste dans Application Support).
    private struct StoredEntry: Codable {
        let date: Date
        let label: String
        let operation: UndoOperation
    }

    private static var historyFileURL: URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let dir = support.appendingPathComponent("MiniFinder", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("operation-history.json")
    }

    /// Recharge l'historique au démarrage (filtre les opérations > 24 h).
    private static func loadHistory() -> [Entry] {
        guard let data = try? Data(contentsOf: historyFileURL),
              let stored = try? JSONDecoder().decode([StoredEntry].self, from: data) else {
            return []
        }
        let cutoff = Date().addingTimeInterval(-retentionInterval)
        return Array(stored.filter { $0.date > cutoff }.suffix(limit))
            .map { Entry(label: $0.label, operation: $0.operation) }
    }

    private static func appendHistory(_ entry: Entry) {
        var stored = (try? Data(contentsOf: historyFileURL))
            .map { (try? JSONDecoder().decode([StoredEntry].self, from: $0)) ?? [] } ?? []
        stored.append(StoredEntry(date: Date(), label: entry.label, operation: entry.operation))
        let cutoff = Date().addingTimeInterval(-retentionInterval)
        stored = Array(stored.filter { $0.date > cutoff }.suffix(limit))
        if let data = try? JSONEncoder().encode(stored) {
            try? data.write(to: historyFileURL, options: .atomic)
        }
    }

    private static func clearHistory() {
        try? FileManager.default.removeItem(at: historyFileURL)
    }
}

/// Collecte thread-safe des paires (source, destination) le long d'un
/// transfert, utilisée UNIQUEMENT pour construire l'annulation : on garde
/// des chemins, jamais de contenu.
final class DestinationRecorder: @unchecked Sendable {

    private let lock = NSLock()
    private var pairs: [(source: URL, destination: URL)] = []

    /// Appelé par FileTransferEngine pour chaque item au ras de sa création.
    func record(source: URL, destination: URL) {
        lock.lock()
        pairs.append((source, destination))
        lock.unlock()
    }

    /// Copie immédiate des paires (à appeler après la fin du transfert).
    var snapshot: [(source: URL, destination: URL)] {
        lock.lock()
        defer { lock.unlock() }
        return pairs
    }

    var isEmpty: Bool { snapshot.isEmpty }
}
