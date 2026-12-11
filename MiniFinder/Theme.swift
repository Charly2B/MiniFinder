import SwiftUI
import AppKit
import Combine

// MARK: - Hex <-> Color
extension Color {
    /// Converts Color to hex string "#RRGGBB"
    var hexString: String {
        let ns = NSColor(self)
        guard let rgb = ns.usingColorSpace(.deviceRGB) else { return "#000000" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)

        let a, r, g, b: UInt64
        switch cleaned.count {
        case 8: (a, r, g, b) = (int >> 24, (int >> 16) & 0xff, (int >> 8) & 0xff, int & 0xff)
        case 6: (a, r, g, b) = (255, int >> 16, (int >> 8) & 0xff, int & 0xff)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }

        self.init(.sRGB,
                  red: Double(r) / 255,
                  green: Double(g) / 255,
                  blue: Double(b) / 255,
                  opacity: Double(a) / 255)
    }
}

extension NSColor {
    func toHex(includeAlpha: Bool = false) -> String {
        guard let rgb = usingColorSpace(.deviceRGB) else { return "#000000" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        let a = Int(round(rgb.alphaComponent * 255))
        if includeAlpha {
            return String(format: "#%02X%02X%02X%02X", a, r, g, b)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - Theme Keys (top-level pour être accessible partout)

enum ThemeKey {
    case sidebarBg, sidebarText, toolbarBg, nasHeaderBg, col0, col1, col2, col3, mainText, selection

    /// Colonne de fichiers (perforations du style Pellicule).
    var isFileColumn: Bool {
        switch self {
        case .col0, .col1, .col2, .col3: return true
        default: return false
        }
    }

    static func column(_ index: Int) -> ThemeKey {
        let keys: [ThemeKey] = [.col0, .col1, .col2, .col3]
        return keys[max(0, index) % keys.count]
    }

    var displayName: String {
        switch self {
        case .col0: return "Colonne 1"
        case .col1: return "Colonne 2"
        case .col2: return "Colonne 3"
        case .col3: return "Colonne 4"
        case .sidebarBg: return "Fond sidebar"
        case .sidebarText: return "Texte sidebar"
        case .toolbarBg: return "Fond barre d'outils"
        case .nasHeaderBg: return "En-tête NAS"
        case .mainText: return "Texte principal"
        case .selection: return "Sélection"
        }
    }
}

// MARK: - Theme Store (simple + persistant)
final class ThemeStore: ObservableObject {
    // Version — force la migration vers la palette MiniFinder actuelle.
    @AppStorage("theme.designVersion") private var designVersion: Int = 0

    // Sidebar
    @AppStorage("theme.sidebarBg") private var sidebarBgHex: String = "#1B1D23"
    @AppStorage("theme.sidebarText") private var sidebarTextHex: String = "#A8ADB7"

    // Barre d'icônes
    @AppStorage("theme.toolbarBg") private var toolbarBgHex: String = "#15171C"

    // Header NAS
    @AppStorage("theme.nasHeaderBg") private var nasHeaderBgHex: String = "#1B1D23"

    // Colonnes — alternance ultra-subtile, palette froide cohérente
    @AppStorage("theme.col0") private var col0Hex: String = "#202228"
    @AppStorage("theme.col1") private var col1Hex: String = "#24262D"
    @AppStorage("theme.col2") private var col2Hex: String = "#202228"
    @AppStorage("theme.col3") private var col3Hex: String = "#24262D"

    // Texte/selection — amber cuivré comme accent signature
    @AppStorage("theme.mainText") private var mainTextHex: String = "#F2F3F5"
    @AppStorage("theme.selection") private var selectionHex: String = "#D4954A"
    @AppStorage("theme.glassBackgrounds") private var glassBackgrounds: Bool = true
    /// Style Cinémathèque : titres de colonnes et de fiches en police à empattements (New York).
    @AppStorage("theme.serifTitles") private var serifTitles: Bool = false
    /// Style Cinémathèque : bas de la colonne d'une série teinté par les couleurs de son affiche.
    @AppStorage("theme.posterTint") private var posterTint: Bool = false
    /// Style d'interface choisi (Thème › Style) : palette + décors.
    @AppStorage("theme.style") private var styleRaw: String = AppStyle.cinematheque.rawValue

    init() {
        if designVersion < 4 {
            toolbarBgHex   = "#15171C"
            sidebarBgHex   = "#1B1D23"
            sidebarTextHex = "#A8ADB7"
            nasHeaderBgHex = "#1B1D23"
            col0Hex        = "#202228"
            col1Hex        = "#24262D"
            col2Hex        = "#202228"
            col3Hex        = "#24262D"
            mainTextHex    = "#F2F3F5"
            selectionHex   = "#D4954A"
            designVersion  = 4
        }
        if designVersion < 5 {
            // Style choisi par l'utilisateur le 29/11/2026 : Cinémathèque (sombre chaud, opaque).
            if let cinema = ThemePreset.all.first(where: { $0.name == ThemePreset.cinematheque }) {
                setHex(cinema.toolbarBg, for: .toolbarBg)
                setHex(cinema.sidebarBg, for: .sidebarBg)
                setHex(cinema.nasHeaderBg, for: .nasHeaderBg)
                for (index, key) in [ThemeKey.col0, .col1, .col2, .col3].enumerated() { setHex(cinema.cols[index], for: key) }
                setHex(cinema.mainText, for: .mainText)
                setHex(cinema.selection, for: .selection)
                serifTitles = cinema.serifTitles
                posterTint = cinema.posterTint
            }
            sidebarTextHex = "#B5AA9C"
            glassBackgrounds = false
            designVersion = 5
        }
        if designVersion < 6 {
            // Demande du 09/12/2026 : la teinte gris-bleu de la fenêtre inactive, fixe.
            // Le verre (Fond Glass) laisse passer le fond d'écran en couleurs vives dès que la
            // fenêtre est au premier plan ; un fond opaque ne dépend plus de la fenêtre active.
            for key in [ThemeKey.toolbarBg, .sidebarBg, .nasHeaderBg, .col0, .col1, .col2, .col3] {
                setHex("#456169", for: key)
            }
            glassBackgrounds = false
            designVersion = 6
        }
    }

    /// Police des titres (colonnes, fiches) selon le style.
    var titleDesign: Font.Design { serifTitles ? .serif : .default }
    var usesPosterTint: Bool { posterTint }
    /// Style Cinémathèque : boutons de la barre du haut en laiton gravé.
    var usesBrassButtons: Bool { serifTitles }

    /// Style d'interface actif ; nil quand un simple préréglage de couleurs est appliqué.
    var activeStyle: AppStyle? { serifTitles ? (AppStyle(rawValue: styleRaw) ?? .cinematheque) : nil }

    /// Fond opaque des listes AppKit ; transparent en verre ou sous une texture (velours, noyer…).
    var listsDrawBackground: Bool { !glassBackgrounds && !(activeStyle?.hasTexture ?? false) }

    func apply(style: AppStyle) {
        apply(preset: style.preset)
        styleRaw = style.rawValue
        glassBackgrounds = false
        objectWillChange.send()
    }

    var sidebarBackground: Color { Color(hex: sidebarBgHex) }
    var sidebarText: Color { Color(hex: sidebarTextHex) }
    var toolbarBackground: Color { Color(hex: toolbarBgHex) }
    var nasHeaderBackground: Color { Color(hex: nasHeaderBgHex) }
    var mainText: Color { Color(hex: mainTextHex) }
    var selection: Color { Color(hex: selectionHex) }
    var usesGlassBackgrounds: Bool { glassBackgrounds }

    var glassBinding: Binding<Bool> {
        Binding<Bool>(
            get: { self.glassBackgrounds },
            set: { newValue in
                self.glassBackgrounds = newValue
                self.objectWillChange.send()
            }
        )
    }

    func columnBackground(for index: Int) -> Color {
        color(for: .column(index))
    }

    func color(for key: ThemeKey) -> Color { Color(hex: hex(for: key)) }

    func hexValue(for key: ThemeKey) -> String { hex(for: key) }

    func appKitBackgroundColor(for key: ThemeKey) -> NSColor {
        Self.appKitBackgroundColor(hex: hex(for: key), usesGlass: usesGlassBackgrounds)
    }

    static func appKitBackgroundColor(hex: String, usesGlass: Bool) -> NSColor {
        if usesGlass { return .clear }
        return nsColor(fromHex: hex)
    }

    func binding(for key: ThemeKey) -> Binding<Color> {
        Binding<Color>(
            get: { Color(hex: self.hex(for: key)) },
            set: { newColor in
                let ns = NSColor(newColor)
                self.setHex(ns.toHex(), for: key)
                self.objectWillChange.send()
            }
        )
    }

    private func hex(for key: ThemeKey) -> String {
        switch key {
        case .sidebarBg:    return sidebarBgHex
        case .sidebarText:  return sidebarTextHex
        case .toolbarBg:    return toolbarBgHex
        case .nasHeaderBg:  return nasHeaderBgHex
        case .col0:         return col0Hex
        case .col1:         return col1Hex
        case .col2:         return col2Hex
        case .col3:         return col3Hex
        case .mainText:     return mainTextHex
        case .selection:    return selectionHex
        }
    }

    /// Applique un hex directement (sans conversion Color/NSColor) et adapte le texte.
    func applyHex(_ hex: String, for key: ThemeKey) {
        setHex(hex, for: key)
        // Sidebar : adapte le texte associé
        if case .sidebarBg = key {
            setHex(readableTextHexFromHex(hex), for: .sidebarText)
        }
        // Colonnes : la couleur de texte est calculée par colonne à la volée (pas de .mainText global)
        objectWillChange.send()
    }

    /// Change la couleur de fond et adapte automatiquement la couleur du texte associé.
    func setBackground(_ color: Color, for key: ThemeKey) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        applyHex(String(format: "#%02X%02X%02X", r, g, b), for: key)
    }

    private func readableTextHexFromHex(_ hex: String) -> String {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xff) / 255
        let g = Double((v >>  8) & 0xff) / 255
        let b = Double( v        & 0xff) / 255
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return lum > 0.55 ? "#1A1A1A" : "#F0F0F0"
    }

    private static func nsColor(fromHex hex: String) -> NSColor {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = CGFloat((v >> 16) & 0xff) / 255
        let g = CGFloat((v >>  8) & 0xff) / 255
        let b = CGFloat( v        & 0xff) / 255
        return NSColor(colorSpace: .sRGB, components: [r, g, b, 1.0], count: 4)
    }

    func apply(preset: ThemePreset) {
        setHex(preset.toolbarBg,    for: .toolbarBg)
        setHex(preset.sidebarBg,    for: .sidebarBg)
        setHex(preset.nasHeaderBg,  for: .nasHeaderBg)
        setHex(preset.cols[0],      for: .col0)
        setHex(preset.cols[1],      for: .col1)
        setHex(preset.cols[2],      for: .col2)
        setHex(preset.cols[3],      for: .col3)
        setHex(preset.mainText,     for: .mainText)
        setHex(preset.selection,    for: .selection)
        serifTitles = preset.serifTitles
        posterTint = preset.posterTint
        objectWillChange.send()
    }

    private func setHex(_ value: String, for key: ThemeKey) {
        switch key {
        case .sidebarBg:    sidebarBgHex = value
        case .sidebarText:  sidebarTextHex = value
        case .toolbarBg:    toolbarBgHex = value
        case .nasHeaderBg:  nasHeaderBgHex = value
        case .col0:         col0Hex = value
        case .col1:         col1Hex = value
        case .col2:         col2Hex = value
        case .col3:         col3Hex = value
        case .mainText:     mainTextHex = value
        case .selection:    selectionHex = value
        }
    }
}

// MARK: - Fond Glass Tahoe

struct ThemeSurfaceBackground: View {
    @ObservedObject var theme: ThemeStore
    let key: ThemeKey
    var cornerRadius: CGFloat = 0
    /// Perforations du style Pellicule : seulement sur les colonnes de fichiers (opt-in),
    /// jamais sur le fond de la fenêtre, la liste des partages ou la recherche.
    var perforates = false

    var body: some View {
        let color = theme.color(for: key)
        Group {
            if theme.usesGlassBackgrounds {
                glassSurface(color)
            } else if let style = theme.activeStyle, style.hasTexture {
                StyleTexture(style: style, base: color, perforated: perforates && key.isFileColumn)
            } else {
                color
            }
        }
        // Fond purement décoratif : sans cela SwiftUI garde pour lui les clics dans le vide
        // d'une liste AppKit posée dessus (clic droit « Coller » sous les fichiers).
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func glassSurface(_ color: Color) -> some View {
        if #available(macOS 26.0, *) {
            Rectangle()
                .fill(color.opacity(0.26))
                .overlay(Color.white.opacity(0.035))
                .glassEffect(.regular.tint(color.opacity(0.34)), in: .rect(cornerRadius: cornerRadius))
        } else {
            color.opacity(0.88)
        }
    }
}

// MARK: - Carte flottante (sidebar et colonnes)

extension View {
    /// Panneau détaché du fond : coins arrondis, reflet haut, liseré et ombre.
    func floatingCard(theme: ThemeStore) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return self
            .overlay {
                LinearGradient(colors: [Color.white.opacity(0.05), .clear],
                               startPoint: .top, endPoint: .center)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
            // Bordure du style (laiton, filets dorés…) ou liseré simple ; jamais cliquable.
            .overlay {
                StyleBorder(style: theme.activeStyle ?? .cinematheque, cornerRadius: 10,
                            fallback: theme.mainText.opacity(0.18))
            }
            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
    }
}

// MARK: - BackgroundColorPicker (NSColorPanel singleton)

/// Ouvre NSColorPanel et notifie à chaque changement de couleur.
final class BackgroundColorPicker: NSObject {
    static let shared = BackgroundColorPicker()
    private var onHex: ((String) -> Void)?

    func present(initialColor: Color, onChange: @escaping (String) -> Void) {
        self.onHex = onChange
        let panel = NSColorPanel.shared
        panel.color = NSColor(initialColor).usingColorSpace(.deviceRGB) ?? NSColor(initialColor)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc func colorChanged(_ sender: NSColorPanel) {
        guard let rgb = sender.color.usingColorSpace(.sRGB) else { return }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        onHex?(String(format: "#%02X%02X%02X", r, g, b))
    }
}

// MARK: - ColorWellView (NSColorWell natif macOS 13+)

struct ColorWellView: NSViewRepresentable {
    @Binding var color: Color

    func makeNSView(context: Context) -> NSColorWell {
        let well: NSColorWell
        if #available(macOS 13, *) {
            well = NSColorWell(style: .expanded)
        } else {
            well = NSColorWell()
        }
        well.isBordered = false
        well.target = context.coordinator
        well.action = #selector(Coordinator.colorChanged(_:))
        return well
    }

    func updateNSView(_ nsView: NSColorWell, context: Context) {
        context.coordinator.binding = $color
        let target = NSColor(color).usingColorSpace(.deviceRGB) ?? NSColor(color)
        if nsView.color != target {
            nsView.color = target
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(binding: $color) }

    class Coordinator: NSObject {
        var binding: Binding<Color>
        init(binding: Binding<Color>) { self.binding = binding }

        @objc func colorChanged(_ sender: NSColorWell) {
            binding.wrappedValue = Color(sender.color)
        }
    }
}

// MARK: - Préréglages thème

struct ThemePreset: Identifiable {
    let id = UUID()
    let name: String
    let toolbarBg: String
    let sidebarBg: String
    let nasHeaderBg: String
    let cols: [String]
    let mainText: String
    let selection: String
    var serifTitles = false
    var posterTint = false

    static let cinematheque = "Cinémathèque"

    func apply(to theme: ThemeStore) {
        theme.apply(preset: self)
    }

    static let all: [ThemePreset] = [
        // Sombre chaud façon programme de cinéma : titres en serif, teinte tirée des affiches.
        ThemePreset(name: cinematheque, toolbarBg: "#1D1916", sidebarBg: "#1A1613",
                    nasHeaderBg: "#1D1916", cols: ["#1D1916","#201B18","#1D1916","#201B18"],
                    mainText: "#ECE4D8", selection: "#D99A52", serifTitles: true, posterTint: true),
        ThemePreset(name: "MiniFinder",  toolbarBg: "#15171C", sidebarBg: "#1B1D23",
                    nasHeaderBg: "#1B1D23", cols: ["#202228","#24262D","#202228","#24262D"],
                    mainText: "#F2F3F5", selection: "#D4954A"),
        ThemePreset(name: "Dusk",        toolbarBg: "#12131A", sidebarBg: "#161B2C",
                    nasHeaderBg: "#161B2C", cols: ["#1E1F28","#1B1C24","#1E1F28","#1B1C24"],
                    mainText: "#C2C8D6", selection: "#D4954A"),
        ThemePreset(name: "Minuit",      toolbarBg: "#000000", sidebarBg: "#0F172A",
                    nasHeaderBg: "#1E3A5F", cols: ["#1E293B","#0F2233","#1A2744","#0D1B2A"],
                    mainText: "#E2E8F0", selection: "#3B82F6"),
        ThemePreset(name: "Ardoise",     toolbarBg: "#1C1C1E", sidebarBg: "#2C2C2E",
                    nasHeaderBg: "#3A3A3C", cols: ["#2C2C2E","#383838","#2A2A2C","#323234"],
                    mainText: "#F5F5F7", selection: "#0A84FF"),
        ThemePreset(name: "Forêt",       toolbarBg: "#0D1F0D", sidebarBg: "#1A2E1A",
                    nasHeaderBg: "#1F3B1F", cols: ["#1A2E1A","#162614","#1C3020","#142218"],
                    mainText: "#D1FAE5", selection: "#22C55E"),
        ThemePreset(name: "Bordeaux",    toolbarBg: "#1A0A0A", sidebarBg: "#2D1515",
                    nasHeaderBg: "#3D1A1A", cols: ["#2D1515","#3A1010","#281212","#321818"],
                    mainText: "#FEE2E2", selection: "#EF4444"),
        ThemePreset(name: "Océan",       toolbarBg: "#020B18", sidebarBg: "#0C2340",
                    nasHeaderBg: "#0E3259", cols: ["#0C2340","#0A1E36","#0E2848","#08182E"],
                    mainText: "#BAE6FD", selection: "#0EA5E9"),
        ThemePreset(name: "Aubergine",   toolbarBg: "#12001F", sidebarBg: "#1E0A30",
                    nasHeaderBg: "#2D1245", cols: ["#1E0A30","#250D3A","#1A0828","#200B35"],
                    mainText: "#E9D5FF", selection: "#A855F7"),
    ]
}

// MARK: - ThemeSettingsView

struct ThemeSettingsView: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var closeHovered = false

    var body: some View {
        VStack(spacing: 0) {

            // ── Titre fenêtre ────────────────────────────────────────────────
            ZStack {
                Text("Thème")
                    .font(.app(size: 13, weight: .semibold))
                HStack {
                    // Bouton fermer style macOS
                    Button { dismiss() } label: {
                        ZStack {
                            Circle()
                                .fill(closeHovered ? Color(hex: "#FF5F57") : Color(nsColor: .tertiaryLabelColor).opacity(0.6))
                                .frame(width: 12, height: 12)
                            if closeHovered {
                                Image(systemName: "xmark")
                                    .font(.app(size: 6, weight: .bold))
                                    .foregroundStyle(.black.opacity(0.55))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { closeHovered = $0 }
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 40)

            Divider()

            // ── Contenu scrollable ───────────────────────────────────────────
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    // Styles complets (palette + décors), boutons en laiton gravé dans tous.
                    VStack(alignment: .leading, spacing: 8) {
                        Text("STYLE")
                            .font(.app(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                        VStack(spacing: 6) {
                            ForEach(AppStyle.allCases) { style in styleCard(style) }
                        }
                    }

                    colorSection("TAHOE") {
                        Toggle("Fond Glass", isOn: theme.glassBinding)
                            .toggleStyle(.switch)
                            .font(.app(size: 13))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                    }

                    colorSection("BARRE D'OUTILS") {
                        colorRow(icon: "menubar.rectangle", label: "Fond", key: .toolbarBg)
                    }

                    colorSection("SIDEBAR") {
                        colorRow(icon: "sidebar.left", label: "Fond", key: .sidebarBg)
                        rowDivider
                        colorRow(icon: "textformat", label: "Texte", key: .sidebarText)
                    }

                    colorSection("NAS") {
                        colorRow(icon: "externaldrive.connected.to.line.below", label: "En-tête", key: .nasHeaderBg)
                    }

                    colorSection("COLONNES") {
                        ForEach(Array(zip([ThemeKey.col0, .col1, .col2, .col3], 1...4)), id: \.1) { key, i in
                            if i > 1 { rowDivider }
                            colorRow(icon: "rectangle.split.3x1", label: key.displayName, key: key)
                        }
                    }

                    colorSection("CONTENU") {
                        colorRow(icon: "character", label: "Texte principal", key: .mainText)
                        rowDivider
                        colorRow(icon: "checkmark.circle.fill", label: "Sélection", key: .selection)
                    }

                    // Préréglages
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PRÉRÉGLAGES")
                            .font(.app(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)

                        LazyVGrid(
                            columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                            spacing: 8
                        ) {
                            ForEach(ThemePreset.all) { preset in
                                presetCard(preset)
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 420, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Helpers

    private func styleCard(_ style: AppStyle) -> some View {
        let selected = theme.activeStyle == style
        let preset = style.preset
        return Button { theme.apply(style: style) } label: {
            HStack(spacing: 12) {
                // Aperçu : barre, barre latérale et colonnes du style, plaque de laiton.
                HStack(spacing: 2) {
                    Color(hex: preset.sidebarBg).frame(width: 14)
                    VStack(spacing: 2) {
                        Color(hex: preset.toolbarBg).frame(height: 8)
                        HStack(spacing: 2) { ForEach(preset.cols.prefix(3), id: \.self) { Color(hex: $0) } }
                    }
                }
                .frame(width: 64, height: 40)
                .overlay(alignment: .topLeading) {
                    BrassPlate(cornerRadius: 2).frame(width: 12, height: 6).offset(x: 18, y: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color(hex: preset.selection).opacity(0.7), lineWidth: 1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.name).font(.app(size: 13, weight: .semibold, design: .serif))
                    Text(style.summary).font(.app(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: preset.selection))
                }
            }
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color(hex: preset.selection).opacity(0.14) : Color.primary.opacity(0.04))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Style \(style.name)")
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 44)
    }

    @ViewBuilder
    private func colorSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.app(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
        }
    }

    private func colorRow(icon: String, label: String, key: ThemeKey) -> some View {
        HStack(spacing: 12) {
            // Icône colorée
            Image(systemName: icon)
                .font(.app(size: 14))
                .foregroundStyle(theme.color(for: key))
                .frame(width: 28, alignment: .center)

            Text(label)
                .font(.app(size: 13))

            Spacer()

            // Code hex
            Text(theme.hexValue(for: key).uppercased())
                .font(.app(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)

            // Color well natif
            ColorWellView(color: theme.binding(for: key))
                .frame(width: 64, height: 26)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func presetCard(_ preset: ThemePreset) -> some View {
        Button { preset.apply(to: theme) } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Aperçu couleurs
                HStack(spacing: 0) {
                    Color(hex: preset.sidebarBg).frame(width: 18)
                    VStack(spacing: 0) {
                        Color(hex: preset.toolbarBg).frame(height: 11)
                        HStack(spacing: 0) {
                            ForEach(preset.cols, id: \.self) { c in Color(hex: c) }
                        }
                    }
                }
                .frame(height: 40)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: 8, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0, topTrailingRadius: 8
                ))

                // Nom
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(hex: preset.selection))
                        .frame(width: 8, height: 8)
                    Text(preset.name)
                        .font(.app(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: 0, bottomLeadingRadius: 8,
                    bottomTrailingRadius: 8, topTrailingRadius: 0
                ))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Laiton gravé (boutons du style Cinémathèque)

/// Plaque de laiton brossé : dégradé métallique, arête claire en haut, liseré sombre, ombre portée.
/// Appuyée, elle s'enfonce (ombre courte, voile sombre) ; allumée, le métal est plus clair.
struct BrassPlate: View {
    var pressed = false
    var lit = false
    var cornerRadius: CGFloat = 9

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(stops: [
                .init(color: Color(hex: lit ? "#FFE7B8" : "#F1D8A8"), location: 0),
                .init(color: Color(hex: lit ? "#E0A85A" : "#C9974F"), location: 0.38),
                .init(color: Color(hex: lit ? "#B07432" : "#9C6B2C"), location: 0.64),
                .init(color: Color(hex: lit ? "#ECC283" : "#D9B070"), location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                // Arête éclairée en haut, ombre en bas : le relief de la plaque.
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.75), Color.clear,
                                                           Color(hex: "#46280A").opacity(0.55)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
            }
            .overlay { shape.stroke(Color(hex: "#5A3A15"), lineWidth: 1) }
            .overlay { if pressed { shape.fill(Color(hex: "#3C1E05").opacity(0.22)) } }
            .shadow(color: .black.opacity(pressed ? 0.45 : 0.6), radius: pressed ? 1.5 : 5, y: pressed ? 1 : 4)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Icône gravée dans le laiton : encre sombre et filet de lumière sous le creux.
    func brassEngraved() -> some View {
        foregroundStyle(Color(hex: "#3A2810"))
            .shadow(color: Color(hex: "#FFF0D2").opacity(0.75), radius: 0, y: 1)
    }
}

/// Bouton en plaque de laiton qui s'enfonce à l'appui.
struct BrassButtonStyle: ButtonStyle {
    var lit = false
    var width: CGFloat? = 40
    var height: CGFloat = 36
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brassEngraved()
            .frame(width: width, height: height)
            .background(BrassPlate(pressed: configuration.isPressed, lit: lit))
            .offset(y: configuration.isPressed ? 1.5 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}
