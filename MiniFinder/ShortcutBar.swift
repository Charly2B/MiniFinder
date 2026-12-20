import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// MARK: - Modèle d'un raccourci d'app

struct AppShortcutItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var bundleID: String       // ex: "com.apple.Safari"
    var displayName: String    // ex: "Safari"
}

// MARK: - Store persistant

final class ShortcutBarStore: ObservableObject {
    static let shared = ShortcutBarStore()
    @Published var shortcuts: [AppShortcutItem] = []

    private static let storageKey = "shortcutBar.items"

    // Valeurs par défaut utilisées si rien n'est enregistré
    private static let defaults: [AppShortcutItem] = [
        AppShortcutItem(bundleID: "com.apple.Safari",        displayName: "Safari"),
        AppShortcutItem(bundleID: "com.apple.mail",          displayName: "Mail"),
        AppShortcutItem(bundleID: "com.apple.Music",         displayName: "Music"),
        AppShortcutItem(bundleID: "com.apple.Photos",        displayName: "Photos"),
    ]

    init() { load() }

    func load() {
        guard
            let data = UserDefaults.standard.data(forKey: Self.storageKey),
            let decoded = try? JSONDecoder().decode([AppShortcutItem].self, from: data),
            !decoded.isEmpty
        else {
            shortcuts = Self.defaults
            return
        }
        shortcuts = decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(shortcuts) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    func remove(id: UUID) {
        shortcuts.removeAll { $0.id == id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        shortcuts.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func add(_ item: AppShortcutItem) {
        guard !shortcuts.contains(where: { $0.bundleID == item.bundleID }) else { return }
        shortcuts.append(item)
        save()
    }

    func reset() {
        shortcuts = Self.defaults
        save()
    }
}

// MARK: - ShortcutBar View

struct ShortcutBar: View {
    @ObservedObject var history: NavigationHistory
    var onBack:    () -> Void
    var onForward: () -> Void
    @ObservedObject var search: SpotlightSearchStore
    var showsSearch = true
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.browserPane) private var pane
    /// Second panneau affiché ou masqué (partagé avec ContentView, mémorisé).
    @AppStorage(ContentView.showsSecondPaneKey) private var showsSecondPane = true

    var body: some View {
        // Les favoris sont dans la barre de titre (`FavoritesBar`), sur toute la largeur de la
        // fenêtre : ici, seulement la navigation, le tri et la recherche du panneau.
        HStack(spacing: 6) {
            // ── Navigation ────────────────────────────────────────────
            if theme.usesBrassButtons {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.app(size: 15, weight: .bold))
                }
                .buttonStyle(BrassButtonStyle(height: 38))
                .disabled(!history.canGoBack)
                .help("Précédent  ⌘[")
                .keyboardShortcut(pane.id == nil ? KeyboardShortcut("[", modifiers: .command) : nil)
            } else {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.app(size: 15, weight: .semibold))
                    .foregroundColor(history.canGoBack ? theme.mainText.opacity(0.86) : theme.mainText.opacity(0.22))
                    .frame(width: 44, height: 44)
                    .background(toolbarButtonBackground(enabled: history.canGoBack))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!history.canGoBack)
            .help("Précédent  ⌘[")
            .keyboardShortcut(pane.id == nil ? KeyboardShortcut("[", modifiers: .command) : nil)
            }

            if theme.usesBrassButtons {
                Button(action: onForward) {
                    Image(systemName: "chevron.right").font(.app(size: 15, weight: .bold))
                }
                .buttonStyle(BrassButtonStyle(height: 38))
                .disabled(!history.canGoForward)
                .help("Suivant  ⌘]")
                .keyboardShortcut(pane.id == nil ? KeyboardShortcut("]", modifiers: .command) : nil)
            } else {
            Button(action: onForward) {
                Image(systemName: "chevron.right")
                    .font(.app(size: 15, weight: .semibold))
                    .foregroundColor(history.canGoForward ? theme.mainText.opacity(0.86) : theme.mainText.opacity(0.22))
                    .frame(width: 44, height: 44)
                    .background(toolbarButtonBackground(enabled: history.canGoForward))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!history.canGoForward)
            .help("Suivant  ⌘]")
            .keyboardShortcut(pane.id == nil ? KeyboardShortcut("]", modifiers: .command) : nil)
            }

            Spacer(minLength: 0)

            // Bouton Tri
            SortMenuButton(sort: pane.sortStore)

            // Recherche globale Spotlight (façon Finder)
            if showsSearch {
                SpotlightSearchField(search: search)
                secondPaneButton
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background {
            ThemeSurfaceBackground(theme: theme, key: .toolbarBg)
        }
        .contextMenu {
            Button("Couleur de fond…") {
                BackgroundColorPicker.shared.present(initialColor: theme.toolbarBackground) { hex in
                    theme.applyHex(hex, for: .toolbarBg)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func toolbarButtonBackground(enabled: Bool) -> some ShapeStyle {
        enabled ? AnyShapeStyle(theme.mainText.opacity(0.07)) : AnyShapeStyle(Color.clear)
    }

}

// MARK: - Favoris (barre de titre, toute la largeur de la fenêtre)

/// Rangée des favoris placée dans la barre de titre : sa largeur est celle de la fenêtre,
/// plus celle d'un panneau (demande du 11/12/2026, les favoris passaient dans » dès qu'une
/// colonne était étroite).
struct FavoritesBar: View {
    private let favoriteButtonSize: CGFloat = 36
    /// Place d'un favori dans la rangée : bouton, marge et espacement.
    static let step: CGFloat = 36 + 4 + 6
    /// Bouton afficher / masquer, à gauche de la rangée : 40 pt et son espacement.
    static let toggleWidth: CGFloat = 40 + 6
    static let showsFavoritesKey = "favorites.shown"
    /// Favoris affichés (bouton étoile, menu Présentation, ⇧⌘B), mémorisé entre lancements.
    @AppStorage(FavoritesBar.showsFavoritesKey) private var showsFavorites = true
    @EnvironmentObject var theme: ThemeStore
    @ObservedObject private var store = ShortcutBarStore.shared
    @State private var showAddSheet = false
    @State private var isDropTarget = false
    @State private var draggingItem: AppShortcutItem? = nil
    /// Largeur réellement disponible pour les favoris.
    @State private var favoritesWidth: CGFloat = 0

    var body: some View {
        ZStack {
            // Overlay drop AppKit — placé en arrière-plan pour ne pas masquer
            // les cibles de drop SwiftUI des icônes (réordonnancement).
            // Reçoit les drags d'apps depuis Finder ET colonnes AppKit.
            // Favoris masqués : pas de dépôt, l'ajout serait invisible.
            if showsFavorites {
                ToolbarDropReceiver(isTargeted: $isDropTarget) { url in
                    addApp(from: url)
                }
                .allowsHitTesting(false)
            }

            HStack(spacing: 6) {
                toggleButton
                if showsFavorites {
                favoritesStrip
                // Bouton « + »
                if theme.usesBrassButtons {
                    Button { showAddSheet = true } label: {
                        Image(systemName: "plus").font(.app(size: 16, weight: .bold))
                    }
                    .buttonStyle(BrassButtonStyle(height: 38))
                    .help("Ajouter un raccourci")
                } else {
                Button {
                    showAddSheet = true
                 } label: {
                     Image(systemName: "plus")
                         .font(.app(size: 18, weight: .semibold))
                         .foregroundColor(theme.mainText.opacity(0.55))
                         .frame(width: favoriteButtonSize, height: favoriteButtonSize)
                         .background(theme.mainText.opacity(0.06))
                         .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                         .overlay {
                             RoundedRectangle(cornerRadius: 12, style: .continuous)
                                 .stroke(theme.mainText.opacity(0.12), lineWidth: 1)
                         }
                }
                .buttonStyle(.plain)
                .help("Ajouter un raccourci")
                }
                }
            }
            // Pas de `Spacer` : il ajouterait 6 pt d'espacement non compté dans
            // `ContentView.favoritesWidth` et le dernier favori passerait dans ».
            .frame(maxWidth: .infinity, alignment: .leading)

            if isDropTarget {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.1).cornerRadius(6))
                    .padding(3)
                    .allowsHitTesting(false)
                    .overlay(alignment: .center) {
                        Label("Ajouter à la barre", systemImage: "plus.circle.fill")
                            .font(.app(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .allowsHitTesting(false)
                    }
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isDropTarget)
        .sheet(isPresented: $showAddSheet) {
            AddShortcutSheet { item in
                store.add(item)
            }
        }
    }

    /// Toujours visible, toujours à la même place : c'est lui qui fait revenir les favoris.
    @ViewBuilder
    private var toggleButton: some View {
        let title = showsFavorites ? "Masquer les favoris" : "Afficher les favoris"
        let icon = Image(systemName: showsFavorites ? "star.fill" : "star")
        Group {
            if theme.usesBrassButtons {
                Button { showsFavorites.toggle() } label: { icon.font(.app(size: 14, weight: .bold)) }
                    .buttonStyle(BrassButtonStyle(lit: showsFavorites, height: 38))
            } else {
                Button { showsFavorites.toggle() } label: {
                    icon.font(.app(size: 15, weight: .semibold))
                        .foregroundColor(theme.mainText.opacity(showsFavorites ? 0.86 : 0.55))
                        .frame(width: 40, height: favoriteButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .help("\(title) (⇧⌘B)")
        .accessibilityLabel(title)
    }

    /// Extrait le bundleID d'une URL .app et l'ajoute à la barre.
    private func addApp(from url: URL) {
        let appURL: URL
        // Si l'URL pointe à l'intérieur d'un .app (ex: MacOS/JDownloader2),
        // on remonte jusqu'au .app parent
        var candidate = url
        while !candidate.pathExtension.lowercased().hasSuffix("app") &&
              candidate.path != "/" {
            candidate = candidate.deletingLastPathComponent()
        }
        appURL = candidate.pathExtension.lowercased() == "app" ? candidate : url

        guard let bundle = Bundle(url: appURL),
              let bundleID = bundle.bundleIdentifier else { return }

        let name = bundle.infoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle.infoDictionary?["CFBundleName"] as? String
            ?? appURL.deletingPathExtension().lastPathComponent

        DispatchQueue.main.async {
            store.add(AppShortcutItem(bundleID: bundleID, displayName: name))
        }
    }
}

// MARK: - Réordonnancement par glisser-déposer

private struct ShortcutReorderDelegate: DropDelegate {
    let item: AppShortcutItem
    @ObservedObject var store: ShortcutBarStore
    @Binding var dragging: AppShortcutItem?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != item,
              let from = store.shortcuts.firstIndex(of: dragging),
              let to   = store.shortcuts.firstIndex(of: item) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            store.shortcuts.move(fromOffsets: IndexSet(integer: from),
                                 toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        store.save()
        return true
    }
}

// MARK: - ToolbarDropReceiver (AppKit natif)

/// NSView transparent qui intercepte les drags AppKit (NSTableView + Finder)
/// et retourne l'URL de l'app droppée.
private struct ToolbarDropReceiver: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDrop: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isTargeted: $isTargeted, onDrop: onDrop)
    }

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.coordinator = context.coordinator
        view.registerForDraggedTypes([
            .fileURL,
            NSPasteboard.PasteboardType("public.file-url"),
            .string,
        ])
        return view
    }

    func updateNSView(_ nsView: DropView, context: Context) {}

    final class DropView: NSView {
        weak var coordinator: Coordinator?

        private func appURL(from pb: NSPasteboard) -> URL? {
            // 1. NSURL directe
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
               let u = urls.first { return u }
            // 2. Data public.file-url
            for t in [NSPasteboard.PasteboardType.fileURL,
                      NSPasteboard.PasteboardType("public.file-url")] {
                if let data = pb.data(forType: t),
                   let u = URL(dataRepresentation: data, relativeTo: nil) { return u }
            }
            // 3. String path
            if let s = pb.string(forType: .string) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.hasPrefix("/") { return URL(fileURLWithPath: t) }
                if t.hasPrefix("file://"), let u = URL(string: t) { return u }
            }
            return nil
        }

        private func isAppOrInsideApp(_ url: URL) -> Bool {
            // Accepte les .app et tout ce qui est à l'intérieur d'un .app
            var candidate = url
            while candidate.path != "/" {
                if candidate.pathExtension.lowercased() == "app" { return true }
                candidate = candidate.deletingLastPathComponent()
            }
            return false
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let url = appURL(from: sender.draggingPasteboard),
                  isAppOrInsideApp(url) else { return [] }
            coordinator?.isTargeted = true
            return .link
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            coordinator?.isTargeted = false
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            coordinator?.isTargeted = false
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            coordinator?.isTargeted = false
            guard let url = appURL(from: sender.draggingPasteboard),
                  isAppOrInsideApp(url) else { return false }
            coordinator?.onDrop(url)
            return true
        }

        override var acceptsFirstResponder: Bool { false }
    }

    final class Coordinator: NSObject {
        @Binding var isTargeted: Bool
        let onDrop: (URL) -> Void
        init(isTargeted: Binding<Bool>, onDrop: @escaping (URL) -> Void) {
            self._isTargeted = isTargeted
            self.onDrop = onDrop
        }
    }
}

// MARK: - Bouton individuel

private struct AppShortcutButton: View {
    let item: AppShortcutItem
    let size: CGFloat

    @State private var resolvedIcon: NSImage? = nil

    var body: some View {
        Button {
            launch()
        } label: {
            Group {
                if let resolvedIcon {
                    Image(nsImage: resolvedIcon)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "app")
                        .resizable()
                        .scaledToFit()
                        .foregroundColor(.white.opacity(0.6))
                }
            }
             .frame(width: size, height: size)
             .padding(2)
             .background(Color.white.opacity(0.035))
             .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
             .overlay {
                 RoundedRectangle(cornerRadius: 12, style: .continuous)
                     .stroke(Color.white.opacity(0.12), lineWidth: 1)
             }
        }
        .buttonStyle(.plain)
        .help(item.displayName)
        .onAppear {
            // L'icône peut nécessiter mdfind (fallback) : un Process bloquant
            // dans le rendu gelait potentiellement l'UI → chargement en fond.
            guard resolvedIcon == nil else { return }
            let bundleID = item.bundleID
            DispatchQueue.global(qos: .utility).async {
                let img = appIcon(for: bundleID)
                DispatchQueue.main.async { resolvedIcon = img }
            }
        }
    }

    private func launch() { Self.launch(item) }

    static func launch(_ item: AppShortcutItem) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) else {
            NSSound.beep()
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        // 1. Méthode standard via NSWorkspace
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 96, height: 96)
            return icon
        }
        // 2. Fallback : mdfind par bundleID (trouve les apps App Store, Setapp, etc.)
        // Quotes/backslash retirés : un bundleID forgé ne doit pas altérer la requête Spotlight.
        let safeID = bundleID.filter { !"'\"\\".contains($0) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["kMDItemCFBundleIdentifier == '\(safeID)'"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError  = Pipe()
        if let _ = try? task.run() {
            let data   = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            if let path = output.components(separatedBy: "\n").first(where: { $0.hasSuffix(".app") }) {
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 96, height: 96)
                return icon
            }
        }
        return nil
    }
}

// MARK: - Sheet d'ajout de raccourci

private struct AddShortcutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var results: [AppShortcutItem] = []
    @State private var cachedApps: [AppShortcutItem] = []   // calculé une fois à l'apparition

    let onAdd: (AppShortcutItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ajouter un raccourci")
                .font(.app(size: 13, weight: .semibold))

            TextField("Rechercher une app…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .onChange(of: searchText) { _, _ in search() }

            if results.isEmpty && !searchText.isEmpty {
                Text("Aucune app trouvée")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 7)
            } else {
                List(results) { item in
                    Button {
                        onAdd(item)
                        dismiss()
                    } label: {
                        HStack {
                            BundleIconView(bundleID: item.bundleID, size: 20)
                            Text(item.displayName)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 200)
            }

            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            // Chargement en arrière-plan pour ne pas bloquer l'UI
            DispatchQueue.global(qos: .userInitiated).async {
                let apps = buildAllApps()
                DispatchQueue.main.async {
                    cachedApps = apps
                    search()
                }
            }
        }
    }

    private func search() {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty {
            results = Array(cachedApps.prefix(50))
        } else {
            results = cachedApps.filter {
                $0.displayName.lowercased().contains(query) ||
                $0.bundleID.lowercased().contains(query)
            }
        }
    }

    /// Toutes les apps connues du système, indexées par Launch Services.
    /// Couvre /Applications, ~/Applications, apps installées via l'App Store,
    /// apps tierces dans des emplacements non-standard (ex: JDownloader dans ~/Downloads).
}

// MARK: - Fonctions libres (appelables depuis un background thread)

private func buildAllApps() -> [AppShortcutItem] {
    var seen = Set<String>()
    var apps = [AppShortcutItem]()

    // ── 1. mdfind via Spotlight : trouve TOUTES les apps que macOS indexe ──
    // Identique à ce que fait le Finder — couvre App Store, apps tierces,
    // apps dans des dossiers non-standard, Setapp, etc.
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
    task.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError  = Pipe()   // silence les erreurs

    if let _ = try? task.run() {
        let data   = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        let paths  = output.components(separatedBy: "\n").filter { !$0.isEmpty }

        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard url.pathExtension == "app" else { continue }
            guard let bundle   = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier,
                  !seen.contains(bundleID) else { continue }
            seen.insert(bundleID)
            let name = bundle.infoDictionary?["CFBundleDisplayName"] as? String
                ?? bundle.infoDictionary?["CFBundleName"] as? String
                ?? url.deletingPathExtension().lastPathComponent
            apps.append(AppShortcutItem(bundleID: bundleID, displayName: name))
        }
    }

    // ── 2. Scan des dossiers standards en fallback ─────────────────────────
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let scanDirs = [
        "/Applications",
        "/System/Applications",
        "/Applications/Utilities",
        "/System/Applications/Utilities",
        "\(home)/Applications",
        "\(home)/Desktop",
        "\(home)/Downloads",
        "\(home)/Documents",
    ]
    for dir in scanDirs {
        scanApps(in: dir, seen: &seen, into: &apps)
    }

    return apps.sorted {
        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
    }
}

// MARK: - Icône par bundleID (chargée en fond)

/// Petite vue réutilisable qui résout l'icône d'une app par bundleID hors du
/// thread principal (l'ancienne version lançait un Process mdfind synchrone
/// dans le rendu de la liste — gel de l'UI possible).
private struct BundleIconView: View {
    let bundleID: String
    let size: CGFloat

    @State private var image: NSImage? = nil

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            guard image == nil else { return }
            let id = bundleID
            DispatchQueue.global(qos: .utility).async {
                let img = iconForBundleID(id)
                DispatchQueue.main.async { image = img }
            }
        }
    }
}

private func iconForBundleID(_ bundleID: String) -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: 20, height: 20)
        return i
    }
    // mdfind fallback — quotes/backslash retirés (cf. AppShortcutButton.appIcon)
    let safeID = bundleID.filter { !"'\"\\".contains($0) }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
    task.arguments = ["kMDItemCFBundleIdentifier == '\(safeID)'"]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError  = Pipe()
    if let _ = try? task.run() {
        let data    = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        if let path = output.components(separatedBy: "\n").first(where: { $0.hasSuffix(".app") }) {
            let i = NSWorkspace.shared.icon(forFile: path)
            i.size = NSSize(width: 20, height: 20)
            return i
        }
    }
    // Icône générique
    let i = NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    i.size = NSSize(width: 20, height: 20)
    return i
}

private func scanApps(in dirPath: String, seen: inout Set<String>, into apps: inout [AppShortcutItem]) {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
        at: URL(fileURLWithPath: dirPath),
        includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
        options: [.skipsHiddenFiles]
    ) else { return }

    for case let url as URL in enumerator {
        if url.pathExtension == "app" {
            enumerator.skipDescendants()
            guard let bundle   = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier,
                  !seen.contains(bundleID) else { continue }
            seen.insert(bundleID)
            let name = bundle.infoDictionary?["CFBundleDisplayName"] as? String
                ?? bundle.infoDictionary?["CFBundleName"] as? String
                ?? url.deletingPathExtension().lastPathComponent
            apps.append(AppShortcutItem(bundleID: bundleID, displayName: name))
        }
    }
}

// MARK: - Bouton de tri

private struct SortMenuButton: View {
    @ObservedObject var sort: SortStore
    @EnvironmentObject private var theme: ThemeStore

    var body: some View {
        Menu {
            // « Aucun » en tête : conserve l'ordre naturel du dossier.
            Button {
                sort.setField(.none)
            } label: {
                HStack {
                    Image(systemName: SortField.none.systemImage)
                    Text(SortField.none.displayName)
                    if sort.field == .none {
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
            }

            Divider()

            // Critères de tri
            ForEach(SortField.allCases.filter { $0 != .none }, id: \.self) { field in
                Button {
                    sort.setField(field)
                } label: {
                    HStack {
                        Image(systemName: field.systemImage)
                        Text(field.displayName)
                        if sort.field == field {
                            Spacer()
                            Image(systemName: sort.order == .ascending ? "chevron.up" : "chevron.down")
                        }
                    }
                }
            }

            Divider()

            // Dossiers en premier
            Button {
                sort.toggleFoldersFirst()
            } label: {
                HStack {
                    Image(systemName: "folder.fill")
                    Text("Dossiers en premier")
                    if sort.foldersFirst {
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            if theme.usesBrassButtons {
                HStack(spacing: 5) {
                    Image(systemName: sortIcon).font(.app(size: 14, weight: .bold))
                    Image(systemName: sort.order == .ascending ? "chevron.up" : "chevron.down")
                        .font(.app(size: 9, weight: .heavy))
                }
                .brassEngraved()
                .frame(width: 56, height: 38)
                .background(BrassPlate())
            } else {
            HStack(spacing: 4) {
                Image(systemName: sortIcon)
                    .font(.app(size: 14, weight: .semibold))
                    .foregroundColor(theme.mainText.opacity(0.9))
                Image(systemName: sort.order == .ascending ? "chevron.up" : "chevron.down")
                    .font(.app(size: 9, weight: .bold))
                    .foregroundColor(theme.mainText.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(theme.mainText.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Trier les fichiers : \(sort.field.displayName)")
    }

    private var sortIcon: String {
        sort.field.systemImage
    }
}

// MARK: - Bouton du second panneau

private extension ShortcutBar {
    /// Icône seule : allumée quand les deux panneaux sont visibles, éteinte sinon.
    @ViewBuilder
    var secondPaneButton: some View {
        if theme.usesBrassButtons {
            Button { showsSecondPane.toggle() } label: {
                Image(systemName: "rectangle.split.2x1").font(.app(size: 14, weight: .bold))
            }
            .buttonStyle(BrassButtonStyle(lit: showsSecondPane, width: 40, height: 32))
            .help(showsSecondPane ? "Masquer le second panneau (⌥⌘2)" : "Afficher le second panneau (⌥⌘2)")
            .accessibilityLabel(showsSecondPane ? "Masquer le second panneau" : "Afficher le second panneau")
        } else {
        Button {
            showsSecondPane.toggle()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.app(size: 14))
                .foregroundStyle(showsSecondPane ? Color.accentColor : theme.mainText.opacity(0.55))
                .frame(width: 30, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(showsSecondPane ? Color.accentColor.opacity(0.18) : .clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(theme.mainText.opacity(showsSecondPane ? 0 : 0.2), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help(showsSecondPane ? "Masquer le second panneau (⌥⌘2)" : "Afficher le second panneau (⌥⌘2)")
        .accessibilityLabel(showsSecondPane ? "Masquer le second panneau" : "Afficher le second panneau")
        }
    }
}

// MARK: - Favoris : débordement dans un bouton »

extension FavoritesBar {
    /// Les favoris qui tiennent restent visibles ; les autres passent dans le menu ».
    /// Largeur : celle de la fenêtre, moins les boutons de fenêtre (voir `ContentView`).
    @ViewBuilder
    var favoritesStrip: some View {
        let step = Self.step
        let fitting = max(0, Int((favoritesWidth + 6) / step))
        let overflows = store.shortcuts.count > fitting
        let shown = overflows ? max(0, fitting - 1) : store.shortcuts.count
        HStack(spacing: 6) {
            ForEach(store.shortcuts.prefix(shown)) { item in
                AppShortcutButton(item: item, size: favoriteButtonSize)
                    .opacity(draggingItem == item ? 0.4 : 1)
                    .onDrag {
                        draggingItem = item
                        return NSItemProvider(object: item.id.uuidString as NSString)
                    }
                    .onDrop(
                        of: [.plainText],
                        delegate: ShortcutReorderDelegate(item: item, store: store, dragging: $draggingItem)
                    )
                    .contextMenu {
                        Button("Retirer \"\(item.displayName)\"") {
                            store.remove(id: item.id)
                        }
                    }
            }
            if overflows {
                overflowMenu(Array(store.shortcuts.dropFirst(shown)))
            }
        }
        .frame(minWidth: step, maxWidth: CGFloat(max(1, store.shortcuts.count)) * step, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { favoritesWidth = $0 }
        .frame(height: 40)
    }

    private func overflowMenu(_ items: [AppShortcutItem]) -> some View {
        Menu {
            ForEach(items) { item in
                Button {
                    AppShortcutButton.launch(item)
                } label: {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) {
                        Label { Text(item.displayName) } icon: {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        }
                    } else {
                        Text(item.displayName)
                    }
                }
            }
        } label: {
            if theme.usesBrassButtons {
                Image(systemName: "chevron.right.2")
                    .font(.app(size: 13, weight: .bold))
                    .brassEngraved()
                    .frame(width: 40, height: 38)
                    .background(BrassPlate())
            } else {
                Image(systemName: "chevron.right.2")
                    .font(.app(size: 13, weight: .semibold))
                    .foregroundColor(theme.mainText.opacity(0.7))
                    .frame(width: favoriteButtonSize, height: favoriteButtonSize)
                    .background(theme.mainText.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Autres favoris (\(items.count))")
        .accessibilityLabel("Autres favoris")
    }
}
