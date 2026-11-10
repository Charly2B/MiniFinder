import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// MARK: - Modèle

struct FolderIcon: Codable, Equatable {
    var symbol:    String
    var colorHex:  String
    var colorHex2: String?
    var imagePath: String?   // chemin vers un PNG custom (copié dans App Support)
}

// MARK: - Store

final class FolderIconStore: ObservableObject {
    static let shared = FolderIconStore()
    private let key = "folderIcons.v2"
    @Published var map: [String: FolderIcon] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: FolderIcon].self, from: data) {
            map = decoded
        }
    }

    func icon(for key: String) -> FolderIcon {
        map[key] ?? FolderIcon.auto(for: key)
    }

    func setIcon(_ icon: FolderIcon, for key: String) {
        map[key] = icon
        persist()
    }

    func resetIcon(for key: String) {
        map.removeValue(forKey: key)
        persist()
    }

    /// Copie une image PNG dans App Support/MiniFinder/Icons/ et retourne le chemin local.
    func importImage(from url: URL) -> String? {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let iconsDir = appSupport.appendingPathComponent("MiniFinder/Icons", isDirectory: true)
        try? fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        let dest = iconsDir.appendingPathComponent(UUID().uuidString + "_" + url.lastPathComponent)
        try? fm.copyItem(at: url, to: dest)
        return dest.path
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Auto-détection

extension FolderIcon {
    static func auto(for key: String) -> FolderIcon {
        let k = key.lowercased()
        for rule in Self.rules where rule.keywords.contains(where: { k.contains($0) }) {
            return FolderIcon(symbol: rule.symbol, colorHex: rule.c1, colorHex2: rule.c2)
        }
        return FolderIcon(symbol: "folder.fill", colorHex: "#3B82F6", colorHex2: "#6366F1")
    }

    private struct Rule {
        let keywords: [String]; let symbol: String; let c1: String; let c2: String
    }

    private static let rules: [Rule] = [
        Rule(keywords: ["film","films","movie","movies","cinéma","cinema"],
             symbol: "popcorn.fill",        c1: "#DC2626", c2: "#7F1D1D"),
        Rule(keywords: ["série","series","séries","télévisée","televisee","show"],
             symbol: "play.tv.fill",        c1: "#7C3AED", c2: "#4C1D95"),
        Rule(keywords: ["musique","music","audio","playlist"],
             symbol: "music.note.house.fill", c1: "#DB2777", c2: "#831843"),
        Rule(keywords: ["photo","photos","picture","pictures","image","images"],
             symbol: "photo.stack.fill",    c1: "#EA580C", c2: "#7C2D12"),
        Rule(keywords: ["document","documents","pdf","texte","text"],
             symbol: "doc.richtext.fill",   c1: "#D97706", c2: "#78350F"),
        Rule(keywords: ["download","downloads","téléchargement","telechargement"],
             symbol: "arrow.down.circle.fill", c1: "#16A34A", c2: "#14532D"),
        Rule(keywords: ["desktop","bureau"],
             symbol: "desktopcomputer",     c1: "#0284C7", c2: "#0C4A6E"),
        Rule(keywords: ["backup","sauvegarde"],
             symbol: "externaldrive.badge.checkmark", c1: "#475569", c2: "#1E293B"),
        Rule(keywords: ["archive"],
             symbol: "archivebox.fill",     c1: "#92400E", c2: "#451A03"),
        Rule(keywords: ["code","dev","xcode","projet","project","github","git"],
             symbol: "chevron.left.forwardslash.chevron.right", c1: "#0D9488", c2: "#042F2E"),
        Rule(keywords: ["design","figma","sketch","assets"],
             symbol: "paintpalette.fill",   c1: "#9333EA", c2: "#581C87"),
        Rule(keywords: ["jeux","game","games","gaming"],
             symbol: "gamecontroller.fill", c1: "#BE123C", c2: "#4C0519"),
        Rule(keywords: ["travail","work","pro","boulot"],
             symbol: "briefcase.fill",      c1: "#1D4ED8", c2: "#1E1B4B"),
        Rule(keywords: ["plex","media","multimedia","multimédia"],
             symbol: "play.rectangle.fill", c1: "#B45309", c2: "#451A03"),
        Rule(keywords: ["nas","synology","qnap"],
             symbol: "externaldrive.connected.to.line.below.fill", c1: "#0369A1", c2: "#0C4A6E"),
        Rule(keywords: ["reseau","réseau","network"],
             symbol: "network.badge.shield.half.filled", c1: "#0D9488", c2: "#042F2E"),
        Rule(keywords: ["home","maison"],
             symbol: "house.fill",          c1: "#2563EB", c2: "#1E3A8A"),
        Rule(keywords: ["application","applications","app","apps"],
             symbol: "square.grid.3x3.fill", c1: "#7C3AED", c2: "#4C1D95"),
        Rule(keywords: ["anime","dessin","cartoon"],
             symbol: "sparkles.tv.fill",    c1: "#C2410C", c2: "#7C2D12"),
        Rule(keywords: ["salon","living"],
             symbol: "sofa.fill",           c1: "#6D28D9", c2: "#2E1065"),
        Rule(keywords: ["disque","disk","external","externe"],
             symbol: "externaldrive.fill",  c1: "#374151", c2: "#111827"),
        Rule(keywords: ["2021","2022","2023","2024","2025","2026","2027"],
             symbol: "calendar.badge.clock", c1: "#0369A1", c2: "#1E3A8A"),
    ]
}

// MARK: - Vue icône style iOS app icon

struct SidebarIconView: View {
    let icon: FolderIcon
    var size: CGFloat = 28

    private var c1: Color { Color(hex: icon.colorHex) }
    private var c2: Color { Color(hex: icon.colorHex2 ?? icon.colorHex) }

    var body: some View {
        Group {
            if let imgPath = icon.imagePath,
               let nsImg = NSImage(contentsOfFile: imgPath) {
                // ── PNG custom (icône 3D importée) ─────────────────────────
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                // ── Style iOS app icon ──────────────────────────────────────
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22)
                        .fill(LinearGradient(
                            stops: [
                                .init(color: c1.lighter(by: 0.08), location: 0.0),
                                .init(color: c1,                   location: 0.5),
                                .init(color: c2,                   location: 1.0),
                            ],
                            startPoint: .topLeading,
                            endPoint:   .bottomTrailing
                        ))
                    RoundedRectangle(cornerRadius: size * 0.22)
                        .fill(LinearGradient(
                            colors: [.white.opacity(0.18), .clear],
                            startPoint: .top,
                            endPoint:   UnitPoint(x: 0.5, y: 0.55)
                        ))
                    Image(systemName: icon.symbol)
                        .font(.system(size: size * 0.50, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .white.opacity(0.65))
                        .shadow(color: .black.opacity(0.20), radius: 1, x: 0, y: 1)
                }
                .shadow(color: c2.opacity(0.50), radius: size * 0.18, x: 0, y: size * 0.10)
                .compositingGroup()
            }
        }
        .frame(width: size, height: size)
    }
}

// Helper : éclaircir une couleur via HSB
private extension Color {
    func lighter(by amount: CGFloat) -> Color {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue:        Double(h),
                     saturation: Double(max(0, s - amount * 0.2)),
                     brightness: Double(min(1, b + amount)),
                     opacity:    Double(a))
    }
}

// MARK: - SmartSidebarIcon : icônes PNG bundlées + custom utilisateur

struct SmartSidebarIcon: View {
    let path: String
    let fallbackIcon: FolderIcon
    var size: CGFloat = 28
    @ObservedObject var store = FolderIconStore.shared

    var body: some View {
        Group {
            if let custom = store.map[path] {
                // Icône custom choisie par l'utilisateur
                SidebarIconView(icon: custom, size: size)
            } else if let bundled = bundledImage(for: path) {
                // Icône PNG générée automatiquement
                Image(nsImage: bundled)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                // Fallback SF Symbol
                SidebarIconView(icon: fallbackIcon, size: size)
            }
        }
    }

    /// Cherche un PNG bundlé dans Icons3D/ selon la clé du chemin
    private func bundledImage(for key: String) -> NSImage? {
        let name = iconFileName(for: key)
        guard !name.isEmpty else { return nil }
        // Cherche dans le bundle de l'app
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Icons3D") {
            return NSImage(contentsOf: url)
        }
        // Fallback : cherche dans le même dossier que l'exécutable (dev)
        let devPath = Bundle.main.bundlePath + "/Contents/Resources/Icons3D/\(name).png"
        if FileManager.default.fileExists(atPath: devPath) {
            return NSImage(contentsOfFile: devPath)
        }
        return nil
    }

    /// Mappe une clé (chemin/favori) vers le nom de fichier PNG
    private func iconFileName(for key: String) -> String {
        let k = key.lowercased()
        // Favoris
        if k.contains("fav:") {
            let name = k.dropFirst(4)
            switch name {
            case "home":            return "home"
            case "applications", "toutes les apps": return "applications"
            case "desktop":         return "desktop"
            case "documents":       return "documents"
            case "downloads":       return "downloads"
            case "pictures":        return "pictures"
            case "music":           return "music_fav"
            case "movies":          return "movies"
            case "réseau", "reseau":return "network"
            default:                return ""
            }
        }
        // Volumes / NAS
        if k.contains("vol:") { return "volumes" }
        if k.contains("nas:") { return "nas" }
        // Chemins custom — on tente de matcher par mot-clé dans le nom
        let keywords: [(String, String)] = [
            ("films","films"), ("film","films"), ("cinéma","cinema"), ("cinema","cinema"),
            ("série","series"), ("series","series"), ("séries","series"),
            ("tv","tv"), ("télé","tv"),
            ("anime","anime"), ("dessin","anime"),
            ("plex","plex"),
            ("épisode","episodes"), ("episode","episodes"),
            ("saison","saisons"),
            ("4k","4k"), ("hdr","hdr"),
            ("sous-titre","sous_titres"), ("subtitle","sous_titres"),
            ("télécharg","a_telecharger"), ("download","a_telecharger"),
            ("garder","a_garder"),
            ("voir","a_voir"),
            ("favoris","favoris"),
            ("supprimer","a_supprimer"), ("trash","a_supprimer"),
            ("vidéo","videos"), ("video","videos"),
            ("kodi","kodi"), ("htpc","kodi"),
            ("cours","en_cours"),
            ("nouveau","nouveautes"), ("new","nouveautes"),
            ("collection","collections"),
            ("marqué","marque"), ("marque","marque"),
            ("utilisateur","multi_user"), ("multi","multi_user"),
            ("musique","musique"), ("music","musique"),
            ("playlist","playlists"),
            ("audio","audio"),
            ("podcast","podcasts"),
            ("radio","radio"),
            ("album","albums"),
            ("enreg","enregistrements"), ("micro","enregistrements"),
            ("hi-fi","hifi"), ("hifi","hifi"),
            ("nas","nas"), ("synology","nas"), ("qnap","nas"),
            ("réseau","network"), ("network","network"),
            ("volume","volumes"), ("disque","volumes"),
            ("document","documents"), ("pdf","documents"),
            ("photo","pictures"), ("image","pictures"),
        ]
        for (kw, fname) in keywords {
            if k.contains(kw) { return fname }
        }
        return ""
    }
}

// MARK: - Catalogue

struct IconEntry: Identifiable {
    let id = UUID()
    let symbol: String
    let label: String
    let c1: String      // couleur principale
    let c2: String      // couleur secondaire (dégradé)
}

let sidebarIconCatalog: [(category: String, icons: [IconEntry])] = [
    ("Films & Séries", [
        IconEntry(symbol: "popcorn.fill",                          label: "Films",         c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "film.stack.fill",                       label: "Médiathèque",   c1: "#991B1B", c2: "#450A0A"),
        IconEntry(symbol: "play.tv.fill",                          label: "Séries",        c1: "#7C3AED", c2: "#4C1D95"),
        IconEntry(symbol: "tv.fill",                               label: "TV",            c1: "#6D28D9", c2: "#2E1065"),
        IconEntry(symbol: "sparkles.tv.fill",                      label: "Anime",         c1: "#EA580C", c2: "#7C2D12"),
        IconEntry(symbol: "play.rectangle.fill",                   label: "Plex",          c1: "#D97706", c2: "#78350F"),
        IconEntry(symbol: "rectangle.stack.fill",                  label: "Épisodes",      c1: "#B45309", c2: "#451A03"),
        IconEntry(symbol: "list.bullet.rectangle.fill",            label: "Saisons",       c1: "#1D4ED8", c2: "#1E1B4B"),
        IconEntry(symbol: "4k.tv.fill",                            label: "4K",            c1: "#0369A1", c2: "#0C4A6E"),
        IconEntry(symbol: "hdr.fill",                              label: "HDR",           c1: "#065F46", c2: "#022C22"),
        IconEntry(symbol: "doc.text.fill",                         label: "Sous-titres",   c1: "#374151", c2: "#111827"),
        IconEntry(symbol: "arrow.down.circle.fill",                label: "À télécharger", c1: "#16A34A", c2: "#14532D"),
        IconEntry(symbol: "checkmark.seal.fill",                   label: "À garder",      c1: "#0891B2", c2: "#164E63"),
        IconEntry(symbol: "clock.fill",                            label: "À voir",        c1: "#9333EA", c2: "#581C87"),
        IconEntry(symbol: "star.fill",                             label: "Favoris",       c1: "#D97706", c2: "#92400E"),
        IconEntry(symbol: "trash.fill",                            label: "À supprimer",   c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "film.fill",                             label: "Cinéma",        c1: "#7F1D1D", c2: "#450A0A"),
        IconEntry(symbol: "video.fill",                            label: "Vidéos",        c1: "#1E40AF", c2: "#1E3A8A"),
        IconEntry(symbol: "tv.and.mediabox",                       label: "Kodi / HTPC",   c1: "#155E75", c2: "#083344"),
        IconEntry(symbol: "antenna.radiowaves.left.and.right",     label: "En cours",      c1: "#BE123C", c2: "#4C0519"),
        IconEntry(symbol: "calendar.badge.clock",                  label: "Nouveautés",    c1: "#0369A1", c2: "#1E3A8A"),
        IconEntry(symbol: "square.3.layers.3d.down.right",         label: "Collections",   c1: "#6D28D9", c2: "#4C1D95"),
        IconEntry(symbol: "flag.fill",                             label: "Marqué",        c1: "#C2410C", c2: "#7C2D12"),
        IconEntry(symbol: "person.2.fill",                         label: "Multi-utilisateur", c1: "#0D9488", c2: "#042F2E"),
    ]),
    ("Musique & Audio", [
        IconEntry(symbol: "music.note.house.fill",                 label: "Musique",       c1: "#DB2777", c2: "#831843"),
        IconEntry(symbol: "music.note.list",                       label: "Playlists",     c1: "#9D174D", c2: "#500724"),
        IconEntry(symbol: "headphones.circle.fill",                label: "Audio",         c1: "#7C3AED", c2: "#3B0764"),
        IconEntry(symbol: "waveform.circle.fill",                  label: "Podcasts",      c1: "#6D28D9", c2: "#2E1065"),
        IconEntry(symbol: "radio.fill",                            label: "Radio",         c1: "#0369A1", c2: "#0C4A6E"),
        IconEntry(symbol: "music.quarternote.3",                   label: "Albums",        c1: "#BE185D", c2: "#831843"),
        IconEntry(symbol: "mic.fill",                              label: "Enreg.",        c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "hifispeaker.fill",                      label: "Hi-Fi",         c1: "#374151", c2: "#111827"),
    ]),
    ("Travail", [
        IconEntry(symbol: "doc.richtext.fill",                     label: "Documents",  c1: "#D97706", c2: "#92400E"),
        IconEntry(symbol: "doc.badge.gearshape.fill",              label: "Config",     c1: "#374151", c2: "#0F172A"),
        IconEntry(symbol: "folder.fill.badge.gear",                label: "Projet",     c1: "#0369A1", c2: "#1E3A8A"),
        IconEntry(symbol: "briefcase.fill",                        label: "Travail",    c1: "#1D4ED8", c2: "#1E1B4B"),
        IconEntry(symbol: "chart.bar.fill",                        label: "Stats",      c1: "#059669", c2: "#064E3B"),
        IconEntry(symbol: "chart.pie.fill",                        label: "Rapports",   c1: "#0891B2", c2: "#164E63"),
        IconEntry(symbol: "envelope.fill",                         label: "Mail",       c1: "#2563EB", c2: "#1E40AF"),
        IconEntry(symbol: "calendar.badge.clock",                  label: "Agenda",     c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "chevron.left.forwardslash.chevron.right", label: "Code",     c1: "#0D9488", c2: "#042F2E"),
        IconEntry(symbol: "paintpalette.fill",                     label: "Design",     c1: "#9333EA", c2: "#581C87"),
        IconEntry(symbol: "cube.fill",                             label: "3D",         c1: "#0284C7", c2: "#0C4A6E"),
        IconEntry(symbol: "hammer.fill",                           label: "Outils",     c1: "#92400E", c2: "#451A03"),
        IconEntry(symbol: "pencil.and.list.clipboard",             label: "Notes",      c1: "#CA8A04", c2: "#713F12"),
        IconEntry(symbol: "person.crop.rectangle.stack.fill",      label: "Contacts",   c1: "#0E7490", c2: "#083344"),
        IconEntry(symbol: "sterlingsign.circle.fill",              label: "Finance",    c1: "#15803D", c2: "#14532D"),
        IconEntry(symbol: "building.2.fill",                       label: "Pro",        c1: "#374151", c2: "#111827"),
    ]),
    ("Système", [
        IconEntry(symbol: "house.fill",                            label: "Home",       c1: "#2563EB", c2: "#1E3A8A"),
        IconEntry(symbol: "desktopcomputer",                       label: "Bureau",     c1: "#0284C7", c2: "#0C4A6E"),
        IconEntry(symbol: "arrow.down.circle.fill",                label: "Télécharg.", c1: "#16A34A", c2: "#14532D"),
        IconEntry(symbol: "externaldrive.fill",                    label: "Disque",     c1: "#475569", c2: "#1E293B"),
        IconEntry(symbol: "externaldrive.connected.to.line.below.fill", label: "NAS",  c1: "#0369A1", c2: "#0C4A6E"),
        IconEntry(symbol: "server.rack",                           label: "Serveur",    c1: "#1D4ED8", c2: "#1E1B4B"),
        IconEntry(symbol: "network.badge.shield.half.filled",      label: "Réseau",     c1: "#0D9488", c2: "#042F2E"),
        IconEntry(symbol: "square.grid.3x3.fill",                  label: "Apps",       c1: "#7C3AED", c2: "#4C1D95"),
        IconEntry(symbol: "sofa.fill",                             label: "Salon",      c1: "#6D28D9", c2: "#2E1065"),
        IconEntry(symbol: "wifi",                                   label: "Wi-Fi",     c1: "#0EA5E9", c2: "#0369A1"),
        IconEntry(symbol: "cloud.fill",                            label: "Cloud",      c1: "#38BDF8", c2: "#0369A1"),
        IconEntry(symbol: "icloud.and.arrow.down.fill",            label: "iCloud",     c1: "#3B82F6", c2: "#1D4ED8"),
        IconEntry(symbol: "externaldrive.badge.checkmark",         label: "Backup",     c1: "#059669", c2: "#064E3B"),
        IconEntry(symbol: "archivebox.fill",                       label: "Archive",    c1: "#B45309", c2: "#78350F"),
        IconEntry(symbol: "trash.fill",                            label: "Corbeille",  c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "gearshape.fill",                        label: "Système",    c1: "#374151", c2: "#111827"),
    ]),
    ("Perso", [
        IconEntry(symbol: "star.fill",                             label: "Favori",     c1: "#D97706", c2: "#92400E"),
        IconEntry(symbol: "heart.fill",                            label: "Aimé",       c1: "#E11D48", c2: "#881337"),
        IconEntry(symbol: "bookmark.fill",                         label: "Marque-p.",  c1: "#7C3AED", c2: "#4C1D95"),
        IconEntry(symbol: "tag.fill",                              label: "Tag",        c1: "#059669", c2: "#064E3B"),
        IconEntry(symbol: "lock.fill",                             label: "Privé",      c1: "#374151", c2: "#0F172A"),
        IconEntry(symbol: "bolt.fill",                             label: "Rapide",     c1: "#CA8A04", c2: "#713F12"),
        IconEntry(symbol: "gift.fill",                             label: "Cadeau",     c1: "#DB2777", c2: "#831843"),
        IconEntry(symbol: "person.fill",                           label: "Perso",      c1: "#2563EB", c2: "#1E3A8A"),
        IconEntry(symbol: "flag.fill",                             label: "Marqué",     c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "tray.full.fill",                        label: "Boîte",      c1: "#0369A1", c2: "#0C4A6E"),
        IconEntry(symbol: "mappin.and.ellipse",                    label: "Lieu",       c1: "#E11D48", c2: "#881337"),
        IconEntry(symbol: "figure.walk",                           label: "Activité",   c1: "#16A34A", c2: "#14532D"),
        IconEntry(symbol: "trophy.fill",                           label: "Réussite",   c1: "#D97706", c2: "#78350F"),
        IconEntry(symbol: "camera.macro.circle.fill",              label: "Nature",     c1: "#15803D", c2: "#14532D"),
        IconEntry(symbol: "fork.knife.circle.fill",                label: "Cuisine",    c1: "#DC2626", c2: "#7F1D1D"),
        IconEntry(symbol: "airplane.circle.fill",                  label: "Voyages",    c1: "#0284C7", c2: "#075985"),
    ]),
]


let sidebarIconColors: [(name: String, c1: String, c2: String)] = [
    ("Rouge",    "#EF4444", "#B91C1C"),
    ("Orange",   "#F97316", "#C2410C"),
    ("Ambre",    "#F59E0B", "#B45309"),
    ("Lime",     "#84CC16", "#3F6212"),
    ("Vert",     "#22C55E", "#15803D"),
    ("Émeraude", "#10B981", "#065F46"),
    ("Teal",     "#14B8A6", "#0D9488"),
    ("Cyan",     "#06B6D4", "#0E7490"),
    ("Bleu",     "#3B82F6", "#1D4ED8"),
    ("Indigo",   "#6366F1", "#4338CA"),
    ("Violet",   "#8B5CF6", "#6D28D9"),
    ("Fuchsia",  "#D946EF", "#A21CAF"),
    ("Rose",     "#EC4899", "#BE185D"),
    ("Slate",    "#64748B", "#334155"),
    ("Zinc",     "#71717A", "#3F3F46"),
    ("Nuit",     "#1E40AF", "#0F172A"),
]

// MARK: - Picker

struct FolderIconPicker: View {
    let itemKey: String
    let itemLabel: String
    @ObservedObject var store: FolderIconStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSymbol: String
    @State private var selectedC1: String
    @State private var selectedC2: String
    @State private var selectedImagePath: String?
    @State private var showImageImporter = false

    init(itemKey: String, itemLabel: String, store: FolderIconStore) {
        self.itemKey   = itemKey
        self.itemLabel = itemLabel
        self.store     = store
        let cur = store.icon(for: itemKey)
        _selectedSymbol    = State(initialValue: cur.symbol)
        _selectedC1        = State(initialValue: cur.colorHex)
        _selectedC2        = State(initialValue: cur.colorHex2 ?? cur.colorHex)
        _selectedImagePath = State(initialValue: cur.imagePath)
    }

    private var previewIcon: FolderIcon {
        FolderIcon(symbol: selectedSymbol, colorHex: selectedC1, colorHex2: selectedC2,
                   imagePath: selectedImagePath)
    }

    var body: some View {
        VStack(spacing: 0) {

            // ── Header ──────────────────────────────────────────────────────
            HStack(spacing: 16) {
                SidebarIconView(icon: previewIcon, size: 64)
                    .animation(.spring(duration: 0.2), value: selectedSymbol)
                    .animation(.spring(duration: 0.2), value: selectedC1)
                    .animation(.spring(duration: 0.2), value: selectedImagePath)
                VStack(alignment: .leading, spacing: 4) {
                    Text(itemLabel).font(.title3.weight(.semibold))
                    Text("Icône et couleur").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                // Bouton importer image
                Button {
                    openImagePicker()
                } label: {
                    Label("Importer une image…", systemImage: "photo.badge.plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .help("Importer un PNG ou JPEG (icônes 3D, etc.)")

                if selectedImagePath != nil {
                    Button {
                        selectedImagePath = nil
                    } label: {
                        Label("Retirer l'image", systemImage: "xmark.circle.fill")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .background(.ultraThinMaterial)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {

                    // Message si image custom active
                    if selectedImagePath != nil {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                            Text("Image personnalisée active — les couleurs et symboles sont ignorés.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(.secondary.opacity(0.1))
                        .cornerRadius(8)
                    }

                    // Palette couleurs
                    VStack(alignment: .leading, spacing: 10) {
                        Text("COULEUR").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 6), count: 16), spacing: 8) {
                            ForEach(sidebarIconColors, id: \.c1) { c in
                                colorSwatch(c1: c.c1, c2: c.c2)
                            }
                        }
                    }
                    .opacity(selectedImagePath != nil ? 0.35 : 1.0)

                    Divider()

                    // Catalogue SF Symbols
                    ForEach(sidebarIconCatalog, id: \.category) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.category.uppercased())
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: 6), count: 8), spacing: 8) {
                                ForEach(group.icons) { entry in iconCell(entry) }
                            }
                        }
                    }
                    .opacity(selectedImagePath != nil ? 0.35 : 1.0)
                }
                .padding(20)
            }

            Divider()

            HStack {
                Button("Réinitialiser") { store.resetIcon(for: itemKey); dismiss() }
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuler") { dismiss() }
                Button("Appliquer") { store.setIcon(previewIcon, for: itemKey); dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 600, height: 620)
    }

    // ── Ouvre un NSOpenPanel pour sélectionner une image ──────────────────────

    private func openImagePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories    = false
        panel.canChooseFiles          = true
        panel.allowedContentTypes     = [.png, .jpeg, .tiff, .gif, .webP, .bmp, .heic]
        panel.title                   = "Choisir une icône"
        panel.prompt                  = "Utiliser cette image"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if let path = store.importImage(from: url) {
                selectedImagePath = path
            }
        }
    }

    // ── Swatches & cells ───────────────────────────────────────────────────────

    @ViewBuilder
    private func colorSwatch(c1: String, c2: String) -> some View {
        let isSelected = selectedC1 == c1
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Color(hex: c1), Color(hex: c2)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 36, height: 36)
                .shadow(color: Color(hex: c1).opacity(0.5), radius: isSelected ? 5 : 1, y: 1)
            if isSelected {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.9), lineWidth: 2)
                    .frame(width: 36, height: 36)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
            }
        }
        .scaleEffect(isSelected ? 1.12 : 1.0)
        .animation(.spring(duration: 0.15), value: isSelected)
        .onTapGesture { selectedC1 = c1; selectedC2 = c2; selectedImagePath = nil }
    }

    @ViewBuilder
    private func iconCell(_ entry: IconEntry) -> some View {
        let isSelected = selectedSymbol == entry.symbol
        let c1 = isSelected ? selectedC1 : entry.c1
        let c2 = isSelected ? selectedC2 : entry.c2
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [Color(hex: c1), Color(hex: c2)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 52, height: 52)
                    .shadow(color: Color(hex: c1).opacity(isSelected ? 0.6 : 0.3),
                            radius: isSelected ? 6 : 3, y: 2)
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [.white.opacity(0.18), .clear],
                                        startPoint: .top, endPoint: .center))
                    .frame(width: 52, height: 52)
                Image(systemName: entry.symbol)
                    .font(.system(size: 22, weight: .medium))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .white.opacity(0.6))
            }
            .scaleEffect(isSelected ? 1.08 : 1.0)
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, Color(hex: selectedC1))
                        .offset(x: 4, y: -4)
                }
            }
            Text(entry.label)
                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color(hex: selectedC1) : .secondary)
                .lineLimit(1)
        }
        .animation(.spring(duration: 0.15), value: isSelected)
        .onTapGesture { selectedSymbol = entry.symbol; selectedImagePath = nil }
    }
}
