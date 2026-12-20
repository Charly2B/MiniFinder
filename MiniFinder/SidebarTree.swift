import SwiftUI
import Combine

// MARK: - Arbre de dossiers dans la barre latérale (comme le Finder)

/// Dossiers dépliés (mémorisés entre lancements) et contenus lus en fond.
/// Seuls les dossiers apparaissent dans l'arbre, jamais les fichiers.
final class SidebarTreeStore: ObservableObject {
    static let shared = SidebarTreeStore()
    private static let expandedKey = "sidebar.expandedFolders"

    @Published private(set) var expanded: Set<String>
    @Published private(set) var children: [String: [URL]] = [:]
    @Published private(set) var nasShares: [String: [URL]] = [:]
    private var nasShareLoads: [String: UUID] = [:]

    private init() {
        expanded = Set(UserDefaults.standard.stringArray(forKey: Self.expandedKey) ?? [])
    }

    static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    func isExpanded(_ key: String) -> Bool { expanded.contains(key) }

    /// Dernier dépliage / repliage : seule raison d'adapter la hauteur de la fenêtre
    /// (jamais au lancement, où la fenêtre garde la hauteur choisie).
    private(set) var lastToggle = Date.distantPast

    var toggledRecently: Bool { Date().timeIntervalSince(lastToggle) < 10 }

    func toggle(_ key: String) {
        lastToggle = Date()
        if expanded.remove(key) == nil { expanded.insert(key) }
        UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey)
    }

    /// Sous-dossiers visibles, triés comme le Finder ; lecture hors du fil principal (NAS lents).
    func loadChildren(of url: URL) {
        let key = Self.key(url)
        DispatchQueue.global(qos: .userInitiated).async {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles])) ?? []
            let folders = entries.filter {
                let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return values?.isDirectory == true && values?.isPackage != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            DispatchQueue.main.async { self.children[key] = folders }
        }
    }

    /// Partages déjà montés d'un NAS (aucune connexion ni mot de passe demandés).
    func loadMountedShares(host: String) {
        let generation = UUID()
        nasShareLoads[host] = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let shares = NASSession.alreadyMountedShares(for: host).compactMap(\.mountURL)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            DispatchQueue.main.async {
                guard self.nasShareLoads[host] == generation, self.nasShares[host] != shares else { return }
                self.nasShares[host] = shares
            }
        }
    }
}

/// Flèche de dépliage (› / ⌄) ; zone de clic séparée du nom, qui lui ouvre le dossier.
struct SidebarDisclosure: View {
    let expanded: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.app(size: 10, weight: .semibold))
                .foregroundStyle(color.opacity(0.6))
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 14, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Replier" : "Déplier")
        .accessibilityLabel(expanded ? "Replier" : "Déplier")
    }
}

/// Sous-dossiers d'un dossier déplié, avec un filet vertical par niveau comme le Finder.
struct SidebarSubtree: View {
    let url: URL
    let depth: Int
    let textColor: Color
    let font: Font
    let onOpen: (URL) -> Void
    @ObservedObject var store = SidebarTreeStore.shared
    @Environment(\.sidebarTreeScope) private var scope

    var body: some View {
        let key = SidebarTreeStore.key(url)
        if store.isExpanded(scope + key) {
            VStack(alignment: .leading, spacing: 1) {
                if let folders = store.children[key] {
                    if folders.isEmpty {
                        Text("Aucun dossier")
                            .font(.app(size: 11))
                            .foregroundStyle(textColor.opacity(0.35))
                            .padding(.leading, 20)
                    }
                    ForEach(folders, id: \.path) { folder in
                        SidebarFolderRow(url: folder, depth: depth, textColor: textColor, font: font, onOpen: onOpen)
                    }
                } else {
                    ProgressView().controlSize(.mini).padding(.leading, 20)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle().fill(textColor.opacity(0.18)).frame(width: 1).allowsHitTesting(false)
            }
            .padding(.leading, 6)
            .onAppear { store.loadChildren(of: url) }
        }
    }
}

/// Ligne d'un dossier de l'arbre : flèche, icône, nom (clic = ouverture dans les colonnes).
struct SidebarFolderRow: View {
    let url: URL
    let depth: Int
    let textColor: Color
    let font: Font
    let onOpen: (URL) -> Void
    @ObservedObject var store = SidebarTreeStore.shared
    @Environment(\.sidebarTreeScope) private var scope
    @Environment(\.sidebarSelection) private var selection

    var body: some View {
        let key = SidebarTreeStore.key(url)
        let selected = selection?.matchesFolder(url) == true
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                SidebarDisclosure(expanded: store.isExpanded(scope + key), color: textColor) {
                    store.toggle(scope + key)
                }
                Button { onOpen(url) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.app(size: 13))
                            .foregroundStyle(Color(hex: "#9FB4CF"))
                        Text(url.lastPathComponent)
                            .font(font)
                            .foregroundStyle(textColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            .sidebarSelectionHighlight(selected)
            .modifier(SidebarFolderDropTarget(directory: url))
            .stripeRow()
            if depth < 12 {
                SidebarSubtree(url: url, depth: depth + 1, textColor: textColor, font: font, onOpen: onOpen)
            }
        }
    }
}

/// Partages montés d'un NAS déplié dans la barre latérale.
struct SidebarNASShares: View {
    let host: String
    let textColor: Color
    let font: Font
    let onOpen: (URL) -> Void
    @ObservedObject var store = SidebarTreeStore.shared
    @Environment(\.sidebarTreeScope) private var scope

    var body: some View {
        let key = "nas:" + host.lowercased()
        if store.isExpanded(scope + key) {
            VStack(alignment: .leading, spacing: 1) {
                if let shares = store.nasShares[host] {
                    if shares.isEmpty {
                        Text("Aucun partage monté")
                            .font(.app(size: 11))
                            .foregroundStyle(textColor.opacity(0.35))
                            .padding(.leading, 20)
                    }
                    ForEach(shares, id: \.path) { share in
                        SidebarFolderRow(url: share, depth: 1, textColor: textColor, font: font, onOpen: onOpen)
                    }
                } else {
                    ProgressView().controlSize(.mini).padding(.leading, 20)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle().fill(textColor.opacity(0.18)).frame(width: 1).allowsHitTesting(false)
            }
            .padding(.leading, 6)
            .onAppear { store.loadMountedShares(host: host) }
        }
    }
}

// MARK: - Sélection de la barre latérale

enum SidebarSelection {
    case folder(URL)
    case nas(host: String, name: String, share: URL?)
    case allApps

    init(mode: BrowserMode, root: URL, share: URL?) {
        switch mode {
        case .filesystem: self = .folder(root)
        case .nasShares(let name, let host): self = .nas(host: host, name: name, share: share)
        case .allApps: self = .allApps
        }
    }

    func matchesFolder(_ url: URL) -> Bool {
        let active: URL?
        switch self {
        case .folder(let root): active = root
        case .nas(_, _, let share): active = share
        case .allApps: active = nil
        }
        guard let active else { return false }
        return url.path == active.path || url.normalized.path == active.normalized.path
    }

    func matchesNAS(_ host: String, name: String) -> Bool {
        guard case .nas(let activeHost, let activeName, _) = self else { return false }
        return NASHostIdentity.normalizedHost(host) == NASHostIdentity.normalizedHost(activeHost)
            || NASHostIdentity.normalizedName(name) == NASHostIdentity.normalizedName(activeName)
    }

    var matchesAllApps: Bool {
        if case .allApps = self { return true }
        return false
    }
}

private struct SidebarSelectionHighlight: ViewModifier {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.navigationPath) private var navigationPath
    let selected: Bool
    let role: NavigationPathRowRole

    func body(content: Content) -> some View {
        content.background {
            if selected {
                let color = theme.activeStyle?.ficheAccent(default: theme.selection) ?? theme.selection
                let shape = RoundedRectangle(cornerRadius: 6)
                shape.fill(color.opacity(0.33))
                    .overlay { shape.strokeBorder(color.opacity(0.9), lineWidth: 1) }
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if selected, let navigationPath {
                NavigationPathRowMarker(presentation: navigationPath, role: role)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func sidebarSelectionHighlight(_ selected: Bool, role: NavigationPathRowRole = .sidebar) -> some View {
        modifier(SidebarSelectionHighlight(selected: selected, role: role))
    }
}

// MARK: - Dépliage propre à chaque panneau

/// Préfixe des clés de dépliage : chaque barre latérale (panneau gauche / droit) a son propre
/// arbre. Le panneau gauche garde les clés d'origine (dépliages déjà mémorisés).
extension EnvironmentValues {
    @Entry var sidebarTreeScope: String = ""
    @Entry var sidebarSelection: SidebarSelection? = nil
}

// MARK: - Hauteur de fenêtre adaptée à la barre latérale

/// La fenêtre grandit vers le bas (jusqu'à l'écran) quand l'arbre de la barre latérale ne tient
/// plus, et rétrécit à la hauteur juste nécessaire quand on replie (plancher : `minSize`).
/// Chaque barre (un par panneau) déclare la hauteur de fenêtre qu'il lui faut ; on prend la plus
/// grande. Mesure en « hauteur nécessaire » (et non en débordement) : pas d'aller-retour.
@MainActor
final class SidebarWindowHeightFitter {
    static let shared = SidebarWindowHeightFitter()
    private var needs: [ObjectIdentifier: [UUID: CGFloat]] = [:]

    func report(contentHeight: CGFloat, visibleHeight: CGFloat, from id: UUID, in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen), !window.inLiveResize, visibleHeight > 0 else { return }
        let key = ObjectIdentifier(window)
        // Hauteur juste nécessaire à la barre la plus remplie : grandit au dépliage, rétrécit au repliage.
        needs[key, default: [:]][id] = (window.frame.height + contentHeight - visibleHeight).rounded(.up)
        guard let needed = needs[key]?.values.max() else { return }
        var target = max(needed, window.minSize.height)
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        target = min(target, visible.height).rounded()
        // Garde-fou anti-boucle (roue multicolore le 09/12/2026) : redimensionner relance la mesure.
        // Une cible déjà demandée n'est jamais redemandée, même si la fenêtre ne l'a pas prise
        // (taille contrainte) ; et une seule application par tour de boucle.
        if let last = lastTargets[key], abs(window.frame.height - last) < 1 { lastTargets[key] = nil }   // atteinte
        guard abs(target - window.frame.height) >= 1, lastTargets[key] != target, !pending.contains(key) else { return }
        lastTargets[key] = target
        pending.insert(key)
        DispatchQueue.main.async { [weak self, weak window] in
            self?.pending.remove(key)
            guard let window, !window.inLiveResize else { return }
            var frame = window.frame
            frame.origin.y = max(visible.minY, frame.maxY - target)   // haut fixe ; remonte au bas de l'écran
            frame.size.height = target
            window.setFrame(frame, display: true, animate: false)
        }
    }

    private var lastTargets: [ObjectIdentifier: CGFloat] = [:]
    private var pending: Set<ObjectIdentifier> = []

    /// Liste AppKit de la barre latérale : la table dont le défilement contient le centre de la sonde.
    static func sidebarTable(near probe: NSView) -> NSTableView? {
        guard let root = probe.window?.contentView else { return nil }
        let r = probe.convert(probe.bounds, to: nil)
        let center = NSPoint(x: r.midX, y: r.midY)
        func find(_ v: NSView) -> NSTableView? {
            if let t = v as? NSTableView, let s = t.enclosingScrollView,
               s.convert(s.bounds, to: nil).contains(center) { return t }
            for sub in v.subviews { if let t = find(sub) { return t } }
            return nil
        }
        return find(root)
    }

    func forget(_ id: UUID, in window: NSWindow?) {
        guard let window else { return }
        needs[ObjectIdentifier(window)]?[id] = nil
    }
}

/// Donne la fenêtre qui contient la vue (pour `SidebarWindowHeightFitter`).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSView) -> Void
    func makeNSView(context: Context) -> NSView { Probe(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        let onWindow: (NSView) -> Void
        init(onWindow: @escaping (NSView) -> Void) { self.onWindow = onWindow; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); onWindow(self) }
    }
}
