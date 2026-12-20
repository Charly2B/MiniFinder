import SwiftUI
import AppKit
import Combine

// MARK: - Store de recherche Spotlight

/// Recherche globale sur tout le Mac via `mdfind` (Spotlight), façon « Ce Mac » du Finder.
/// La recherche tourne en arrière-plan avec un léger debounce ; les résultats (limités)
/// sont publiés sur le thread principal.
// Toutes les mutations des propriétés publiées ont lieu sur le thread principal
// (bindings SwiftUI, asyncAfter main, main.async) : l'annotation rend cette
// contrainte explicite.
@MainActor
final class SpotlightSearchStore: ObservableObject {
    @Published var query: String = ""
    @Published private(set) var results: [URL] = []
    @Published private(set) var isSearching: Bool = false

    /// Nombre maximum de résultats affichés (garde l'UI fluide).
    let maxResults = 300

    /// `true` dès qu'une requête non vide est saisie → l'UI bascule en mode résultats.
    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var pendingWork: DispatchWorkItem?
    private var runningProcess: Process?

    // ── API ────────────────────────────────────────────────────────────────

    /// Met à jour la requête (depuis le champ) et planifie une recherche.
    func updateQuery(_ newValue: String) {
        query = newValue
        scheduleSearch()
    }

    /// Réinitialise tout (vide le champ, stoppe la recherche en cours).
    func clear() {
        pendingWork?.cancel()
        cancelProcess()
        query = ""
        results = []
        isSearching = false
    }

    // ── Recherche ────────────────────────────────────────────────────────────

    private func scheduleSearch() {
        pendingWork?.cancel()
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else {
            cancelProcess()
            results = []
            isSearching = false
            return
        }
        isSearching = true
        let work = DispatchWorkItem { [weak self] in self?.runSearch(term) }
        pendingWork = work
        // Léger debounce pour ne pas relancer mdfind à chaque frappe
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func runSearch(_ term: String) {
        cancelProcess()

        // Durcissement : on neutralise les métacaractères du langage de requête
        // Spotlight (guillemets, échappement, jokers) pour traiter le terme comme
        // une chaîne purement littérale — empêche toute injection de prédicat.
        let forbidden = CharacterSet(charactersIn: "\"\\*?")
        let safe = String(term.unicodeScalars.filter { !forbidden.contains($0) })
        guard !safe.isEmpty else { isSearching = false; return }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        // Recherche par nom de fichier, insensible à la casse et aux accents (cd)
        task.arguments = ["-0", "kMDItemFSName == \"*\(safe)*\"cd"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError  = Pipe()   // silence les erreurs
        runningProcess = task

        let limit = maxResults
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var urls: [URL] = []
            if (try? task.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                let output = String(data: data, encoding: .utf8) ?? ""
                urls = output
                    .components(separatedBy: "\0")
                    .filter { !$0.isEmpty }
                    .prefix(limit)
                    .map { URL(fileURLWithPath: $0) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                // Ignore le résultat si la requête a changé entre-temps
                guard self.query.trimmingCharacters(in: .whitespaces) == term else { return }
                self.results = urls
                self.isSearching = false
            }
        }
    }

    private func cancelProcess() {
        if let process = runningProcess, process.isRunning { process.terminate() }
        runningProcess = nil
    }
}

// MARK: - Champ de recherche (barre d'outils)

/// Champ de recherche compact placé dans la barre d'outils, à droite (façon Finder).
struct SpotlightSearchField: View {
    @ObservedObject var search: SpotlightSearchStore
    @EnvironmentObject var theme: ThemeStore
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.app(size: 12))
                .foregroundColor(theme.mainText.opacity(0.45))

            TextField("Rechercher dans tout le Mac…", text: Binding(
                get: { search.query },
                set: { search.updateQuery($0) }
            ))
            .textFieldStyle(.plain)
            .font(.app(size: 12))
            .foregroundColor(theme.mainText)
            .focused($focused)

            if !search.query.isEmpty {
                Button {
                    search.clear()
                    focused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.app(size: 12))
                        .foregroundColor(theme.mainText.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help("Effacer la recherche")
            }
        }
        .padding(.horizontal, 8)
        // Rétrécit au besoin (jusqu'à 150 pt) : à 230 pt fixes, la barre du haut dépassait le
        // panneau à sa largeur minimale (591 pt pour 562) et tout le panneau était décalé de 14,5 pt.
        .frame(minWidth: 150, idealWidth: 230, maxWidth: 230)
        .frame(height: 30)
        .background(theme.mainText.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Vue des résultats

/// Affiche les résultats Spotlight à plat (icône + nom + chemin), façon recherche Finder.
struct SearchResultsView: View {
    @EnvironmentObject var theme: ThemeStore
    @ObservedObject var search: SpotlightSearchStore
    /// Action déclenchée au double-clic / menu « Ouvrir ».
    let onOpen: (URL) -> Void

    @State private var selection: URL?

    var body: some View {
        VStack(spacing: 0) {
            // En-tête : compteur + indicateur de recherche
            HStack(spacing: 8) {
                Text(headerText)
                    .font(.app(size: 12, weight: .medium))
                    .foregroundStyle(theme.mainText.opacity(0.6))
                if search.isSearching {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            if search.results.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: search.isSearching ? "hourglass" : "magnifyingglass")
                        .font(.app(size: 30))
                        .foregroundStyle(theme.mainText.opacity(0.25))
                    Text(search.isSearching
                         ? "Recherche…"
                         : "Aucun résultat pour « \(search.query) »")
                        .font(.app(size: 13))
                        .foregroundStyle(theme.mainText.opacity(0.5))
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(search.results, id: \.self) { url in
                            SearchResultRow(url: url, isSelected: selection == url)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { onOpen(url) }
                                .onTapGesture { selection = url }
                                .contextMenu {
                                    Button("Ouvrir") { onOpen(url) }
                                    if FileOpening.canOpen([url]) {
                                        Menu(ContextMenuAction.openWith.title) {
                                            ForEach(FileOpening.applications(for: [url])) { application in
                                                Button(application.title) { FileOpening.open([url], with: application.url) }
                                            }
                                            Divider()
                                            Button("Autre…") { FileOpening.chooseApplication(for: [url]) }
                                        }
                                    }
                                    Button("Afficher dans le Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    Divider()
                                    Button("Copier le chemin") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.path, forType: .string)
                                    }
                                }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .background {
            ThemeSurfaceBackground(theme: theme, key: .col0)
        }
    }

    private var headerText: String {
        if search.isSearching && search.results.isEmpty { return "Recherche en cours…" }
        let count = search.results.count
        switch count {
        case 0:  return "Aucun résultat"
        case 1:  return "1 résultat"
        default: return count >= search.maxResults ? "Premiers \(count) résultats" : "\(count) résultats"
        }
    }
}

// MARK: - Ligne de résultat

private struct SearchResultRow: View {
    @EnvironmentObject var theme: ThemeStore
    let url: URL
    let isSelected: Bool

    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "doc")
                        .resizable().scaledToFit()
                        .foregroundStyle(theme.mainText.opacity(0.3))
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.app(size: 13))
                    .foregroundStyle(theme.mainText)
                    .lineLimit(1)
                Text(url.deletingLastPathComponent().path)
                    .font(.app(size: 11))
                    .foregroundStyle(theme.mainText.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? theme.mainText.opacity(0.12) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onAppear { loadIcon() }
    }

    private func loadIcon() {
        let path = url.path
        DispatchQueue.global(qos: .utility).async {
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 26, height: 26)
            DispatchQueue.main.async { self.icon = img }
        }
    }
}
