import Foundation
import Combine

// MARK: - Recherche sauvegardée

/// Critères persistés d'une recherche latérale. Les contenus de fichiers ne
/// sont jamais indexés : le filtrage reste local au dossier affiché.
struct SavedSearch: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var nameContains: String
    var fileExtension: String
    var modifiedAfter: Date?

    init(id: UUID = UUID(), name: String, nameContains: String = "",
         fileExtension: String = "", modifiedAfter: Date? = nil) {
        self.id = id
        self.name = name
        self.nameContains = nameContains
        self.fileExtension = fileExtension
        self.modifiedAfter = modifiedAfter
    }

    func matches(_ url: URL) -> Bool {
        let query = nameContains.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty && !url.lastPathComponent.localizedCaseInsensitiveContains(query) { return false }
        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !ext.isEmpty && url.pathExtension.caseInsensitiveCompare(ext) != .orderedSame { return false }
        if let modifiedAfter {
            guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  date >= modifiedAfter else { return false }
        }
        return true
    }
}

@MainActor
final class SavedSearchStore: ObservableObject {
    static let shared = SavedSearchStore()
    private static let key = "sidebar.savedSearches.v1"

    @Published private(set) var searches: [SavedSearch] = []

    private init() { load() }

    func add(_ search: SavedSearch) {
        searches.append(search)
        save()
    }

    func update(_ search: SavedSearch) {
        guard let index = searches.firstIndex(where: { $0.id == search.id }) else { return }
        searches[index] = search
        save()
    }

    func remove(_ search: SavedSearch) {
        searches.removeAll { $0.id == search.id }
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let value = try? JSONDecoder().decode([SavedSearch].self, from: data) else { return }
        searches = value
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(searches) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
