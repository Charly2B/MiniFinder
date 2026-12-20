import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLookThumbnailing
import QuickLookUI

/// Valeurs préparées hors interface et réutilisées pendant le filtrage.
nonisolated private struct ColumnRowPresentation: Sendable {
    let detail: String
    let nameWidth: CGFloat
    let detailWidth: CGFloat
}

private final class MiniFinderTableRowView: NSTableRowView {
    var selectionColor: NSColor = NSColor.controlAccentColor.withAlphaComponent(0.22)

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 5, dy: 2)
        selectionColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    }
}

/// Table AppKit pour une navigation en colonnes fidèle au Finder.
/// - Single click sur un dossier → ouvre la colonne suivante (si sélection unique).
/// - Shift+clic / Cmd+clic → multi-sélection.
/// - Double click → ouvre fichier/app.
/// - Vraies icônes via NSWorkspace.icon(forFile:).
/// - Largeur adaptive calculée à partir des noms de fichiers.
struct ColumnTableView: NSViewRepresentable {
    @Environment(\.browserPane) private var pane
    @Environment(\.navigationPath) private var navigationPath
    let directory: URL
    let refreshToken: UUID
    let sortToken: UUID          // change quand SortStore change → force re-tri
    let filter: String           // texte de filtrage (vide = tout afficher)
    let filterCriteria: SavedSearch?
    let theme: ThemeStore
    @Binding var selection: URL?

    let onOpen: (URL) -> Void           // simple clic → preview / navigation
    let onSelectionChanged: ([URL]) -> Void
    let onDoubleOpen: (URL) -> Void     // double clic → ouvre dans l'app externe
    let onMove: ([URL], FileClipboardMode, URL) -> Void

    let onCopy: ([URL]) -> Void
    let onCut:  ([URL]) -> Void
    let onPaste: (URL) -> Void
    let canPaste: () -> Bool
    let onDelete: ([URL]) -> Void          // confirmation groupée côté appelant
    let onDeleteImmediately: ([URL]) -> Void   // bypass Corbeille, confirmation systématique côté appelant
    let onDuplicate: ([URL]) -> Void          // ⌘D : dupliquer la sélection
    let onPasteMove: (URL) -> Void            // ⌥⌘V : coller-déplacer dans la colonne
    let onNewFolderWithSelection: ([URL]) -> Void   // ⌃⌘N : nouveau dossier avec la sélection
    let onSpringOpen: (Int, URL) -> Void      // dossier à ressort (drag 0,6 s)
    let onRenameRequest: (URL) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    /// Labels pour le menu contextuel : « Annuler ▸ le déplacement » / nil
    /// (grisé). Appelés uniquement sur le thread principal.
    let undoLabelProvider: () -> String?
    let redoLabelProvider: () -> String?
    /// Largeur fixée manuellement (poignée) : prime sur la largeur auto.
    let customColumnWidth: CGFloat?

    let onPreferredWidth: (CGFloat) -> Void
    let colorThemeKey: ThemeKey
    let columnIndex: Int
    let focusedIndex: Int?
    let focusNonce: UUID
    let onMoveFocusLeft: () -> Void
    let onMoveFocusRight: () -> Void
    /// Hauteur de toutes les lignes affichées (dossier média : fiche placée dessous).
    var onContentHeight: ((CGFloat) -> Void)? = nil
    /// Dossier de série : un clic sur un sous-dossier (saison) le déplie dans la colonne.
    var expandsSubfolders: Bool = false
    var revealedFile: URL? = nil

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            directory: directory.pathComponents.count >= 2 && directory.pathComponents[1] == "Volumes" ? directory : directory.normalized,
            theme: theme,
            filterCriteria: filterCriteria,
            selection: $selection,
            onOpen: onOpen,
            onSelectionChanged: onSelectionChanged,
            onDoubleOpen: onDoubleOpen,
            onMove: onMove,
            onCopy: onCopy,
            onCut: onCut,
            onPaste: onPaste,
            canPaste: canPaste,
            onDelete: onDelete,
            onDeleteImmediately: onDeleteImmediately,
            onDuplicate: onDuplicate,
            onPasteMove: onPasteMove,
            onNewFolderWithSelection: onNewFolderWithSelection,
            onSpringOpen: onSpringOpen,
            columnIndex: columnIndex,
            onRenameRequest: onRenameRequest,
            onUndo: onUndo,
            onRedo: onRedo,
            undoLabelProvider: undoLabelProvider,
            redoLabelProvider: redoLabelProvider,
            customColumnWidth: customColumnWidth,
            onPreferredWidth: onPreferredWidth,
            onMoveFocusLeft: onMoveFocusLeft,
            onMoveFocusRight: onMoveFocusRight,
            colorThemeKey: colorThemeKey
        )
        coordinator.pane = pane
        coordinator.filter = filter
        coordinator.onContentHeight = onContentHeight
        coordinator.expandsSubfolders = expandsSubfolders
        coordinator.revealedFile = revealedFile
        return coordinator
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelSeriesLookup()
        if let table = nsView.documentView as? KeyAwareTableView {
            table.navigationPath?.unregister(table)
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyAwareTableView()   // sous-classe qui gère ⌫ / ⌦
        table.headerView = nil
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.focusRingType = .none
        table.rowSizeStyle = .custom
        table.rowHeight = 24
        // Ne pas étirer la colonne à la largeur de la table (sinon la valeur
        // alignée à droite, comme la date, passe sous le scroller vertical).
        table.columnAutoresizingStyle = .noColumnAutoresizing

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.resizingMask = []   // pas d'auto-resize, on contrôle la largeur manuellement
        table.addTableColumn(col)

        table.dataSource = context.coordinator
        table.delegate   = context.coordinator
        table.backgroundColor = .clear   // NSScrollView dessine le fond

        table.target       = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClick(_:))
        table.action       = #selector(Coordinator.singleClick(_:))

        // Drag source + destination
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: false)
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)

        // Context menu
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Annuler/Rétablir en tête, mis à jour à l'ouverture (menuNeedsUpdate).
        let undoItem   = NSMenuItem(title: "Annuler", action: #selector(Coordinator.menuUndo(_:)), keyEquivalent: "")
        let redoItem   = NSMenuItem(title: "Rétablir", action: #selector(Coordinator.menuRedo(_:)), keyEquivalent: "")
        let openWith = NSMenuItem(title: ContextMenuAction.openWith.title,
                                  action: #selector(Coordinator.menuOpenWith(_:)), keyEquivalent: "")
        let applications = NSMenu(title: openWith.title)
        applications.autoenablesItems = false
        applications.delegate = context.coordinator
        applications.addItem(withTitle: "Autre…", action: #selector(Coordinator.menuOpenWith(_:)), keyEquivalent: "")
            .target = context.coordinator
        openWith.submenu = applications
        menu.addItem(openWith)
        menu.addItem(undoItem)
        menu.addItem(redoItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Nouveau dossier", action: #selector(Coordinator.menuNewFolder(_:)), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Copier",    action: #selector(Coordinator.menuCopy(_:)),   keyEquivalent: "")
        menu.addItem(withTitle: "Copier le chemin", action: #selector(Coordinator.menuCopyPath(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Couper",    action: #selector(Coordinator.menuCut(_:)),    keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Coller",    action: #selector(Coordinator.menuPaste(_:)),  keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Renommer",  action: #selector(Coordinator.menuRename(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Renommer en lot…",  action: #selector(Coordinator.menuBatchRename(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Supprimer", action: #selector(Coordinator.menuDelete(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Supprimer immédiatement…", action: #selector(Coordinator.menuDeleteImmediately(_:)), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Renommer automatiquement…",  action: #selector(Coordinator.menuRenameMedia(_:)),  keyEquivalent: "")
        menu.addItem(withTitle: "Analyser l'espace disque…", action: #selector(Coordinator.menuAnalyzeDisk(_:)),  keyEquivalent: "")
        menu.addItem(withTitle: "Comparer avec un dossier…", action: #selector(Coordinator.menuCompareFolder(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Compresser…", action: #selector(Coordinator.menuCompress(_:)), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Couleur de fond…", action: #selector(Coordinator.menuColorPick(_:)), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        let hiddenItem = NSMenuItem(title: "Afficher les fichiers cachés",
                                    action: #selector(Coordinator.menuToggleHidden(_:)),
                                    keyEquivalent: ".")
        hiddenItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(hiddenItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Organiser le menu…", action: #selector(Coordinator.menuOrganize(_:)), keyEquivalent: "")
        for item in menu.items { item.target = context.coordinator }
        menu.delegate = context.coordinator
        ContextMenuOrder(defaults: context.coordinator.pane.defaults).apply(to: menu)
        table.menu = menu

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle       = .overlay   // scroller flottant : ne réserve pas d'espace
        scroll.autohidesScrollers  = true
        scroll.drawsBackground     = theme.listsDrawBackground
        scroll.backgroundColor     = theme.appKitBackgroundColor(for: colorThemeKey)
        scroll.documentView        = table

        context.coordinator.tableView  = table
        context.coordinator.scrollView = scroll
        context.coordinator.applyColumnSizing()
        table.coordinator = context.coordinator   // pour keyDown
        table.navigationPath = navigationPath
        navigationPath?.register(table)
        context.coordinator.reload(directory: directory)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        if let table = nsView.documentView as? KeyAwareTableView {
            table.navigationPath = navigationPath
            navigationPath?.register(table)
        }
        let previousSeriesMove = context.coordinator.pane.seriesMove
        context.coordinator.pane = pane
        context.coordinator.theme = theme
        context.coordinator.colorThemeKey = colorThemeKey
        context.coordinator.onContentHeight = onContentHeight
        context.coordinator.setExpandsSubfolders(expandsSubfolders)

        // Largeur manuelle (poignée) : appliquée immédiatement à la colonne.
        if context.coordinator.customColumnWidth != customColumnWidth {
            context.coordinator.customColumnWidth = customColumnWidth
            if let custom = customColumnWidth,
               let col = context.coordinator.tableView?.tableColumns.first {
                col.width = custom
            }
        }

        // Fond géré directement en AppKit — recharge les cellules si le fond a changé
        let currentBgHex = theme.hexValue(for: colorThemeKey)
        // « Transparent » : verre, ou texture du style peinte sous la liste.
        let currentGlass = !theme.listsDrawBackground
        if context.coordinator.lastBgHex != currentBgHex ||
            context.coordinator.lastUsesGlassBackgrounds != currentGlass {
            context.coordinator.lastBgHex = currentBgHex
            context.coordinator.lastUsesGlassBackgrounds = currentGlass
            nsView.drawsBackground = !currentGlass
            nsView.backgroundColor = theme.appKitBackgroundColor(for: colorThemeKey)
            (nsView.documentView as? KeyAwareTableView)?.stripeColor = RowStripes.color(forBackgroundHex: currentBgHex)
            context.coordinator.reloadAppearance()
        }

        let revealChanged = context.coordinator.revealedFile != revealedFile
        context.coordinator.revealedFile = revealedFile
        let needsReload = revealChanged || context.coordinator.directory != directory ||
                          context.coordinator.lastRefreshToken != refreshToken ||
                          context.coordinator.lastSortToken    != sortToken
        if needsReload {
            context.coordinator.lastRefreshToken = refreshToken
            context.coordinator.lastSortToken    = sortToken
            context.coordinator.filter           = filter
            context.coordinator.filterCriteria   = filterCriteria
            context.coordinator.reload(directory: directory)
            // reloadData() est appelé dans reload() → applyFilter() — pas besoin ici
        } else if context.coordinator.filter != filter || context.coordinator.filterCriteria != filterCriteria {
            context.coordinator.filter = filter
            context.coordinator.filterCriteria = filterCriteria
            context.coordinator.applyFilter()
        }

        // Un Binding SwiftUI fige sa valeur à la mise à jour de la vue qui le reçoit :
        // celui gardé depuis makeCoordinator rendrait toujours la sélection d'origine
        // (restaurée au lancement) et la ligne surlignée y reviendrait à chaque mise à jour.
        context.coordinator.refreshSelectionBinding($selection)
        context.coordinator.synchronizeSelectionFromBinding()
        context.coordinator.refreshSeriesMove(previous: previousSeriesMove)

        // Focus clavier (← / →) : si cette colonne est la cible demandée, on en fait
        // le first responder et on sélectionne la 1re ligne si rien n'est sélectionné.
        if focusedIndex == columnIndex, context.coordinator.lastFocusNonce != focusNonce {
            context.coordinator.lastFocusNonce = focusNonce
            if let tv = context.coordinator.tableView {
                DispatchQueue.main.async {
                    tv.window?.makeFirstResponder(tv)
                    if tv.selectedRow >= 0 {
                        tv.scrollRowToVisible(tv.selectedRow)
                    } else if context.coordinator.selection == nil, tv.numberOfRows > 0 {
                        tv.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                    }
                }
            }
        }
    }

    // MARK: - KeyAwareTableView

    /// Sous-classe de NSTableView : raccourcis clavier façon Finder
    /// (⌫/⌦ corbeille, ⌘⌥⌫ suppression immédiate, ↩ renommer, espace Quick
    /// Look, ←/→ navigation colonnes, ⌘X/⌘C/⌘V via le menu Édition,
    /// ⌘⇧N nouveau dossier).
    final class KeyAwareTableView: NSTableView, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
        weak var coordinator: Coordinator?
        weak var navigationPath: NavigationPathPresentation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            navigationPath?.trackGeometry(of: self)
        }
        /// Bandes alternées (`RowStripes`), teinte suivant le fond de la colonne.
        var stripeColor: NSColor? { didSet { needsDisplay = true } }

        override func drawBackground(inClipRect clipRect: NSRect) {
            super.drawBackground(inClipRect: clipRect)
            if let stripeColor { RowStripes.draw(in: self, clip: clipRect, color: stripeColor) }
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { coordinator?.pane.activate() }
            return accepted
        }

        override func mouseDown(with event: NSEvent) {
            coordinator?.pane.activate()
            super.mouseDown(with: event)
        }

        override func rightMouseDown(with event: NSEvent) {
            coordinator?.pane.activate()
            super.rightMouseDown(with: event)
        }

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Raccourcis ⌘⇧… façon Finder
            if flags.contains([.command, .shift]) {
                if event.keyCode == 47 {        // ⌘⇧. → afficher/masquer les fichiers cachés
                    Coordinator.toggleHiddenFiles()
                    return
                }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "n":                       // ⌘⇧N → nouveau dossier (⌘N = nouvelle fenêtre)
                    coordinator?.menuNewFolder(nil)
                    return
                case "z":                       // ⌘⇧Z → rétablir (symétrique de ⌘Z)
                    coordinator?.onRedo()
                    return
                case "g":                       // ⌘⇧G → aller au dossier…
                    coordinator?.pane.post(.goToFolder)
                    return
                default:
                    break
                }
            }

            // ⌘Z → Annuler la dernière opération (⌘Z est courcircuiterait sinon
            // par le menu Édition, qui n'a rien à annuler côté texte).
            if flags.contains(.command), !flags.contains(.shift), !flags.contains(.option),
               event.charactersIgnoringModifiers?.lowercased() == "z" {
                coordinator?.onUndo()
                return
            }

            // ⌘D → dupliquer la sélection (façon Finder).
            if flags.contains(.command), !flags.contains(.shift), !flags.contains(.option),
               event.charactersIgnoringModifiers?.lowercased() == "d" {
                let urls = coordinator?.selectedURLs ?? []
                if !urls.isEmpty { coordinator?.onDuplicate(urls) }
                return
            }

            // ⌥⌘V → coller-déplacer : les éléments copiés (MiniFinder ou Finder)
            // sont DÉPLACÉS dans la colonne, sans repasser par Couper.
            if flags.contains([.command, .option]), !flags.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "v" {
                coordinator?.onPasteMove(coordinator?.directory ?? URL(fileURLWithPath: "/"))
                return
            }

            // ⌃⌘N → nouveau dossier qui récupère la sélection (façon Finder).
            if flags.contains([.command, .control]),
               event.charactersIgnoringModifiers?.lowercased() == "n" {
                let urls = coordinator?.selectedURLs ?? []
                if !urls.isEmpty { coordinator?.onNewFolderWithSelection(urls) }
                return
            }

            switch event.keyCode {
            case 51, 117:
                // ⌫ / ⌦ (et ⌘⌫) → corbeille ; ⌘⌥⌫ → suppression immédiate (bypass corbeille)
                guard let coord = coordinator else { return }
                let urls = coord.selectedURLs
                guard !urls.isEmpty else { return }
                if flags.contains([.command, .option]) {
                    coord.onDeleteImmediately(urls)
                } else {
                    coord.onDelete(urls)
                }
            case 36:
                // ↩ → renommer inline (comme Finder)
                if let url = coordinator?.selectedURLs.first {
                    coordinator?.startInlineRename(url: url)
                }
            case 49:
                // Espace → Quick Look (comme Finder)
                togglePreviewPanel()
            case 123:
                // ← → colonne parente
                coordinator?.onMoveFocusLeft()
            case 124:
                // → → descend dans le dossier sélectionné
                coordinator?.onMoveFocusRight()
            default:
                super.keyDown(with: event)
            }
        }

        // MARK: ⌘X / ⌘C / ⌘V via le menu Édition standard

        @objc func copy(_ sender: Any?) {
            guard let coord = coordinator else { return }
            let urls = coord.selectedURLs
            if !urls.isEmpty { coord.onCopy(urls) }
        }

        @objc func cut(_ sender: Any?) {
            guard let coord = coordinator else { return }
            let urls = coord.selectedURLs
            if !urls.isEmpty { coord.onCut(urls) }
        }

        @objc func paste(_ sender: Any?) {
            guard let coord = coordinator else { return }
            coord.onPaste(coord.directory)
        }

        // ── Dossier à ressort : drag sorti ou terminé ─────────────────────────

        override func draggingExited(_ sender: NSDraggingInfo?) {
            coordinator?.cancelSpringOpen()
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            coordinator?.cancelSpringOpen()
        }

        // MARK: Quick Look (barre d'espace)

        private func togglePreviewPanel() {
            guard let panel = QLPreviewPanel.shared() else { return }
            if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
                panel.orderOut(nil)
            } else {
                panel.makeKeyAndOrderFront(nil)
            }
        }

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
            panel.dataSource = self
            panel.delegate   = self
        }

        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { }

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
            coordinator?.selectedURLs.count ?? 0
        }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            guard let urls = coordinator?.selectedURLs, index >= 0, index < urls.count else { return nil }
            return urls[index] as NSURL
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation, NSMenuDelegate, NSTextFieldDelegate, NSControlTextEditingDelegate {
        var directory: URL
        var theme: ThemeStore
        @Binding var selection: URL?
        var revealedFile: URL?

        let onOpen: (URL) -> Void
        let onSelectionChanged: ([URL]) -> Void
        let onDoubleOpen: (URL) -> Void
        var pendingOpenWork: DispatchWorkItem? = nil
        private var isReloading = false
        private var isSelectingRevealedEpisode = false
        private var seriesLookup: Task<Void, Never>?
        nonisolated private static let seriesButtonWidth: CGFloat = 20
        nonisolated private static let seriesButtonGap: CGFloat = 3
        nonisolated private static let seriesButtonSpace = seriesButtonWidth + seriesButtonGap

        private var supportsSeriesAction: Bool { columnIndex == 0 && pane.openSeriesOnRight != nil }
        let onMove: ([URL], FileClipboardMode, URL) -> Void

        let onCopy: ([URL]) -> Void
        let onCut:  ([URL]) -> Void
        let onPaste: (URL) -> Void
        let canPaste: () -> Bool
        let onDelete: ([URL]) -> Void
        let onDeleteImmediately: ([URL]) -> Void
        let onDuplicate: ([URL]) -> Void
        let onPasteMove: (URL) -> Void
        let onNewFolderWithSelection: ([URL]) -> Void
        let onSpringOpen: (Int, URL) -> Void
        let columnIndex: Int
        let onRenameRequest: (URL) -> Void
        let onUndo: () -> Void
        let onRedo: () -> Void
        let undoLabelProvider: () -> String?
        let redoLabelProvider: () -> String?
        var pane = BrowserPaneContext.legacy
        var customColumnWidth: CGFloat?
        let onPreferredWidth: (CGFloat) -> Void
        var onContentHeight: ((CGFloat) -> Void)?
        var expandsSubfolders = false
        /// Sous-dossiers dépliés dans la colonne (chemins) et leur contenu trié.
        private var expandedFolders: Set<String> = []
        private var childrenByFolder: [String: [URL]] = [:]
        let onMoveFocusLeft: () -> Void
        let onMoveFocusRight: () -> Void
        var lastFocusNonce: UUID? = nil
        var colorThemeKey: ThemeKey

        weak var tableView: KeyAwareTableView?
        weak var scrollView: NSScrollView?
        var lastBgHex: String = ""
        var lastUsesGlassBackgrounds: Bool = false
        var items: [URL] = []            // items affichés (après filtre)
        var allItems: [URL] = []         // items chargés (avant filtre)
        var filter: String = ""
        var filterCriteria: SavedSearch?
        var lastRefreshToken: UUID = UUID()
        var lastSortToken: UUID    = UUID()

        // Cache des aperçus Quick Look (images), par chemin de fichier.
        // NSCache : éviction automatique sous pression mémoire (les
        // thumbnails seraient sinon conservés par colonne jusqu'à la fermeture).
        private let thumbnailCache = NSCache<NSString, NSImage>()
        private var pendingThumbnails: Set<String> = []
        // Textes et mesures exactes d'un listing, jamais recalculés pendant le rendu.
        private var rowPresentations: [String: ColumnRowPresentation] = [:]
        private var childPresentations: [String: [String: ColumnRowPresentation]] = [:]
        /// Frontière de mesure, remplaçable pour contrôler les lectures lentes en test.
        var measureText: @Sendable (String, CGFloat) -> CGFloat = { text, pointSize in
            (text as NSString).size(withAttributes: [.font: AppFont.nsFont(size: pointSize)]).width
        }
        private static let imageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "gif", "heic", "heif",
            "tiff", "tif", "bmp", "webp", "ico", "icns"
        ]

        init(directory: URL,
             theme: ThemeStore,
             filterCriteria: SavedSearch?,
             selection: Binding<URL?>,
             onOpen: @escaping (URL) -> Void,
             onSelectionChanged: @escaping ([URL]) -> Void,
             onDoubleOpen: @escaping (URL) -> Void,
             onMove: @escaping ([URL], FileClipboardMode, URL) -> Void,
             onCopy: @escaping ([URL]) -> Void,
             onCut:  @escaping ([URL]) -> Void,
             onPaste: @escaping (URL) -> Void,
             canPaste: @escaping () -> Bool,
             onDelete: @escaping ([URL]) -> Void,
             onDeleteImmediately: @escaping ([URL]) -> Void,
             onDuplicate: @escaping ([URL]) -> Void,
             onPasteMove: @escaping (URL) -> Void,
             onNewFolderWithSelection: @escaping ([URL]) -> Void,
             onSpringOpen: @escaping (Int, URL) -> Void,
             columnIndex: Int,
             onRenameRequest: @escaping (URL) -> Void,
             onUndo: @escaping () -> Void,
             onRedo: @escaping () -> Void,
             undoLabelProvider: @escaping () -> String?,
             redoLabelProvider: @escaping () -> String?,
             customColumnWidth: CGFloat?,
             onPreferredWidth: @escaping (CGFloat) -> Void,
             onMoveFocusLeft: @escaping () -> Void,
             onMoveFocusRight: @escaping () -> Void,
             colorThemeKey: ThemeKey) {
            self.directory        = directory.pathComponents.count >= 2 && directory.pathComponents[1] == "Volumes" ? directory : directory.normalized
             self.theme            = theme
             self.filterCriteria    = filterCriteria
            self._selection       = selection
            self.onOpen           = onOpen
            self.onSelectionChanged = onSelectionChanged
            self.onDoubleOpen     = onDoubleOpen
            self.onMove           = onMove
            self.onCopy           = onCopy
            self.onCut            = onCut
            self.onPaste          = onPaste
            self.canPaste         = canPaste
            self.onDelete         = onDelete
            self.onDeleteImmediately = onDeleteImmediately
            self.onDuplicate      = onDuplicate
            self.onPasteMove      = onPasteMove
            self.onNewFolderWithSelection = onNewFolderWithSelection
            self.onSpringOpen     = onSpringOpen
            self.columnIndex      = columnIndex
            self.onRenameRequest  = onRenameRequest
            self.onUndo           = onUndo
            self.onRedo           = onRedo
            self.undoLabelProvider = undoLabelProvider
            self.redoLabelProvider = redoLabelProvider
            self.customColumnWidth = customColumnWidth
            self.onPreferredWidth = onPreferredWidth
            self.onMoveFocusLeft  = onMoveFocusLeft
            self.onMoveFocusRight = onMoveFocusRight
            self.colorThemeKey    = colorThemeKey
        }

        // Clé UserDefaults pour l'affichage des fichiers cachés (bascule ⌘⇧.)
        static let showHiddenKey = "showHiddenFiles"

        static func toggleHiddenFiles() {
            let newValue = !UserDefaults.standard.bool(forKey: showHiddenKey)
            UserDefaults.standard.set(newValue, forKey: showHiddenKey)
            NotificationCenter.default.post(name: .refreshColumns, object: nil)
        }

        // MARK: Surveillance du dossier (auto-refresh local)

        private var dirWatchFD: Int32 = -1
        private var dirWatchSource: DispatchSourceFileSystemObject?
        private var watchDebounce: DispatchWorkItem?

        /// Observe le dossier courant (modification, renommage, suppression)
        /// pour rafraîchir la table automatiquement — comme le Finder.
        /// Actif sur tout volume local, disques externes de /Volumes compris
        /// (USB, NVMe) : y tester le chemin « /Volumes » excluait ces disques et
        /// un fichier déposé par une autre app n'apparaissait qu'en ressortant.
        /// Désactivé sur les montages réseau (SMB) : le descripteur n'y est pas
        /// fiable, on y garde le refresh manuel.
        func updateDirectoryWatch() {
            stopDirectoryWatch()
            guard (try? directory.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true else { return }
            let path = directory.path
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { return }
            dirWatchFD = fd
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async { self.scheduleWatchReload() }
            }
            source.setCancelHandler { [fd] in
                if fd >= 0 { close(fd) }
            }
            source.resume()
            dirWatchSource = source
        }

        /// Debounce : un glisser de 20 fichiers ne doit pas déclencher 20 rechargements.
        private func scheduleWatchReload() {
            watchDebounce?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.dirWatchSource != nil else { return }
                self.reload(directory: self.directory)
                // Le compteur « N éléments » de la barre d'état est calculé ailleurs.
                NotificationCenter.default.post(name: .directoryContentsChanged, object: self.directory)
            }
            watchDebounce = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }

        func stopDirectoryWatch() {
            watchDebounce?.cancel()
            watchDebounce = nil
            dirWatchSource?.cancel()
            dirWatchSource = nil
            dirWatchFD = -1
        }

        deinit {
            filterTask?.cancel()
            dirWatchSource?.cancel()
        }

        // MARK: Chargement

        private var reloadGeneration = UUID()
        private var loadedGeneration: UUID?
        private var reloadCompletions: [() -> Void] = []
        private var deferredRowsUpdate = false
        private var filterGeneration = UUID()
        private var filterTask: Task<Void, Never>?

        /// Copie indépendante : un changement de tri du panneau n'altère pas un listing en vol.
        private func sortingSnapshot() -> SortStore {
            let snapshot = SortStore(namespace: pane.namespace, defaults: pane.defaults)
            snapshot.field = pane.sortStore.field
            snapshot.order = pane.sortStore.order
            snapshot.foldersFirst = pane.sortStore.foldersFirst
            return snapshot
        }

        func reload(directory: URL, completion: (() -> Void)? = nil) {
            let changedDirectory = self.directory.path != directory.path
            self.directory = directory
            let generation = UUID()
            reloadGeneration = generation
            loadedGeneration = nil
            filterGeneration = UUID()
            filterTask?.cancel()
            cancelSpringOpen()
            if changedDirectory {
                expandedFolders = []
                childrenByFolder = [:]
                childPresentations = [:]
                rowPresentations = [:]
            } else {
                expandedFolders.forEach { loadChildren(ofPath: $0) }
            }
            if changedDirectory {
                reloadCompletions.removeAll()
                removeRenameEditor()
                deferredRowsUpdate = false
                allItems = []
                replaceRows(with: [])
            }
            if let completion { reloadCompletions.append(completion) }
            updateDirectoryWatch()
            let dir = directory
            let showHidden = UserDefaults.standard.bool(forKey: Self.showHiddenKey)
            let revealedFile = revealedFile
            let sort = sortingSnapshot()
            let sortField = sort.field
            let measure: @Sendable (String, CGFloat) -> CGFloat = measureText
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                // Énumération préchargée : les valeurs de tri (dossier, taille,
                // dates) sont lues en UN SEUL appel système au lieu d'un stat
                // par fichier — gros gain sur les montages SMB.
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey,
                                                 .contentModificationDateKey, .creationDateKey,
                                                 .addedToDirectoryDateKey]
                var urls = (try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: Array(keys),
                    options: showHidden ? [] : [.skipsHiddenFiles]
                )) ?? []
                // Racine d'un disque Time Machine : les sauvegardes sont des
                // instantanés APFS, absents du dossier lui-même. Le manifeste
                // (seul fichier non caché) reste réservé aux fichiers cachés.
                if let backups = TimeMachineBackups.backups(in: dir) {
                    urls = showHidden ? backups + urls : backups
                }
                // Le chemin saisi peut désigner un fichier caché dans cette colonne.
                if !showHidden, let revealedFile, !urls.contains(where: { $0.path == revealedFile.path }),
                   FileTransferEngine.entryExists(at: revealedFile) {
                    urls.append(revealedFile)
                }
                let sorted = sort.sort(urls)
                let presentations = Self.preparePresentations(sorted, field: sortField, measure: measure)
                DispatchQueue.main.async {
                    guard let self, self.reloadGeneration == generation else { return }
                    self.allItems = sorted
                    self.rowPresentations = presentations
                    self.loadedGeneration = generation
                    self.applyFilter()
                }
            }
        }

        /// Un rappel de création attend le dernier listing du même dossier.
        private func finishReloadCompletions() {
            while renameURL == nil, loadedGeneration == reloadGeneration, !reloadCompletions.isEmpty {
                let completion = reloadCompletions.removeFirst()
                completion()
            }
        }

        /// Recalcule `items` à partir de `allItems` selon le filtre courant, puis recharge.
        func applyFilter() {
            filterTask?.cancel()
            let generation = UUID()
            filterGeneration = generation
            // Recharger une cellule éditée retire son champ de renommage.
            guard renameURL == nil else { deferredRowsUpdate = true; return }
            // Le premier résultat doit annoncer sa largeur finale, y compris pour un dossier vide.
            guard loadedGeneration == reloadGeneration else { return }
            deferredRowsUpdate = false
            let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
            let criteria = filterCriteria
            let source = allItems
            let expanded = expandedFolders
            let children = childrenByFolder
            let presentations = rowPresentations
            let reload = reloadGeneration
            let directoryPath = directory.standardizedFileURL.path
            let supportsSeriesAction = supportsSeriesAction
            filterTask = Task.detached(priority: .userInitiated) { [weak self] in
                // Une saison dépliée reste visible si un épisode correspond au filtre.
                var visible: [URL] = []
                var maxText: CGFloat = 0
                var maxDetail: CGFloat = 0
                for item in source {
                    guard !Task.isCancelled else { return }
                    let key = item.standardizedFileURL.path
                    let matchingChildren = expanded.contains(key)
                        ? (children[key] ?? []).filter { Self.matchesFilter($0, query: query, criteria: criteria) } : []
                    guard Self.matchesFilter(item, query: query, criteria: criteria) || !matchingChildren.isEmpty else { continue }
                    visible.append(item)
                    visible += matchingChildren
                    // Les épisodes dépliés ne contribuent pas à la largeur de la colonne.
                    if item.deletingLastPathComponent().standardizedFileURL.path == directoryPath,
                       let presentation = presentations[item.path] {
                        // Réserve la place de la validation sans élargir la colonne après le clic.
                        let actionSpace = supportsSeriesAction && SeriesFolderLookup.episodeTitle(for: item) != nil
                            ? 2 * Self.seriesButtonSpace : 0
                        maxText = max(maxText, presentation.nameWidth + actionSpace)
                        maxDetail = max(maxDetail, presentation.detailWidth)
                    }
                }
                guard !Task.isCancelled else { return }
                let filtered = visible
                let textWidth = maxText
                let detailWidth = maxDetail
                await self?.publishFilteredRows(filtered, maxText: textWidth, maxDetail: detailWidth,
                                                generation: generation, reload: reload)
            }
        }

        private func publishFilteredRows(_ rows: [URL], maxText: CGFloat, maxDetail: CGFloat,
                                         generation: UUID, reload: UUID) {
            guard filterGeneration == generation, reloadGeneration == reload else { return }
            guard renameURL == nil else { deferredRowsUpdate = true; return }
            replaceRows(with: rows)
            reportPreferredWidth(maxText: maxText, maxDetail: maxDetail)
            reportContentHeight()
            finishReloadCompletions()
        }

        /// Même sémantique que SavedSearch.matches, exécutée sur le snapshot hors interface.
        nonisolated private static func matchesFilter(_ url: URL, query: String, criteria: SavedSearch?) -> Bool {
            guard let criteria else {
                return query.isEmpty || url.lastPathComponent.lowercased().contains(query)
            }
            let name = criteria.nameContains.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && !url.lastPathComponent.localizedCaseInsensitiveContains(name) { return false }
            let ext = criteria.fileExtension.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !ext.isEmpty && url.pathExtension.caseInsensitiveCompare(ext) != .orderedSame { return false }
            if let after = criteria.modifiedAfter {
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      date >= after else { return false }
            }
            return true
        }

        /// Hauteur réelle des lignes (espacement et marges du défilement compris).
        private func reportContentHeight() {
            guard let report = onContentHeight else { return }
            let generation = filterGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.filterGeneration == generation, let tableView = self.tableView else { return }
                let rows = tableView.numberOfRows > 0 ? tableView.rect(ofRow: tableView.numberOfRows - 1).maxY : 0
                let insets = self.scrollView.map { $0.contentInsets.top + $0.contentInsets.bottom } ?? 0
                report(ceil(rows + insets))
            }
        }

        func reloadAppearance() {
            guard renameURL == nil else { deferredRowsUpdate = true; return }
            replaceRows(with: items)
        }

        private func replaceRows(with updated: [URL]) {
            defer { tableView?.navigationPath?.invalidate() }
            cancelSpringOpen()
            let selectedPaths = Set(selectedURLs.map(\.path))
            let previousAnchor = selection?.path
            withoutSelectionCallbacks {
                items = updated
                guard let tableView else { return }
                tableView.reloadData()
                // AppKit conserve des indices qui peuvent désigner d'autres fichiers.
                let restored = IndexSet(updated.indices.filter { selectedPaths.contains(updated[$0].path) })
                if tableView.selectedRowIndexes != restored {
                    tableView.selectRowIndexes(restored, byExtendingSelection: false)
                }
                synchronizeSelectionFromBinding()
            }

            guard let previousAnchor, selectedPaths.contains(previousAnchor),
                  !selectedURLs.contains(where: { $0.path == previousAnchor }) else { return }
            // Une sélection visible disparue change l'ancre, hors updateNSView.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selection?.path == previousAnchor else { return }
                let surviving = self.selectedURLs
                guard !surviving.contains(where: { $0.path == previousAnchor }) else { return }
                self.selection = surviving.first
            }
        }

        func synchronizeSelectionFromBinding() {
            // Le binding ne décrit qu'une ancre. Une valeur nil ne dit rien de
            // la sélection multiple native, qui peut rester valide.
            guard renameURL == nil, let tableView, let selection,
                  let index = items.firstIndex(where: { $0.path == selection.path }),
                  !tableView.selectedRowIndexes.contains(index) else { return }
            withoutSelectionCallbacks {
                tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                tableView.scrollRowToVisible(index)
            }
        }

        private func withoutSelectionCallbacks(_ update: () -> Void) {
            let wasReloading = isReloading
            isReloading = true
            defer { isReloading = wasReloading }
            update()
        }

        func refreshSelectionBinding(_ binding: Binding<URL?>) {
            _selection = binding
        }

        // MARK: Sous-dossiers dépliés (saisons d'une série)

        func setExpandsSubfolders(_ value: Bool) {
            guard value != expandsSubfolders else { return }
            expandsSubfolders = value
            if !value {
                expandedFolders = []
                childrenByFolder = [:]
                childPresentations = [:]
            }
            applyColumnSizing()
            applyFilter()
        }

        /// Dossier de série : la liste occupe toute la largeur de la colonne, pour que les
        /// noms d'épisodes (non comptés dans la largeur auto) se tronquent le moins possible.
        /// Ailleurs, largeur fixe (sinon la date à droite passe sous l'ascenseur).
        func applyColumnSizing() {
            guard let tv = tableView, let col = tv.tableColumns.first else { return }
            if expandsSubfolders {
                tv.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
                col.resizingMask = .autoresizingMask
                tv.sizeLastColumnToFit()
            } else {
                tv.columnAutoresizingStyle = .noColumnAutoresizing
                col.resizingMask = []
            }
        }

        /// Ligne d'un sous-dossier déplié (et non du dossier de la colonne).
        func isNested(_ url: URL) -> Bool {
            url.deletingLastPathComponent().standardizedFileURL.path != directory.standardizedFileURL.path
        }

        /// Seuls les dossiers de saison se déplient ; tout autre sous-dossier s'ouvre en colonne.
        func isExpandable(_ url: URL) -> Bool {
            guard expandsSubfolders, !isNested(url), !url.isApplication,
                  SeasonFolders.isSeasonFolder(url) else { return false }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }

        /// Même chemin quelle que soit son écriture (« /var » ou « /private/var », lien, « .. »).
        static func expansionKey(_ url: URL) -> String { url.standardizedFileURL.path }

        func toggleExpansion(of url: URL) {
            let key = Self.expansionKey(url)
            if expandedFolders.remove(key) != nil {
                applyFilter()
                return
            }
            expandedFolders.insert(key)
            loadChildren(ofPath: key)
        }

        /// Même listing que `reload` (tri du panneau, fichiers cachés selon le réglage).
        private func loadChildren(ofPath path: String) {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let showHidden = UserDefaults.standard.bool(forKey: Self.showHiddenKey)
            let sort = sortingSnapshot()
            let sortField = sort.field
            let generation = reloadGeneration
            let measure: @Sendable (String, CGFloat) -> CGFloat = measureText
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                              .creationDateKey, .addedToDirectoryDateKey]
                let urls = (try? FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: keys,
                    options: showHidden ? [] : [.skipsHiddenFiles])) ?? []
                let sorted = sort.sort(urls)
                let presentations = Self.preparePresentations(sorted, field: sortField, measure: measure,
                                                               measuresWidths: false)
                DispatchQueue.main.async {
                    guard let self, self.reloadGeneration == generation, self.expandedFolders.contains(path) else { return }
                    self.childrenByFolder[path] = sorted
                    self.childPresentations[path] = presentations
                    self.applyFilter()
                }
            }
        }

        /// Retrait de l'icône : place pour la flèche des saisons, épisodes décalés dessous.
        func rowLeading(nested: Bool) -> CGFloat {
            guard expandsSubfolders else { return 6 }
            return nested ? 40 : 22
        }

        /// Clic simple sur une saison : déplie / replie (sans ouvrir de colonne).
        @objc func singleClick(_ sender: Any?) {
            guard expandsSubfolders, let tv = tableView else { return }
            let row = tv.clickedRow
            guard row >= 0, row < items.count else { return }
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            guard flags.isDisjoint(with: [.command, .shift]) else { return }
            let url = items[row]
            if isExpandable(url) { toggleExpansion(of: url) }
        }

        private func reportPreferredWidth(maxText: CGFloat, maxDetail: CGFloat) {
            // Largeur fixée manuellement (poignée définie) : prime sur le
            // calcul auto, on la rejoue telle quelle.
            if let custom = customColumnWidth {
                onPreferredWidth(custom)
                tableView?.tableColumns.first?.width = custom
                if expandsSubfolders { tableView?.sizeLastColumnToFit() }
                return
            }
            let detailSpace = maxDetail > 0 ? maxDetail + 6 : 0
            // Largeur du scroller vertical (réservée en dehors de la colonne)
            let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 4

            // Largeur du contenu (colonne) : leading(6)+icon(16)+gap(6)+text+detail+trailing.
            // La marge finale couvre l'offset réel du détail (-20) + le gap (-6) + un petit
            // tampon, sinon le nom le plus long se fait tronquer de quelques pixels.
            let content = ceil(rowLeading(nested: false) + 16 + 6 + maxText + detailSpace + 12) + 22
            let columnWidth = max(content, 160)
            // Largeur totale du cadre = colonne + scroller (le scroller ne recouvre pas la colonne)
            let frameWidth  = columnWidth + scroller
            onPreferredWidth(frameWidth)
            // La colonne s'arrête avant le scroller.
            tableView?.tableColumns.first?.width = columnWidth
            if expandsSubfolders { tableView?.sizeLastColumnToFit() }
        }

        // MARK: DataSource

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        // Type-select : taper le début d'un nom saute au fichier correspondant.
        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard row >= 0, row < items.count else { return nil }
            return items[row].lastPathComponent
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id  = NSUserInterfaceItemIdentifier("cell")
            let url = items[row]

            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? NSTableCellView()
            cell.identifier = id

            // ImageView
            let iv: NSImageView
            if let existing = cell.imageView {
                iv = existing
            } else {
                iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleProportionallyDown
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 16),
                    iv.heightAnchor.constraint(equalToConstant: 16)
                ])
            }
            // Retrait (épisodes d'une saison dépliée) et flèche de dépliage.
            let iconLeading = cell.constraints.first {
                ($0.firstItem as? NSImageView) === iv && $0.firstAttribute == .leading
            }
            iconLeading?.constant = rowLeading(nested: isNested(url))
            let chevron: NSImageView
            if let existing = cell.viewWithTag(98) as? NSImageView {
                chevron = existing
            } else {
                chevron = NSImageView()
                chevron.tag = 98
                chevron.translatesAutoresizingMaskIntoConstraints = false
                chevron.imageScaling = .scaleProportionallyDown
                cell.addSubview(chevron)
                NSLayoutConstraint.activate([
                    chevron.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    chevron.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    chevron.widthAnchor.constraint(equalToConstant: 11),
                    chevron.heightAnchor.constraint(equalToConstant: 11)
                ])
            }
            let expandable = isExpandable(url)
            chevron.isHidden = !expandable
            if expandable {
                let open = expandedFolders.contains(Self.expansionKey(url))
                chevron.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right",
                                        accessibilityDescription: open ? "Replier" : "Déplier")
                chevron.contentTintColor = readableTextNSColor(forBgHex: theme.hexValue(for: colorThemeKey))
                    .withAlphaComponent(0.6)
            }

            if TimeMachineBackups.isSnapshotURL(url) {
                // Instantané non monté : aucune icône de fichier disponible,
                // on garde l'apparence d'un dossier.
                iv.image = NSWorkspace.shared.icon(for: .folder)
            } else {
                iv.image = thumbnailForImage(url) ?? NSWorkspace.shared.icon(forFile: url.path)
            }

            // Detail (valeur du critère de tri : date modifiée / créée / taille)
            let detail: NSTextField
            if let existing = cell.viewWithTag(99) as? NSTextField {
                detail = existing
            } else {
                detail = NSTextField()
                detail.tag           = 99
                detail.isBezeled     = false
                detail.drawsBackground = false
                detail.isEditable    = false
                detail.isSelectable  = false
                detail.alignment     = .right
                detail.font          = AppFont.nsFont(size: 10)
                detail.lineBreakMode = .byClipping
                detail.translatesAutoresizingMaskIntoConstraints = false
                detail.setContentHuggingPriority(.required, for: .horizontal)
                detail.setContentCompressionResistancePriority(.required, for: .horizontal)
                cell.addSubview(detail)
                NSLayoutConstraint.activate([
                    detail.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
                    detail.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }

            // TextField (non-éditable par défaut, éditable sur rename)
            let tf: NSTextField
            if let existing = cell.textField {
                tf = existing
            } else {
                tf = NSTextField()
                tf.isBezeled       = false
                tf.drawsBackground = false
                tf.isEditable      = false   // activé seulement lors du rename
                tf.isSelectable    = false
                tf.lineBreakMode   = .byTruncatingMiddle
                tf.font            = AppFont.nsFont(size: 13)
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.delegate        = self
                // Le nom se tronque en priorité ; la date à droite garde toute sa place
                tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
                cell.addSubview(tf)
                cell.textField = tf
                let nameLimit = tf.trailingAnchor.constraint(lessThanOrEqualTo: detail.leadingAnchor, constant: -6)
                nameLimit.identifier = "fileNameLimit"
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                    nameLimit,
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            tf.stringValue = url.lastPathComponent
            let textColor  = readableTextNSColor(forBgHex: theme.hexValue(for: colorThemeKey))
            tf.textColor   = textColor

            let showsSeriesArrow = supportsSeriesAction && SeriesFolderLookup.episodeTitle(for: url) != nil
            let move = showsSeriesArrow && pane.seriesMove?.episode.path == url.path ? pane.seriesMove : nil
            let actionCount = (showsSeriesArrow ? 1 : 0) + (move == nil ? 0 : 1)
            cell.constraints.first { $0.identifier == "fileNameLimit" }?.constant =
                -6 - CGFloat(actionCount) * Self.seriesButtonSpace
            updateSeriesButtons(in: cell, after: tf, showsArrow: showsSeriesArrow, move: move, color: textColor)

            detail.stringValue = detailString(for: url)
            detail.textColor   = textColor.withAlphaComponent(0.5)
            return cell
        }

        private func updateSeriesButtons(in cell: NSTableCellView, after name: NSTextField,
                                         showsArrow: Bool, move: SeriesMove?, color: NSColor) {
            let arrowTag = 100
            let moveTag = 101
            let existingArrow = cell.viewWithTag(arrowTag) as? NSButton
            let existingMove = cell.viewWithTag(moveTag) as? NSButton
            existingArrow?.isHidden = !showsArrow
            existingMove?.isHidden = move == nil
            guard showsArrow else { return }

            let arrow = existingArrow ?? makeSeriesButton(in: cell, after: name, tag: arrowTag,
                symbol: "arrow.right", identifier: "ouvrir-dossier-serie", action: #selector(openEpisodeSeries(_:)))
            let openLabel = "Ouvrir le dossier de la série à droite"
            arrow.toolTip = openLabel
            arrow.setAccessibilityLabel(openLabel)
            arrow.contentTintColor = color.withAlphaComponent(0.8)

            guard let move else { return }
            let confirmation = existingMove ?? makeSeriesButton(in: cell, after: arrow, tag: moveTag,
                symbol: "circle.fill", identifier: "deplacer-episode", action: #selector(confirmEpisodeMove(_:)))
            let folderName = move.folder.lastPathComponent
            let destination = SeasonFolders.isSeasonFolder(move.folder)
                ? "\(move.folder.deletingLastPathComponent().lastPathComponent) / \(folderName)" : folderName
            let moveLabel = "Déplacer l’épisode vers « \(destination) »"
            confirmation.toolTip = moveLabel
            confirmation.setAccessibilityLabel(moveLabel)
            confirmation.contentTintColor = .systemGreen
        }

        private func makeSeriesButton(in cell: NSTableCellView, after precedingView: NSView, tag: Int,
                                      symbol: String, identifier: String, action: Selector) -> NSButton {
            let button = NSButton()
            button.tag = tag
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.setAccessibilityIdentifier(identifier)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.target = self
            button.action = action
            cell.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: precedingView.trailingAnchor, constant: Self.seriesButtonGap),
                button.centerYAnchor.constraint(equalTo: precedingView.centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: Self.seriesButtonWidth),
                button.heightAnchor.constraint(equalToConstant: Self.seriesButtonWidth)
            ])
            return button
        }

        @objc private func openEpisodeSeries(_ sender: NSButton) {
            guard !sender.isHidden, supportsSeriesAction, let tableView,
                  let openSeries = pane.openSeriesOnRight else { return }
            let row = tableView.row(for: sender)
            guard items.indices.contains(row) else { return }
            let episode = items[row]
            pane.activate()
            cancelSeriesLookup()
            sender.isEnabled = false
            seriesLookup = Task { [weak self, weak sender] in
                defer { sender?.isEnabled = true }
                guard await openSeries(episode), !Task.isCancelled else { return }
                self?.selectRevealedEpisode(episode)
            }
        }

        @objc private func confirmEpisodeMove(_ sender: NSButton) {
            guard !sender.isHidden, supportsSeriesAction, let tableView,
                  let move = pane.seriesMove, let consume = pane.consumeSeriesMove else { return }
            let row = tableView.row(for: sender)
            guard items.indices.contains(row), items[row].path == move.episode.path, consume(move) else { return }
            pane.activate()
            onMove([move.episode], .cut, move.folder)
        }

        func refreshSeriesMove(previous: SeriesMove?) {
            guard supportsSeriesAction, previous != pane.seriesMove, let tableView else { return }
            let paths = Set([previous?.episode.path, pane.seriesMove?.episode.path].compactMap { $0 })
            let rows = IndexSet(items.indices.filter { paths.contains(items[$0].path) })
            guard !rows.isEmpty else { return }
            guard renameURL == nil else { deferredRowsUpdate = true; return }
            withoutSelectionCallbacks {
                tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
            }
        }

        func cancelSeriesLookup() {
            seriesLookup?.cancel()
        }

        /// Texte secondaire affiché à droite (date/taille), avec cache par chemin.
        private func detailString(for url: URL) -> String {
            if let presentation = rowPresentations[url.path] { return presentation.detail }
            let folder = Self.expansionKey(url.deletingLastPathComponent())
            return childPresentations[folder]?[url.path]?.detail ?? ""
        }

        nonisolated private static func preparePresentations(
            _ urls: [URL], field: SortField, measure: @Sendable (String, CGFloat) -> CGFloat,
            measuresWidths: Bool = true
        ) -> [String: ColumnRowPresentation] {
            // Chaque préparation possède son formateur : aucun état mutable partagé entre threads.
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .none
            var result: [String: ColumnRowPresentation] = [:]
            result.reserveCapacity(urls.count)
            for url in urls {
                let detail = computeDetailString(for: url, field: field, formatter: formatter)
                result[url.path] = ColumnRowPresentation(
                    detail: detail,
                    nameWidth: measuresWidths ? measure(url.lastPathComponent, 13) : 0,
                    detailWidth: measuresWidths && !detail.isEmpty ? measure(detail, 10) : 0)
            }
            return result
        }

        /// Calcule le texte de détail selon le critère de tri actif.
        nonisolated private static func computeDetailString(for url: URL, field: SortField, formatter: DateFormatter) -> String {
            switch field {
            case .dateModif:
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                return v?.contentModificationDate.map { formatter.string(from: $0) } ?? ""
            case .dateCreate:
                let v = try? url.resourceValues(forKeys: [.creationDateKey])
                return v?.creationDate.map { formatter.string(from: $0) } ?? ""
            case .dateAdded:
                let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey])
                return v?.addedToDirectoryDate.map { formatter.string(from: $0) } ?? ""
            case .lastOpened:
                if let date = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date {
                    return formatter.string(from: date)
                }
                return ""
            case .appCategory:
                if let categories = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemApplicationCategories") as? [String] {
                    return categories.first ?? ""
                }
                return ""
            case .size:
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if v?.isDirectory == true { return "" }
                return v?.fileSize.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? ""
            case .none, .name, .kind:
                return ""
            }
        }

        /// Renvoie l'aperçu en cache pour un fichier image, ou lance sa génération.
        private func thumbnailForImage(_ url: URL) -> NSImage? {
            guard Self.imageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            let key = url.path
            if let cached = thumbnailCache.object(forKey: key as NSString) { return cached }
            requestThumbnail(for: url, key: key)
            return nil
        }

        private func requestThumbnail(for url: URL, key: String) {
            guard !pendingThumbnails.contains(key) else { return }
            pendingThumbnails.insert(key)

            let scale = tableView?.window?.backingScaleFactor ?? 2
            let req = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 32, height: 32),
                scale: scale,
                representationTypes: .thumbnail
            )
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                let image = rep?.nsImage
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingThumbnails.remove(key)
                    guard let image else { return }
                    self.thumbnailCache.setObject(image, forKey: key as NSString)
                    if self.renameURL?.path == key {
                        self.deferredRowsUpdate = true
                        return
                    }
                    if let tv = self.tableView,
                       let row = self.items.firstIndex(where: { $0.path == key }),
                       row < tv.numberOfRows {
                        self.withoutSelectionCallbacks {
                            tv.reloadData(forRowIndexes: IndexSet(integer: row),
                                          columnIndexes: IndexSet(integer: 0))
                        }
                    }
                }
            }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = MiniFinderTableRowView()
            rowView.selectionColor = nsColor(fromHex: theme.hexValue(for: .selection)).withAlphaComponent(0.24)
            return rowView
        }

        // MARK: Sélection

        /// URLs actuellement sélectionnées dans la table.
        var selectedURLs: [URL] {
            guard let tv = tableView else { return [] }
            return tv.selectedRowIndexes.compactMap { idx in
                idx < items.count ? items[idx] : nil
            }
        }

        private func selectRevealedEpisode(_ episode: URL) {
            guard let row = items.firstIndex(of: episode) else { return }
            isSelectingRevealedEpisode = true
            defer { isSelectingRevealedEpisode = false }
            tableView?.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isReloading else { return }
            let urls = selectedURLs
            selection = urls.first
            onSelectionChanged(urls)
            // En multi-sélection (Shift/Cmd-click), on ne navigue pas — sinon
            // l'ajout d'un item à la sélection ouvre le 1er fichier en preview
            // ou pousse une nouvelle colonne, ce qui casse le geste utilisateur.
            guard !isSelectingRevealedEpisode, urls.count == 1, let first = urls.first else { return }
            // Une saison se déplie au clic (singleClick) : pas de colonne de plus.
            guard !isExpandable(first) else { return }
            onOpen(first)
        }

        // MARK: Double click

        @objc func doubleClick(_ sender: Any?) {
            guard let tv = tableView else { return }
            let row = tv.clickedRow
            guard row >= 0, row < items.count else { return }
            let url = items[row]
            guard !isExpandable(url) else { return }
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &d)
            // Une app est un bundle (donc « directory ») : un double-clic doit la LANCER,
            // pas naviguer dans son contenu. Les vrais dossiers ouvrent la colonne suivante.
            if d.boolValue && !url.isApplication { onOpen(url) } else { onDoubleOpen(url) }
        }

        // MARK: Drag source — supporte la multi-sélection

        private static let internalDragType = NSPasteboard.PasteboardType("com.remyj.MiniFinder.internalDrag")

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let url  = items[row]
            let item = NSPasteboardItem()
            item.setData(url.dataRepresentation,      forType: .fileURL)
            item.setString(url.path,                  forType: .string)
            item.setString(url.absoluteString,        forType: NSPasteboard.PasteboardType("public.url"))
            // Marqueur interne : distingue un glisser MiniFinder d'un glisser
            // venu du Finder (pour lequel on ne doit jamais déplacer la source).
            item.setData(Data(), forType: Self.internalDragType)
            return item
        }

        /// Quand le drag démarre sur une ligne sélectionnée, on inclut toute la sélection.
        func tableView(_ tableView: NSTableView,
                       draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint,
                       forRowIndexes rowIndexes: IndexSet) {
            // NSTableView gère déjà le multi-drag via selectedRowIndexes — pas d'action supplémentaire.
        }

        // MARK: - Dossier à ressort (spring loading)

        /// Ouverture à ressort façon Finder : quand un drag stationne au moins
        /// 0,6 s sur une ligne dossier, celle-ci s'ouvre (la colonne suivante
        /// apparaît) pendant que le drag continue. Un autre survol annule et
        /// reprogramme le compte à rebours.
        private var springOpenWork: DispatchWorkItem?

        func scheduleSpringOpen(row: Int) {
            cancelSpringOpen()
            guard row >= 0, row < items.count, items[row].isBrowsableDirectory else { return }
            let targetURL   = items[row]
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.items.indices.contains(row), self.items[row].path == targetURL.path else { return }
                self.springOpenWork = nil
                self.onSpringOpen(self.columnIndex, targetURL)
            }
            springOpenWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }

        func cancelSpringOpen() {
            springOpenWork?.cancel()
            springOpenWork = nil
        }

        // MARK: Drop destination

        func fileDropOperation(for info: NSDraggingInfo) -> NSDragOperation {
            guard info.draggingPasteboard.canReadItem(withDataConformingToTypes: [UTType.fileURL.identifier]) else {
                return []
            }
            let offered = info.draggingSourceOperationMask
            let internalDrag = info.draggingSource != nil &&
                info.draggingPasteboard.availableType(from: [Self.internalDragType]) != nil
            if internalDrag, offered.contains(.move), !NSEvent.modifierFlags.contains(.option) {
                return .move
            }
            return offered.intersection(.copy)
        }

        func tableView(_ tableView: NSTableView,
                       validateDrop info: NSDraggingInfo,
                       proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            let operation = fileDropOperation(for: info)
            guard !operation.isEmpty else {
                cancelSpringOpen()
                return []
            }
            // Dépose « sur » une ligne seulement quand elle est un vrai dossier
            // (les apps sont des bundles : un drop dessus doit rester dans le
            // dossier de la colonne). Sinon la cible reste le dossier courant.
            if row >= 0, row < items.count, items[row].isBrowsableDirectory {
                tableView.setDropRow(row, dropOperation: .on)
                // Dossier à ressort : le drag stationne sur un dossier → programmé.
                scheduleSpringOpen(row: row)
            } else {
                // Hors dossier : le compte à rebours en cours est annulé.
                cancelSpringOpen()
            }
            return operation
        }

        func tableView(_ tableView: NSTableView,
                       acceptDrop info: NSDraggingInfo,
                       row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            cancelSpringOpen()
            let target = dropOperation == .on && items.indices.contains(row) && items[row].isBrowsableDirectory
                ? items[row] : directory
            return acceptFileDrop(info, into: target)
        }

        private func draggedFileURLs(_ info: NSDraggingInfo) -> [URL] {
            info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }

        func acceptTrashDrop(_ info: NSDraggingInfo) -> Bool {
            guard fileDropOperation(for: info) == .move else { return false }
            let urls = draggedFileURLs(info)
            guard !urls.isEmpty else { return false }
            onDelete(urls)
            return true
        }

        func acceptFileDrop(_ info: NSDraggingInfo, into target: URL) -> Bool {
            let operation = fileDropOperation(for: info)
            guard !operation.isEmpty else { return false }
            let urls = draggedFileURLs(info)
            guard !urls.isEmpty else { return false }
            // Une source en lecture seule reste copiable.
            let move = operation == .move && urls.allSatisfy {
                FileManager.default.isWritableFile(atPath: $0.deletingLastPathComponent().path)
            }
            onMove(urls, move ? .cut : .copy, target)
            return true
        }

        // MARK: Context menu

        /// Items ciblés par le menu : la sélection entière si le clic droit est dans la sélection,
        /// sinon uniquement la ligne cliquée (comportement identique au Finder).
        private func menuTargetURLs(_ sender: Any? = nil) -> [URL] {
            if let item = sender as? NSMenuItem, let captured = item.representedObject as? [URL] {
                let visiblePaths = Set(items.map(\.path))
                return captured.filter { visiblePaths.contains($0.path) }
            }
            guard let tv = tableView else { return [] }
            let clicked = tv.clickedRow
            guard clicked >= 0, clicked < items.count else { return [] }

            let clickedURL = items[clicked]
            let sel = selectedURLs

            // Si la ligne cliquée fait partie de la sélection, on opère sur toute la sélection
            if sel.contains(clickedURL) { return sel }
            // Sinon, uniquement l'item sous le curseur
            return [clickedURL]
        }

        private func openWithParent(of menu: NSMenu?) -> NSMenuItem? {
            guard let menu else { return nil }
            return menu.supermenu?.items.first {
                $0.submenu === menu && $0.action == #selector(menuOpenWith(_:))
            }
        }

        @objc func menuOpenWith(_ sender: NSMenuItem) {
            FileOpening.chooseApplication(for: menuTargetURLs(openWithParent(of: sender.menu) ?? sender))
        }

        @objc private func menuOpenWithApplication(_ sender: NSMenuItem) {
            guard let application = sender.representedObject as? URL,
                  let parent = openWithParent(of: sender.menu) else { return }
            FileOpening.open(menuTargetURLs(parent), with: application)
        }

        private func updateOpenWithMenu(_ menu: NSMenu, parent: NSMenuItem) {
            let applications = FileOpening.applications(for: menuTargetURLs(parent))
            menu.removeAllItems()
            for application in applications {
                let item = menu.addItem(withTitle: application.title,
                                        action: #selector(menuOpenWithApplication(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = application.url
            }
            if !applications.isEmpty { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Autre…", action: #selector(menuOpenWith(_:)), keyEquivalent: "").target = self
        }

        @objc func menuCopy(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            if !urls.isEmpty { onCopy(urls) }
        }

        @objc func menuCut(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            if !urls.isEmpty { onCut(urls) }
        }

        @objc func menuCopyPath(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            guard !urls.isEmpty else { return }
            let paths = urls.map(\.path).joined(separator: "\n")
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(paths, forType: .string)
        }

        @objc func menuPaste(_ sender: Any?) { onPaste(directory) }

        @objc func menuUndo(_ sender: Any?) { onUndo() }
        @objc func menuRedo(_ sender: Any?) { onRedo() }

        @objc func menuNewFolder(_ sender: Any?) {
            var finalURL = directory.appendingPathComponent("Sans titre", isDirectory: true)
            var counter  = 2
            while FileManager.default.fileExists(atPath: finalURL.path) {
                finalURL = directory.appendingPathComponent("Sans titre \(counter)", isDirectory: true)
                counter += 1
            }
            // createDirectory peut être lent sur un montage SMB → hors thread
            // principal, puis renommage inline APRÈS le chargement réel de la
            // table (via le callback de reload — corrige la course où l'éditeur
            // inline s'ouvrait avant que les items soient chargés).
            DispatchQueue.global(qos: .utility).async {
                do {
                    try FileManager.default.createDirectory(at: finalURL, withIntermediateDirectories: false)
                } catch {
                    DispatchQueue.main.async { NSAlert(error: error).runModal() }
                    return
                }
                DispatchQueue.main.async {
                    guard self.directory.path == finalURL.deletingLastPathComponent().path else { return }
                    self.reload(directory: self.directory) {
                        self.startInlineRename(url: finalURL)
                    }
                }
            }
        }

        @objc func menuRename(_ sender: Any?) {
            if let u = menuTargetURLs(sender).first { startInlineRename(url: u) }
        }

        // MARK: - Inline rename

        var renameURL: URL?
        private var renameEditor: NSTextField?
        private var isCommitting = false

        func startInlineRename(url: URL, attempt: Int = 0) {
            guard renameURL == nil, let tv = tableView,
                  let row = items.firstIndex(where: { $0.path == url.path }) else { return }

            // Sélection + défilement AVANT de récupérer la vue : la ligne
            // nouvellement créée peut ne pas encore avoir de cellule.
            withoutSelectionCallbacks {
                tv.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            tv.scrollRowToVisible(row)
            tv.layoutSubtreeIfNeeded()

            guard let cell = tv.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let label = cell.textField else {
                // La vue de ligne n'est pas encore prête (reload asynchrone) :
                // quelques reprises courtes, puis abandon silencieux.
                if attempt < 6 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        self.startInlineRename(url: url, attempt: attempt + 1)
                    }
                }
                return
            }

            renameURL = items[row]
            selection = items[row]

            // Crée un NSTextField éditable positionné sur le label
            let editor = NSTextField(frame: label.frame)
            editor.stringValue     = url.lastPathComponent
            editor.font            = label.font
            editor.textColor       = NSColor.labelColor
            editor.backgroundColor = NSColor.textBackgroundColor
            editor.isBezeled       = true
            editor.bezelStyle      = .roundedBezel
            editor.isEditable      = true
            editor.isSelectable    = true
            editor.cell?.isScrollable  = true
            editor.cell?.wraps         = false
            editor.translatesAutoresizingMaskIntoConstraints = false
            editor.target = self
            editor.action = #selector(renameCommit(_:))
            editor.delegate = self

            label.isHidden = true
            cell.addSubview(editor)
            NSLayoutConstraint.activate([
                editor.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: -2),
                editor.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                editor.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])

            renameEditor = editor
            cell.window?.makeFirstResponder(editor)

            // Sélectionne sans l'extension
            DispatchQueue.main.async {
                let name = url.lastPathComponent
                let ext  = url.pathExtension
                let end  = ext.isEmpty ? name.count : name.count - ext.count - 1
                editor.currentEditor()?.selectedRange = NSRange(location: 0, length: max(0, end))
            }
        }

        @objc private func renameCommit(_ sender: NSTextField) {
            commitRename(newName: sender.stringValue)
        }

        private func commitRename(newName: String) {
            guard !isCommitting else { return }
            isCommitting = true
            defer { isCommitting = false }

            guard let url = renameURL else { return }
            removeRenameEditor()
            defer { resumeRowsAfterRename() }

            let name = newName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name != url.lastPathComponent else { return }
            let dest = url.deletingLastPathComponent().appendingPathComponent(name)
            // moveItem peut être lent sur un montage SMB → hors thread principal.
            DispatchQueue.global(qos: .utility).async {
                do {
                    try FileManager.default.moveItem(at: url, to: dest)
                } catch {
                    DispatchQueue.main.async { NSAlert(error: error).runModal() }
                }
                DispatchQueue.main.async { self.reload(directory: self.directory) }
            }
        }

        private func removeRenameEditor() {
            renameURL = nil
            let editor = renameEditor
            renameEditor = nil
            (editor?.superview as? NSTableCellView)?.textField?.isHidden = false
            editor?.removeFromSuperview()
        }

        private func resumeRowsAfterRename() {
            // Même sans rendu différé, un filtre peut encore être en vol.
            // Ses rappels sont consommés uniquement après publication des lignes.
            applyFilter()
        }

        // Return → commit, Escape → annule
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                commitRename(newName: (control as? NSTextField)?.stringValue ?? "")
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                removeRenameEditor()
                resumeRowsAfterRename()
                return true
            }
            return false
        }

        // Commit si perte de focus
        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField, field === renameEditor else { return }
            commitRename(newName: field.stringValue)
        }


        @objc func menuDelete(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            if !urls.isEmpty { onDelete(urls) }
        }

        @objc func menuDeleteImmediately(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            if !urls.isEmpty { onDeleteImmediately(urls) }
        }

        @objc func menuColorPick(_ sender: Any?) {
            let key = colorThemeKey
            BackgroundColorPicker.shared.present(initialColor: theme.color(for: key)) { [weak self] hex in
                guard let self else { return }

                // Fond AppKit immédiat
                self.scrollView?.drawsBackground = self.theme.listsDrawBackground
                self.scrollView?.backgroundColor = self.theme.appKitBackgroundColor(for: key)
                (self.tableView as? KeyAwareTableView)?.stripeColor = RowStripes.color(forBackgroundHex: hex)

                // Texte des cellules visibles mis à jour directement (pas de reloadData)
                let textColor = self.readableTextNSColor(forBgHex: hex)
                if let tv = self.tableView {
                    for row in 0..<tv.numberOfRows {
                        if let cell = tv.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView {
                            cell.textField?.textColor = textColor
                        }
                    }
                }

                // Persistance synchrone — évite la course avec updateNSView
                self.theme.applyHex(hex, for: key)
            }
        }

        /// Calcule la couleur de texte lisible sur un fond donné (luminance).
        func readableTextNSColor(forBgHex hex: String) -> NSColor {
            let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            var v: UInt64 = 0
            Scanner(string: s).scanHexInt64(&v)
            let r = Double((v >> 16) & 0xff) / 255
            let g = Double((v >>  8) & 0xff) / 255
            let b = Double( v        & 0xff) / 255
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            return lum > 0.55
                ? NSColor(deviceWhite: 0.10, alpha: 1)   // fond clair → texte sombre
                : NSColor(deviceWhite: 0.94, alpha: 1)   // fond sombre → texte clair
        }

        func nsColor(fromHex hex: String) -> NSColor {
            let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            var v: UInt64 = 0
            Scanner(string: s).scanHexInt64(&v)
            let r = CGFloat((v >> 16) & 0xff) / 255.0
            let g = CGFloat((v >>  8) & 0xff) / 255.0
            let b = CGFloat( v        & 0xff) / 255.0
            return NSColor(colorSpace: .sRGB, components: [r, g, b, 1.0], count: 4)
        }

        @objc func menuToggleHidden(_ sender: Any?) {
            Self.toggleHiddenFiles()
        }

        // ── Features distinctives (déclenchées via NotificationCenter) ──────────

        @objc func menuRenameMedia(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            guard !urls.isEmpty else { return }
            pane.post(.renameMediaRequested, userInfo: ["urls": urls])
        }

        @objc func menuBatchRename(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            guard !urls.isEmpty else { return }
            pane.post(.batchRenameRequested, userInfo: ["urls": urls])
        }

        @objc func menuAnalyzeDisk(_ sender: Any?) {
            pane.post(.analyzeDiskRequested, userInfo: ["url": menuTargetDirectory(sender)])
        }

        @objc func menuCompareFolder(_ sender: Any?) {
            pane.post(.compareFolderRequested, userInfo: ["url": menuTargetDirectory(sender)])
        }

        @objc func menuCompress(_ sender: Any?) {
            let urls = menuTargetURLs(sender)
            guard !urls.isEmpty else { return }
            pane.post(.compressRequested, userInfo: ["urls": urls])
        }

        /// Dossier ciblé : l'élément cliqué si c'est un dossier, sinon le dossier de la colonne.
        private func menuTargetDirectory(_ sender: Any?) -> URL {
            if let clicked = menuTargetURLs(sender).first, clicked.isBrowsableDirectory { return clicked }
            return directory
        }

        @objc func menuOrganize(_ sender: Any?) {
            guard let window = tableView?.window, window.attachedSheet == nil else { return }
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                                styleMask: [.titled], backing: .buffered, defer: false)
            panel.title = "Organiser le menu"
            panel.isReleasedWhenClosed = false
            panel.appearance = window.effectiveAppearance
            let editor = ContextMenuOrderEditor(order: ContextMenuOrder(defaults: pane.defaults)) { [weak window, weak panel] in
                guard let panel else { return }
                window?.endSheet(panel)
                panel.close()
            }
            panel.contentView = NSHostingView(rootView: editor)
            window.beginSheet(panel)
        }

        // Met à jour la coche « fichiers cachés » + le « dernier vol » des
        // entrées Annuler/Rétablir à chaque ouverture du menu.
        func menuNeedsUpdate(_ menu: NSMenu) {
            if let parent = openWithParent(of: menu) {
                updateOpenWithMenu(menu, parent: parent)
                return
            }
            // La préférence est commune aux deux panneaux et relue à chaque ouverture.
            ContextMenuOrder(defaults: pane.defaults).apply(to: menu)
            // L'action garde les fichiers du clic même si les lignes bougent
            // pendant que le menu est ouvert.
            let targets = menuTargetURLs()
            for item in menu.items where !item.isSeparatorItem {
                item.representedObject = targets
            }
            if let item = menu.items.first(where: { $0.action == #selector(menuOpenWith(_:)) }) {
                item.isHidden = !FileOpening.canOpen(targets)
            }
            if let item = menu.items.first(where: { $0.action == #selector(menuToggleHidden(_:)) }) {
                item.state = UserDefaults.standard.bool(forKey: Self.showHiddenKey) ? .on : .off
            }
            if let item = menu.items.first(where: { $0.action == #selector(menuCompress(_:)) }) {
                item.title = targets.count == 1
                    ? "Compresser \"\(targets[0].lastPathComponent)\"…"
                    : "Compresser \(targets.count) éléments…"
            }
            if let item = menu.items.first(where: { $0.action == #selector(menuUndo(_:)) }) {
                item.title = undoLabelProvider().map { "Annuler \($0.lowercased())" } ?? "Annuler"
            }
            if let item = menu.items.first(where: { $0.action == #selector(menuRedo(_:)) }) {
                item.title = redoLabelProvider().map { "Rétablir \($0.lowercased())" } ?? "Rétablir"
            }
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem.action {
            case #selector(menuNewFolder(_:)):
                return true
            case #selector(menuUndo(_:)):
                return undoLabelProvider() != nil
            case #selector(menuRedo(_:)):
                return redoLabelProvider() != nil
            case #selector(menuPaste(_:)):
                return canPaste()
            case #selector(menuCopy(_:)), #selector(menuCut(_:)), #selector(menuDelete(_:)),
                 #selector(menuCopyPath(_:)), #selector(menuCompress(_:)), #selector(menuDeleteImmediately(_:)):
                return !menuTargetURLs(menuItem).isEmpty
            case #selector(menuRename(_:)):
                return menuTargetURLs(menuItem).count == 1
            case #selector(menuBatchRename(_:)):
                return !menuTargetURLs(menuItem).isEmpty
            case #selector(menuColorPick(_:)):
                menuItem.title = "Couleur de fond \(colorThemeKey.displayName.lowercased())…"
                return true
            default:
                return true
            }
        }
    }
}
