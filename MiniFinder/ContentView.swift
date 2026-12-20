import SwiftUI
import AppKit

enum BrowserMode: Equatable {
    case filesystem
    case nasShares(hostDisplayName: String, host: String)
    case allApps
}

struct ContentView: View {
    @EnvironmentObject private var theme: ThemeStore
    @StateObject private var clipboard: FileClipboard
    @StateObject private var transferProgress = FileTransferProgress()
    @StateObject private var left: BrowserPaneState
    @StateObject private var right: BrowserPaneState
    @State private var activePaneID: String
    @State private var pendingSeriesMove: SeriesMove?
    private let findSeriesFolders: (String, Int) async -> SeriesFolderLookup.SearchResult
    /// Calcul automatique de la largeur (fenêtre + séparation selon le contenu) : actif à
    /// l'ouverture (lancement, nouveau dossier racine, mode, partage NAS), puis figé dès que
    /// le contenu ne bouge plus. Pendant la navigation dans les colonnes, rien ne bouge.
    @State private var autoSizing = true
    @State private var freezeTask: Task<Void, Never>?
    @AppStorage("sidebar.iconSize") private var sidebarIconSize: Double = 22

    static let showsSecondPaneKey = "panes.showsSecond"
    /// Second panneau affiché (bouton de la barre du haut, ⌥⌘2), mémorisé entre lancements.
    @AppStorage(ContentView.showsSecondPaneKey) private var showsSecondPane = true
    @ObservedObject private var favorites = ShortcutBarStore.shared
    @AppStorage(FavoritesBar.showsFavoritesKey) private var showsFavorites = true

    private var layout: BrowserPaneLayout {
        BrowserPaneLayout(sidebarIconSize: sidebarIconSize, leftMode: left.effectiveMode, rightMode: right.effectiveMode,
                          leftShowsFiles: left.showsFiles, rightShowsFiles: right.showsFiles)
    }

    init(left: BrowserPaneState = BrowserPaneState(namespace: "left"),
         right: BrowserPaneState = BrowserPaneState(namespace: "right"),
         clipboard: FileClipboard = FileClipboard(),
         findSeriesFolders: @escaping (String, Int) async -> SeriesFolderLookup.SearchResult = SeriesFolderLookup.findOnSynology) {
        _left = StateObject(wrappedValue: left)
        _right = StateObject(wrappedValue: right)
        _clipboard = StateObject(wrappedValue: clipboard)
        _activePaneID = State(initialValue: left.id)
        self.findSeriesFolders = findSeriesFolders
    }

    var body: some View {
        VStack(spacing: 0) {
            // Favoris dans la barre de titre, sur toute la largeur de la fenêtre (demande du
            // 11/12/2026) : dans la barre d'un panneau, ils passaient dans » dès que ses colonnes
            // étaient étroites. Pas de `.toolbar` : macOS synchronise les NSToolbar de même
            // identifiant entre fenêtres, et redimensionner une fenêtre en redimensionnait une autre.
            FavoritesBar()
                .padding(.leading, Self.windowButtonsWidth)
                .padding(.trailing, 14)
                .frame(height: Self.titleBarHeight)
                .background { ThemeSurfaceBackground(theme: theme, key: .toolbarBg) }
                .background { WindowDragArea() }
            panes
        }
        // La barre des favoris remplace la barre de titre (`.hiddenTitleBar`, MiniFinderApp).
        .ignoresSafeArea(.container, edges: .top)
        .background { ThemeSurfaceBackground(theme: theme, key: .col0) }
        .frame(minHeight: 300)
        // Demande explicite : largeur calculée automatiquement à l'ouverture, puis fixe.
        // Avant, fenêtre et séparation suivaient chaque colonne ouverte et faisaient
        // glisser la colonne de la série (deux sauts par clic sur un épisode).
        // Second panneau masqué : la fenêtre se cale sur le seul panneau gauche (bord gauche fixe).
        .background(BrowserWindowSizingView(
            minimumWidth: showsSecondPane ? layout.minimumWindowWidth : layout.leftMinimumWidth,
            desiredWidth: max(favoritesNeed, !showsSecondPane ? leftNeed
                : max(layout.minimumWindowWidth, centeredDesiredWidth)),
            suspendsSizing: false,
            growsRightOnly: !autoSizing))
        .onAppear { scheduleFreeze() }
        .onReceive(NotificationCenter.default.publisher(for: .sidebarWillEjectVolumes)) { notification in
            guard let urls = notification.object as? [URL] else { return }
            left.leaveVolumes(urls)
            right.leaveVolumes(urls)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            left.leaveVolumes([url])
            right.leaveVolumes([url])
        }
        .onChange(of: left.contentWidth) { _, _ in if autoSizing { scheduleFreeze() } }
        .onChange(of: right.contentWidth) { _, _ in if autoSizing { scheduleFreeze() } }
        .onChange(of: left.widthGeneration) { _, _ in
            pendingSeriesMove = nil
            restartAutoSizing()
        }
        .onChange(of: availableSeriesMove) { _, available in
            if available == nil { pendingSeriesMove = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .fileSystemDidMutate)) { notification in
            guard let move = pendingSeriesMove, let mutation = notification.object as? FileSystemMutation,
                  mutation.removes(move.episode) || mutation.removes(move.folder) else { return }
            pendingSeriesMove = nil
        }
        .onChange(of: right.widthGeneration) { _, _ in restartAutoSizing() }
        .onChange(of: sidebarIconSize) { _, _ in restartAutoSizing() }
        .onChange(of: showsSecondPane) { _, shows in
            if !shows { activePaneID = left.id }
        }
        .background {
            // Un seul porteur de chaque raccourci pour toute la fenêtre.
            Group {
                Button("") { activeContext.post(.navigateBack) }
                    .keyboardShortcut("[", modifiers: .command)
                Button("") { showsSecondPane.toggle() }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("") { activeContext.post(.navigateForward) }
                    .keyboardShortcut("]", modifiers: .command)
                Button("") { activeContext.post(.focusBrowserFilter) }
                    .keyboardShortcut("f", modifiers: .command)
            }
            .hidden()
            .frame(width: 0, height: 0)
        }
        .overlay { TransferProgressOverlay() }
        .environmentObject(clipboard)
        .environmentObject(transferProgress)
    }

    /// Largeur réservée aux boutons de fenêtre (fermer, réduire, agrandir) à gauche des favoris.
    static let windowButtonsWidth: CGFloat = 84
    /// Hauteur de la barre de titre qui porte les favoris.
    static let titleBarHeight: CGFloat = 52

    private var panes: some View {
        GeometryReader { geometry in
            // Demande du 09/12/2026 : l'axe central toujours au milieu. Les deux panneaux ont la
            // même largeur ; la dernière colonne de chacun prend l'espace libre (pas de vide).
            let widths = layout.widths(in: geometry.size.width, fraction: 0.5)
            let leftWidth = widths.left
            // Le panneau gauche garde sa place dans la pile : le masquage du second ne le recrée pas.
            HStack(spacing: 0) {
                BrowserPaneView(state: left, side: .leading)
                    .environment(\.browserPane, context(for: left))
                    .frame(width: showsSecondPane ? leftWidth : geometry.size.width)
                if showsSecondPane {
                separator
                BrowserPaneView(state: right, side: .leading, showsSharedToolbarControls: false)
                    .environment(\.browserPane, context(for: right))
                    .frame(width: widths.right)
                }
            }
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(theme.mainText.opacity(0.13))
            .overlay {
                Capsule()
                    .fill(theme.mainText.opacity(0.35))
                    .frame(width: 3, height: 42)
            }
            .frame(width: BrowserPaneLayout.separatorWidth)
    }

    private func restartAutoSizing() {
        autoSizing = true
        scheduleFreeze()
    }

    /// Fige la largeur une fois le contenu stable (plus de nouvelle mesure pendant 0,9 s).
    private func scheduleFreeze() {
        freezeTask?.cancel()
        freezeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, autoSizing else { return }
            autoSizing = false
        }
    }

    /// Axe au centre : chaque moitié doit contenir le plus large des deux panneaux.
    /// Ouvrir une colonne agrandit le bord droit, revenir en arrière le resserre ;
    /// le bord gauche de la fenêtre ne bouge jamais (`growsRightOnly` une fois figé).
    private var centeredDesiredWidth: CGFloat {
        let half = max(leftNeed, layout.rightDesiredWidth(right.contentWidth))
        return 2 * half + BrowserPaneLayout.separatorWidth
    }

    /// Besoin du panneau gauche : il suit son contenu (s'élargit ou se resserre) ; le panneau
    /// droit garde sa largeur et se décale d'autant. Rien ne bouge dans le panneau gauche.
    private var leftNeed: CGFloat {
        layout.leftDesiredWidth(left.contentWidth)
    }

    /// La fenêtre s'ouvre assez large pour montrer tous les favoris (demande du 11/12/2026) ;
    /// sans favori ou favoris masqués, largeur normale. Ce n'est pas un minimum : resserrée à la main, les favoris
    /// en trop passent dans ».
    private var favoritesNeed: CGFloat {
        showsFavorites ? Self.favoritesWidth(count: favorites.shortcuts.count) : 0
    }

    /// Largeur de fenêtre qui montre `count` favoris : boutons de fenêtre, bouton étoile, favoris (pas de
    /// `FavoritesBar.step`), bouton « + » (40 pt au plus) et marge droite.
    static func favoritesWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return windowButtonsWidth + FavoritesBar.toggleWidth + CGFloat(count) * FavoritesBar.step + 40 + 14
    }

    private var activeContext: BrowserPaneContext {
        context(for: activePaneID == right.id ? right : left)
    }

    private var availableSeriesMove: SeriesMove? {
        guard let move = pendingSeriesMove, showsSecondPane, right.mode == .filesystem,
              !right.search.isActive, right.rootURL.path == move.folder.path else { return nil }
        return move
    }

    private func consumeSeriesMove(_ move: SeriesMove) -> Bool {
        guard availableSeriesMove == move, let window = left.window,
              window.isKeyWindow, window.attachedSheet == nil else { return false }
        pendingSeriesMove = nil
        return true
    }

    private func openSeriesOnRight(_ episode: URL) async -> Bool {
        guard let title = SeriesFolderLookup.episodeTitle(for: episode),
              let season = SeasonFolders.seasonNumber(fileName: episode.lastPathComponent) else { return false }
        pendingSeriesMove = nil
        let result = await findSeriesFolders(title, season)
        guard !Task.isCancelled, activePaneID == left.id, let window = left.window,
              window.isKeyWindow, window.attachedSheet == nil else { return false }
        let missingSeason = result.seriesFound ? season : nil
        guard let folder = await chooseSeriesFolder(from: result.folders, missingSeason: missingSeason, in: window),
              !Task.isCancelled, activePaneID == left.id, left.window === window else { return false }

        right.search.clear()
        right.shouldRestoreNavigation = false
        right.rootURL = folder
        right.mode = .filesystem
        showsSecondPane = true

        let sourcePath = episode.normalized.path
        if !sourcePath.hasPrefix(folder.normalized.path + "/") {
            pendingSeriesMove = SeriesMove(episode: episode, folder: folder)
        }
        return true
    }

    private func chooseSeriesFolder(from matches: [URL], missingSeason: Int?, in window: NSWindow) async -> URL? {
        guard matches.count != 1 else { return matches.first }
        let alert = NSAlert()
        guard !matches.isEmpty else {
            if let missingSeason {
                alert.messageText = "\(SeasonFolders.folderName(season: missingSeason)) introuvable"
                alert.informativeText = "Vérifiez le dossier de cette saison sur le Synology .37."
            } else {
                alert.messageText = "Dossier de série introuvable"
                alert.informativeText = "Vérifiez le nom de l’épisode et l’accès aux partages du Synology .37."
            }
            alert.beginSheetModal(for: window, completionHandler: nil)
            return nil
        }

        alert.messageText = "Plusieurs dossiers correspondent à cette série"
        alert.informativeText = "Choisis le dossier à ouvrir sur le Synology .37."
        alert.addButton(withTitle: "Ouvrir")
        alert.addButton(withTitle: "Annuler")
        let locations = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 28), pullsDown: false)
        locations.addItems(withTitles: matches.map { $0.path.replacingOccurrences(of: "/Volumes/", with: "", options: .anchored) })
        alert.accessoryView = locations
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn,
              matches.indices.contains(locations.indexOfSelectedItem) else { return nil }
        return matches[locations.indexOfSelectedItem]
    }

    private func context(for state: BrowserPaneState) -> BrowserPaneContext {
        let generation = state.widthGeneration
        var context = BrowserPaneContext(id: state.id, namespace: state.namespace, defaults: state.defaults,
                                         sortStore: state.sort, isActive: activePaneID == state.id,
                                         acceptsUntargeted: { state.window?.isKeyWindow == true },
                                         activate: { if activePaneID != state.id { activePaneID = state.id } },
                                         widthGeneration: generation,
                                         reportContentWidth: { width, source in
                                             state.reportContentWidth(width, source: source, generation: generation)
                                         },
                                         growsWindow: true)
        if state === left {
            context.openSeriesOnRight = { episode in await openSeriesOnRight(episode) }
            context.seriesMove = availableSeriesMove
            context.consumeSeriesMove = { move in consumeSeriesMove(move) }
        }
        return context
    }
}

/// Fond de la barre des favoris : la fenêtre se déplace en la tirant par une zone vide,
/// comme par une barre de titre (la vraie est masquée, `.hiddenTitleBar`).
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        /// Barre d'outils vide, propre à cette fenêtre : elle donne à la barre de titre la
        /// hauteur des favoris et y centre les boutons de fenêtre. Identifiant unique : macOS
        /// synchronise les barres de même identifiant entre fenêtres (une fenêtre redimensionnée
        /// relançait la mise en page de l'autre). Seulement avec la barre de titre masquée.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.styleMask.contains(.fullSizeContentView), window.toolbar == nil else { return }
            window.toolbar = NSToolbar(identifier: "MiniFinder.titre.\(UUID().uuidString)")
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
        }
        /// Double-clic : même action que sur une barre de titre (réglage Système du Mac).
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { return super.mouseDown(with: event) }
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" { window?.performMiniaturize(nil) }
            else if action != "None" { window?.performZoom(nil) }
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}
