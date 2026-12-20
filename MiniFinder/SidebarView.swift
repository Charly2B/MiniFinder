import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SidebarView: View {
    /// Dossiers dépliés de l'arbre (volumes, raccourcis, partages NAS montés).
    @ObservedObject private var tree = SidebarTreeStore.shared
    @Environment(\.sidebarTreeScope) private var scope
    private enum MovableSection: String, CaseIterable, Identifiable {
        case favorites, shortcuts, volumes
        var id: String { rawValue }
        var title: String {
            switch self {
            case .favorites: return "FAVORIS"
            case .shortcuts: return "RACCOURCIS"
            case .volumes: return "VOLUMES"
            }
        }
    }

    @EnvironmentObject var theme: ThemeStore
    @EnvironmentObject private var transferProgress: FileTransferProgress
    @ObservedObject private var ejector = SidebarVolumeEjector.shared
    @State private var ejectError: String?

    @Binding var rootURL: URL
    @Binding var nasRootURL: URL?
    @Binding var nasResetToken: UUID
    @Binding var mode: BrowserMode

    @State private var mountedVolumes: [URL] = []
    @StateObject private var discovery = NetworkDiscovery()

    @AppStorage("sidebar.hidden")        private var hiddenJSON:        String = "{}"
    @AppStorage("sidebar.order")         private var orderJSON:         String = "{}"
    @AppStorage("sidebar.customFolders") private var customFoldersJSON: String = "[]"
    @AppStorage("sidebar.favoriteFolders") private var favoriteFoldersJSON: String = "[]"
    @AppStorage("sidebar.homeNameVersion") private var homeNameVersion = 0
    @AppStorage("sidebar.iconSize")      private var iconSize:          Double = 22
    @AppStorage("sidebar.selectedVolumes") private var selectedVolumesJSON: String?
    @AppStorage("sidebar.sectionOrder") private var sectionOrderJSON: String = "[\"favorites\",\"shortcuts\",\"volumes\"]"

    @State private var showSizeSlider: Bool = false
    @State private var showVolumeManager: Bool = false

    @AppStorage("sidebar.fontFamily") private var fontName: String = "system"   // nouvelle clé : l’ancienne gardait Avenir

    // Taille du label synchronisée avec le slider d'icônes (base 13 pt à iconSize 22)
    private var labelFontSize: CGFloat { 13 * CGFloat(iconSize) / 22 }

    // Fontes proposées dans la sidebar ("system" = fonte système fine)
    private static let fontOptions: [(id: String, name: String)] = [
        ("system",               "Système"),
        ("AvenirNext-UltraLight", "Avenir Next"),
        ("HelveticaNeue-Thin",   "Helvetica Neue"),
        ("GillSans-Light",       "Gill Sans"),
        ("Optima-Regular",       "Optima"),
        ("Baskerville",          "Baskerville"),
    ]

    /// Fonte appliquée aux libellés de la sidebar, à la taille synchronisée.
    private var labelFont: Font {
        fontName == "system"
            ? .system(size: labelFontSize, weight: .light)
            : .custom(fontName, size: labelFontSize)
    }

    /// Nom affichable de la fonte sélectionnée.
    private var currentFontName: String {
        Self.fontOptions.first { $0.id == fontName }?.name ?? "Système"
    }

    @State private var isDropTargetSidebar: Bool = false
    @State private var hostWindow: NSWindow?
    @State private var heightFitterID = UUID()
    @State private var hostProbe: NSView?

    /// Bandes alternées (`RowStripes`) : teinte lisible sur le fond de la barre latérale.
    private var stripeColor: Color { Color(nsColor: RowStripes.color(forBackgroundHex: theme.hexValue(for: .sidebarBg))) }

    private func fitWindowHeight() {
        guard tree.toggledRecently, let probe = hostProbe, let window = probe.window,
              let table = SidebarWindowHeightFitter.sidebarTable(near: probe),
              let scroll = table.enclosingScrollView else { return }
        let rows = table.numberOfRows
        let content = (rows > 0 ? table.rect(ofRow: rows - 1).maxY : 0) + scroll.contentInsets.top + scroll.contentInsets.bottom
        SidebarWindowHeightFitter.shared.report(contentHeight: content, visibleHeight: scroll.contentView.bounds.height,
                                                from: heightFitterID, in: window)
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 14) {
            sidebarList.floatingCard(theme: theme)
            sizeControlBar.floatingCard(theme: theme)
        }
        .alert("Éjection impossible", isPresented: Binding(get: { ejectError != nil }, set: { if !$0 { ejectError = nil } })) {
            Button("OK", role: .cancel) { ejectError = nil }
        } message: { Text(ejectError ?? "") }
    }

    private var selection: SidebarSelection {
        SidebarSelection(mode: mode, root: rootURL, share: nasRootURL)
    }

    private var sidebarList: some View {
        ZStack {
            SidebarDropReceiver(isTargeted: $isDropTargetSidebar) { url in acceptIfDirectory(url, section: .shortcuts) }
                .allowsHitTesting(false)

            List {
                ForEach(movableSections) { section in movableSection(section) }

                Section {
                    if orderedNAS.isEmpty {
                        Text("Aucun NAS détecté")
                            .foregroundStyle(theme.sidebarText.opacity(0.35))
                            .font(.app(size: 11, design: .monospaced))
                            .padding(.vertical, 4)
                    } else {
                        // Une ligne de liste par NAS : parité donnée par le rang.
                        ForEach(Array(orderedNAS.enumerated()), id: \.element.id) { index, nas in
                            nasRow(nas).stripedRows(stripeColor, firstTinted: index.isMultiple(of: 2))
                        }
                    }
                } header: { framedHeader(sidebarSectionHeader("NAS")) }

            }
            .environment(\.sidebarSelection, selection)
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            // Arbre déplié qui ne tient plus : la fenêtre grandit (et revient en repliant).
            // Mesure sur les lignes réelles de la colonne de gauche : la liste remplit toujours la
            // hauteur visible, sa taille de contenu ne baisse donc jamais au repliage.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in fitWindowHeight() }
            .onChange(of: tree.expanded) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { fitWindowHeight() } }
            .background(WindowReader { hostProbe = $0; hostWindow = $0.window })
            .onDisappear { SidebarWindowHeightFitter.shared.forget(heightFitterID, in: hostWindow) }
            .background {
                ThemeSurfaceBackground(theme: theme, key: .sidebarBg)
            }
            .contextMenu {
                Button("Couleur de fond…") {
                    BackgroundColorPicker.shared.present(initialColor: theme.sidebarBackground) { hex in
                        theme.applyHex(hex, for: .sidebarBg)
                    }
                }
            }
            .onAppear {
                // Une sélection vide est un choix ; seule l’absence de clé déclenche la migration.
                if selectedVolumesJSON == nil { selectedVolumesJSON = volumeSelection.json }
                if homeNameVersion == 0 {
                    unhide(Favorite.home.rawValue, in: "favorites")
                    homeNameVersion = 1
                }
                reloadMountedVolumes()
                discovery.start()
            }
            .onDisappear { discovery.stop() }
            .onChange(of: discovery.nas.map(\.connectionHost)) { _, _ in refreshNASMounts() }
            .onChange(of: ejector.isEjecting) { _, ejecting in
                if !ejecting { reloadMountedVolumes() }
            }
            // Volumes : rafraîchit la section dès que macOS monte, démonte ou
            // renomme un volume (l'ancien reload à l'apparition seule faisait
            // apparaître un montage avec du retard, voire jamais).
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didMountNotification)) { _ in reloadMountedVolumes() }
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didUnmountNotification)) { _ in reloadMountedVolumes() }
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in reloadMountedVolumes() }

            if isDropTargetSidebar {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08).cornerRadius(10))
                    .padding(6).allowsHitTesting(false)
                    .overlay(alignment: .bottom) {
                        Label("Ajouter aux raccourcis", systemImage: "plus.circle.fill")
                            .font(.app(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.bottom, 14).allowsHitTesting(false)
                    }
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isDropTargetSidebar)
    }

    // MARK: - Sections déplaçables

    private var movableSections: [MovableSection] {
        guard let data = sectionOrderJSON.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String].self, from: data) else {
            return MovableSection.allCases
        }
        let saved = raw.compactMap { MovableSection(rawValue: $0) }
        return saved + MovableSection.allCases.filter { !saved.contains($0) }
    }

    @ViewBuilder
    private func movableSection(_ section: MovableSection) -> some View {
        switch section {
        case .favorites:
            VStack(alignment: .leading, spacing: 2) {
                pinnedSectionHeader(section)
                ForEach(orderedFavorites, id: \.self) { item in
                    if Favorite(rawValue: item) != nil {
                        favRow(item).stripeRow()
                    } else {
                        customRow(item, section: .favorites)
                    }
                }
            }
            .stripedRows(stripeColor)
        case .shortcuts:
            VStack(alignment: .leading, spacing: 2) {
                pinnedSectionHeader(section)
                if orderedCustomFolders.isEmpty {
                    Text("Glisse un dossier ici").foregroundStyle(theme.sidebarText.opacity(0.35))
                        .font(.app(size: 11, design: .monospaced)).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(SidebarSectionDropTarget(section: section.rawValue) { acceptIfDirectory($0, section: section) })
                } else {
                    ForEach(orderedCustomFolders, id: \.self) { path in customRow(path) }
                }
            }
            .stripedRows(stripeColor)
        case .volumes:
            VStack(alignment: .leading, spacing: 2) {
                movableHeader(section)
                if orderedVolumes.isEmpty {
                    Text("Aucun volume monté").foregroundStyle(theme.sidebarText.opacity(0.35))
                        .font(.app(size: 11, design: .monospaced)).padding(.vertical, 4)
                } else {
                    ForEach(orderedVolumes, id: \.lastPathComponent) { url in volumeRow(url) }
                }
            }
            .stripedRows(stripeColor)
        }
    }

    private func pinnedSectionHeader(_ section: MovableSection) -> some View {
        movableHeader(section)
            .modifier(SidebarSectionDropTarget(section: section.rawValue) { acceptIfDirectory($0, section: section) })
    }

    private func movableHeader(_ section: MovableSection) -> some View {
        framedHeader(HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal").font(.app(size: 9)).foregroundStyle(headerAccent.opacity(0.7))
            sidebarSectionHeader(section.title)
        })
        .contentShape(Rectangle())
        .contextMenu {
            Button("Mettre en haut") {
                var order = movableSections.map(\.rawValue)
                guard let index = order.firstIndex(of: section.rawValue), index > 0 else { return }
                let item = order.remove(at: index)
                order.insert(item, at: 0)
                saveSectionOrder(order)
            }
            Button("Monter") {
                var order = movableSections.map(\.rawValue)
                guard let index = order.firstIndex(of: section.rawValue), index > 0 else { return }
                order.swapAt(index, index - 1)
                saveSectionOrder(order)
            }
            Button("Descendre") {
                var order = movableSections.map(\.rawValue)
                guard let index = order.firstIndex(of: section.rawValue), index + 1 < order.count else { return }
                order.swapAt(index, index + 1)
                saveSectionOrder(order)
            }
        }
    }

    private func moveSection(source: String, before target: String) {
        var order = movableSections.map(\.rawValue)
        guard let sourceIndex = order.firstIndex(of: source),
              let targetIndex = order.firstIndex(of: target),
              sourceIndex != targetIndex else { return }
        let item = order.remove(at: sourceIndex)
        let adjustedTarget = sourceIndex < targetIndex ? targetIndex - 1 : targetIndex
        order.insert(item, at: adjustedTarget)
        saveSectionOrder(order)
    }

    private func saveSectionOrder(_ order: [String]) {
        guard let data = try? JSONEncoder().encode(order),
              let json = String(data: data, encoding: .utf8) else { return }
        sectionOrderJSON = json
    }

    // MARK: - Header de section

    /// Icônes au trait d'une seule teinte (maquette validée le 11/12/2026) : elles remplacent
    /// les icônes colorées / personnalisées d'origine. Taille suivant le curseur de la barre.
    static let lineIconColor = Color(hex: "#9FB4CF")

    private func lineIcon(_ symbol: String) -> some View {
        let scale = CGFloat(iconSize) / 22
        return Image(systemName: symbol)
            .font(.system(size: 15 * scale, weight: .regular))
            .foregroundStyle(Self.lineIconColor)
            .frame(width: 26 * scale, height: 24 * scale)
    }

    /// Dossier de la section Raccourcis : picto d'après son nom, dossier sinon.
    static func folderSymbol(_ name: String) -> String {
        let n = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if n.contains("download") { return "arrow.down.circle" }
        if ["serie", "film", "movie", "video"].contains(where: n.contains) { return "film" }
        if n == "tnt" || n.contains("tele") || n == "tv" { return "antenna.radiowaves.left.and.right" }
        if n.contains("mac") { return "desktopcomputer" }
        return "folder"
    }

    /// Volume : disque interne, sauvegarde, SSD/NVMe ou disque externe, d'après son nom
    /// (pas de lecture disque pendant le rendu).
    static func volumeSymbol(_ url: URL) -> String {
        if url.path == "/" { return "internaldrive" }
        let n = url.lastPathComponent.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if ["sauvegarde", "backup", "time machine"].contains(where: n.contains) { return "clock.arrow.circlepath" }
        if n.contains("nvme") || n.contains("ssd") { return "memorychip" }
        return "externaldrive"
    }

    /// Couleur d'accent du style (dorée en Cinémathèque), sinon celle de la sélection.
    private var headerAccent: Color { theme.activeStyle?.ficheAccent(default: theme.selection) ?? theme.selection }

    private func sidebarSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.app(size: 10, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(headerAccent)
            .textCase(nil)
    }

    /// Titre de section en bandeau encadré pleine largeur (choix « A » du 11/12/2026) :
    /// les titres ressortent entre les bandes alternées des entrées.
    private func framedHeader(_ content: some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(headerAccent.opacity(0.14), in: shape)
            .overlay(shape.strokeBorder(headerAccent.opacity(0.55), lineWidth: 1))
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    // MARK: - Barre de contrôle taille icônes

    private var sizeControlBar: some View {
        VStack(spacing: 0) {
            if showSizeSlider {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.minus")
                        .font(.app(size: 11))
                        .foregroundStyle(.secondary)
                    Slider(value: $iconSize, in: 18...48, step: 2)
                        .controlSize(.mini)
                    Image(systemName: "photo.badge.plus")
                        .font(.app(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        iconSize = 28
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.app(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Réinitialiser")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .transition(.move(edge: .bottom).combined(with: .opacity))

                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "textformat")
                        .font(.app(size: 11))
                        .foregroundStyle(.secondary)
                    Menu {
                        ForEach(Self.fontOptions, id: \.id) { opt in
                            Button {
                                fontName = opt.id
                            } label: {
                                HStack {
                                    Text(opt.name)
                                    if fontName == opt.id {
                                        Spacer()
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(currentFontName)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.app(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        .font(.app(size: 11))
                    }
                    .menuStyle(.borderlessButton)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                Divider()
            }
            HStack {
                Spacer()
                Button {
                    withAnimation(.spring(duration: 0.2)) { showSizeSlider.toggle() }
                } label: {
                    Image(systemName: showSizeSlider ? "chevron.down.circle.fill" : "rectangle.3.group")
                        .font(.app(size: 13))
                        .foregroundStyle(showSizeSlider ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
                .help("Taille des icônes")
            }
            .frame(height: 26) // Même hauteur que la barre du bas du navigateur.
            .background {
                ThemeSurfaceBackground(theme: theme, key: .sidebarBg)
            }
        }
    }

    // MARK: - favRow

    private func favRow(_ title: String) -> some View {
        let favorite = Favorite(rawValue: title)
        let folder = favorite.flatMap(favoriteFolder)
        let selected = folder.map(selection.matchesFolder) ?? (favorite == .allApps && selection.matchesAllApps)
        let destination: SidebarFolderDropTarget.Destination? = switch favorite {
        case .trash: .trash
        case .network, .allApps, nil: nil
        default: folder.map(SidebarFolderDropTarget.Destination.folder)
        }
        return Button {
            if let folder {
                openInColumns(folder)
            } else if favorite == .allApps {
                clearRight()
                mode = .allApps
            }
        } label: {
            HStack(spacing: 8) {
                lineIcon(favorite?.lineSymbol ?? "folder")
                Text(favorite == .home ? NSUserName() : title)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: title, items: orderedFavorites, section: "favorites")
                Divider()
                Button("Retirer de la liste") { hide(title, in: "favorites") }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sidebarSelectionHighlight(selected)
        .modifier(SidebarFolderDropTarget(destination: destination))
    }

    // MARK: - customRow

    private func customRow(_ path: String, section: MovableSection = .shortcuts) -> some View {
        let url  = URL(fileURLWithPath: path, isDirectory: true)
        let name = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
        let selected = selection.matchesFolder(url)
        return VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 2) {
            SidebarDisclosure(expanded: tree.isExpanded(scope + SidebarTreeStore.key(url)), color: theme.sidebarText) { tree.toggle(scope + SidebarTreeStore.key(url)) }
            Button {
            clearRight(); rootURL = url.normalized; mode = .filesystem
        } label: {
            HStack(spacing: 8) {
                lineIcon(Self.folderSymbol(name))
                Text(name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                let storageKey = section == .favorites ? "favorites" : "custom"
                reorderMenu(item: path, items: section == .favorites ? orderedFavorites : orderedCustomFolders, section: storageKey)
                Divider()
                Button("Retirer de la liste") { hide(path, in: storageKey) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
          }
          .sidebarSelectionHighlight(selected)
          .modifier(SidebarFolderDropTarget(directory: url))
          .stripeRow()
          SidebarSubtree(url: url, depth: 1, textColor: theme.sidebarText, font: labelFont, onOpen: openInColumns)
        }
    }

    // MARK: - volumeRow

    private func volumeRow(_ url: URL) -> some View {
        let name = url.path == "/" ? "Macintosh HD" : url.lastPathComponent
        let selected = selection.matchesFolder(url)
        return VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 2) {
            SidebarDisclosure(expanded: tree.isExpanded(scope + SidebarTreeStore.key(url)), color: theme.sidebarText) { tree.toggle(scope + SidebarTreeStore.key(url)) }
            Button {
            clearRight(); rootURL = url.normalized; mode = .filesystem
        } label: {
            HStack(spacing: 8) {
                lineIcon(Self.volumeSymbol(url))
                Text(name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: name, items: orderedVolumes.map(\.lastPathComponent), section: "volumes")
                Divider()
                Button("Retirer de la liste") { setVolumeSelected(false, name: name) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
            ejectButton(name: name, target: .volume(url))
          }
          .sidebarSelectionHighlight(selected)
          .modifier(SidebarFolderDropTarget(directory: url))
          .stripeRow()
          SidebarSubtree(url: url, depth: 1, textColor: theme.sidebarText, font: labelFont, onOpen: openInColumns)
        }
    }

    // MARK: - nasRow

    private func nasRow(_ nas: DiscoveredNAS) -> some View {
        let host = hostFor(nas)
        let selected = selection.matchesNAS(host, name: nas.name)
        let key  = "nas:" + host.lowercased()
        return VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 2) {
            SidebarDisclosure(expanded: tree.isExpanded(scope + key), color: theme.sidebarText) { tree.toggle(scope + key) }
            Button {
            nasRootURL = nil; nasResetToken = UUID()
            mode = .nasShares(hostDisplayName: nas.name, host: hostFor(nas))
        } label: {
            HStack(spacing: 8) {
                lineIcon("server.rack")
                Text(nas.name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: host.lowercased(), items: orderedNAS.map { hostFor($0).lowercased() }, section: "nas")
                Divider()
                Button("Retirer de la liste") { hide(host.lowercased(), in: "nas") }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
            if tree.nasShares[host]?.isEmpty == false {
                ejectButton(name: nas.name, target: .nas(host))
            }
          }
          .sidebarSelectionHighlight(selected, role: .nasHost)
          .stripeRow()
          SidebarNASShares(host: host, textColor: theme.sidebarText, font: labelFont, onOpen: openInColumns)
        }
    }

    private func ejectButton(name: String, target: SidebarEjectTarget) -> some View {
        Button {
            Task { ejectError = await ejector.eject(target, transferProgress: transferProgress) }
        } label: {
            Image(systemName: "eject.fill")
                .font(.app(size: 11))
                .foregroundStyle(theme.sidebarText.opacity(0.7))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ejector.isEjecting || transferProgress.isRunning)
        .help("Éjecter \(name)")
        .accessibilityLabel("Éjecter \(name)")
    }

    // MARK: - Navigate

    private func favoriteFolder(_ favorite: Favorite) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return switch favorite {
        case .home: home
        case .applications: URL(fileURLWithPath: "/Applications", isDirectory: true)
        case .allApps: nil
        case .desktop: home.appendingPathComponent("Desktop", isDirectory: true)
        case .documents: preferredDocumentsURL()
        case .downloads: home.appendingPathComponent("Downloads", isDirectory: true)
        case .pictures: home.appendingPathComponent("Pictures", isDirectory: true)
        case .music: home.appendingPathComponent("Music", isDirectory: true)
        case .movies: home.appendingPathComponent("Movies", isDirectory: true)
        case .network: URL(fileURLWithPath: "/Network", isDirectory: true)
        case .trash: home.appendingPathComponent(".Trash", isDirectory: true)
        }
    }

    // MARK: - Reorder menu

    @ViewBuilder
    private func reorderMenu(item: String, items: [String], section: String) -> some View {
        if let idx = items.firstIndex(of: item) {
            if idx > 0 {
                Button {
                    var arr = items; arr.swapAt(idx, idx - 1); writeOrder(arr, for: section)
                } label: { Label("Monter", systemImage: "arrow.up") }
            }
            if idx < items.count - 1 {
                Button {
                    var arr = items; arr.swapAt(idx, idx + 1); writeOrder(arr, for: section)
                } label: { Label("Descendre", systemImage: "arrow.down") }
            }
            if idx > 0 {
                Button {
                    var arr = items; arr.remove(at: idx); arr.insert(item, at: 0)
                    writeOrder(arr, for: section)
                } label: { Label("Mettre en premier", systemImage: "arrow.up.to.line") }
            }
            Divider()
        }
    }

    // MARK: - Favorites enum

    private enum Favorite: String, CaseIterable {
        case home = "Home", applications = "Applications", allApps = "Toutes les apps"
        case desktop = "Desktop", documents = "Documents", downloads = "Downloads"
        case pictures = "Pictures", music = "Music", movies = "Movies", network = "Réseau"
        case trash = "Corbeille"

        /// Picto au trait de la barre latérale.
        var lineSymbol: String {
            switch self {
            case .home: return "house"; case .applications, .allApps: return "square.grid.2x2"
            case .desktop: return "desktopcomputer"; case .documents: return "doc"
            case .downloads: return "arrow.down.circle"; case .pictures: return "photo"
            case .music: return "music.note"; case .movies: return "film"
            case .network: return "network"; case .trash: return "trash"
            }
        }
    }

    private var orderedFavorites: [String] {
        let hidden = hiddenSet(for: "favorites")
        return applyOrder(section: "favorites", items: (Favorite.allCases.map(\.rawValue) + storedPaths(favoriteFoldersJSON)).filter { !hidden.contains($0) })
    }

    // MARK: - Custom folders

    private var orderedCustomFolders: [String] {
        applyOrder(section: "custom", items: customFolders().filter { !hiddenSet(for: "custom").contains($0) })
    }

    private struct IdentifiablePath: Identifiable {
        let id: String; let path: String
        init(path: String) { self.id = path; self.path = path }
    }


    private func acceptIfDirectory(_ url: URL, section: MovableSection) {
        switch url.scheme?.lowercased() {
        case "file":
            if url.isBrowsableDirectory { addPinnedFolder(url.normalized, section: section) }
        case "smb":
            let host = url.host ?? ""
            let components = Array(url.pathComponents.dropFirst())
            guard !host.isEmpty, let share = components.first, !share.isEmpty else { return }
            let credentials = NASCredentialStore.findByHost(host).map {
                NASSession.Credentials(user: $0.user, password: $0.password)
            }
            NASSession.doNetfsMount(host: host, share: share, requestedUser: url.user, credentials: credentials) { mountedURL in
                guard let mountedURL else { return }
                let folder = components.dropFirst().reduce(mountedURL) { $0.appendingPathComponent($1, isDirectory: true) }
                if folder.isBrowsableDirectory { self.addPinnedFolder(folder, section: section) }
            }
        default: break
        }
    }

    private func addPinnedFolder(_ url: URL, section: MovableSection) {
        let key = section == .favorites ? "favorites" : "custom"
        let path = url.path
        if section == .favorites,
           let builtin = Favorite.allCases.first(where: { favoriteFolder($0)?.normalized.path == path }) {
            unhide(builtin.rawValue, in: key)
            return
        }
        unhide(path, in: key)
        var list = section == .favorites ? storedPaths(favoriteFoldersJSON) : customFolders()
        if !list.contains(path) {
            list.append(path)
            guard let data = try? JSONEncoder().encode(list) else { return }
            let json = String(decoding: data, as: UTF8.self)
            if section == .favorites { favoriteFoldersJSON = json } else { customFoldersJSON = json }
        }
        // Respecter le rang affiché existant, y compris les favoris intégrés.
        let ordered = section == .favorites ? orderedFavorites : orderedCustomFolders
        writeOrder(ordered, for: key)
    }

    private func storedPaths(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8), let paths = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return paths
    }

    private func customFolders() -> [String] { storedPaths(customFoldersJSON) }

    // MARK: - Volumes

    private var volumeSelection: SidebarVolumeSelection {
        SidebarVolumeSelection(
            savedJSON: selectedVolumesJSON,
            legacyOrder: orderDict()["volumes"] ?? [],
            legacyHidden: hiddenSet(for: "volumes")
        )
    }

    private var orderedVolumes: [URL] {
        // Les partages SMB/NAS ne sont pas listés dans la sidebar : ils sont
        // accessibles dans le panneau droit après sélection de leur hôte NAS.
        let networkPaths = Set(SMBMountInventory.entries().map { $0.mountURL.path })
        return mountedVolumes.filter {
            $0.path != "/" && !networkPaths.contains($0.path)
        }
    }

    private var volumeManager: some View {
        let selected = volumeSelection.names
        let mountedNames = Set(mountedVolumes.map(\.lastPathComponent))
        let names = selected + mountedVolumes.map(\.lastPathComponent).filter { !selected.contains($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Volumes à afficher")
                    .font(.app(size: 13, weight: .semibold))
                    .padding(.bottom, 4)
                if names.isEmpty {
                    Text("Aucun volume disponible")
                        .foregroundStyle(.secondary)
                }
                ForEach(names, id: \.self) { name in
                    Toggle(isOn: Binding(
                        get: { volumeSelection.names.contains(name) },
                        set: { setVolumeSelected($0, name: name) }
                    )) {
                        HStack {
                            Text(name)
                            if !mountedNames.contains(name) {
                                Text("Non monté")
                                    .font(.app(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 300)
        .frame(maxHeight: 360)
    }

    private func setVolumeSelected(_ selected: Bool, name: String) {
        var selection = volumeSelection
        selection.setSelected(selected, name: name)
        selectedVolumesJSON = selection.json
    }

    // MARK: - NAS

    private var orderedNAS: [DiscoveredNAS] {
        let hidden = hiddenSet(for: "nas")
        let visible = discovery.nas.filter { !hidden.contains(hostFor($0).lowercased()) }
        let orderedKeys = applyOrder(section: "nas", items: visible.map { hostFor($0).lowercased() })
        var map: [String: DiscoveredNAS] = [:]; for n in visible { map[hostFor(n).lowercased()] = n }
        return orderedKeys.compactMap { map[$0] }
    }

    // MARK: - Helpers

    private func clearRight() { nasRootURL = nil }

    /// Dossier choisi dans l'arbre de la barre latérale : ouvert dans les colonnes.
    private func openInColumns(_ url: URL) {
        clearRight(); rootURL = url.normalized; mode = .filesystem
    }

    private func hostFor(_ nas: DiscoveredNAS) -> String {
        nas.connectionHost
    }

    private func preferredDocumentsURL() -> URL {
        let cloud = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Documents")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: cloud.path, isDirectory: &isDir), isDir.boolValue { return cloud }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
    }

    private func reloadMountedVolumes() {
        mountedVolumes = NASSession.allVolumesPaths()
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        refreshNASMounts()
    }

    private func refreshNASMounts() {
        for nas in discovery.nas { tree.loadMountedShares(host: hostFor(nas)) }
    }

    // MARK: - Storage

    private func hiddenDict() -> [String: [String]] {
        guard let data = hiddenJSON.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return dict
    }
    private func hiddenSet(for section: String) -> Set<String> { Set(hiddenDict()[section] ?? []) }
    private func hide(_ item: String, in section: String) {
        var dict = hiddenDict(); var set = Set(dict[section] ?? []); set.insert(item); dict[section] = Array(set)
        if let out = try? JSONEncoder().encode(dict), let str = String(data: out, encoding: .utf8) { hiddenJSON = str }
    }
    private func unhide(_ item: String, in section: String) {
        var dict = hiddenDict()
        var hidden = Set(dict[section] ?? [])
        guard hidden.remove(item) != nil else { return }
        dict[section] = Array(hidden)
        if let data = try? JSONEncoder().encode(dict) { hiddenJSON = String(decoding: data, as: UTF8.self) }
    }
    private func orderDict() -> [String: [String]] {
        guard let data = orderJSON.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return dict
    }
    private func applyOrder(section: String, items: [String]) -> [String] {
        let saved = orderDict()[section] ?? []; let itemSet = Set(items)
        var out: [String] = []
        for k in saved where itemSet.contains(k) { out.append(k) }
        for k in items where !out.contains(k) { out.append(k) }
        return out
    }
    private func writeOrder(_ ordered: [String], for section: String) {
        if section == "volumes" {
            var selection = volumeSelection
            selection.reorderVisible(ordered)
            selectedVolumesJSON = selection.json
            return
        }
        var dict = orderDict(); dict[section] = ordered
        if let out = try? JSONEncoder().encode(dict), let str = String(data: out, encoding: .utf8) { orderJSON = str }
    }
}
