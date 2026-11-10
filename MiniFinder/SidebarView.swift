import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SidebarView: View {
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

    @Binding var rootURL: URL
    @Binding var nasRootURL: URL?
    @Binding var nasResetToken: UUID
    @Binding var mode: BrowserMode

    @State private var mountedVolumes: [URL] = []
    @StateObject private var discovery = NetworkDiscovery()

    @AppStorage("sidebar.hidden")        private var hiddenJSON:        String = "{}"
    @AppStorage("sidebar.order")         private var orderJSON:         String = "{}"
    @AppStorage("sidebar.customFolders") private var customFoldersJSON: String = "[]"
    @AppStorage("sidebar.iconSize")      private var iconSize:          Double = 22
    @AppStorage("sidebar.selectedVolumes") private var selectedVolumesJSON: String?
    @AppStorage("sidebar.sectionOrder") private var sectionOrderJSON: String = "[\"favorites\",\"shortcuts\",\"volumes\"]"

    @State private var showSizeSlider: Bool = false
    @State private var showVolumeManager: Bool = false

    @AppStorage("sidebar.fontName") private var fontName: String = "AvenirNext-UltraLight"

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
    @ObservedObject private var iconStore = FolderIconStore.shared
    @State private var iconPickerPath: String? = nil

    // MARK: - Body

    var body: some View {
        VStack(spacing: 14) {
            sidebarList.floatingCard(theme: theme)
            sizeControlBar.floatingCard(theme: theme)
        }
    }

    private var sidebarList: some View {
        ZStack {
            List {
                ForEach(movableSections) { section in movableSection(section) }

                Section {
                    if orderedNAS.isEmpty {
                        Text("Aucun NAS détecté")
                            .foregroundStyle(theme.sidebarText.opacity(0.35))
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.vertical, 4)
                    } else {
                        ForEach(orderedNAS, id: \.id) { nas in nasRow(nas) }
                    }
                } header: { sidebarSectionHeader("NAS") }

            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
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
                reloadMountedVolumes()
                discovery.start()
            }
            .onDisappear { discovery.stop() }
            // Volumes : rafraîchit la section dès que macOS monte, démonte ou
            // renomme un volume (l'ancien reload à l'apparition seule faisait
            // apparaître un montage avec du retard, voire jamais).
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didMountNotification)) { _ in reloadMountedVolumes() }
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didUnmountNotification)) { _ in reloadMountedVolumes() }
            .onReceive(NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in reloadMountedVolumes() }

            SidebarDropReceiver(isTargeted: $isDropTargetSidebar) { url in acceptIfDirectory(url) }
                .allowsHitTesting(false)

            if isDropTargetSidebar {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08).cornerRadius(10))
                    .padding(6).allowsHitTesting(false)
                    .overlay(alignment: .bottom) {
                        Label("Ajouter aux raccourcis", systemImage: "plus.circle.fill")
                            .font(.callout.weight(.medium))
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
                movableHeader(section)
                ForEach(orderedFavorites, id: \.self) { item in favRow(item) }
            }
        case .shortcuts:
            VStack(alignment: .leading, spacing: 2) {
                movableHeader(section)
                if orderedCustomFolders.isEmpty {
                    Text("Glisse un dossier ici").foregroundStyle(theme.sidebarText.opacity(0.35))
                        .font(.system(size: 11, design: .monospaced)).padding(.vertical, 4)
                } else {
                    ForEach(orderedCustomFolders, id: \.self) { path in customRow(path) }
                }
            }
        case .volumes:
            VStack(alignment: .leading, spacing: 2) {
                movableHeader(section)
                if orderedVolumes.isEmpty {
                    Text("Aucun volume monté").foregroundStyle(theme.sidebarText.opacity(0.35))
                        .font(.system(size: 11, design: .monospaced)).padding(.vertical, 4)
                } else {
                    ForEach(orderedVolumes, id: \.lastPathComponent) { url in volumeRow(url) }
                }
            }
        }
    }

    private func movableHeader(_ section: MovableSection) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(.secondary)
            sidebarSectionHeader(section.title)
        }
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

    @ViewBuilder
    private func sidebarSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(theme.sidebarText.opacity(0.44))
            .textCase(nil)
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
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Slider(value: $iconSize, in: 18...48, step: 2)
                        .controlSize(.mini)
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        iconSize = 28
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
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
                        .font(.system(size: 11))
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
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11))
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
                        .font(.system(size: 13))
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
        let key      = "fav:" + title
        let fallback: FolderIcon = {
            if let fav = Favorite(rawValue: title) {
                return FolderIcon(symbol: fav.systemImage, colorHex: fav.iconColor.hexString, colorHex2: fav.iconColor2.hexString)
            }
            return FolderIcon(symbol: "folder.fill", colorHex: "#3B82F6", colorHex2: "#1D4ED8")
        }()
        return Button {
            navigateToFavorite(title)
        } label: {
            HStack(spacing: 8) {
                SmartSidebarIcon(path: key, fallbackIcon: fallback, size: 18)
                    .frame(width: 22, height: 22)
                Text(title)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: title, items: orderedFavorites, section: "favorites")
                Button { iconPickerPath = key } label: { Label("Choisir une icône…", systemImage: "paintpalette") }
                Divider()
                Button("Retirer de la liste") { hide(title, in: "favorites") }
            }
        }
        .buttonStyle(.plain)
        .sheet(item: Binding(
            get: { iconPickerPath == key ? IdentifiablePath(path: key) : nil },
            set: { if $0 == nil { iconPickerPath = nil } }
        )) { ip in FolderIconPicker(itemKey: ip.path, itemLabel: title, store: iconStore) }
    }

    // MARK: - customRow

    private func customRow(_ path: String) -> some View {
        let url  = URL(fileURLWithPath: path, isDirectory: true)
        let name = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
        let fi   = iconStore.icon(for: path)
        return Button {
            clearRight(); rootURL = url.normalized; mode = .filesystem
        } label: {
            HStack(spacing: 8) {
                SmartSidebarIcon(path: path, fallbackIcon: fi, size: 22).frame(width: 26, height: 26).scaleEffect(CGFloat(iconSize) / 22, anchor: .center).frame(width: 26, height: 26)
                Text(name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: path, items: orderedCustomFolders, section: "custom")
                Button { iconPickerPath = path } label: { Label("Choisir une icône…", systemImage: "paintpalette") }
                Divider()
                Button("Retirer de la liste") { hide(path, in: "custom") }
            }
        }
        .buttonStyle(.plain)
        .sheet(item: Binding(
            get: { iconPickerPath == path ? IdentifiablePath(path: path) : nil },
            set: { if $0 == nil { iconPickerPath = nil } }
        )) { ip in FolderIconPicker(itemKey: ip.path, itemLabel: name, store: iconStore) }
    }

    // MARK: - volumeRow

    private func volumeRow(_ url: URL) -> some View {
        let name = url.path == "/" ? "Macintosh HD" : url.lastPathComponent
        let fi   = iconStore.icon(for: "vol:" + name)
        return Button {
            clearRight(); rootURL = url.normalized; mode = .filesystem
        } label: {
            HStack(spacing: 8) {
                SmartSidebarIcon(path: url.path, fallbackIcon: fi, size: 28).frame(width: 32, height: 32).scaleEffect(CGFloat(iconSize) / 28, anchor: .center).frame(width: 32, height: 32)
                Text(name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: name, items: orderedVolumes.map(\.lastPathComponent), section: "volumes")
                Button { iconPickerPath = "vol:" + name } label: { Label("Choisir une icône…", systemImage: "paintpalette") }
                Divider()
                Button("Retirer de la liste") { setVolumeSelected(false, name: name) }
            }
        }
        .buttonStyle(.plain)
        .sheet(item: Binding(
            get: { iconPickerPath == "vol:" + name ? IdentifiablePath(path: "vol:" + name) : nil },
            set: { if $0 == nil { iconPickerPath = nil } }
        )) { ip in FolderIconPicker(itemKey: ip.path, itemLabel: name, store: iconStore) }
    }

    // MARK: - nasRow

    private func nasRow(_ nas: DiscoveredNAS) -> some View {
        let host = hostFor(nas)
        let key  = "nas:" + host.lowercased()
        let fi   = iconStore.icon(for: key)
        return Button {
            nasRootURL = nil; nasResetToken = UUID()
            mode = .nasShares(hostDisplayName: nas.name, host: hostFor(nas))
        } label: {
            HStack(spacing: 8) {
                SmartSidebarIcon(path: key, fallbackIcon: fi, size: 28).frame(width: 32, height: 32).scaleEffect(CGFloat(iconSize) / 28, anchor: .center).frame(width: 32, height: 32)
                Text(nas.name)
                    .font(labelFont)
                    .foregroundStyle(theme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contextMenu {
                reorderMenu(item: host.lowercased(), items: orderedNAS.map { hostFor($0).lowercased() }, section: "nas")
                Button { iconPickerPath = key } label: { Label("Choisir une icône…", systemImage: "paintpalette") }
                Divider()
                Button("Retirer de la liste") { hide(host.lowercased(), in: "nas") }
            }
        }
        .buttonStyle(.plain)
        .sheet(item: Binding(
            get: { iconPickerPath == key ? IdentifiablePath(path: key) : nil },
            set: { if $0 == nil { iconPickerPath = nil } }
        )) { ip in FolderIconPicker(itemKey: ip.path, itemLabel: nas.name, store: iconStore) }
    }

    // MARK: - Navigate

    private func navigateToFavorite(_ title: String) {
        clearRight()
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch Favorite(rawValue: title) {
        case .home:         rootURL = home.normalized;                                     mode = .filesystem
        case .applications: rootURL = URL(fileURLWithPath: "/Applications").normalized;    mode = .filesystem
        case .allApps:                                                                     mode = .allApps
        case .desktop:      rootURL = home.appendingPathComponent("Desktop").normalized;   mode = .filesystem
        case .documents:    rootURL = preferredDocumentsURL().normalized;                  mode = .filesystem
        case .downloads:    rootURL = home.appendingPathComponent("Downloads").normalized; mode = .filesystem
        case .pictures:     rootURL = home.appendingPathComponent("Pictures").normalized;  mode = .filesystem
        case .music:        rootURL = home.appendingPathComponent("Music").normalized;     mode = .filesystem
        case .movies:       rootURL = home.appendingPathComponent("Movies").normalized;    mode = .filesystem
        case .network:      rootURL = URL(fileURLWithPath: "/Network").normalized;         mode = .filesystem
        case .trash:        rootURL = home.appendingPathComponent(".Trash").normalized;    mode = .filesystem
        case .none: break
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

        var systemImage: String {
            switch self {
            case .home: return "house.fill"; case .applications: return "square.grid.3x3.fill"
            case .allApps: return "square.grid.3x3.fill"; case .desktop: return "desktopcomputer"
            case .documents: return "doc.richtext.fill"; case .downloads: return "arrow.down.circle.fill"
            case .pictures: return "photo.stack.fill"; case .music: return "music.note.house.fill"
            case .movies: return "popcorn.fill"; case .network: return "network.badge.shield.half.filled"
            case .trash: return "trash.fill"
            }
        }
        var iconColor: Color {
            switch self {
            case .home: return Color(hex: "#3B82F6"); case .applications: return Color(hex: "#8B5CF6")
            case .allApps: return Color(hex: "#6366F1"); case .desktop: return Color(hex: "#0EA5E9")
            case .documents: return Color(hex: "#F59E0B"); case .downloads: return Color(hex: "#22C55E")
            case .pictures: return Color(hex: "#F97316"); case .music: return Color(hex: "#EC4899")
            case .movies: return Color(hex: "#EF4444"); case .network: return Color(hex: "#14B8A6")
            case .trash: return Color(hex: "#71717A")
            }
        }
        var iconColor2: Color {
            switch self {
            case .home: return Color(hex: "#1D4ED8"); case .applications: return Color(hex: "#6D28D9")
            case .allApps: return Color(hex: "#4338CA"); case .desktop: return Color(hex: "#0369A1")
            case .documents: return Color(hex: "#B45309"); case .downloads: return Color(hex: "#15803D")
            case .pictures: return Color(hex: "#C2410C"); case .music: return Color(hex: "#BE185D")
            case .movies: return Color(hex: "#B91C1C"); case .network: return Color(hex: "#0D9488")
            case .trash: return Color(hex: "#3F3F46")
            }
        }
    }

    private var orderedFavorites: [String] {
        let hidden = hiddenSet(for: "favorites")
        return applyOrder(section: "favorites", items: Favorite.allCases.map(\.rawValue).filter { !hidden.contains($0) })
    }

    // MARK: - Custom folders

    private var orderedCustomFolders: [String] {
        applyOrder(section: "custom", items: customFolders().filter { !hiddenSet(for: "custom").contains($0) })
    }

    private struct IdentifiablePath: Identifiable {
        let id: String; let path: String
        init(path: String) { self.id = path; self.path = path }
    }


    private func acceptIfDirectory(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "file":
            let norm = url.normalized; var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: norm.path, isDirectory: &isDir)
            if isDir.boolValue { addCustomFolderPath(norm.path) }
        case "smb":
            let host = url.host ?? ""; let share = url.pathComponents.dropFirst().first ?? ""
            guard !host.isEmpty, !share.isEmpty else { return }
            let credentials = NASCredentialStore.findByHost(host).map {
                NASSession.Credentials(user: $0.user, password: $0.password)
            }
            NASSession.doNetfsMount(host: host, share: share, requestedUser: url.user, credentials: credentials) { mountedURL in
                guard let mountedURL else { return }
                self.addCustomFolderPath(mountedURL.path)
            }
        default: break
        }
    }


    private func addCustomFolderPath(_ path: String) {
        var hDict = hiddenDict(); var hiddenCustom = Set(hDict["custom"] ?? [])
        if hiddenCustom.contains(path) {
            hiddenCustom.remove(path); hDict["custom"] = Array(hiddenCustom)
            if let out = try? JSONEncoder().encode(hDict), let str = String(data: out, encoding: .utf8) { hiddenJSON = str }
        }
        var list = customFolders()
        if !list.contains(path) { list.append(path); writeCustomFolders(list) }
        var dict = orderDict(); var orderedKeys = dict["custom"] ?? []
        if !orderedKeys.contains(path) { orderedKeys.append(path); dict["custom"] = orderedKeys
            if let out = try? JSONEncoder().encode(dict), let str = String(data: out, encoding: .utf8) { orderJSON = str }
        }
    }

    private func customFolders() -> [String] {
        guard let data = customFoldersJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return arr
    }
    private func writeCustomFolders(_ arr: [String]) {
        guard let out = try? JSONEncoder().encode(arr), let str = String(data: out, encoding: .utf8) else { return }
        customFoldersJSON = str
    }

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
                    .font(.headline)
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
                                    .font(.caption)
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
