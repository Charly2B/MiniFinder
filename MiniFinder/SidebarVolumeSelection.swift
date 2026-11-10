import Foundation

/// Choix explicites des volumes affichés, indépendants des montages présents.
struct SidebarVolumeSelection {
    private(set) var names: [String]

    init(savedJSON: String?, legacyOrder: [String], legacyHidden: Set<String>) {
        let saved: [String]
        if let savedJSON {
            saved = savedJSON.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        } else {
            saved = legacyOrder.filter { !legacyHidden.contains($0) }
        }
        var seen = Set<String>()
        names = saved.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var json: String {
        guard let data = try? JSONEncoder().encode(names),
              let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }

    func visibleVolumes(in mounted: [URL]) -> [URL] {
        var volumesByName: [String: URL] = [:]
        for url in mounted { volumesByName[url.lastPathComponent] = url }
        return names.compactMap { volumesByName[$0] }
    }

    mutating func setSelected(_ selected: Bool, name: String) {
        if selected {
            if !name.isEmpty && !names.contains(name) { names.append(name) }
        } else {
            names.removeAll { $0 == name }
        }
    }

    /// Réordonne uniquement les volumes visibles, sans déplacer les absents.
    mutating func reorderVisible(_ ordered: [String]) {
        var seen = Set<String>()
        let visible = ordered.filter { names.contains($0) && seen.insert($0).inserted }
        let visibleSet = Set(visible)
        var iterator = visible.makeIterator()
        names = names.map { visibleSet.contains($0) ? iterator.next() ?? $0 : $0 }
    }
}
