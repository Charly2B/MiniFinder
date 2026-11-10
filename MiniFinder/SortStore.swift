import SwiftUI
import Combine

// MARK: - Options de tri

enum SortField: String, CaseIterable, Codable {
    case none         = "Aucun"
    case name         = "Nom"
    case kind         = "Extension"
    case appCategory  = "Catégorie d’application"
    case lastOpened   = "Date de dernière ouverture"
    case dateAdded    = "Date de l’ajout"
    case dateModif    = "Modifié"
    case dateCreate   = "Créé"
    case size         = "Taille"

    /// Libellé affiché dans le menu. Les valeurs brutes restent stables pour
    /// ne pas invalider le tri mémorisé dans UserDefaults.
    var displayName: String {
        switch self {
        case .dateModif:  return "Date de modification"
        case .dateCreate: return "Date de création"
        default:          return rawValue
        }
    }

    var systemImage: String {
        switch self {
        case .none:        return "line.3.horizontal.decrease"
        case .name:        return "character.cursor.ibeam"
        case .kind:        return "doc.badge.ellipsis"
        case .appCategory: return "square.grid.2x2"
        case .lastOpened:  return "clock.arrow.circlepath"
        case .dateAdded:   return "tray.and.arrow.down"
        case .size:        return "scalemass.fill"
        case .dateModif:   return "clock.fill"
        case .dateCreate:  return "calendar.badge.plus"
        }
    }
}

enum SortOrder: String, Codable {
    case ascending  = "ascending"
    case descending = "descending"
}

// MARK: - Store global

final class SortStore: ObservableObject {
    static let shared = SortStore()

    @Published var field: SortField = .name
    @Published var order: SortOrder = .ascending
    @Published var foldersFirst: Bool = true

    private let defaults: UserDefaults
    private let namespace: String?
    private var keyField: String { preferenceKey("sort.field") }
    private var keyOrder: String { preferenceKey("sort.order") }
    private var keyFolders: String { preferenceKey("sort.foldersFirst") }

    private func preferenceKey(_ key: String) -> String {
        namespace.map { "browserPane.\($0).\(key)" } ?? key
    }

    init(namespace: String? = nil, defaults: UserDefaults = .standard) {
        self.namespace = namespace
        self.defaults = defaults
        if let raw = defaults.string(forKey: keyField),
           let f = SortField(rawValue: raw) { field = f }
        if let raw = defaults.string(forKey: keyOrder),
           let o = SortOrder(rawValue: raw) { order = o }
        foldersFirst = defaults.object(forKey: keyFolders) as? Bool ?? true
    }

    func setField(_ f: SortField) {
        if field == f {
            order = (order == .ascending) ? .descending : .ascending
        } else {
            field = f
            order = .ascending
        }
        persist()
    }

    func toggleFoldersFirst() {
        foldersFirst.toggle()
        persist()
    }

    private func persist() {
        defaults.set(field.rawValue,   forKey: keyField)
        defaults.set(order.rawValue,   forKey: keyOrder)
        defaults.set(foldersFirst,      forKey: keyFolders)
        NotificationCenter.default.post(name: .sortChanged, object: self)
    }

    /// Trie un tableau d'URLs selon les préférences actuelles.
    /// `Aucun` conserve l'ordre naturel du dossier (comme le Finder).
    func sort(_ urls: [URL]) -> [URL] {
        guard field != .none else { return urls }

        struct Meta {
            let url: URL
            let isDir: Bool
            let fileSize: Int
            let modDate: Date
            let createDate: Date
            let addedDate: Date
            let lastOpened: Date
            let appCategory: String
        }

        // Trois attributs viennent de Spotlight (dernière ouverture et
        // catégorie d'application) : ils ne sont interrogés que si le tri
        // actif en a besoin, pour ne pas ralentir les tris classiques.
        let needsSpotlight = (field == .lastOpened || field == .appCategory)

        // Pré-calcul de toutes les métadonnées en un seul passage
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey,
                                         .contentModificationDateKey, .creationDateKey,
                                         .addedToDirectoryDateKey]
        let metas: [Meta] = urls.map { u in
            let vals = try? u.resourceValues(forKeys: keys)
            var lastOpened = Date.distantPast
            var category = ""
            if needsSpotlight, let item = NSMetadataItem(url: u) {
                if let date = item.value(forAttribute: "kMDItemLastUsedDate") as? Date {
                    lastOpened = date
                }
                if let categories = item.value(forAttribute: "kMDItemApplicationCategories") as? [String] {
                    category = categories.first ?? ""
                }
            }
            return Meta(
                url:         u,
                isDir:       vals?.isDirectory ?? u.isDirectory,
                fileSize:    vals?.fileSize ?? 0,
                modDate:     vals?.contentModificationDate ?? .distantPast,
                createDate:  vals?.creationDate ?? .distantPast,
                addedDate:   vals?.addedToDirectoryDate ?? .distantPast,
                lastOpened:  lastOpened,
                appCategory: category
            )
        }

        let sorted = metas.sorted { a, b in
            if foldersFirst, a.isDir != b.isDir { return a.isDir }

            let asc: Bool
            switch field {
            case .name:
                asc = a.url.lastPathComponent.localizedCaseInsensitiveCompare(b.url.lastPathComponent) == .orderedAscending
            case .kind:
                let ea = a.url.pathExtension.lowercased()
                let eb = b.url.pathExtension.lowercased()
                if ea == eb {
                    asc = a.url.lastPathComponent.localizedCaseInsensitiveCompare(b.url.lastPathComponent) == .orderedAscending
                } else {
                    asc = ea < eb
                }
            case .size:       asc = a.fileSize   < b.fileSize
            case .dateModif:  asc = a.modDate    < b.modDate
            case .dateCreate: asc = a.createDate < b.createDate
            case .dateAdded:  asc = a.addedDate  < b.addedDate
            case .lastOpened: asc = a.lastOpened < b.lastOpened
            case .appCategory:
                // Les fichiers sans catégorie passent après les applications.
                if a.appCategory == b.appCategory {
                    asc = a.url.lastPathComponent.localizedCaseInsensitiveCompare(b.url.lastPathComponent) == .orderedAscending
                } else if a.appCategory.isEmpty {
                    asc = false
                } else if b.appCategory.isEmpty {
                    asc = true
                } else {
                    asc = a.appCategory.localizedCaseInsensitiveCompare(b.appCategory) == .orderedAscending
                }
            case .none:
                asc = true
            }

            return order == .ascending ? asc : !asc
        }

        return sorted.map(\.url)
    }
}
