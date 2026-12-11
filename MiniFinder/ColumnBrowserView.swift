import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers
import QuickLookUI
import QuickLookThumbnailing
import AVFoundation
import CoreServices
import CoreImage
import CoreImage.CIFilterBuiltins

/// Révèle le plus grand suffixe de colonnes entières sans modifier leurs largeurs.
struct ColumnViewportPlan {
    let firstVisibleIndex: Int?
    let trailingPadding: CGFloat

    init(widths: [CGFloat], viewportWidth: CGFloat, spacing: CGFloat) {
        guard !widths.isEmpty, viewportWidth > 0 else {
            firstVisibleIndex = nil
            trailingPadding = 0
            return
        }
        let usableWidth = max(0, viewportWidth - spacing * 2)
        var first = widths.count - 1
        var suffixWidth = widths[first]
        if suffixWidth <= usableWidth {
            while first > 0 {
                let candidate = widths[first - 1] + spacing + suffixWidth
                guard candidate <= usableWidth else { break }
                first -= 1
                suffixWidth = candidate
            }
        }
        firstVisibleIndex = first
        trailingPadding = max(0, usableWidth - suffixWidth)
    }

    func revealIndex(columnIDs: [String], preferredID: String?) -> Int? {
        preferredID.flatMap { columnIDs.firstIndex(of: $0) } ?? firstVisibleIndex
    }
}

// MARK: - ColumnBrowserView

struct ColumnBrowserView: View {
    @Environment(\.browserPane) private var pane
    @EnvironmentObject var theme: ThemeStore
    @EnvironmentObject var clipboard: FileClipboard
    @EnvironmentObject var transferProgress: FileTransferProgress

    @Binding var rootURL: URL
    @Binding var shouldRestoreNavigation: Bool
    private let restoresSavedColumns: Bool

    init(rootURL: Binding<URL>, shouldRestoreNavigation: Binding<Bool> = .constant(false),
         restoresSavedColumns: Bool = true) {
        _rootURL = rootURL
        _shouldRestoreNavigation = shouldRestoreNavigation
        self.restoresSavedColumns = restoresSavedColumns
    }

    // ── Colonnes ──────────────────────────────────────────────────────────────
    private enum BrowserColumn: Hashable {
        case directory(URL)
        case preview(URL)

        var stableID: String {
            switch self {
            case .directory(let u): return "dir:" + u.normalized.path
            case .preview(let u):   return "preview:" + u.normalized.path
            }
        }
        var url: URL {
            switch self { case .directory(let u), .preview(let u): return u }
        }
    }

    @State private var timeMachineOwner = UUID()
    @State private var isBrowserVisible = false
    @State private var widthSource = UUID()
    @State private var resizedColumnID: String?
    @State private var pendingSnapshotProbes: Set<UUID> = []
    @State private var pendingOpen: OpenIntent?
    @State private var columns: [BrowserColumn] = []
    @State private var forwardStack: [BrowserColumn] = []
    @State private var selectedByColumn: [Int: URL] = [:]
    @State private var columnWidths: [Int: CGFloat] = [:]
    /// Largeur automatique mesurée de chaque dossier (par chemin). Tant qu'elle
    /// manque, la colonne reste invisible : elle apparaît d'un coup à sa largeur
    /// finale au lieu de s'afficher à 260 px puis de sauter.
    @State private var measuredWidths: [String: CGFloat] = [:]
    /// Dossiers de série / film : leur fiche s'affiche sous la liste (par chemin).
    @State private var mediaFolders: Set<String> = []
    /// Colonne où l'utilisateur vient de cliquer : tant qu'elle est définie, aucun
    /// défilement automatique (la colonne cliquée ne bouge pas, seules les suivantes changent).
    @State private var revealAnchorIndex: Int?
    /// Hauteur totale des lignes de chaque dossier média (par chemin).
    @State private var rowsHeights: [String: CGFloat] = [:]
    @State private var focusedColumnIndex: Int? = nil
    @State private var focusNonce: UUID = UUID()
    @State private var statusItemCountValue: Int? = nil
    @State private var selectionSizeText: String = ""
    @State private var freeSpaceText: String = ""
    @State private var showGoToFolder: Bool = false
    @State private var goToFolderText: String = ""
    @State private var showRenameMedia = false
    @State private var renameMediaTargets: [URL] = []
    @State private var showBatchRename = false
    @State private var batchRenameTargets: [URL] = []
    @State private var showDiskUsage = false
    @State private var diskUsageTarget: URL? = nil
    @State private var showCompare = false
    @State private var compareTarget: URL? = nil
    @State private var refreshToken: UUID = UUID()
    @State private var sortToken: UUID    = UUID()      // change quand SortStore change
    @State private var filterByPath: [String: String] = [:]   // filtre par dossier (clé = chemin)
    @State private var savedFilterByPath: [String: SavedSearch] = [:]
    @StateObject private var undoStack: UndoStore = UndoStore()   // pile ⌘Z
    /// Colonne dont le champ filtre a le focus (⌘F cible la colonne active).
    @FocusState private var focusedFilterColumn: Int?
    /// Largeurs de colonnes fixées à la main (poignée), clé = chemin normalisé.
    /// Persistées dans UserDefaults pour se retrouver telles quelles au lancement.
    @State private var manualWidths: [String: Double] = [:]
    /// Largeur de fenêtre hors navigateur (sidebar, liste NAS), pour `fitWindow`.
    @State private var windowChromeWidth: CGFloat? = nil

    // Rename sheet
    @State private var renameTarget: URL? = nil
    @State private var showRename: Bool = false
    @State private var renameText: String = ""


    // ── Body ─────────────────────────────────────────────────────────────────
    var body: some View {
        contentView
            .sheet(isPresented: $showRename) { renameSheetView }
            .sheet(isPresented: $showDiskUsage) { diskUsageSheet }
            .sheet(isPresented: $showCompare) { compareSheet }
            .sheet(isPresented: $showRenameMedia) { renameMediaSheet }
            .sheet(isPresented: $showBatchRename) { batchRenameSheet }
            .sheet(isPresented: $showGoToFolder) { goToFolderSheet }
    }

    private var lifecycleView: some View {
        eventBaseView
        .onChange(of: columns) { _, _ in
            resizedColumnID = nil
            recomputeItemCount()
            recomputeSelectionSize()
            saveNavigationState()          // persistance de la chaîne pour la relance
            updateTimeMachineUsage()
            // Colonne pas encore mesurée : la largeur sera annoncée une seule fois,
            // à sa mesure, sinon la fenêtre se redimensionne deux fois de suite.
            if !hasUnmeasuredColumn { reportContentWidth() }
        }
        .onDisappear {
            isBrowserVisible = false
            pendingOpen = nil
            pendingSnapshotProbes.removeAll()
            TimeMachineBackups.setSnapshotUsage(owner: timeMachineOwner, usesSnapshots: false)
            pane.reportContentWidth(nil, widthSource)
        }
        .erased()
        .onChange(of: refreshToken) { _, _ in recomputeItemCount() }
        .onAppear { isBrowserVisible = true; initializeView(); reportContentWidth() }
        .onChange(of: pane.widthGeneration) { _, _ in reportContentWidth() }
        .onChange(of: rootURL) { _, newURL in
            if case .directory(let current) = columns.first {
                if current.path != newURL.path { resetColumns() }
            } else {
                resetColumns()
            }
        }
    }

    private var navigationView: some View {
        lifecycleView
        .onReceive(NotificationCenter.default.publisher(for: .navigateBack)) { notification in
            guard pane.accepts(notification) else { return }
            goBack()
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateForward)) { notification in
            guard pane.accepts(notification) else { return }
            goForward()
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusBrowserFilter)) { notification in
            guard pane.accepts(notification) else { return }
            focusActiveFilter()
        }
    }

    private var refreshingView: some View {
        navigationView
        .onReceive(NotificationCenter.default.publisher(for: .refreshColumns)) { _ in
            refreshToken = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .fileSystemDidMutate)) { notification in
            guard let mutation = notification.object as? FileSystemMutation else { return }
            applyFileSystemMutation(mutation)
        }
        .onReceive(NotificationCenter.default.publisher(for: .sortChanged)) { notification in
            guard let sort = notification.object as? SortStore, sort === pane.sortStore else { return }
            sortToken = UUID()
        }
    }

    private var contentView: some View {
        refreshingView
        .onReceive(NotificationCenter.default.publisher(for: .goToFolder)) { notification in
            guard pane.accepts(notification) else { return }
            handleGoToFolderNotification()
        }
        .erased()
        .onReceive(NotificationCenter.default.publisher(for: .renameMediaRequested)) { notif in
            guard pane.accepts(notif) else { return }
            handleRenameMediaNotification(notif)
        }
        .onReceive(NotificationCenter.default.publisher(for: .batchRenameRequested)) { notif in
            guard pane.accepts(notif) else { return }
            handleBatchRenameNotification(notif)
        }
        .erased()
        .onReceive(sidebarFeaturePublisher) { notif in
            guard pane.accepts(notif) else { return }
            handleSidebarFeatureNotification(notif)
        }
        .erased()
        .onReceive(NotificationCenter.default.publisher(for: .compressRequested)) { notif in
            guard pane.accepts(notif) else { return }
            handleCompressNotification(notif)
        }
        .onReceive(NotificationCenter.default.publisher(for: .analyzeDiskRequested)) { notif in
            guard pane.accepts(notif) else { return }
            handleAnalyzeDiskNotification(notif)
        }
        .onReceive(NotificationCenter.default.publisher(for: .compareFolderRequested)) { notif in
            guard pane.accepts(notif) else { return }
            handleCompareNotification(notif)
        }
    }

    private var eventBaseView: some View {
        VStack(spacing: 0) {
            ZStack {
                GeometryReader { geometry in
                    ScrollViewReader { scroller in
                        columnStrip(available: geometry.size.width, scroller: scroller)
                    }
                }
                if pane.id == nil { TransferProgressOverlay() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomBar
        }
        .background {
            Button { focusActiveFilter() } label: { EmptyView() }
                .opacity(0)
                .frame(width: 0, height: 0)
                .keyboardShortcut(pane.id == nil ? KeyboardShortcut("f", modifiers: .command) : nil)
        }
    }

    private func columnStrip(available: CGFloat, scroller: ScrollViewProxy) -> some View {
        let plan = viewportPlan(available: available)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.element.stableID) { index, column in
                    // L'espace libre (axe central déplacé) revient à la dernière colonne :
                    // elle suit l'axe au lieu de laisser un vide à sa droite.
                    renderedColumn(column, index: index, available: available, scroller: scroller,
                                   extra: index == columns.count - 1 ? plan.trailingPadding : 0)
                        .padding(.leading, Self.columnSpacing)
                        .id(column.stableID)
                }
            }
            .padding(.vertical, Self.columnSpacing)
            .padding(.trailing, Self.columnSpacing)
        }
        // Pas d'ascenseur horizontal : la fenêtre s'agrandit pour montrer toutes les colonnes.
        .scrollIndicators(.hidden)
        .onChange(of: columns) { _, _ in
            // Une colonne pas encore mesurée se cale à l'arrivée de sa largeur :
            // un seul défilement et un seul élargissement de fenêtre.
            guard !hasUnmeasuredColumn else { return }
            fitWindowAndReveal(scroller, available: available)
        }
        .onChange(of: measuredWidths) { _, _ in
            fitWindowAndReveal(scroller, available: available)
            reportContentWidth()
        }
        .onChange(of: available) { _, width in
            measureWindowChrome(browserWidth: width)
            revealWholeColumns(scroller, available: width)
        }
        .onAppear {
            measureWindowChrome(browserWidth: available)
            fitWindowAndReveal(scroller, available: available)
        }
    }

    @ViewBuilder
    private func renderedColumn(_ column: BrowserColumn, index: Int, available: CGFloat,
                                scroller: ScrollViewProxy, extra: CGFloat = 0) -> some View {
        switch column {
        case .directory(let directory):
            directoryColumn(index: index, dir: directory, extra: extra, onResizeEnd: {
                resizedColumnID = column.stableID
                fitWindowAndReveal(scroller, available: available, preferredIndex: index)
            })
        case .preview(let file):
            let key = ThemeKey.column(index)
            Group {
                if file.isApplication {
                    AppInfoColumnView(appURL: file)
                } else {
                    FilePreviewColumnView(fileURL: file)
                }
            }
            .environmentObject(theme)
            .frame(width: previewWidth(for: file, at: index, available: available) + extra)
            .background { ThemeSurfaceBackground(theme: theme, key: key) }
            .floatingCard(theme: theme)
            .contextMenu {
                Button("Couleur de fond \(key.displayName.lowercased())…") {
                    BackgroundColorPicker.shared.present(initialColor: theme.color(for: key)) { hex in
                        theme.applyHex(hex, for: key)
                    }
                }
            }
        }
    }

    private func focusActiveFilter() {
        let target = focusedColumnIndex
            ?? columns.lastIndex(where: { if case .directory = $0 { return true }; return false })
        if let target, target >= 0 { focusedFilterColumn = target }
    }

    private func updateTimeMachineUsage() {
        TimeMachineBackups.setSnapshotUsage(owner: timeMachineOwner,
            usesSnapshots: !pendingSnapshotProbes.isEmpty || columns.contains { TimeMachineBackups.isSnapshotURL($0.url) })
    }

    // MARK: - Largeur et visibilité de la dernière colonne

    private static let columnSpacing: CGFloat = BrowserPaneLayout.spacing

    /// Demande naturelle, indépendante de la place reçue et du remplissage de défilement.
    private func reportContentWidth() {
        let width = columns.isEmpty ? CGFloat(288) : columns.enumerated().reduce(CGFloat(0)) {
            $0 + idealWidth(of: $1.element, at: $1.offset)
        } + Self.columnSpacing * CGFloat(columns.count + 1)
        let report = pane.reportContentWidth
        let source = widthSource
        DispatchQueue.main.async {
            guard isBrowserVisible else { return }
            report(width, source)
        }
    }

    /// Largeur voulue d'une colonne (manuelle ou automatique ; idéale pour un aperçu).
    private func idealWidth(of column: BrowserColumn, at index: Int) -> CGFloat {
        switch column {
        case .directory(let dir):
            return directoryWidth(of: dir, at: index)
        case .preview(let file):
            return file.isApplication ? 340 : 520
        }
    }

    /// Manuelle, sinon mesurée. En attendant la mesure, la largeur de la colonne
    /// précédente à cet index sert de réserve : le défilement ne bouge pas.
    private func directoryWidth(of dir: URL, at index: Int) -> CGFloat {
        let path = dir.normalized.path
        if let manual = manualWidths[path] { return CGFloat(manual) }
        let auto = measuredWidths[path] ?? columnWidths[index] ?? 260
        // Place minimale pour l'affiche et le résumé de la fiche.
        return mediaFolders.contains(path) ? max(auto, MediaFolderLayout.minimumWidth) : auto
    }

    /// Chaîne restaurée ou avance : la sonde d'ouverture n'est pas passée par ce dossier.
    private func detectMediaFolder(_ dir: URL) async {
        let path = dir.normalized.path
        guard !mediaFolders.contains(path), dir.pathExtension != "backup",
              !SeasonFolders.isSeasonFolder(dir), !TimeMachineBackups.isSnapshotURL(dir) else { return }
        // Lecture disque (SMB possible) hors du fil principal, comme la sonde d'ouverture.
        let isMedia = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: SeasonFolders.isMediaFolder(dir))
            }
        }
        if isMedia { mediaFolders.insert(path) }
    }

    private func isMeasured(_ dir: URL) -> Bool {
        let path = dir.normalized.path
        return manualWidths[path] != nil || measuredWidths[path] != nil
    }

    private var hasUnmeasuredColumn: Bool {
        columns.contains { if case .directory(let dir) = $0 { return !isMeasured(dir) } else { return false } }
    }

    /// Largeur de l'aperçu entre son minimum lisible et sa largeur idéale.
    private func previewWidth(for file: URL, at index: Int, available: CGFloat) -> CGFloat {
        let ideal: CGFloat = file.isApplication ? 340 : 520
        let used = columns.prefix(index).enumerated().reduce(CGFloat(0)) { total, entry in
            total + idealWidth(of: entry.element, at: entry.offset)
        }
        let remaining = available - used - Self.columnSpacing * CGFloat(index + 2)
        return min(ideal, max(340, remaining))
    }

    private func viewportPlan(available: CGFloat) -> ColumnViewportPlan {
        let widths = columns.enumerated().map { index, column in
            switch column {
            case .directory:
                return idealWidth(of: column, at: index)
            case .preview(let file):
                return previewWidth(for: file, at: index, available: available)
            }
        }
        return ColumnViewportPlan(widths: widths, viewportWidth: available, spacing: Self.columnSpacing)
    }

    private var windowCanGrowRight: Bool {
        guard pane.growsWindow || pane.allowsWindowResize,
              let window = browserWindow, !window.styleMask.contains(.fullScreen),
              let screen = window.screen else { return false }
        return window.frame.maxX < screen.visibleFrame.maxX - 1
    }

    private var browserWindow: NSWindow? {
        NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    /// Mémorise ce qui entoure le navigateur dans la fenêtre (sidebar, liste NAS).
    /// Mesuré quand la mise en page est stable : le calcul de `fitWindow` reste
    /// exact même si plusieurs changements de colonnes arrivent avant la suivante.
    private func measureWindowChrome(browserWidth: CGFloat) {
        guard pane.allowsWindowResize, let window = browserWindow else { return }
        windowChromeWidth = window.frame.width - browserWidth
    }

    /// Élargit la fenêtre pour montrer toutes les colonnes, jusqu'à la largeur de
    /// l'écran. Elle ne rétrécit jamais seule : la largeur reste à l'utilisateur.
    private func fitWindow() {
        guard pane.allowsWindowResize, let chrome = windowChromeWidth, let window = browserWindow,
              !window.styleMask.contains(.fullScreen), let screen = window.screen else { return }
        let columnsWidth = columns.enumerated().reduce(CGFloat(0)) { total, entry in
            total + idealWidth(of: entry.element, at: entry.offset)
        }
        let needed = chrome + columnsWidth + Self.columnSpacing * CGFloat(columns.count + 1)
        let visible = screen.visibleFrame
        let width = min(needed, visible.width)
        guard width > window.frame.width else { return }
        var frame = window.frame
        frame.size.width = width
        frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - width))
        window.setFrame(frame, display: true)
    }

    private func fitWindowAndReveal(_ scroller: ScrollViewProxy, available: CGFloat, preferredIndex: Int? = nil) {
        fitWindow()
        revealWholeColumns(scroller, available: available, preferredIndex: preferredIndex)
    }

    private func revealWholeColumns(_ scroller: ScrollViewProxy, available: CGFloat, preferredIndex: Int? = nil) {
        DispatchQueue.main.async {
            let preferredID = preferredIndex.flatMap { columns.indices.contains($0) ? columns[$0].stableID : nil }
                ?? resizedColumnID
            // Après un clic dans une colonne, la bande ne défile pas tant que tout tient ou que
            // la fenêtre peut encore s'agrandir vers la droite (elle le fera, puis ce calage est
            // relancé) : la colonne cliquée ne bouge pas. Défilement seulement au bord de l'écran.
            if preferredID == nil, revealAnchorIndex != nil {
                // Tout tient : bande calée au début. Sans cela, un décalage pris pendant un
                // resserrement (second panneau masqué, axe centré) restait et rognait la 1re colonne.
                if (viewportPlan(available: available).firstVisibleIndex ?? 0) == 0 {
                    if let firstColumn = columns.first { scroller.scrollTo(firstColumn.stableID, anchor: .leading) }
                    return
                }
                if windowCanGrowRight { return }
            }
            guard let first = viewportPlan(available: available).revealIndex(
                columnIDs: columns.map(\.stableID), preferredID: preferredID),
                  columns.indices.contains(first) else { return }
            scroller.scrollTo(columns[first].stableID, anchor: .leading)
        }
    }

    // MARK: - Recherche sauvegardée

    private func applySavedSearch(_ search: SavedSearch) {
        guard let active = activeDirectoryIndex, active < columns.count,
              case .directory(let dir) = columns[active] else { return }
        let path = dir.normalized.path
        savedFilterByPath[path] = search
        filterByPath[path] = ""
        refreshToken = UUID()
    }

    private func handleSidebarFeatureNotification(_ notification: Notification) {
        if let search = notification.userInfo?["search"] as? SavedSearch {
            applySavedSearch(search)
            return
        }
        guard let urls = notification.userInfo?["urls"] as? [URL], !urls.isEmpty,
              let active = activeDirectoryIndex, active < columns.count,
              case .directory(let dir) = columns[active] else { return }
        enqueueTransfer(items: urls, mode: .copy, target: dir.normalized)
    }

    private var sidebarFeaturePublisher: AnyPublisher<Notification, Never> {
        NotificationCenter.default.publisher(for: .savedSearchRequested)
            .merge(with: NotificationCenter.default.publisher(for: .shelfCopyRequested))
            .eraseToAnyPublisher()
    }

    private func handleGoToFolderNotification() {
        goToFolderText = ""
        showGoToFolder = true
    }

    private func handleRenameMediaNotification(_ notification: Notification) {
        let videos = expandToVideoFiles((notification.userInfo?["urls"] as? [URL]) ?? [])
        guard !videos.isEmpty else { NSSound.beep(); return }
        renameMediaTargets = videos
        showRenameMedia = true
    }

    private func handleBatchRenameNotification(_ notification: Notification) {
        let urls = (notification.userInfo?["urls"] as? [URL]) ?? []
        guard !urls.isEmpty else { return }
        batchRenameTargets = urls
        showBatchRename = true
    }

    private func handleCompressNotification(_ notification: Notification) {
        let urls = (notification.userInfo?["urls"] as? [URL]) ?? []
        guard !urls.isEmpty else { return }
        compressSelection(urls)
    }

    private func handleAnalyzeDiskNotification(_ notification: Notification) {
        diskUsageTarget = notification.userInfo?["url"] as? URL
        showDiskUsage = diskUsageTarget != nil
    }

    private func handleCompareNotification(_ notification: Notification) {
        compareTarget = notification.userInfo?["url"] as? URL
        showCompare = compareTarget != nil
    }

    private var renameSheetView: some View {
        RenameSheet(initialName: renameText, onCancel: { showRename = false }) { newName in
            if let target = renameTarget { renameItem(target, to: newName) }
            showRename = false
        }
    }

    private var renameMediaSheet: some View {
        MediaRenameView(files: renameMediaTargets, onDone: { refreshToken = UUID() })
            .environmentObject(theme)
    }

    private var goToFolderSheet: some View {
        GoToFolderSheet(initialText: goToFolderText, onGo: { path in
            showGoToFolder = false
            goToFolder(path)
        }, onCancel: { showGoToFolder = false })
    }

    private var batchRenameSheet: some View {
        BatchRenameView(files: batchRenameTargets, undoStack: undoStack,
                        onDone: { refreshToken = UUID() })
            .environmentObject(theme)
    }

    @ViewBuilder
    private var diskUsageSheet: some View {
        if let url = diskUsageTarget { DiskUsageView(root: url).environmentObject(theme) }
    }

    @ViewBuilder
    private var compareSheet: some View {
        if let url = compareTarget { FolderCompareView(folderA: url).environmentObject(theme) }
    }

    private func initializeView() {
        if columns.isEmpty {
            let canChangeRoot = shouldRestoreNavigation
            shouldRestoreNavigation = false
            if !restoresSavedColumns || !restoreSavedNavigation(canChangeRoot: canChangeRoot) {
                resetColumns()
            }
        }
        recomputeItemCount()
        updateTimeMachineUsage()
        if manualWidths.isEmpty {
            manualWidths = pane.defaults.dictionary(forKey: pane.preferenceKey(Self.manualWidthsKey)) as? [String: Double] ?? [:]
        }
        undoStack.onCompleted = { operation, direction in
            switch (operation.kind, direction) {
            case (.copy, .undo): removeDeletedPreviews(deletedURLs: operation.items.map { $0.destination })
            case (.trash, .redo): removeDeletedPreviews(deletedURLs: operation.items.map { $0.source })
            case (.rename, .undo): removeDeletedPreviews(deletedURLs: operation.items.map { $0.destination })
            case (.rename, .redo): removeDeletedPreviews(deletedURLs: operation.items.map { $0.source })
            case (.move, .undo), (.move, .redo), (.copy, .redo), (.trash, .undo): break
            }
            refreshToken = UUID()
        }
    }

    // ── Colonne répertoire via ColumnTableView (AppKit) ──────────────────────

    /// Clé UserDefaults des largeurs manuelles de colonnes.
    static let manualWidthsKey = "manualColumnWidths"

    /// Écrit les largeurs manuelles dans les préférences (appelé à la FIN d'un
    /// glissement — pas pendant, pour éviter une écriture plist par pixel).
    private func persistManualWidths(_ dict: [String: Double]) {
        pane.defaults.set(dict, forKey: pane.preferenceKey(Self.manualWidthsKey))
    }

    @ViewBuilder
    private func directoryColumn(index: Int, dir: URL, extra: CGFloat = 0,
                                 onResizeEnd: @escaping () -> Void) -> some View {
        let pathKey = dir.normalized.path
        // Largeur : manuelle (poignée, persistée) si fixée, sinon auto (contenu).
        let manualWidth = manualWidths[pathKey].map { CGFloat($0) }
        let width = directoryWidth(of: dir, at: index) + extra
        let themeKey = ThemeKey.column(index)
        let filterBinding = Binding(
            get: { filterByPath[pathKey] ?? "" },
            set: { filterByPath[pathKey] = $0 }
        )
        let savedFilter = savedFilterByPath[pathKey]

        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let style = theme.activeStyle {
                    StyleColumnTitle(title: FileManager.default.displayName(atPath: dir.path),
                                     style: style, text: theme.mainText)
                } else {
                    Text(FileManager.default.displayName(atPath: dir.path))
                        .font(.app(size: 13, weight: .semibold))
                        .foregroundStyle(theme.mainText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 4)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.app(size: 11))
                    .foregroundStyle(theme.mainText.opacity(0.4))
                TextField("Filtrer…", text: filterBinding)
                    .textFieldStyle(.plain)
                    .font(.app(size: 12))
                    .foregroundStyle(theme.mainText)
                    .focused($focusedFilterColumn, equals: index)
                    .onExitCommand {
                        // Échap : efface le filtre, et si déjà vide, rend le
                        // focus à la table.
                        if filterBinding.wrappedValue.isEmpty {
                            focusedFilterColumn = nil
                        } else {
                            filterBinding.wrappedValue = ""
                        }
                    }
                if !filterBinding.wrappedValue.isEmpty {
                    Button {
                        filterBinding.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.app(size: 11))
                            .foregroundStyle(theme.mainText.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)

            ColumnTableView(
                directory: dir,
                refreshToken: refreshToken,
                sortToken: sortToken,
                filter: filterBinding.wrappedValue,
                filterCriteria: savedFilter,
                theme: theme,
            selection: Binding(
                get: { selectedByColumn[index] },
                set: { if isSourceColumn(dir, at: index) { selectedByColumn[index] = $0 } }
            ),
            onOpen:       { url in handleOpen(columnIndex: index, source: dir, url: url) },
            onSelectionChanged: { urls in
                if let intent = pendingOpen,
                   urls.count != 1 || intent.source.path != dir.path || urls.first?.path != intent.target.path {
                    pendingOpen = nil
                }
            },
            onDoubleOpen: { url in
                // Double-clic fichier → ouvre avec l'app par défaut
                NSWorkspace.shared.open(url)
            },
            onMove:    { srcs, mode, target in moveByDrag(srcItems: srcs, mode: mode, targetDir: target) },
            onCopy:    { urls in clipboard.setCopy(urls) },
            onCut:     { urls in clipboard.setCut(urls) },
            onPaste:   { targetDir in paste(into: targetDir) },
            canPaste:  { clipboard.hasItems },
            onDelete:  { urls in deleteToTrash(urls) },
            onDeleteImmediately: { urls in deleteImmediately(urls) },
            onDuplicate:              { urls in duplicateSelection(urls) },
            onPasteMove:              { dir in paste(into: dir, forceMode: .cut) },
            onNewFolderWithSelection: { urls in newFolderWithSelection(urls) },
            onSpringOpen:             { col, url in handleOpen(columnIndex: col, source: dir, url: url) },
            onRenameRequest: { url in
                renameTarget = url
                renameText   = url.lastPathComponent
                showRename   = true
            },
            onUndo:     { undoStack.undo() },
            onRedo:     { undoStack.redo() },
            undoLabelProvider: { undoStack.canUndo ? undoStack.lastActionLabel : nil },
            redoLabelProvider: { undoStack.canRedo ? undoStack.lastRedoLabel : nil },
            customColumnWidth: manualWidth,
            onPreferredWidth: { w in
                // La largeur auto n'est plus mise à jour une fois que
                // l'utilisateur a fixé cette colonne à la main.
                if isSourceColumn(dir, at: index), manualWidths[pathKey] == nil {
                    columnWidths[index] = max(w, 160)
                    measuredWidths[pathKey] = max(w, 160)
                }
            },
            colorThemeKey: themeKey,
            columnIndex: index,
            focusedIndex: focusedColumnIndex,
            focusNonce: focusNonce,
            onMoveFocusLeft:  { focusColumn(index - 1) },
            onMoveFocusRight: { moveFocusRight(from: index) },
            onContentHeight: { h in
                if isSourceColumn(dir, at: index) { rowsHeights[pathKey] = h }
            },
            expandsSubfolders: mediaFolders.contains(pathKey)
            )
            .modifier(MediaFolderLayout(folder: dir, enabled: mediaFolders.contains(pathKey),
                                        rowsHeight: rowsHeights[pathKey], refreshToken: refreshToken,
                                        selected: selectedByColumn[index],
                                        onSortBySeason: { sortBySeason($0) }))
        }
        // Pellicule : la liste laisse les perforations visibles sur les bords.
        .padding(.horizontal, theme.activeStyle?.columnInset ?? 0)
        // La racine du panneau n'a jamais de fiche (« Films-4K » a un nom « média »).
        .task(id: pathKey) { if index > 0 { await detectMediaFolder(dir) } }
        .frame(width: width)
        .background {
            ThemeSurfaceBackground(theme: theme, key: themeKey, perforates: true)
        }
        .floatingCard(theme: theme)
        // Poignée de redimensionnement à cheval sur le bord droit et l'espace
        // entre colonnes (largeur persistée) : elle ne masque pas l'ascenseur.
        .overlay(alignment: .trailing) {
            ColumnResizeHandle(
                currentWidth: width,
                onChange: { manualWidths[pathKey] = Double($0) },
                onEnd: {
                    persistManualWidths(manualWidths)
                    reportContentWidth()
                    onResizeEnd()
                })
                .offset(x: 7)
        }
        .opacity(isMeasured(dir) ? 1 : 0)
    }

    // ── Barre du bas : fil d'Ariane cliquable + statut ─────────────────────────

    private var activeDirectoryIndex: Int? {
        columns.lastIndex { if case .directory = $0 { return true } else { return false } }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            breadcrumb
                .frame(maxWidth: .infinity, alignment: .leading)
            if isViewingTrash {
                Button(action: emptyTrash) {
                    Label("Vider", systemImage: "trash.slash")
                        .font(.app(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.mainText.opacity(0.75))
                .help("Vider la corbeille")
            }
            Text(statusText)
                .font(.app(size: 11))
                .foregroundStyle(theme.mainText.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: 26)
        .background {
            ThemeSurfaceBackground(theme: theme, key: .toolbarBg)
        }
        .floatingCard(theme: theme)
        .padding([.horizontal, .bottom], Self.columnSpacing)
    }

    /// `true` si le dossier actif est la Corbeille locale (~/.Trash).
    private var isViewingTrash: Bool {
        guard let i = activeDirectoryIndex, case .directory(let dir) = columns[i] else { return false }
        let trashPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash").normalized.path
        return dir.normalized.path == trashPath
    }

    private var breadcrumb: some View {
        let dirs: [(Int, URL)] = columns.enumerated().compactMap { idx, col in
            if case .directory(let u) = col { return (idx, u) }
            return nil
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(dirs.enumerated()), id: \.offset) { pos, pair in
                    if pos > 0 {
                        Image(systemName: "chevron.compact.right")
                            .font(.app(size: 9, weight: .semibold))
                            .foregroundStyle(theme.mainText.opacity(0.3))
                    }
                    Button {
                        navigateToColumn(pair.0)
                    } label: {
                        Text(breadcrumbLabel(pair.1))
                            .font(.app(size: 11))
                            .foregroundStyle(theme.mainText.opacity(pair.0 == activeDirectoryIndex ? 0.95 : 0.55))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(pair.1.path)
                }
            }
        }
    }

    private func breadcrumbLabel(_ url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? "/" : name
    }

    private var statusText: String {
        let count = statusItemCountValue ?? 0
        var parts = ["\(count) élément\(count > 1 ? "s" : "")"]
        if activeDirectoryIndex.flatMap({ selectedByColumn[$0] }) != nil {
            var sel = "1 sélectionné"
            if !selectionSizeText.isEmpty { sel += " · \(selectionSizeText)" }
            parts.append(sel)
        }
        if !freeSpaceText.isEmpty { parts.append("\(freeSpaceText) dispo.") }
        return parts.joined(separator: "   ·   ")
    }

    /// Tronque les colonnes jusqu'à `idx` (clic sur le fil d'Ariane) et y place le focus.
    private func navigateToColumn(_ idx: Int) {
        pendingOpen = nil
        guard idx >= 0, idx < columns.count else { return }
        if columns.count > idx + 1 {
            columns.removeSubrange((idx + 1)...)
            columnWidths.keys.filter { $0 > idx }.forEach { columnWidths.removeValue(forKey: $0) }
            selectedByColumn.keys.filter { $0 > idx }.forEach { selectedByColumn.removeValue(forKey: $0) }
        }
        forwardStack = []
        focusColumn(idx)
        postNavigateState()
    }

    /// « Aller au dossier » (⌘⇧G) : navigue le navigateur vers le chemin saisi.
    private func goToFolder(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard url.isBrowsableDirectory else { NSSound.beep(); return }
        rootURL = url.normalized
    }

    /// Étend une sélection en fichiers vidéo (les dossiers donnent leurs vidéos directes).
    private func expandToVideoFiles(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls {
            if url.isVideoFile {
                result.append(url)
            } else if url.isBrowsableDirectory {
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                result.append(contentsOf: children.filter { $0.isVideoFile })
            }
        }
        return result
    }

    /// Nombre d'éléments (non cachés) du dossier actif — calculé en tâche de fond.
    private func recomputeItemCount() {
        guard let i = activeDirectoryIndex, case .directory(let dir) = columns[i] else {
            statusItemCountValue = nil
            freeSpaceText = ""
            return
        }
        let showHidden = UserDefaults.standard.bool(forKey: "showHiddenFiles")
        DispatchQueue.global(qos: .utility).async {
            var count = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
                .filter { showHidden || !$0.hasPrefix(".") }.count
            if let backups = TimeMachineBackups.backups(in: dir) {
                count = backups.count + (showHidden ? count ?? 0 : 0)
            }
            // Espace disque disponible sur le volume du dossier actif
            var free = ""
            // « ImportantUsage » vaut 0 sur un disque Time Machine à quota : repli sur la valeur brute.
            if let values = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                              .volumeAvailableCapacityKey]),
               let capacity = (values.volumeAvailableCapacityForImportantUsage).flatMap({ $0 > 0 ? $0 : nil })
                ?? values.volumeAvailableCapacity.map(Int64.init) {
                free = ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file)
            }
            DispatchQueue.main.async {
                if self.activeDirectoryIndex == i {
                    self.statusItemCountValue = count
                    self.freeSpaceText = free
                }
            }
        }
    }

    /// Taille du fichier sélectionné dans le dossier actif — calculée en tâche de fond.
    private func recomputeSelectionSize() {
        guard let i = activeDirectoryIndex, let url = selectedByColumn[i] else {
            selectionSizeText = ""
            return
        }
        DispatchQueue.global(qos: .utility).async {
            var text = ""
            if !url.isDirectory {
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                text = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            }
            DispatchQueue.main.async {
                if self.selectedByColumn[i] == url { self.selectionSizeText = text }
            }
        }
    }

    // ── Navigation ────────────────────────────────────────────────────────────


    private func resetColumns() {
        pendingOpen      = nil
        revealAnchorIndex = nil
        focusedColumnIndex = nil
        columns          = [.directory(rootURL)]
        forwardStack     = []
        selectedByColumn = [:]
        columnWidths     = [:]
        refreshToken     = UUID()
        postNavigateState()
    }

    // ── Restauration de la navigation entre lancements ────────────────────────

    /// Clés UserDefaults de l'état de navigation (chaîne de dossiers, sélections).
    static let savedColumnsKey    = "browserState.columns"
    static let savedSelectionsKey = "browserState.selections"

    /// Persiste les colonnes du navigateur : uniquement les .directory (un
    /// aperçu serait périmé au relancement) et les sélections indexées par
    /// position de colonne-répertoire (0, 1, 2… — les aperçus n'ont pas de
    /// sélection).
    private func saveNavigationState() {
        var directoryPaths: [String] = []
        var selections: [String: String] = [:]
        var directoryOrdinal = 0
        for (columnIndex, col) in columns.enumerated() {
            switch col {
            case .directory(let url):
                directoryPaths.append(url.normalized.path)
                // Les sélections sont indexées par index de colonne ; on les
                // re-clé par ordre de colonne-répertoire (les aperçus ne
                // décalent pas l'ordinal).
                if let selected = selectedByColumn[columnIndex] {
                    selections["\(directoryOrdinal)"] = selected.normalized.path
                }
                directoryOrdinal += 1
            case .preview:
                break
            }
        }
        guard !directoryPaths.isEmpty else { return }   // état transitoire vide : on ne persiste pas
        pane.defaults.set(directoryPaths, forKey: pane.preferenceKey(Self.savedColumnsKey))
        pane.defaults.set(selections, forKey: pane.preferenceKey(Self.savedSelectionsKey))
    }

    /// Restaure la chaîne de dossiers + sélections de la session précédente.
    /// Retourne false si rien de valable (premier lancement, dossiers disparus,
    /// chaîne trop courte — une seule colonne = état par défaut).
    private func restoreSavedNavigation(canChangeRoot: Bool) -> Bool {
        let savedPaths = pane.defaults.stringArray(forKey: pane.preferenceKey(Self.savedColumnsKey)) ?? []
        let minimumCount = pane.namespace == nil ? 2 : 1
        guard savedPaths.count >= minimumCount else { return false }
        let chain = savedPaths.map { URL(fileURLWithPath: $0) }
            .filter { $0.isBrowsableDirectory }
        guard chain.count >= minimumCount else { return false }
        guard canChangeRoot || chain[0].normalized.path == rootURL.normalized.path else { return false }

        let savedSelections = pane.defaults
            .dictionary(forKey: pane.preferenceKey(Self.savedSelectionsKey)) as? [String: String] ?? [:]
        var selections: [Int: URL] = [:]
        for (key, path) in savedSelections {
            guard let index = Int(key), index < chain.count else { continue }
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                selections[index] = url
            }
        }

        pendingOpen  = nil
        focusedColumnIndex = nil
        columns      = chain.map { .directory($0) }
        rootURL      = chain[0].normalized
        forwardStack = []
        selectedByColumn = selections
        columnWidths = [:]
        refreshToken = UUID()
        postNavigateState()
        return true
    }

    /// Retourne au dossier précédent (retire la dernière colonne)
    func goBack() {
        pendingOpen = nil
        revealAnchorIndex = nil
        guard columns.count > 1 else { return }
        let last = columns.removeLast()
        forwardStack.append(last)
        columnWidths.removeValue(forKey: columns.count)
        selectedByColumn.removeValue(forKey: columns.count)
        if let focusedColumnIndex, focusedColumnIndex >= columns.count { self.focusedColumnIndex = nil }
        postNavigateState()
    }

    /// Avance vers le dossier suivant (remet la dernière colonne retirée)
    func goForward() {
        pendingOpen = nil
        revealAnchorIndex = nil
        guard !forwardStack.isEmpty else { return }
        columns.append(forwardStack.removeLast())
        postNavigateState()
    }

    private func postNavigateState() {
        pane.post(.navigateStateChanged,
                  userInfo: ["back": columns.count > 1, "forward": !forwardStack.isEmpty])
    }

    // ── Focus clavier entre colonnes (← / →) ───────────────────────────────────

    /// Donne le focus clavier à la colonne répertoire d'index `k` (si elle existe).
    private func focusColumn(_ k: Int) {
        guard k >= 0, k < columns.count, case .directory = columns[k] else { return }
        focusedColumnIndex = k
        focusNonce = UUID()
    }

    /// → : descend dans le dossier sélectionné de la colonne `index` et y place le focus.
    private func moveFocusRight(from index: Int) {
        guard columns.indices.contains(index), case .directory(let source) = columns[index],
              let selected = selectedByColumn[index] else { return }
        if selected.isBrowsableDirectory {
            handleOpen(columnIndex: index, source: source, url: selected)
            focusColumn(index + 1)
        }
    }

    /// Navigation arrière/avant — ouvre le chemin complet en colonnes


    private struct OpenIntent {
        let id = UUID()
        let columnIndex: Int
        let source: URL
        let target: URL
    }

    private func isSourceColumn(_ source: URL, at index: Int) -> Bool {
        guard columns.indices.contains(index), case .directory(let current) = columns[index] else { return false }
        return current.path == source.path
    }

    private func isCurrentOpen(_ intent: OpenIntent) -> Bool {
        isBrowserVisible && pendingOpen?.id == intent.id && isSourceColumn(intent.source, at: intent.columnIndex)
    }

    private func handleOpen(columnIndex: Int, source: URL, url raw: URL) {
        guard isBrowserVisible, isSourceColumn(source, at: columnIndex) else { return }
        let url = raw.isFileURL ? raw : raw.normalized
        let intent = OpenIntent(columnIndex: columnIndex, source: source, target: url)
        pendingOpen = intent

        // Application (.app) → colonne d'aperçu (icône + infos), comme le Finder.
        // Une app est un bundle (donc « directory » pour FileManager) : on l'intercepte
        // AVANT la navigation pour ne pas descendre dans le contenu du bundle.
        // (coût négligeable — test d'extension — donc traité de façon synchrone.)
        if url.isApplication {
            applyProbeResult(intent, probe: .applicationPreview)
            return
        }

        let isSnapshot = TimeMachineBackups.isSnapshotURL(url)
        if isSnapshot {
            pendingSnapshotProbes.insert(intent.id)
            // Réservation avant de lancer la sonde : le voisin peut se fermer entre-temps.
            updateTimeMachineUsage()
        }

        // Sonde en fond de tâche : fileExists + détection média relisent le
        // disque (2-3 contentOfDirectory synchrones) — sur un montage SMB cela
        // gelait l'UI à chaque clic sur un dossier.
        DispatchQueue.global(qos: .userInitiated).async {
            // Instantané Time Machine non monté : le monter seulement maintenant,
            // au moment où l'utilisateur l'ouvre réellement.
            if isSnapshot {
                TimeMachineBackups.ensureMounted(url, owner: timeMachineOwner)
            }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let probe: OpenProbe
            switch (exists, isDir.boolValue) {
            case (false, _):
                probe = .missing
            case (true, true):
                // Une sauvegarde Time Machine a une année dans son nom : pas une fiche média.
                // Un dossier « Saison 01 » se déplie dans la colonne de sa série : pas de fiche à lui.
                let mediaDirectory = url.pathExtension != "backup"
                    && !SeasonFolders.isSeasonFolder(url)
                    && SeasonFolders.isMediaFolder(url)
                probe = mediaDirectory ? .directoryWithPreview : .directory
            case (true, false):
                if self.isArchive(url) {
                    probe = .archive
                } else if self.canPreviewInColumn(url) {
                    probe = .previewable
                } else {
                    probe = .plainFile
                }
            }
            DispatchQueue.main.async {
                guard self.isBrowserVisible else { return }
                if isSnapshot { self.pendingSnapshotProbes.remove(intent.id) }
                self.applyProbeResult(intent, probe: probe)
                self.updateTimeMachineUsage()
            }
        }
    }

    /// Résultats de la sonde asynchrone de handleOpen.
    private enum OpenProbe: Equatable {
        case missing
        case applicationPreview
        case directory
        case directoryWithPreview
        case archive
        case previewable
        case plainFile
    }

    /// Applique le résultat de la sonde : ouvre/mutate la pile de colonnes.
    private func applyProbeResult(_ intent: OpenIntent, probe: OpenProbe) {
        guard isCurrentOpen(intent) else { return }
        if probe != .archive { pendingOpen = nil }
        let columnIndex = intent.columnIndex
        revealAnchorIndex = columnIndex
        let url = intent.target
        func truncateAfter() {
            if columns.count > columnIndex + 1 {
                columns.removeSubrange((columnIndex + 1)...)
                // La largeur de la colonne remplacée reste en réserve pour la suivante.
                columnWidths.keys.filter { $0 > columnIndex + 1 }.forEach { columnWidths.removeValue(forKey: $0) }
                if let focusedColumnIndex, focusedColumnIndex > columnIndex { self.focusedColumnIndex = nil }
            }
            selectedByColumn.keys.filter { $0 > columnIndex }.forEach { selectedByColumn.removeValue(forKey: $0) }
            forwardStack = []
        }

        switch probe {
        case .missing:
            NSSound.beep()

        case .applicationPreview:
            // Aperçu déjà ouvert pour cette app dans la colonne suivante → ne rien faire
            if columns.count > columnIndex + 1,
               case .preview(let existing) = columns[columnIndex + 1],
               existing.path == url.path {
                return
            }
            truncateAfter()
            columns.append(.preview(url))
            postNavigateState()

        case .directory:
            if columns.count > columnIndex + 1,
               case .directory(let existing) = columns[columnIndex + 1],
               existing.path == url.path {
                return
            }
            truncateAfter()
            columns.append(.directory(url))
            postNavigateState()

        case .directoryWithPreview:
            // La fiche est affichée sous les fichiers du dossier, pas dans une colonne de plus.
            truncateAfter()
            mediaFolders.insert(url.normalized.path)
            columns.append(.directory(url))
            postNavigateState()

        case .archive:
            truncateAfter()
            extractArchive(url, intent: intent)

        case .previewable:
            truncateAfter()
            // Épisode ou film d'un dossier de série / film : sa fiche est déjà sous la liste,
            // pas de colonne d'aperçu en plus (double-clic = lecture).
            if url.isVideoFile, mediaFolders.contains(intent.source.normalized.path) {
                postNavigateState()
                return
            }
            columns.append(.preview(url))
            postNavigateState()

        case .plainFile:
            NSWorkspace.shared.open(url)
        }
    }

    // ── Détection archive ─────────────────────────────────────────────────────
    private func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        // .tar.gz / .tar.bz2 : l'extension détectée est "gz" ou "bz2"
        // on vérifie aussi le path complet pour les doubles extensions
        if url.path.lowercased().hasSuffix(".tar.gz")  { return true }
        if url.path.lowercased().hasSuffix(".tar.bz2") { return true }
        if url.path.lowercased().hasSuffix(".tar.xz")  { return true }
        return ["zip", "tar", "tgz", "tbz2", "rar", "7z", "gz", "bz2", "xz"].contains(ext)
    }

    // ── Extraction ────────────────────────────────────────────────────────────
    private func extractArchive(_ archiveURL: URL, intent: OpenIntent) {
        let destDir = archiveURL.deletingLastPathComponent()
        // File d'attente : une extraction ne se lance jamais en même temps
        // qu'un transfert (Pas de Pause/Stop : sous-processus non atomique).
        let token = TransferToken()
        let job = TransferQueue.Job(title: "Extraction « \(archiveURL.lastPathComponent) »",
                                    detail: destDir.lastPathComponent,
                                    canPause: false, canStop: false, token: token)
        TransferQueue.shared.enqueue(job) {
            DispatchQueue.main.async {
                guard self.isCurrentOpen(intent) else { TransferQueue.shared.finishedCurrent(); return }
                self.transferProgress.start(title: "Extraction…")
                SleepBlocker.shared.begin("Extraction d'archive")

                DispatchQueue.global(qos: .userInitiated).async {
                    // La liste des entrées sert à la fois à la garde anti « Zip-Slip »
                    // (chemin absolu ou composant « .. ») et à la progression.
                    let entries = self.listArchiveEntries(archiveURL)
                    if let entries, entries.contains(where: { ArchivePathSafety.isUnsafe($0) }) {
                        DispatchQueue.main.async {
                            defer { TransferQueue.shared.finishedCurrent() }
                            self.transferProgress.finish()
                            SleepBlocker.shared.end()
                            if self.isCurrentOpen(intent) { self.pendingOpen = nil }
                            let alert = NSAlert()
                            alert.messageText     = "Extraction bloquée"
                            alert.informativeText = "Cette archive contient des chemins non sécurisés (« .. » ou absolus) qui écriraient en dehors du dossier de destination. Extraction annulée par précaution."
                            alert.alertStyle      = .critical
                            alert.runModal()
                        }
                        return
                    }
                    let totalEntries = entries?.count   // nil : format non listable (gz/bz2 seuls…)

                    // Boucle de progression dédiée : compte les entrées déjà écrites
                    // dans le dossier de destination pendant que runExtract bloque.
                    // (gz/bz2/xz : total inconnu → pas de fraction, la pastille reste
                    // indéterminée.) La boucle s'arrête juste après runExtract.
                    func progressLoop() {
                        guard let total = totalEntries, total > 0 else { return }
                        while !token.isCancelled {
                            let written = self.countItems(in: destDir)
                            let fraction = min(1.0, Double(written) / Double(total))
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    guard TransferQueue.shared.current?.id == job.id, !token.isCancelled else { return }
                                    self.transferProgress.update(fraction: fraction, bytesPerSecond: 0)
                                    self.transferProgress.title = "Extraction… (\(min(written, total))/\(total))"
                                }
                            }
                            Thread.sleep(forTimeInterval: 0.4)
                        }
                    }

                    // La boucle tourne pendant toute la durée de runExtract (bloquant).
                    if totalEntries != nil {
                        DispatchQueue.global(qos: .utility).async { progressLoop() }
                    }
                    let result = self.runExtract(archiveURL: archiveURL, into: destDir)
                    token.cancel()

                    DispatchQueue.main.async {
                        defer { TransferQueue.shared.finishedCurrent() }
                        self.transferProgress.finish()
                        SleepBlocker.shared.end()
                        FileSystemMutation(directories: [destDir]).publish()
                        let mayOpen = self.isCurrentOpen(intent)
                        if mayOpen { self.pendingOpen = nil }

                        switch result {
                        case .success(let extractedURL):
                            // Ouvre directement le dossier extrait s'il est détectable
                            if mayOpen, let dir = extractedURL, dir.isBrowsableDirectory {
                                self.columns.append(.directory(dir))
                                self.postNavigateState()
                            }

                        case .failure(let error):
                            let alert = NSAlert()
                            alert.messageText     = "Extraction échouée"
                            alert.informativeText = error.localizedDescription
                            alert.alertStyle      = .warning
                            alert.runModal()
                        }
                    }
                }
            }
        }
    }

    /// Compte les entrées d'un dossier de destination pendant une extraction
    /// (un « Path » d'archive = un fichier ou un dossier créé). Best-effort :
    /// un dossier non lisible compte 0, la pastille reste simplement plus lente.
    private func countItems(in dir: URL) -> Int {
        let fm = FileManager.default
        let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        var count = 0
        while let _ = enumerator?.nextObject() as? URL { count += 1 }
        return count
    }

    // ── Sécurité extraction (anti Zip-Slip) ────────────────────────────────────

    /// Localise un outil CLI (rar, 7z…) : Homebrew Intel (/usr/local), Homebrew
    /// Apple Silicon (/opt/homebrew), puis /usr (Homebrew officiel depuis
    /// 2024). Retourne nil si introuvable.
    private static func locateTool(_ name: String) -> String? {
        ["/usr/local/bin/\(name)", "/opt/homebrew/bin/\(name)"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Liste les chemins internes de l'archive, ou nil si le format n'est pas listable.
    private func listArchiveEntries(_ archiveURL: URL) -> [String]? {
        let path = archiveURL.path.lowercased()
        let ext  = archiveURL.pathExtension.lowercased()
        let isSevenZ = (ext == "7z")

        let task = Process()
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError  = Pipe()

        if ext == "zip" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            task.arguments     = ["-Z1", archiveURL.path]
        } else if path.hasSuffix(".tar.gz") || path.hasSuffix(".tar.bz2") || path.hasSuffix(".tar.xz")
                    || ["tar", "tgz", "tbz2"].contains(ext) {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments     = ["-tf", archiveURL.path]
        } else if ext == "rar" {
            guard let unrar = Self.locateTool("unrar") else { return nil }
            task.executableURL = URL(fileURLWithPath: unrar)
            task.arguments     = ["lb", archiveURL.path]
        } else if isSevenZ {
            guard let sevenZ = Self.locateTool("7z") else { return nil }
            task.executableURL = URL(fileURLWithPath: sevenZ)
            task.arguments     = ["l", "-slt", "-ba", archiveURL.path]
        } else {
            // gz/bz2 seuls (fichier unique) ou format inconnu → rien à vérifier
            return nil
        }

        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return nil }

        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if isSevenZ {
            // Format -slt : on ne garde que les lignes « Path = … »
            return lines.compactMap { line in
                line.hasPrefix("Path = ") ? String(line.dropFirst("Path = ".count)) : nil
            }
        }
        return lines
    }

    /// Lance le bon outil en ligne de commande selon le type d'archive.
    /// Retourne l'URL du dossier extrait si détectable.
    private func runExtract(archiveURL: URL, into destDir: URL) -> Result<URL?, Error> {
        let path = archiveURL.path.lowercased()
        let ext  = archiveURL.pathExtension.lowercased()

        let task = Process()
        task.currentDirectoryURL = destDir

        if ext == "zip" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            task.arguments     = ["-o", archiveURL.path, "-d", destDir.path]

        } else if path.hasSuffix(".tar.gz") || ext == "tgz" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments     = ["-xzf", archiveURL.path, "-C", destDir.path]

        } else if path.hasSuffix(".tar.bz2") || ext == "tbz2" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments     = ["-xjf", archiveURL.path, "-C", destDir.path]

        } else if path.hasSuffix(".tar.xz") {
            // Un .xz seul (pas .tar.xz) n'est pas une archive tar : il tombe dans le
            // fallback Archive Utility plus bas, tar -xJf échouerait dessus.
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments     = ["-xJf", archiveURL.path, "-C", destDir.path]

        } else if ext == "tar" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments     = ["-xf", archiveURL.path, "-C", destDir.path]

        } else if ext == "gz" {
            // .gz seul (pas tar.gz) → gunzip en place
            task.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
            task.arguments     = ["-k", archiveURL.path]   // -k = keep original

        } else if ext == "bz2" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/bunzip2")
            task.arguments     = ["-k", archiveURL.path]

        } else if ext == "rar" {
            // unrar doit être installé (Homebrew : brew install rar)
            guard let unrar = Self.locateTool("unrar") else {
                return .failure(NSError(domain: "MiniFinder", code: 0,
                    userInfo: [NSLocalizedDescriptionKey:
                        "unrar n'est pas installé. Installez-le via Homebrew : brew install rar"]))
            }
            task.executableURL = URL(fileURLWithPath: unrar)
            task.arguments     = ["x", "-o+", archiveURL.path, destDir.path + "/"]

        } else if ext == "7z" {
            // 7z doit être installé (Homebrew : brew install p7zip)
            guard let sevenZ = Self.locateTool("7z") else {
                return .failure(NSError(domain: "MiniFinder", code: 0,
                    userInfo: [NSLocalizedDescriptionKey:
                        "7z n'est pas installé. Installez-le via Homebrew : brew install p7zip"]))
            }
            task.executableURL = URL(fileURLWithPath: sevenZ)
            task.arguments     = ["x", archiveURL.path, "-o\(destDir.path)", "-y"]

        } else {
            // Fallback : Archive Utility macOS
            NSWorkspace.shared.open(archiveURL)
            return .success(nil)
        }

        // Capture stderr pour les messages d'erreur
        let errPipe = Pipe()
        task.standardError = errPipe

        do {
            try task.run()
        } catch {
            return .failure(error)
        }
        // Lecture du stderr AVANT waitUntilExit (sinon risque de deadlock si
        // la sortie dépasse le buffer du pipe).
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        if task.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "Code d'erreur \(task.terminationStatus)"
            return .failure(NSError(domain: "MiniFinder", code: Int(task.terminationStatus),
                                    userInfo: [NSLocalizedDescriptionKey: msg]))
        }

        // Essaye de deviner le dossier extrait pour les .zip
        // (unzip place souvent le contenu dans un sous-dossier du même nom)
        if ext == "zip" {
            let guessName = archiveURL.deletingPathExtension().lastPathComponent
            let guessURL  = destDir.appendingPathComponent(guessName)
            if guessURL.isBrowsableDirectory { return .success(guessURL) }
        }

        return .success(nil)
    }

    // ── Transferts ────────────────────────────────────────────────────────────
    private func paste(into targetDir: URL, forceMode: FileClipboardMode? = nil) {
        let target = targetDir.normalized
        let snapshot = clipboard.snapshot()
        guard !snapshot.items.isEmpty else {
            pasteImageIfNeeded(into: target)
            return
        }
        enqueueTransfer(items: snapshot.items, mode: forceMode ?? snapshot.mode,
                        target: target, clipboardSnapshot: snapshot)
    }

    /// Compresse la sélection en .zip dans le dossier courant (menu contextuel « Compresser… »).
    private func compressSelection(_ urls: [URL]) {
        guard let destDir = urls.first?.deletingLastPathComponent() else { return }
        // File d'attente : une compression ne s'exécute jamais en parallèle
        // d'un autre transfert (pas de Pause/Stop : sous-processus zip).
        let token = TransferToken()
        TransferQueue.shared.enqueue(
            TransferQueue.Job(
                title: urls.count == 1
                    ? "Compresser « \(urls[0].lastPathComponent) »"
                    : "Compresser \(urls.count) éléments",
                detail: destDir.lastPathComponent,
                canPause: false, canStop: false, token: token),
            body: {
                SleepBlocker.shared.begin("Compression")
                ArchiveCompressor.compress(items: urls, into: destDir, progress: self.transferProgress) { result in
                    SleepBlocker.shared.end()
                    TransferQueue.shared.finishedCurrent()
                    switch result {
                    case .success:
                        self.refreshToken = UUID()
                    case .failure(let error):
                        self.presentTransferError(error)
                    }
                }
            })
    }

    // ── Conflits de noms (feuille dédiée, façon FileOctopus) ─────────────────

    /// Décision de l'utilisateur face à un élément existant déjà dans la cible.
    enum ConflictDecision {
        case replace    // écrase l'existant
        case ignore     // abandonne le nouvel élément
        case keepBoth   // comportement historique : uniquification « … 2 »
        case cancel     // tout le transfert est annulé
    }

    /// Plan de transfert : chaque entrée = (source, destination imposée ou nil
    /// → le moteur uniquifie comme avant).
    typealias TransferPlan = [(source: URL, forcedDestination: URL?)]
    typealias TransferCandidate = (source: URL, existing: URL?)

    /// Pré-analyse un collage/drag : pour chaque source dont le nom existe déjà
    /// dans la cible (et qui ne vient pas de cette cible), une feuille demande
    /// « Remplacer / Ignorer / Garder les 2 », avec « Appliquer à tout ».
    /// La feuille ne s'ouvre QUE si un vrai conflit existe : sans homonyme,
    /// le comportement est inchangé. Appelant : transfert lancé ou non via
    /// completion (nil = annulé par l'utilisateur).
    private func planTransfer(items: [URL],
                              into target: URL,
                              mode: FileClipboardMode,
                              token: TransferToken,
                              completion: @escaping (TransferPlan?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let candidates: [TransferCandidate] = items.compactMap { item in
                let source = FileTransferEngine.prepareSource(item)
                let sameDirectory = source.deletingLastPathComponent().path == target.path
                // Un déplacement sur place ne change rien. Une copie crée un exemplaire.
                if sameDirectory, mode == .cut { return nil }
                let destination = target.appendingPathComponent(source.lastPathComponent)
                let existing = !sameDirectory && FileTransferEngine.entryExists(at: destination) ? destination : nil
                return (source, existing)
            }
            DispatchQueue.main.async {
                guard !token.isCancelled else { completion(nil); return }
                completion(Self.resolveTransferCandidates(candidates) { source, existing, count in
                    guard !token.isCancelled else { return (.cancel, false) }
                    return Self.askConflict(existing: existing, incoming: source, totalConflicts: count)
                })
            }
        }
    }

    static func resolveTransferCandidates(_ candidates: [TransferCandidate],
        choose: (URL, URL, Int) -> (decision: ConflictDecision, applyToAll: Bool)) -> TransferPlan? {
        let conflictCount = candidates.filter { $0.existing != nil }.count
        var rule: ConflictDecision?
        var plan: TransferPlan = []
        for (source, existing) in candidates {
            guard let existing else { plan.append((source, nil)); continue }
            let decision: ConflictDecision
            if let rule {
                decision = rule
            } else {
                let answer = choose(source, existing, conflictCount)
                decision = answer.decision
                if answer.applyToAll { rule = decision }
            }
            switch decision {
            case .replace: plan.append((source, existing))
            case .ignore: break
            case .keepBoth: plan.append((source, nil))
            case .cancel: return nil
            }
        }
        return plan
    }

    /// Feuille de conflit : EXISTANT vs NOUVEAU (taille, date), « plus récent »
    /// indiqué. ⏎ = « Garder les 2 » (le choix le plus sûr, comportement
    /// historique de l'app) ; ⎋ = annule tout le transfert.
    private static func askConflict(existing: URL, incoming: URL, totalConflicts: Int)
        -> (decision: ConflictDecision, applyToAll: Bool) {
        let fm = FileManager.default
        func info(_ url: URL) -> (size: String, modified: String, date: Date?) {
            let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
            let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let size  = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            let date  = attrs[.modificationDate] as? Date
            var modified = "?"
            if let date = date {
                let cal = Calendar.current
                if cal.isDateInToday(date)      { modified = "aujourd'hui" }
                else if cal.isDateInYesterday(date) { modified = "hier" }
                else {
                    let formatter = DateFormatter()
                    formatter.dateStyle = .medium
                    formatter.timeStyle = .none
                    modified = "le \(formatter.string(from: date))"
                }
            }
            return (size, modified, date)
        }
        let before = info(existing)
        let after  = info(incoming)
        var hint = ""
        if let dExisting = before.date, let dNew = after.date {
            if dNew > dExisting      { hint = " (le nouveau est plus récent)" }
            else if dNew < dExisting { hint = " (l'existant est plus récent)" }
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "« \(incoming.lastPathComponent) » existe déjà dans « \(existing.deletingLastPathComponent().lastPathComponent) »"
        alert.informativeText =
            "EXISTANT : \(before.size) — modifié \(before.modified)\n"
            + "NOUVEAU  : \(after.size) — modifié \(after.modified)\(hint)"
            + "\n\nUn remplacement ne peut pas être annulé."

        alert.addButton(withTitle: "Remplacer")
        alert.addButton(withTitle: "Ignorer")
        alert.addButton(withTitle: "Garder les 2")
        alert.addButton(withTitle: "Annuler")
        alert.buttons[2].keyEquivalent = "\r"        // ⏎ → Garder les 2
        alert.buttons[3].keyEquivalent = "\u{1b}"    // ⎋ → Annuler

        var applyToAll = false
        if totalConflicts > 1 {
            let checkbox = NSButton(checkboxWithTitle:
                "Appliquer à tous les conflits de ce transfert (\(totalConflicts))",
                target: nil, action: nil)
            alert.accessoryView = checkbox
        }
        let response = alert.runModal()
        applyToAll = (alert.accessoryView as? NSButton)?.state == .on
        switch response {
        case .alertFirstButtonReturn:  return (.replace,  applyToAll)
        case .alertSecondButtonReturn: return (.ignore,   applyToAll)
        case .alertThirdButtonReturn:  return (.keepBoth, applyToAll)
        default:                       return (.cancel,   false)
        }
    }

    /// L'ordre d'arrivée dans la file précède la recherche de conflits sur disque.
    private func enqueueTransfer(items: [URL], mode: FileClipboardMode, target: URL,
                                 clipboardSnapshot: FileClipboard.Snapshot? = nil) {
        guard let first = items.first else { return }
        let verb   = mode == .cut ? "Déplacer" : "Copier"
        let subject = items.count == 1 ? "« \(first.lastPathComponent) »" : "\(items.count) éléments"
        let title  = "\(verb) \(subject) → « \(target.lastPathComponent) »"

        let token    = TransferToken()
        TransferQueue.shared.enqueue(
            TransferQueue.Job(title: title,
                              detail: target.path,
                              canPause: true, canStop: true, token: token),
            body: {
                DispatchQueue.main.async {
                    self.planTransfer(items: items, into: target, mode: mode, token: token) { plan in
                        guard let plan, !plan.isEmpty, !token.isCancelled else {
                            TransferQueue.shared.finishedCurrent()
                            return
                        }
                        self.runTransfer(plan, mode: mode, target: target, title: title,
                                         token: token, clipboardSnapshot: clipboardSnapshot)
                    }
                }
            })
    }

    private func runTransfer(_ plan: TransferPlan, mode: FileClipboardMode, target: URL, title: String,
                             token: TransferToken, clipboardSnapshot: FileClipboard.Snapshot?) {
        let sources = plan.map(\.source)
        let recorder = DestinationRecorder()
        let replacements = ReplacementRecorder()
        transferProgress.start(title: title)
        SleepBlocker.shared.begin("Transfert de fichiers")
        DispatchQueue.global(qos: .userInitiated).async {
            FileTransferEngine.transfer(items: sources, mode: mode, into: target,
                uniqueDestination: { self.uniqueDestination(for: $0, in: target) },
                progress: self.transferProgress, token: token, completion: { result in
                    defer { TransferQueue.shared.finishedCurrent() }
                    SleepBlocker.shared.end()
                    let pairs = recorder.snapshot
                    let moved = mode == .cut ? pairs.map(\.source) : []
                    if !moved.isEmpty, let clipboardSnapshot { self.clipboard.consumeCut(clipboardSnapshot, moved: moved) }
                    let replaced = replacements.paths
                    let replacedURLs = pairs.filter { replaced.contains($0.destination.path) }.map(\.destination)
                    UndoStore.invalidateReplacements(replacedURLs)
                    let undoable = pairs.filter { !replaced.contains($0.destination.path) }
                    if !undoable.isEmpty {
                        self.undoStack.record(label: mode == .cut ? "Déplacement" : "Copie",
                            operation: UndoOperation(kind: mode == .cut ? .move : .copy,
                                items: undoable.map { PathPair(source: $0.source, destination: $0.destination) }))
                    }
                    var directories = pairs.map { $0.destination.deletingLastPathComponent() }
                        + moved.map { $0.deletingLastPathComponent() }
                    directories += replacedURLs
                    if case .failure = result {
                        directories += [target] + sources.map { $0.deletingLastPathComponent() }
                    }
                    FileSystemMutation(directories: directories, removed: moved + replacedURLs).publish()
                    if case .failure(let error) = result, (error as? FileTransferError) != .cancelled {
                        self.presentTransferError(error)
                    }
                }, destinationOverrides: plan.map(\.forcedDestination),
                replacementRecorded: { replacements.record($0) },
                destinationRecorded: { recorder.record(source: $0, destination: $1) })
        }
    }

    private final class ReplacementRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storedPaths: Set<String> = []

        func record(_ url: URL) {
            lock.lock()
            storedPaths.insert(url.path)
            lock.unlock()
        }

        var paths: Set<String> {
            lock.lock()
            defer { lock.unlock() }
            return storedPaths
        }
    }

    /// Affiche l'erreur de transfert (un bip seul ne dit pas ce qui a échoué).
    private func presentTransferError(_ error: Error) {
        refreshToken = UUID()   // montre l'état réel après un échec partiel
        let alert = NSAlert()
        alert.messageText     = "Le transfert a échoué"
        alert.informativeText = error.localizedDescription
        alert.alertStyle      = .warning
        alert.runModal()
    }

    /// Retire toutes les colonnes preview/directory dont le fichier n'existe plus.
    private func removeDeletedPreviews(deletedURLs: [URL]) {
        applyFileSystemMutation(FileSystemMutation(directories: [], removed: deletedURLs))
    }

    private func applyFileSystemMutation(_ mutation: FileSystemMutation) {
        let refreshesColumn = columns.contains { column in
            if case .directory(let directory) = column { return mutation.refreshes(directory) }
            return false
        }
        if let intent = pendingOpen, mutation.removes(intent.source) || mutation.removes(intent.target) {
            pendingOpen = nil
        }
        var navigationChanged = false
        if let firstAffected = columns.firstIndex(where: { mutation.removes($0.url) }) {
            columns.removeSubrange(firstAffected...)
            columnWidths.keys.filter { $0 >= firstAffected }.forEach { columnWidths.removeValue(forKey: $0) }
            selectedByColumn.keys.filter { $0 >= firstAffected }.forEach { selectedByColumn.removeValue(forKey: $0) }
            forwardStack.removeAll()
            pendingOpen = nil
            if let focusedColumnIndex, focusedColumnIndex >= firstAffected { self.focusedColumnIndex = nil }
            if firstAffected == 0, pane.id == nil {
                rootURL = mutation.survivingParent(of: rootURL)
                resetColumns()
            }
            navigationChanged = true
        } else if let broken = forwardStack.lastIndex(where: { mutation.removes($0.url) }) {
            forwardStack.removeSubrange(...broken)
            navigationChanged = true
        }
        let removedSelections = selectedByColumn.filter { mutation.removes($0.value) }.keys
        for index in removedSelections { selectedByColumn.removeValue(forKey: index) }
        if !removedSelections.isEmpty {
            recomputeSelectionSize()
            saveNavigationState()
        }
        if navigationChanged { postNavigateState() }
        if refreshesColumn || navigationChanged || !removedSelections.isEmpty {
            refreshToken = UUID()
            // Les listings SMB peuvent renvoyer brièvement l'état d'avant le
            // déplacement (cache client) : deuxième passage après un court délai.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.refreshToken = UUID()
            }
        }
    }

    private func publishDeletion(_ deleted: [URL]) {
        FileSystemMutation(directories: deleted.map { $0.deletingLastPathComponent() }, removed: deleted).publish()
    }

    /// Supprime chaque URL avec FileManager (best-effort, sur le thread courant
    /// — appeler hors main). Retourne les URLs supprimées et les erreurs ;
    /// l'affichage des erreurs reste à la charge de l'appelant (sur main).
    private func bestEffortRemove(_ urls: [URL]) -> (deleted: [URL], errors: [String]) {
        var errors: [String] = []
        var deleted: [URL]   = []
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
                deleted.append(url)
            } catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        return (deleted, errors)
    }

    /// Affiche une seule alerte groupée si des suppressions ont échoué.
    private func presentRemovalErrors(_ errors: [String]) {
        guard !errors.isEmpty else { return }
        let errAlert = NSAlert()
        errAlert.messageText     = "Certains éléments n'ont pas pu être supprimés"
        errAlert.informativeText = errors.joined(separator: "\n")
        errAlert.alertStyle      = .warning
        errAlert.runModal()
    }

    private func deleteToTrash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let srcs = urls.map(FileTransferEngine.prepareSource)

        // ── Tentative corbeille (volumes locaux) — trashItem peut être lent
        // (disque en veille, volume réseau non corbeillable) → hors main. ──
        DispatchQueue.global(qos: .userInitiated).async {
            var needsConfirm: [URL] = []
            var removed: [URL] = []
            // Paires (chemin dans la Corbeille, emplacement d'origine) → ⌘Z.
            var trashed: [(trash: URL, origin: URL)] = []
            for src in srcs {
                var resultingURL: NSURL?
                do {
                    try FileManager.default.trashItem(at: src, resultingItemURL: &resultingURL)
                    removed.append(src)
                    if let n = resultingURL, n.isFileURL, let path = n.path {
                        trashed.append((trash: URL(fileURLWithPath: path), origin: src))
                    }
                } catch {
                    needsConfirm.append(src)
                }
            }
            DispatchQueue.main.async {
                if !trashed.isEmpty {
                    self.undoStack.record(label: "Déplacement vers la Corbeille",
                        operation: UndoOperation(kind: .trash,
                            items: trashed.map { PathPair(source: $0.origin, destination: $0.trash) }))
                }
                self.publishDeletion(removed)
                if !needsConfirm.isEmpty { self.confirmPermanentDeletion(of: needsConfirm) }
            }
        }
    }

    /// Confirmation groupée puis suppression définitive (items non
    /// corbeillables : SMB/NAS). Suppression en fond, mise à jour UI sur main.
    private func confirmPermanentDeletion(of urls: [URL]) {
        let count  = urls.count
        let title  = count == 1
            ? "Supprimer définitivement \"\(urls[0].lastPathComponent)\" ?"
            : "Supprimer définitivement ces \(count) éléments ?"
        let detail = count == 1
            ? (urls[0].isDirectory
                ? "Ce dossier et tout son contenu seront supprimés définitivement."
                : "Ce fichier sera supprimé définitivement. Cette action est irréversible.")
            : "Ces \(count) éléments seront supprimés définitivement. Cette action est irréversible."

        let alert = NSAlert()
        alert.messageText     = title
        alert.informativeText = detail
        alert.alertStyle      = .critical
        alert.addButton(withTitle: "Supprimer")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.bestEffortRemove(urls)
            DispatchQueue.main.async {
                self.publishDeletion(outcome.deleted)
                self.presentRemovalErrors(outcome.errors)
            }
        }
    }

    /// Vide la Corbeille locale (~/.Trash) après confirmation.
    private func emptyTrash() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        // Pas de .skipsHiddenFiles : vider la corbeille doit tout supprimer,
        // y compris les fichiers cachés qui auraient pu y être déposés.
        let items = (try? FileManager.default.contentsOfDirectory(
            at: trashURL, includingPropertiesForKeys: nil, options: [])) ?? []
        guard !items.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText     = "Vider la corbeille ?"
        alert.informativeText = "\(items.count) élément\(items.count > 1 ? "s" : "") seront supprimés définitivement. Cette action est irréversible."
        alert.alertStyle      = .critical
        alert.addButton(withTitle: "Vider la corbeille")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.bestEffortRemove(items)
            DispatchQueue.main.async {
                self.publishDeletion(outcome.deleted)
                self.presentRemovalErrors(outcome.errors)
            }
        }
    }

    /// Supprime définitivement sans passer par la Corbeille (⌘⌥⌫ ou menu
    /// contextuel). Confirmation systématique, contrairement à
    /// deleteToTrash qui ne la demande que pour les items non-corbeillables
    /// (SMB/NAS). Réutilise `bestEffortRemove` pour la suppression + l'agrégation
    /// d'erreurs, avec I/O en fond et UI sur main.
    private func deleteImmediately(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let srcs = urls.map(FileTransferEngine.prepareSource)

        let count  = srcs.count
        let title  = count == 1
            ? "Supprimer définitivement \"\(srcs[0].lastPathComponent)\" ?"
            : "Supprimer définitivement ces \(count) éléments ?"
        let detail = "La Corbeille sera court-circuitée. Cette action est irréversible."

        let alert = NSAlert()
        alert.messageText     = title
        alert.informativeText = detail
        alert.alertStyle      = .critical
        alert.addButton(withTitle: "Supprimer")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.bestEffortRemove(srcs)
            DispatchQueue.main.async {
                self.publishDeletion(outcome.deleted)
                self.presentRemovalErrors(outcome.errors)
            }
        }
    }

    private func moveByDrag(srcItems: [URL],
                            mode: FileClipboardMode,
                            targetDir: URL) {
        let target  = targetDir.normalized
        // Ignore les no-ops : item déposé sur lui-même ou déjà directement dans la
        // cible — un drag maladroit créerait sinon un doublon « copy » puis
        // supprimerait l'original.
        let sources = srcItems.map(FileTransferEngine.prepareSource)
            .filter { $0.path != target.path && $0.deletingLastPathComponent().path != target.path }
        guard !sources.isEmpty else { return }

        enqueueTransfer(items: sources, mode: mode, target: target)
    }

    private func uniqueDestination(for src: URL, in targetDir: URL) -> URL {
        let base = src.deletingPathExtension().lastPathComponent
        let ext  = src.pathExtension

        var i = 0
        while FileTransferEngine.entryExists(at: targetDir.appendingPathComponent(FileNaming.candidate(base: base, ext: ext, index: i))) { i += 1 }
        return targetDir.appendingPathComponent(FileNaming.candidate(base: base, ext: ext, index: i))
    }

    private func renameItem(_ url: URL, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { NSSound.beep(); return }
        let src = url.normalized
        let dst = src.deletingLastPathComponent().appendingPathComponent(trimmed)
        guard src != dst, !FileManager.default.fileExists(atPath: dst.path) else {
            NSSound.beep(); return
        }
        // moveItem peut être lent sur un montage SMB → hors thread principal.
        DispatchQueue.global(qos: .utility).async {
            do {
                try FileManager.default.moveItem(at: src, to: dst)
                // ⌘Z / ⌘⇧Z : le renommage inverse/rejoue (nom d'origine ↔ nouveau nom).
                DispatchQueue.main.async {
                    self.undoStack.record(
                        label: "Renommage",
                        operation: UndoOperation(
                            kind: .rename,
                            items: [PathPair(source: src, destination: dst)]))
                }
            } catch {
                DispatchQueue.main.async { self.presentRenameFailure() }
            }
            DispatchQueue.main.async {
                self.removeDeletedPreviews(deletedURLs: [src])
                self.refreshToken = UUID()
            }
        }
    }

    private func presentRenameFailure() {
        NSSound.beep()
        let alert = NSAlert()
        alert.messageText     = "Le renommage a échoué"
        alert.alertStyle      = .warning
        alert.runModal()
    }

    // ── Collage d'une image du presse-papiers ─────────────────────────────────

    /// ⌘V lorsqu'il n'y a aucun fichier dans le presse-papiers : si une image
    /// y est présente (capture d'écran, copie d'aperçu…), elle est sauvegardée
    /// en fichier PNG « Collé 2026-10-31 14-22.png » dans la colonne, à la
    /// façon du Finder. Encodage sur le thread principal (NSImage est AppKit,
    /// l'écriture sur disque reste en arrière-plan).
    private func pasteImageIfNeeded(into targetDir: URL) {
        guard let image = clipboard.image(),
              let tiff = image.tiffRepresentation,
              let rep  = NSBitmapImageRep(data: tiff),
              let png  = rep.representation(using: .png, properties: [:]) else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let baseName = "Collé \(formatter.string(from: Date()))"
        let firstURL = targetDir.appendingPathComponent("\(baseName).png")

        DispatchQueue.global(qos: .userInitiated).async {
            // Uniquification (collages en rafale dans la même seconde).
            var destination = firstURL
            var counter = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                destination = targetDir.appendingPathComponent("\(baseName) \(counter).png")
                counter += 1
            }
            do {
                try png.write(to: destination, options: .atomic)
                DispatchQueue.main.async { FileSystemMutation(directories: [targetDir]).publish() }
            } catch {
                NSLog("[Collage image] écriture impossible : %@", String(describing: error))
            }
        }
    }

    // ── Dupliquer (⌘D) / Nouveau dossier avec la sélection (⌃⌘N) ─────────────

    /// ⌘D : duplique la sélection dans son dossier parent, à la façon du
    /// Finder (« Nom copie », uniquifié « Nom copie 2 »…). Best-effort :
    /// un échec n'annule pas les autres copies. Annulable avec ⌘Z
    /// (les exemplaires créés sont supprimés).
    private func duplicateSelection(_ urls: [URL]) {
        let sources = urls.map(\.normalized)
        guard let first = sources.first else { return }
        let parent = first.deletingLastPathComponent()

        SleepBlocker.shared.begin("Duplication")
        DispatchQueue.global(qos: .userInitiated).async {
            var pairs: [PathPair]  = []
            var errors: [String]   = []
            for src in sources {
                let ext  = src.pathExtension
                let base = src.deletingPathExtension().lastPathComponent + " copie"
                // « Nom copie », puis « Nom copie 2 », « Nom copie 3 »…
                var name = ext.isEmpty ? base : "\(base).\(ext)"
                if FileManager.default.fileExists(atPath: parent.appendingPathComponent(name).path) {
                    var counter = 2
                    while FileManager.default.fileExists(
                        atPath: parent.appendingPathComponent(
                            ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)")
                            .path) { counter += 1 }
                    name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
                }
                let destination = parent.appendingPathComponent(name)
                do {
                    try FileManager.default.copyItem(at: src, to: destination)
                    pairs.append(PathPair(source: src, destination: destination))
                } catch {
                    errors.append("\(src.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                SleepBlocker.shared.end()
                if !pairs.isEmpty {
                    self.undoStack.record(
                        label: "Duplication",
                        operation: UndoOperation(kind: .copy, items: pairs))
                }
                if !errors.isEmpty { self.presentRemovalErrors(errors) }
                self.refreshToken = UUID()
            }
        }
    }

    /// ⌃⌘N : crée un dossier « Nouveau dossier » (uniquifié) dans le dossier
    /// courant et y déPLACE la sélection, à la façon du Finder. Annulable avec
    /// ⌘Z (les items remontent à leur emplacement d'origine).
    /// Range les épisodes en vrac d'une série dans des dossiers « Saison XX »,
    /// après confirmation. Déplacements seulement (rien n'est effacé), annulables par ⌘Z.
    private func sortBySeason(_ folder: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let plan = SeasonFolders.plan(for: folder)
            DispatchQueue.main.async {
                guard let plan, !plan.moves.isEmpty else { NSSound.beep(); return }
                let names = plan.seasons.map(SeasonFolders.folderName(season:))
                let alert = NSAlert()
                alert.messageText = "Ranger \(plan.moves.count) fichiers par saison ?"
                alert.informativeText = "Range les épisodes et leurs sous-titres dans « "
                    + names.joined(separator: " », « ")
                    + " » (les dossiers manquants sont créés dans « \(folder.lastPathComponent) »). ⌘Z annule."
                alert.addButton(withTitle: "Ranger")
                alert.addButton(withTitle: "Annuler")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                performSeasonSort(plan)
            }
        }
    }

    private func performSeasonSort(_ plan: SeasonFolders.Plan) {
        SleepBlocker.shared.begin("Rangement par saison")
        DispatchQueue.global(qos: .userInitiated).async {
            var pairs: [PathPair] = []
            var errors: [String] = []
            for folder in plan.newFolders where !FileManager.default.fileExists(atPath: folder.path) {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                } catch {
                    errors.append("\(folder.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            for move in plan.moves {
                // Jamais d'écrasement : un fichier déjà présent dans la saison reste en vrac.
                guard !FileManager.default.fileExists(atPath: move.destination.path) else {
                    errors.append("\(move.source.lastPathComponent) : déjà présent dans \(move.destination.deletingLastPathComponent().lastPathComponent)")
                    continue
                }
                do {
                    try FileManager.default.moveItem(at: move.source, to: move.destination)
                    pairs.append(PathPair(source: move.source, destination: move.destination))
                } catch {
                    errors.append("\(move.source.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                SleepBlocker.shared.end()
                if !pairs.isEmpty {
                    self.undoStack.record(label: "Rangement par saison",
                                          operation: UndoOperation(kind: .move, items: pairs))
                }
                if !errors.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Certains fichiers n'ont pas été rangés"
                    alert.informativeText = errors.joined(separator: "\n")
                    alert.alertStyle = .warning
                    alert.runModal()
                }
                self.removeDeletedPreviews(deletedURLs: pairs.map(\.source))
                self.refreshToken = UUID()
            }
        }
    }

    private func newFolderWithSelection(_ urls: [URL]) {
        let sources = urls.map(\.normalized)
        guard let first = sources.first else { return }
        let parent = first.deletingLastPathComponent()

        // Nom unique dans le dossier parent.
        var folderURL = parent.appendingPathComponent("Nouveau dossier", isDirectory: true)
        var counter = 2
        while FileManager.default.fileExists(atPath: folderURL.path) {
            folderURL = parent.appendingPathComponent(
                "Nouveau dossier \(counter)", isDirectory: true)
            counter += 1
        }

        SleepBlocker.shared.begin("Création du dossier")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(
                    at: folderURL, withIntermediateDirectories: false)
            } catch {
                DispatchQueue.main.async {
                    SleepBlocker.shared.end()
                    NSAlert(error: error).runModal()
                }
                return
            }
            var pairs: [PathPair] = []
            var errors: [String]  = []
            for src in sources {
                let destination = folderURL.appendingPathComponent(src.lastPathComponent)
                do {
                    try FileManager.default.moveItem(at: src, to: destination)
                    pairs.append(PathPair(source: src, destination: destination))
                } catch {
                    errors.append("\(src.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                SleepBlocker.shared.end()
                if !pairs.isEmpty {
                    self.undoStack.record(
                        label: "Déplacement vers le nouveau dossier",
                        operation: UndoOperation(kind: .move, items: pairs))
                }
                if !errors.isEmpty { self.presentRemovalErrors(errors) }
                // Les aperçus pointant vers les anciens emplacements sont périmés.
                self.removeDeletedPreviews(deletedURLs: sources)
                self.refreshToken = UUID()
            }
        }
    }

    private func canPreviewInColumn(_ url: URL) -> Bool {
        // QLPreviewView gère nativement images, PDF, texte, vidéo, audio,
        // Office, archives, code source… on l'utilise pour tout sauf les packages/apps.
        guard !url.isPackage else { return false }
        guard !url.isDirectory else {
            return MediaPosterFinder.posterURL(for: url) != nil || MediaTitleParser.isLikelyMediaDirectory(url) || MediaPosterFinder.containsMediaCandidate(in: url)
        }
        return true
    }


}

// MARK: - Suivi du transfert dans la fenêtre

struct TransferProgressOverlay: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var transferProgress: FileTransferProgress
    @ObservedObject private var transferQueue = TransferQueue.shared

    var body: some View {
        if transferProgress.isRunning || !transferQueue.waiting.isEmpty {
            ZStack {
                Color.black.opacity(0.15).ignoresSafeArea().allowsHitTesting(false)
                progressOverlay
            }
        }
    }

    private var progressOverlay: some View {
        VStack(spacing: 8) {
            // ── Élément en cours ──
            if let current = transferQueue.current {
                HStack(spacing: 8) {
                    Image(systemName: current.canPause
                          ? "arrow.triangle.swap" : "square.and.arrow.down.on.square")
                        .foregroundStyle(theme.mainText.opacity(0.7))
                    Text("En cours : \(current.title)")
                        .foregroundStyle(theme.mainText)
                        .lineLimit(1)
                        .help(current.title)
                    Spacer()
                }
                .font(.app(size: 12))
                if transferProgress.fraction > 0 {
                    ProgressView(value: transferProgress.fraction)
                } else {
                    // Progression indéterminée (extraction gz/bz2, compression…).
                    ProgressView()
                }
                HStack(spacing: 8) {
                    Text("\(Int(transferProgress.fraction * 100)) %")
                    Text(formattedSpeed(transferProgress.bytesPerSecond))
                    Text("Temps restant : \(transferProgress.remainingSeconds().map(formattedETA) ?? "—")")
                        .foregroundStyle(.white)
                        .fontWeight(.medium)
                }
                .foregroundStyle(theme.mainText.opacity(0.85))
                .font(.app(size: 12))

                // ── Pause / Stop (transferts uniquement ; extract/COMP indispo.) ──
                HStack(spacing: 10) {
                    if current.canPause {
                        Button(transferQueue.currentPaused ? "Reprendre" : "Pause") {
                            if transferQueue.currentPaused {
                                transferQueue.resumeCurrent()
                            } else {
                                transferQueue.pauseCurrent()
                            }
                        }
                    }
                    if current.canStop {
                        Button("Stop") { transferQueue.stopCurrent() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(.top, 2)
            }

            // ── File d'attente ──
            if !transferQueue.waiting.isEmpty {
                Divider()
                VStack(spacing: 4) {
                    ForEach(transferQueue.waiting) { job in
                        HStack(spacing: 6) {
                            Image(systemName: "hourglass")
                                .font(.app(size: 10))
                                .foregroundStyle(theme.mainText.opacity(0.5))
                            Text(job.title)
                                .font(.app(size: 12))
                                .foregroundStyle(theme.mainText.opacity(0.85))
                                .lineLimit(1)
                            Text("en attente")
                                .font(.app(size: 10))
                                .foregroundStyle(theme.mainText.opacity(0.5))
                            Spacer()
                            // Un job non démarré peut toujours être retiré.
                            Button {
                                transferQueue.removeWaiting(job.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.app(size: 9))
                                    .foregroundStyle(theme.mainText.opacity(0.45))
                            }
                            .buttonStyle(.plain)
                            .help("Retirer de la file d'attente")
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 340)
        .background(.ultraThinMaterial)
        .cornerRadius(12)
        .padding(8)
    }

    private func formattedSpeed(_ bps: Double) -> String {
        guard bps > 0 else { return "Vitesse : —" }
        let units: [(Double, String)] = [(1e9, "Go/s"), (1e6, "Mo/s"), (1e3, "Ko/s")]
        for (factor, label) in units where bps >= factor {
            return String(format: "Vitesse : %.2f \(label)", bps / factor)
        }
        return String(format: "Vitesse : %.0f o/s", bps)
    }

    /// Temps restant : « 45 s » sous la minute, « 3 min », puis « 1 h 05 ».
    private func formattedETA(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total < 60   { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", minutes))"
    }
}

private extension View {
    func erased() -> AnyView { AnyView(self) }
}

// MARK: - Poignée de redimensionnement de colonne

/// Bord droit invisible (12 px) que l'on peut tirer pour élargir/rétrécir une
/// colonne. La largeur vit dans le parent pendant le glissement ; seule la
/// fin du glissement déclenche la persistance.
private struct ColumnResizeHandle: View {
    let currentWidth: CGFloat
    let onChange: (CGFloat) -> Void    // appelé à chaque pixel de glissement
    let onEnd: () -> Void              // appelé au relâchement

    @State private var dragStarted: (x: CGFloat, width: CGFloat)? = nil

    /// Largeur minimale : sous ce seuil les tris/dates deviennent illisibles.
    private let minWidth: CGFloat = 140

    var body: some View {
        Color.clear
            .frame(width: 12)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragStarted == nil {
                            dragStarted = (value.startLocation.x, currentWidth)
                        }
                        guard let start = dragStarted else { return }
                        let delta = value.location.x - start.x
                        onChange(max(minWidth, start.width + delta))
                    }
                    .onEnded { _ in
                        dragStarted = nil
                        onEnd()
                    }
            )
            // Curseur ↔ pendant le survol (pop si déséquilibré : on ne pousse
            // que quand la souris entre, et le pop correspondant à la sortie).
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
    }
}

// MARK: - Preview colonne

enum MediaPosterFinder {
    /// Cache session-scopé de la détection « dossier média ». NSCache : éviction
    /// automatique sous pression mémoire.
    private static let mediaDirectoryCache = NSCache<NSString, NSNumber>()

    nonisolated static func posterURL(for url: URL, fileManager: FileManager = .default,
                                     isDirectory knownDirectory: Bool? = nil) -> URL? {
        let isDirectory: Bool
        if let knownDirectory {
            isDirectory = knownDirectory
        } else {
            var directoryFlag: ObjCBool = false
            fileManager.fileExists(atPath: url.path, isDirectory: &directoryFlag)
            isDirectory = directoryFlag.boolValue
        }
        let dir = isDirectory ? url : url.deletingLastPathComponent()
        let baseName = isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let baseCandidates = [
            baseName,
            "\(baseName)-poster",
            "\(baseName).poster",
            "\(baseName)-cover",
            "\(baseName).cover"
        ]
        let genericCandidates = [
            "poster", "cover", "folder", "fanart", "affiche",
            "movie", "series", "serie", "saison", "season"
        ]
        let imageExtensions = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "heic"]

        // Un seul listing, y compris quand aucune affiche n'existe. Les noms
        // restent prioritaires dans le même ordre que les anciennes sondes.
        guard let entries = try? fileManager.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isHiddenKey], options: []
        ) else { return nil }
        let byName = Dictionary(entries.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        let caseSensitive = (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? true
        let foldedNames = caseSensitive ? [:] : Dictionary(entries.map { ($0.lastPathComponent.lowercased(), $0) },
                                                          uniquingKeysWith: { first, _ in first })
        for name in baseCandidates + genericCandidates {
            for ext in imageExtensions {
                let candidate = "\(name).\(ext)"
                if let match = byName[candidate] ?? foldedNames[candidate.lowercased()] { return match }
            }
        }

        let imageFiles = entries.filter {
            imageExtensions.contains($0.pathExtension.lowercased())
                && (try? $0.resourceValues(forKeys: [.isHiddenKey]).isHidden) != true
        }
        let normalizedBase = normalizedMediaName(baseName)

        if let match = imageFiles.first(where: {
            normalizedMediaName($0.deletingPathExtension().lastPathComponent) == normalizedBase
        }) {
            return match
        }

        return imageFiles.first { url in
            let name = normalizedMediaName(url.deletingPathExtension().lastPathComponent)
            return ["poster", "cover", "folder", "affiche"].contains(name)
        }
    }

    nonisolated static func posterImage(for url: URL, isDirectory: Bool? = nil) -> NSImage? {
        guard let posterURL = posterURL(for: url, isDirectory: isDirectory),
              let bytes = try? Data(contentsOf: posterURL), let image = NSImage(data: bytes),
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        // Lire et décoder ici : NSImage(contentsOf:) pouvait reporter la lecture
        // SMB jusqu'au dessin de l'image sur le fil de l'interface.
        return NSImage(cgImage: bitmap, size: image.size)
    }

    static func containsMediaCandidate(in url: URL) -> Bool {
        guard url.isDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else { return false }

        return files.contains { file in
            if file.isVideoFile { return true }
            guard file.isDirectory else { return false }
            return file.lastPathComponent.range(of: #"s\d{1,2}|season|saison"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// Détermine si un dossier est un « dossier média » (affiche, vidéo ou
    /// sous-dossier de saison) en UNE seule lecture de son contenu, avec mise en
    /// cache. Avant, `posterURL` (≈105 `fileExists` + un listing complet) puis
    /// `containsMediaCandidate` (un second listing) étaient rejoués à chaque clic
    /// sur un dossier : sur un montage NAS, chaque `fileExists` est un aller-retour
    /// réseau, ce qui rendait la navigation très lente.
    static func isMediaDirectory(in url: URL) -> Bool {
        // Nom manifestement média (contient « films », une année, « S01 »…) :
        // pas besoin de lister le contenu.
        if MediaTitleParser.isLikelyMediaDirectory(url) { return true }
        guard url.isDirectory else { return false }
        let key = url.normalized.path
        if let cached = mediaDirectoryCache.object(forKey: key as NSString) {
            return cached.boolValue
        }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return false }

        let imageExtensions = Set(["jpg", "jpeg", "png", "webp", "tif", "tiff", "heic"])
        let generic = Set(["poster", "cover", "folder", "fanart", "affiche",
                           "movie", "series", "serie", "saison", "season"])
        let normalizedBase = normalizedMediaName(url.lastPathComponent)

        var found = false
        for file in files {
            if file.isVideoFile { found = true; break }
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if file.lastPathComponent.range(of: #"s\d{1,2}|season|saison"#,
                                                options: [.regularExpression, .caseInsensitive]) != nil {
                    found = true; break
                }
                continue
            }
            guard imageExtensions.contains(file.pathExtension.lowercased()) else { continue }
            let name = normalizedMediaName(file.deletingPathExtension().lastPathComponent)
            if name == normalizedBase || name == normalizedBase + "poster"
                || name == normalizedBase + "cover" || generic.contains(name) {
                found = true; break
            }
        }
        mediaDirectoryCache.setObject(NSNumber(value: found), forKey: key as NSString)
        return found
    }

    nonisolated private static func normalizedMediaName(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "", options: .regularExpression)
            .lowercased()
    }
}

/// Cache mémoire des métadonnées vidéo (miniature, durée, résolution) par chemin.
/// Évite de régénérer la miniature à chaque réouverture de l'aperçu. Accès sur
/// le thread principal. NSCache : éviction automatique sous pression mémoire
/// (les affiches 960×540 étaient sinon conservées indéfiniment).
private final class VideoMetaCache {
    static let shared = VideoMetaCache()
    private init() {}
    private let thumbnails:  NSCache<NSString, NSImage>   = NSCache()
    private let durations:   NSCache<NSString, NSString>  = NSCache()
    private let resolutions: NSCache<NSString, NSString>  = NSCache()
    func thumbnail(_ path: String) -> NSImage? { thumbnails.object(forKey: path as NSString) }
    func duration(_ path: String) -> String? { durations.object(forKey: path as NSString) as String? }
    func resolution(_ path: String) -> String? { resolutions.object(forKey: path as NSString) as String? }
    func setThumbnail(_ image: NSImage, _ path: String) { thumbnails.setObject(image, forKey: path as NSString) }
    func setDuration(_ value: String, _ path: String) { durations.setObject(value as NSString, forKey: path as NSString) }
    func setResolution(_ value: String, _ path: String) { resolutions.setObject(value as NSString, forKey: path as NSString) }
}

/// Valeurs locales regroupées pour éviter les accès disque depuis le rendu SwiftUI.
nonisolated struct FilePreviewLocalData: @unchecked Sendable {
    let url: URL
    var icon: NSImage? = nil
    var poster: NSImage? = nil
    var isDirectory = false
    var fileSize = ""
    var dateModified = "—"
    var dateCreated = "—"
    var dateAccessed = "—"

    static func read(_ url: URL) -> FilePreviewLocalData {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey,
            .contentModificationDateKey, .creationDateKey, .contentAccessDateKey]
        let values = try? url.resourceValues(forKeys: keys)
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: "fr_FR")
        func date(_ value: Date?) -> String { value.map(formatter.string(from:)) ?? "—" }
        var result = FilePreviewLocalData(url: url)
        result.icon = NSWorkspace.shared.icon(forFile: url.path)
        result.isDirectory = values?.isDirectory ?? false
        result.fileSize = ByteCountFormatter.string(fromByteCount: Int64(values?.fileSize ?? 0), countStyle: .file)
        result.dateModified = date(values?.contentModificationDate)
        result.dateCreated = date(values?.creationDate)
        result.dateAccessed = date(values?.contentAccessDate)
        if url.isVideoFile {
            result.poster = MediaPosterFinder.posterImage(for: url, isDirectory: result.isDirectory)
        }
        return result
    }
}

@MainActor
final class FilePreviewLocalLoader: ObservableObject {
    @Published private(set) var data: FilePreviewLocalData?
    private var generation = UUID()
    private let read: @Sendable (URL) -> FilePreviewLocalData

    init(read: @escaping @Sendable (URL) -> FilePreviewLocalData = FilePreviewLocalData.read) {
        self.read = read
    }

    func load(_ url: URL) async -> UUID? {
        guard !Task.isCancelled else { return nil }
        let request = UUID()
        generation = request
        data = nil
        let reader = read
        let result: FilePreviewLocalData = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: reader(url))
            }
        }
        guard !Task.isCancelled, isCurrent(request) else { return nil }
        data = result
        return request
    }

    func isCurrent(_ request: UUID) -> Bool { generation == request }

    func invalidate() {
        generation = UUID()
        data = nil
    }
}

private struct FilePreviewColumnView: View {
    @EnvironmentObject var theme: ThemeStore
    let fileURL: URL
    @StateObject private var localLoader = FilePreviewLocalLoader()

    @State private var videoPoster: NSImage? = nil
    @State private var mediaInfo: TMDBMediaInfo? = nil
    @State private var videoThumbnail: NSImage? = nil
    @State private var videoDuration: String    = ""
    @State private var videoResolution: String  = ""
    @State private var thumbnailRequest: QLThumbnailGenerator.Request?

    private var isVideo: Bool {
        fileURL.isVideoFile
    }

    // ── Body ─────────────────────────────────────────────────────────────────

    var body: some View {
        VStack(spacing: 0) {

            // ── Header ────────────────────────────────────────────────────────
            HStack(spacing: 8) {
                Image(nsImage: localLoader.data?.icon ?? NSImage())
                    .resizable().frame(width: 20, height: 20)
                Text(fileURL.lastPathComponent)
                    .foregroundStyle(theme.mainText)
                    .font(.app(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Button {
                    NSWorkspace.shared.open(fileURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(theme.mainText.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Ouvrir dans l'application par défaut")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            if isVideo {
                videoPreview
            } else {
                QuickLookPreview(url: fileURL).background(.clear)
            }
        }
        // Seuls les fichiers atteignent cette vue ; les dossiers médias ont
        // leur fiche sous la liste. Aucun test disque dans le body.
        .task(id: fileURL) { await loadVideoMetadata() }
        .onDisappear {
            localLoader.invalidate()
            cancelThumbnail()
        }
    }

    // ── Vue vidéo ─────────────────────────────────────────────────────────────

    private var videoPreview: some View {
        ScrollView {
            VStack(spacing: 0) {

                // Affiche / miniature
                VStack(spacing: 14) {
                    if let poster = videoPoster {
                        Image(nsImage: poster)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260, maxHeight: 380)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    } else if let thumbnail = videoThumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 390)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "film.fill")
                                .font(.app(size: 36))
                                .foregroundStyle(theme.mainText.opacity(0.28))
                            Text("Chargement…")
                                .font(.app(size: 10))
                                .foregroundStyle(theme.mainText.opacity(0.38))
                        }
                        .frame(maxWidth: .infinity, minHeight: 260)
                    }

                    Text(MediaTitleParser.clean(fileURL.deletingPathExtension().lastPathComponent))
                        .font(.app(size: theme.titleDesign == .serif ? 24 : 20,
                                      weight: theme.titleDesign == .serif ? .regular : .semibold, design: theme.titleDesign))
                        .foregroundStyle(theme.mainText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 24)

                    if !videoDuration.isEmpty {
                        Text(videoDuration)
                            .font(.app(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.mainText.opacity(0.76))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(theme.mainText.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
                .padding(.bottom, 22)
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0.08), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(maxWidth: .infinity)

                mediaInfoSection

                // Métadonnées
                VStack(spacing: 0) {
                    if !videoResolution.isEmpty {
                        metaRow(icon: "aspectratio.fill",     label: "Résolution", value: videoResolution)
                        Divider().padding(.leading, 36)
                    }
                    if localLoader.data?.isDirectory != true {
                        metaRow(icon: "scalemass.fill",       label: "Taille",     value: localLoader.data?.fileSize ?? "—")
                        Divider().padding(.leading, 36)
                    }
                    metaRow(icon: "pencil.and.clock",         label: "Modifié",    value: localLoader.data?.dateModified ?? "—")
                    Divider().padding(.leading, 36)
                    metaRow(icon: "calendar.badge.plus",      label: "Créé",       value: localLoader.data?.dateCreated ?? "—")
                    Divider().padding(.leading, 36)
                    metaRow(icon: "eye.fill",                 label: "Ouvert",     value: localLoader.data?.dateAccessed ?? "—")
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func metaRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.app(size: 12))
                .foregroundStyle(theme.mainText.opacity(0.45))
                .frame(width: 16)
                .padding(.leading, 12)
            Text(label)
                .font(.app(size: 12))
                .foregroundStyle(theme.mainText.opacity(0.55))
                .frame(width: 80, alignment: .leading)
            Text(value)
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(theme.mainText)
                .lineLimit(1)
            Spacer()
        }
        .padding(.vertical, 7)
    }

    // ── Fiche média TMDB ──────────────────────────────────────────────────────

    @ViewBuilder
    private var mediaInfoSection: some View {
        if let info = mediaInfo {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    if let rating = info.rating, rating > 0 {
                        Label(String(format: "%.1f", rating), systemImage: "star.fill")
                            .font(.app(size: 12, weight: .semibold))
                            .foregroundStyle(theme.mainText)
                    }
                    if let year = info.year {
                        Text(year)
                            .font(.app(size: 12))
                            .foregroundStyle(theme.mainText.opacity(0.7))
                    }
                    Spacer(minLength: 0)
                }
                if !info.genres.isEmpty {
                    Text(info.genres.prefix(4).joined(separator: " · "))
                        .font(.app(size: 11))
                        .foregroundStyle(theme.mainText.opacity(0.6))
                }
                if !info.overview.isEmpty {
                    Text(info.overview)
                        .font(.app(size: 12))
                        .foregroundStyle(theme.mainText.opacity(0.85))
                        .lineLimit(10)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !info.cast.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Distribution")
                            .font(.app(size: 10, weight: .semibold))
                            .foregroundStyle(theme.mainText.opacity(0.5))
                        Text(info.cast.joined(separator: ", "))
                            .font(.app(size: 11))
                            .foregroundStyle(theme.mainText.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
    }

    // ── Chargement miniature ──────────────────────────────────────────────────

    private func loadVideoMetadata() async {
        guard !Task.isCancelled else { return }
        cancelThumbnail()
        videoPoster     = nil
        videoThumbnail  = nil
        videoDuration   = ""
        videoResolution = ""
        mediaInfo       = nil

        let url = fileURL
        guard let request = await localLoader.load(url) else { return }
        videoPoster = localLoader.data?.poster
        guard !Task.isCancelled, localLoader.isCurrent(request), isVideo else { return }

        // Deux tâches structurées : changer de fichier annule aussi TMDB et
        // les lectures AVFoundation. Les callbacks QL vérifient le même jeton.
        async let info: Void = loadMediaInfo(for: url, request: request)
        await loadVideoTechnicalMetadata(for: url, request: request)
        await info
    }

    private func cancelThumbnail() {
        if let thumbnailRequest { QLThumbnailGenerator.shared.cancel(thumbnailRequest) }
        thumbnailRequest = nil
    }

    private func loadVideoTechnicalMetadata(for url: URL, request: UUID) async {

        // Cache : réutilise miniature/durée/résolution déjà extraites pour ce fichier.
        let cachePath = url.path
        if let cachedThumb = VideoMetaCache.shared.thumbnail(cachePath) {
            videoThumbnail  = cachedThumb
            videoDuration   = VideoMetaCache.shared.duration(cachePath) ?? ""
            videoResolution = VideoMetaCache.shared.resolution(cachePath) ?? ""
            return
        }

        async let thumbnail: Void = loadVideoThumbnail(for: url, request: request)
        await loadVideoAssetMetadata(for: url, request: request)
        await thumbnail
    }

    private func loadVideoThumbnail(for url: URL, request: UUID) async {
        // ── QLThumbnailGenerator en PREMIER (marche pour tous formats y compris MKV) ──
        let req = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 960, height: 540),
            scale: 2,
            representationTypes: .thumbnail
        )
        thumbnailRequest = req
        let representation = try? await withTaskCancellationHandler {
            try await QLThumbnailGenerator.shared.generateBestRepresentation(for: req)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(req)
        }
        guard !Task.isCancelled, localLoader.isCurrent(request), let image = representation?.nsImage else { return }
        videoThumbnail = image
        VideoMetaCache.shared.setThumbnail(image, url.path)
    }

    private func loadVideoAssetMetadata(for url: URL, request: UUID) async {
        let cachePath = url.path

        // ── AVFoundation pour durée + résolution ──────────────────────────────
        // @MainActor : les @State (videoDuration…) et VideoMetaCache doivent être
        // touchés sur le thread principal ; les load() AVFoundation restent async.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let duration = try? await asset.load(.duration)
        guard !Task.isCancelled, localLoader.isCurrent(request) else { return }
        let loadedSeconds = duration.map(CMTimeGetSeconds) ?? 0
        let secs = loadedSeconds.isFinite ? loadedSeconds : 0
        if secs > 1 {
            let h = Int(secs) / 3600
            let m = (Int(secs) % 3600) / 60
            let s = Int(secs) % 60
            videoDuration = h > 0
                ? String(format: "%d:%02d:%02d", h, m, s)
                : String(format: "%d:%02d", m, s)
            VideoMetaCache.shared.setDuration(videoDuration, cachePath)
        }

        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let naturalSize = try? await track.load(.naturalSize),
           let preferredTransform = try? await track.load(.preferredTransform) {
            guard !Task.isCancelled, localLoader.isCurrent(request) else { return }
            let size = naturalSize.applying(preferredTransform)
            let w = Int(abs(size.width)); let h = Int(abs(size.height))
            if w > 0 && h > 0 {
                let label: String
                switch h {
                case 2160...: label = "4K UHD"
                case 1080...: label = "1080p HD"
                case 720...:  label = "720p HD"
                default:      label = "SD"
                }
                videoResolution = "\(w) × \(h)  \(label)"
                VideoMetaCache.shared.setResolution(videoResolution, cachePath)
            }
        }

        // AVAssetImageGenerator en fallback si QL n'a rien donné.
        guard !Task.isCancelled, localLoader.isCurrent(request), videoThumbnail == nil else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1280, height: 720)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 120, preferredTimescale: 1)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 120, preferredTimescale: 1)
        for offset in [secs * 0.2, secs * 0.1, 60, 30, 10, 5, 2, 0].map({ max($0, 0) }) {
            guard !Task.isCancelled, localLoader.isCurrent(request) else { return }
            let time = CMTime(seconds: offset, preferredTimescale: 1)
            do {
                let cgImage = try await gen.image(at: time).image
                guard !Task.isCancelled, localLoader.isCurrent(request) else { return }
                let img = NSImage(cgImage: cgImage, size: .zero)
                videoThumbnail = img
                VideoMetaCache.shared.setThumbnail(img, cachePath)
                return
            } catch {
                continue
            }
        }
    }

    private func loadMediaInfo(for url: URL, request: UUID) async {
        guard !Task.isCancelled, localLoader.isCurrent(request) else { return }
        let title = MediaTitleParser.clean(url.deletingPathExtension().lastPathComponent)
        let info = await TMDBPosterService.shared.mediaInfo(forTitle: title)
        guard !Task.isCancelled, localLoader.isCurrent(request), let info else { return }
        self.mediaInfo = info
        // Utilise le poster TMDB si aucun poster local n'a été trouvé.
        if self.videoPoster == nil, let poster = info.poster {
            self.videoPoster = poster
        }
    }

}

// MARK: - Fiche sous les fichiers d'un dossier média

/// Dossier de série ou de film : fichiers en haut, fiche dessous, dans la même colonne.
/// La liste prend la hauteur de ses lignes et la fiche se réduit (affiche, résumé,
/// distribution, dates) pour tenir dans le reste. La liste ne défile qu'en dernier
/// recours, quand même la fiche minimale ne laisse pas la place à toutes les lignes.
/// Structure identique avec ou sans fiche : la table AppKit n'est jamais recréée.
private struct MediaFolderLayout: ViewModifier {
    static let minimumWidth: CGFloat = 400
    let folder: URL
    let enabled: Bool
    let rowsHeight: CGFloat?
    let refreshToken: UUID
    /// Élément choisi dans la liste : la fiche montre ses infos (date d'ajout, taille…).
    let selected: URL?
    let onSortBySeason: (URL) -> Void

    /// Couleurs moyennes du haut et du bas de l'affiche (style Cinémathèque).
    @State private var posterTint: [Color] = []
    @EnvironmentObject private var theme: ThemeStore

    /// Part de la colonne réservée aux fichiers (demande explicite : 60 % fichiers, 40 % fiche).
    static let filesShare: CGFloat = 0.6

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let total = geometry.size.height
            let showsCard = enabled && rowsHeight != nil
            // Partage FIXE : la fiche reçoit toujours ses 40 % et y choisit sa variante (ViewThatFits),
            // sans mesure en retour. Les versions qui mesuraient la fiche la bloquaient sur une
            // variante réduite, et les cadres extensibles faisaient poser par SwiftUI un calque
            // au-dessus de la liste qui volait ses clics. Liste : hauteur fixe, elle défile au-delà.
            let listHeight = (total * Self.filesShare).rounded()
            let cardSpace = max(0, total - listHeight)
            VStack(spacing: 0) {
                content.frame(height: showsCard ? listHeight : nil)
                if showsCard {
                    VStack(spacing: 0) {
                        Divider()
                        MediaFolderCard(folder: folder, refreshToken: refreshToken, selected: selected,
                                        onSortBySeason: onSortBySeason,
                                        availableHeight: cardSpace - 1, onTint: { posterTint = $0 })
                        Spacer(minLength: 0)
                    }
                    .background {
                        if let style = theme.activeStyle { StyleFicheBackground(style: style) }
                    }
                    .background {
                        // Signature Cinémathèque : la fiche baigne dans les couleurs de son affiche.
                        if theme.usesPosterTint, posterTint.count == 2 {
                            LinearGradient(colors: [posterTint[0].opacity(0.16), posterTint[0].opacity(0.38),
                                                    posterTint[1].opacity(0.48)],
                                           startPoint: .top, endPoint: .bottom)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(height: cardSpace, alignment: .top)
                    .clipped()
                }
            }
        }
    }
}

private struct MediaFolderCard: View {
    /// Hauteur de la variante la plus réduite (petite affiche + titre).
    static let minimalHeight: CGFloat = 112
    @EnvironmentObject var theme: ThemeStore
    let folder: URL
    let refreshToken: UUID
    /// Épisode ou film choisi : ses infos remplacent celles du dossier (demande du 11/12/2026 :
    /// sans colonne d'aperçu pour les vidéos des séries et films, rien ne montrait sa date d'ajout).
    var selected: URL? = nil
    let onSortBySeason: (URL) -> Void
    /// Hauteur de la zone de la fiche : l'affiche s'y agrandit.
    var availableHeight: CGFloat = 0
    /// Couleurs du haut et du bas de l'affiche (vide tant qu'il n'y a pas d'affiche).
    var onTint: ([Color]) -> Void = { _ in }

    /// Texte de la fiche selon le style (sombre sur l'étiquette crème du cabinet).
    private var ficheText: Color { theme.activeStyle?.ficheText(default: theme.mainText) ?? theme.mainText }
    private var ficheAccent: Color { theme.activeStyle?.ficheAccent(default: theme.selection) ?? theme.selection }

    @State private var poster: NSImage?
    @State private var info: TMDBMediaInfo?
    @State private var dates: [(String, String)] = []
    /// Infos de `selected` (vide sans sélection ou en cours de lecture).
    @State private var selectedRows: [(String, String)] = []
    /// Nombre de saisons quand des épisodes de plusieurs saisons sont en vrac.
    @State private var looseSeasons: Int?

    var body: some View {
        // Du plus complet au plus réduit : la première variante qui tient est affichée.
        // L'affiche grandit avec la zone de la fiche (40 % de la colonne) : d'abord avec les dates
        // dessous, puis seule sur toute la hauteur, avant les tailles fixes de repli.
        let padding: CGFloat = theme.activeStyle == .cabinet ? 40 : 24
        let fullPoster = max(120, availableHeight - padding)
        ViewThatFits(in: .vertical) {
            card(posterHeight: max(120, fullPoster - 68), overviewLines: 16, showsCast: true, showsDates: true)
            card(posterHeight: fullPoster, overviewLines: 14, showsCast: true, showsDates: false)
            card(posterHeight: 270, overviewLines: 14, showsCast: true, showsDates: true)
            card(posterHeight: 210, overviewLines: 10, showsCast: true, showsDates: true)
            card(posterHeight: 165, overviewLines: 6, showsCast: true, showsDates: false)
            card(posterHeight: 120, overviewLines: 3, showsCast: false, showsDates: false)
            card(posterHeight: 84, overviewLines: 0, showsCast: false, showsDates: false)
        }
        .task(id: folder.path) { await load() }
        .task(id: selected?.path ?? "") { await loadSelected() }
        // Relu après chaque modification du dossier (le bouton disparaît une fois rangé).
        .task(id: "\(folder.path)|\(refreshToken)") { await loadSeasons() }
    }

    private func loadSeasons() async {
        let url = folder
        let count: Int? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: SeasonFolders.plan(for: url)?.seasons.count)
            }
        }
        guard !Task.isCancelled else { return }
        looseSeasons = count
    }

    private func card(posterHeight: CGFloat, overviewLines: Int, showsCast: Bool, showsDates: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                posterView(height: posterHeight)
                VStack(alignment: .leading, spacing: 6) {
                    Text(MediaTitleParser.clean(folder.lastPathComponent))
                        .font(theme.activeStyle.map { $0.ficheTitleFont(size: posterHeight >= 250 ? 27 : posterHeight >= 160 ? 24 : posterHeight >= 110 ? 19 : 15) }
                              ?? .app(size: 16, weight: .semibold))
                        .foregroundStyle(ficheText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let looseSeasons {
                        Button {
                            onSortBySeason(folder)
                        } label: {
                            Label("Ranger par saison (\(looseSeasons) saisons)", systemImage: "folder.badge.plus")
                                .font(.app(size: 12))
                        }
                        .help("Crée un dossier « Saison XX » par saison et y déplace les épisodes")
                    }
                    if let info {
                        HStack(spacing: 10) {
                            if let rating = info.rating, rating > 0 {
                                Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                    .font(.app(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.activeStyle != nil ? ficheAccent : ficheText)
                            }
                            if let year = info.year {
                                Text(year)
                                    .font(.app(size: 12))
                                    .foregroundStyle(theme.activeStyle != nil ? ficheAccent.opacity(0.85) : ficheText.opacity(0.7))
                            }
                        }
                        if !info.genres.isEmpty {
                            Text(info.genres.prefix(4).joined(separator: " · "))
                                .font(.app(size: 11))
                                .foregroundStyle(ficheText.opacity(0.6))
                                .lineLimit(1)
                        }
                        if overviewLines > 0, !info.overview.isEmpty {
                            Text(info.overview)
                                .font(.app(size: 12))
                                .foregroundStyle(ficheText.opacity(0.85))
                                .lineLimit(overviewLines)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if showsCast, !info.cast.isEmpty {
                            Text("Distribution : " + info.cast.joined(separator: ", "))
                                .font(.app(size: 11))
                                .foregroundStyle(ficheText.opacity(0.7))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Infos de l'élément choisi : dans toutes les variantes (la fiche réduit plutôt
            // affiche et résumé), sinon une fenêtre basse les masquait.
            if showsDates || !selectedRows.isEmpty, !metaRows.isEmpty {
                VStack(spacing: 3) {
                    if let selected, !selectedRows.isEmpty {
                        Text(selected.lastPathComponent)
                            .font(.app(size: 11, weight: .semibold))
                            .foregroundStyle(ficheText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(metaRows, id: \.0) { label, value in
                        HStack {
                            Text(label)
                                .foregroundStyle(ficheText.opacity(0.55))
                                .frame(width: 70, alignment: .leading)
                            Text(value)
                                .fontWeight(.medium)
                                .foregroundStyle(ficheText)
                            Spacer(minLength: 0)
                        }
                        .font(.app(size: 11))
                    }
                }
            }
        }
        // Étiquette crème du cabinet : texte en retrait de son bord.
        .padding(theme.activeStyle == .cabinet ? 20 : 12)
    }

    /// Infos de l'élément choisi s'il y en a un, sinon celles du dossier.
    private var metaRows: [(String, String)] { selectedRows.isEmpty ? dates : selectedRows }

    private func loadSelected() async {
        selectedRows = []
        guard let url = selected else { return }
        let rows: [(String, String)] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Self.itemRows(for: url)) }
        }
        guard !Task.isCancelled, url == selected else { return }
        selectedRows = rows
        guard url.isVideoFile, let resolution = await Self.resolution(of: url),
              !Task.isCancelled, url == selected else { return }
        let at = (selectedRows.firstIndex { $0.0 == "Taille" } ?? 0) + 1
        selectedRows.insert(("Résolution", resolution), at: min(at, selectedRows.count))
    }

    /// Date d'ajout dans le dossier, taille (fichiers) et date de modification.
    /// Sur un NAS (SMB), macOS ne connaît pas la date d'ajout : la date de création sur le NAS,
    /// moment où le fichier y est arrivé, la remplace.
    nonisolated private static func itemRows(for url: URL) -> [(String, String)] {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey,
                                         .isDirectoryKey, .contentModificationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return [] }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: "fr_FR")
        var rows: [(String, String)] = []
        if let added = values.addedToDirectoryDate ?? values.creationDate {
            rows.append(("Ajouté", formatter.string(from: added)))
        }
        if values.isDirectory != true, let size = values.fileSize {
            rows.append(("Taille", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
        }
        if let modified = values.contentModificationDate { rows.append(("Modifié", formatter.string(from: modified))) }
        return rows
    }

    /// Résolution : en-tête du MKV (`MatroskaInfo`, AVFoundation ne lit pas ce format), sinon
    /// AVFoundation, sinon repère du nom de fichier (« 2160p », « 4K »…).
    private static func resolution(of url: URL) async -> String? {
        if let cached = VideoMetaCache.shared.resolution(url.path) { return cached }
        if MatroskaInfo.extensions.contains(url.pathExtension.lowercased()) {
            let size = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: MatroskaInfo.pixelSize(of: url))
                }
            }
            if let size { return "\(size.width) × \(size.height)" }
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize), size.width > 0, size.height > 0 {
            return "\(Int(size.width)) × \(Int(size.height))"
        }
        let name = url.lastPathComponent
        guard let range = name.range(of: #"(?i)(?<![0-9])(2160p|1080p|720p|480p|4K|UHD)(?![0-9a-z])"#,
                                     options: .regularExpression) else { return nil }
        return String(name[range])
    }

    @ViewBuilder
    private func posterView(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let poster {
            Image(nsImage: poster)
                .resizable()
                .scaledToFill()
                .frame(width: height * 2 / 3, height: height)
                .clipShape(shape)
                .modifier(StylePosterFrame(style: theme.activeStyle ?? .cinematheque, cornerRadius: 6))
        } else {
            shape.fill(ficheText.opacity(0.08))
                .frame(width: height * 2 / 3, height: height)
                .overlay {
                    Image(systemName: "film")
                        .foregroundStyle(ficheText.opacity(0.3))
                }
        }
    }

    /// Affiche locale et dates lues hors du fil principal (dossier souvent sur SMB),
    /// puis fiche TMDB ; son affiche ne sert que s'il n'y en a pas dans le dossier.
    private func load() async {
        let url = folder
        poster = nil
        info = nil
        dates = []
        let local: (NSImage?, [(String, String)]) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (MediaPosterFinder.posterImage(for: url), Self.dates(for: url)))
            }
        }
        guard !Task.isCancelled else { return }
        poster = local.0
        dates = local.1
        onTint([])
        if let image = local.0 { await reportTint(of: image) }
        let fetched = await TMDBPosterService.shared.mediaInfo(forTitle: MediaTitleParser.clean(url.lastPathComponent))
        guard !Task.isCancelled, let fetched else { return }
        info = fetched
        if poster == nil, let remote = fetched.poster {
            poster = remote
            await reportTint(of: remote)
        }
    }

    private func reportTint(of image: NSImage) async {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let colors: [NSColor] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.averageColors(of: cgImage))
            }
        }
        guard !Task.isCancelled, colors.count == 2 else { return }
        onTint(colors.map { Color(nsColor: $0) })
    }

    /// Couleur moyenne de la moitié haute puis de la moitié basse de l'affiche.
    nonisolated private static func averageColors(of cgImage: CGImage) -> [NSColor] {
        let image = CIImage(cgImage: cgImage)
        let extent = image.extent
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        // Repère Core Image : origine en bas à gauche.
        let halves = [CGRect(x: extent.minX, y: extent.midY, width: extent.width, height: extent.height / 2),
                      CGRect(x: extent.minX, y: extent.minY, width: extent.width, height: extent.height / 2)]
        return halves.compactMap { rect in
            let filter = CIFilter.areaAverage()
            filter.inputImage = image
            filter.extent = rect
            guard let output = filter.outputImage else { return nil }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(output, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                           blue: CGFloat(pixel[2]) / 255, alpha: 1)
        }
    }

    nonisolated private static func dates(for url: URL) -> [(String, String)] {
        let keys: [(String, URLResourceKey)] = [("Ajouté", .addedToDirectoryDateKey),
                                                ("Modifié", .contentModificationDateKey),
                                                ("Créé", .creationDateKey),
                                                ("Ouvert", .contentAccessDateKey)]
        guard let values = try? url.resourceValues(forKeys: Set(keys.map(\.1))) else { return [] }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: "fr_FR")
        return keys.compactMap { label, key in
            (values.allValues[key] as? Date).map { (label, formatter.string(from: $0)) }
        }
    }
}

// MARK: - Aperçu application (.app)

/// Colonne d'aperçu d'une application : grande icône + métadonnées,
/// dans l'esprit de la colonne d'aperçu du Finder.
private struct AppInfoColumnView: View {
    @EnvironmentObject var theme: ThemeStore
    let appURL: URL

    @State private var icon: NSImage? = nil
    @State private var sizeText: String = "Calcul…"

    // ── Métadonnées du bundle ──────────────────────────────────────────────

    private var bundle: Bundle? { Bundle(url: appURL) }

    private var displayName: String {
        bundle?.infoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle?.infoDictionary?["CFBundleName"] as? String
            ?? appURL.deletingPathExtension().lastPathComponent
    }

    private var versionText: String {
        let short = bundle?.infoDictionary?["CFBundleShortVersionString"] as? String
        let build = bundle?.infoDictionary?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (s?, b?) where s != b: return "\(s) (\(b))"
        case let (s?, _):               return s
        case let (_, b?):               return b
        default:                        return "—"
        }
    }

    /// « Application » complété de l'architecture si elle est lisible.
    private var kindText: String {
        guard let archs = bundle?.executableArchitectures?.map(\.intValue), !archs.isEmpty else {
            return "Application"
        }
        let hasArm   = archs.contains(NSBundleExecutableArchitectureARM64)
        let hasIntel = archs.contains(NSBundleExecutableArchitectureX86_64)
        switch (hasArm, hasIntel) {
        case (true, true):  return "Application (Universal)"
        case (true, false): return "Application (Apple silicon)"
        case (false, true): return "Application (Intel)"
        default:            return "Application"
        }
    }

    private func formattedDate(_ key: URLResourceKey) -> String {
        guard let date = (try? appURL.resourceValues(forKeys: [key]))?
            .allValues[key] as? Date else { return "—" }
        return Self.dateFormatter.string(from: date)
    }

    /// Dernière ouverture via Spotlight (kMDItemLastUsedDate), nil si non indexé.
    private var lastOpenedText: String? {
        guard let item = MDItemCreate(nil, appURL.path as CFString),
              let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { return nil }
        return Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.locale    = Locale(identifier: "fr_FR")
        return f
    }()

    // ── Body ───────────────────────────────────────────────────────────────

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {

                // En-tête : grande icône + nom + bouton Ouvrir
                VStack(spacing: 12) {
                    Group {
                        if let icon {
                            Image(nsImage: icon).resizable().scaledToFit()
                        } else {
                            Image(systemName: "app.dashed")
                                .resizable().scaledToFit()
                                .foregroundStyle(theme.mainText.opacity(0.3))
                        }
                    }
                    .frame(width: 128, height: 128)
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 6)

                    Text(displayName)
                        .font(.app(size: 17, weight: .semibold))
                        .foregroundStyle(theme.mainText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 16)

                    Button {
                        NSWorkspace.shared.open(appURL)
                    } label: {
                        Label("Ouvrir", systemImage: "arrow.up.forward.app")
                            .font(.app(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
                .padding(.bottom, 22)

                Divider()

                // Métadonnées (style identique à l'aperçu fichier)
                VStack(spacing: 0) {
                    metaRow(icon: "info.circle",         label: "Type",    value: kindText)
                    Divider().padding(.leading, 36)
                    metaRow(icon: "scalemass.fill",      label: "Taille",  value: sizeText)
                    Divider().padding(.leading, 36)
                    metaRow(icon: "number",              label: "Version", value: versionText)
                    Divider().padding(.leading, 36)
                    metaRow(icon: "calendar.badge.plus", label: "Créé",    value: formattedDate(.creationDateKey))
                    Divider().padding(.leading, 36)
                    metaRow(icon: "pencil.and.clock",    label: "Modifié", value: formattedDate(.contentModificationDateKey))
                    if let lastOpenedText {
                        Divider().padding(.leading, 36)
                        metaRow(icon: "clock.arrow.circlepath", label: "Ouvert", value: lastOpenedText)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .onAppear { loadIcon(); computeSize() }
        .onChange(of: appURL) { _, _ in loadIcon(); computeSize() }
    }

    private func metaRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.app(size: 12))
                .foregroundStyle(theme.mainText.opacity(0.45))
                .frame(width: 16)
                .padding(.leading, 12)
            Text(label)
                .font(.app(size: 12))
                .foregroundStyle(theme.mainText.opacity(0.55))
                .frame(width: 80, alignment: .leading)
            Text(value)
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(theme.mainText)
                .lineLimit(1)
            Spacer()
        }
        .padding(.vertical, 7)
    }

    // ── Chargements asynchrones ─────────────────────────────────────────────

    private func loadIcon() {
        let path = appURL.path
        DispatchQueue.global(qos: .userInitiated).async {
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 128, height: 128)
            DispatchQueue.main.async {
                guard self.appURL.path == path else { return }
                self.icon = img
            }
        }
    }

    private func computeSize() {
        sizeText = "Calcul…"
        let url = appURL
        DispatchQueue.global(qos: .utility).async {
            let bytes = Self.directorySize(url)
            let text  = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            DispatchQueue.main.async {
                guard self.appURL == url else { return }
                self.sizeText = text
            }
        }
    }

    /// Somme récursive de la taille allouée des fichiers du bundle.
    private static func directorySize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys)
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}

private struct QuickLookPreview: NSViewRepresentable {
    let url: URL
    final class Coordinator { weak var previewView: QLPreviewView? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        if let v = QLPreviewView(frame: .zero, style: .normal) {
            v.autostarts = true
            v.previewItem = url as NSURL
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                v.topAnchor.constraint(equalTo: container.topAnchor),
                v.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            context.coordinator.previewView = v
        } else {
            let label = NSTextField(labelWithString: "Aperçu indisponible")
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
        }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.previewView?.previewItem = url as NSURL
    }
}

// MARK: - Rename sheet

private struct GoToFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var path: String
    let onGo: (String) -> Void
    let onCancel: () -> Void

    init(initialText: String, onGo: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _path = State(initialValue: initialText)
        self.onGo = onGo
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Aller au dossier").font(.app(size: 13, weight: .semibold))
            TextField("/chemin/vers/le/dossier (ou ~/…)", text: $path)
                .textFieldStyle(.roundedBorder)
                .frame(width: 380)
            HStack {
                Spacer()
                Button("Annuler") { onCancel(); dismiss() }
                Button("Aller")   { onGo(path); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

private struct RenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    let onCancel: () -> Void
    let onOK: (String) -> Void

    init(initialName: String, onCancel: @escaping () -> Void, onOK: @escaping (String) -> Void) {
        _name = State(initialValue: initialName)
        self.onCancel = onCancel
        self.onOK     = onOK
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renommer").font(.app(size: 13, weight: .semibold))
            TextField("Nom", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            HStack {
                Spacer()
                Button("Annuler") { onCancel(); dismiss() }
                Button("OK")      { onOK(name); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}
