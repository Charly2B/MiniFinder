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

    var body: some View {
        let color = theme.color(for: key)
        Group {
            if theme.usesGlassBackgrounds {
                glassSurface(color)
            } else {
                color
            }
        }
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
            .overlay { shape.strokeBorder(theme.mainText.opacity(0.18), lineWidth: 1) }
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

    func apply(to theme: ThemeStore) {
        theme.apply(preset: self)
    }

    static let all: [ThemePreset] = [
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
                    .font(.system(size: 13, weight: .semibold))
                HStack {
                    // Bouton fermer style macOS
                    Button { dismiss() } label: {
                        ZStack {
                            Circle()
                                .fill(closeHovered ? Color(hex: "#FF5F57") : Color(nsColor: .tertiaryLabelColor).opacity(0.6))
                                .frame(width: 12, height: 12)
                            if closeHovered {
                                Image(systemName: "xmark")
                                    .font(.system(size: 6, weight: .bold))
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
                    colorSection("TAHOE") {
                        Toggle("Fond Glass", isOn: theme.glassBinding)
                            .toggleStyle(.switch)
                            .font(.system(size: 13))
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
                            .font(.system(size: 11, weight: .semibold))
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
                .font(.system(size: 11, weight: .semibold))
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
                .font(.system(size: 14))
                .foregroundStyle(theme.color(for: key))
                .frame(width: 28, alignment: .center)

            Text(label)
                .font(.system(size: 13))

            Spacer()

            // Code hex
            Text(theme.hexValue(for: key).uppercased())
                .font(.system(size: 11, design: .monospaced))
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
                        .font(.system(size: 11, weight: .medium))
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
