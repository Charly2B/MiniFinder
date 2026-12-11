import SwiftUI

// MARK: - Styles d'interface (choisis dans Thème › Style)

/// Habillage complet de l'app : palette + décors (cartes, titres de colonnes, fiche).
/// Les boutons de la barre du haut restent en laiton gravé dans tous les styles.
enum AppStyle: String, CaseIterable, Identifiable {
    case cinematheque, projection, pellicule, cabinet, artDeco

    var id: String { rawValue }

    var name: String {
        switch self {
        case .cinematheque: return "Cinémathèque"
        case .projection:   return "Salle de projection"
        case .pellicule:    return "Pellicule"
        case .cabinet:      return "Cabinet de noyer"
        case .artDeco:      return "Art déco"
        }
    }

    var summary: String {
        switch self {
        case .cinematheque: return "Sombre chaud, fiche teintée par l'affiche"
        case .projection:   return "Velours, laiton, projecteur sur la fiche"
        case .pellicule:    return "Colonnes en bande de film perforée"
        case .cabinet:      return "Noyer veiné, plaques de laiton"
        case .artDeco:      return "Laque noire, filets et éventails dorés"
        }
    }

    /// Palette appliquée au choix du style (mêmes clés que les préréglages de couleurs).
    var preset: ThemePreset {
        switch self {
        case .cinematheque:
            return ThemePreset(name: name, toolbarBg: "#1D1916", sidebarBg: "#1A1613", nasHeaderBg: "#1D1916",
                               cols: ["#1D1916", "#201B18", "#1D1916", "#201B18"], mainText: "#ECE4D8",
                               selection: "#D99A52", serifTitles: true, posterTint: true)
        case .projection:
            return ThemePreset(name: name, toolbarBg: "#24090B", sidebarBg: "#350E11", nasHeaderBg: "#350E11",
                               cols: ["#350E11", "#310C10", "#350E11", "#310C10"], mainText: "#F1E2D0",
                               selection: "#C9974F", serifTitles: true)
        case .pellicule:
            return ThemePreset(name: name, toolbarBg: "#191512", sidebarBg: "#16120F", nasHeaderBg: "#191512",
                               cols: ["#1B1612", "#1B1612", "#1B1612", "#1B1612"], mainText: "#EADBC4",
                               selection: "#D99A52", serifTitles: true)
        case .cabinet:
            return ThemePreset(name: name, toolbarBg: "#4A2F1B", sidebarBg: "#1F160F", nasHeaderBg: "#2A1C12",
                               cols: ["#1F160F", "#22180F", "#1F160F", "#22180F"], mainText: "#F2E4CF",
                               selection: "#E0A85A", serifTitles: true)
        case .artDeco:
            return ThemePreset(name: name, toolbarBg: "#111113", sidebarBg: "#121213", nasHeaderBg: "#121213",
                               cols: ["#121213", "#141415", "#121213", "#141415"], mainText: "#EDE6D8",
                               selection: "#C9974F", serifTitles: true)
        }
    }

    /// Texture peinte sous les listes : leur fond AppKit doit alors rester transparent.
    var hasTexture: Bool { self == .projection || self == .cabinet || self == .pellicule }

    /// Marge latérale des colonnes (place des perforations de la pellicule).
    var columnInset: CGFloat { self == .pellicule ? 18 : 0 }
}

// MARK: - Texture des cartes

/// Fond texturé d'une carte selon le style : velours strié, noyer veiné, perforations de film.
struct StyleTexture: View {
    let style: AppStyle
    let base: Color
    /// Les perforations ne concernent que les colonnes de fichiers.
    var perforated = false

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            switch style {
            case .projection:
                // Velours : fines côtes verticales sombres.
                var x: CGFloat = 0
                while x < size.width {
                    context.fill(Path(CGRect(x: x, y: 0, width: 6, height: size.height)),
                                 with: .color(.black.opacity(0.10)))
                    x += 12
                }
            case .cabinet:
                // Noyer : veines légèrement ondulées, réparties de façon fixe (pas de hasard).
                for i in 0..<Int(size.width / 9) {
                    let x = CGFloat(i) * 9 + CGFloat((i * 37) % 5)
                    var vein = Path()
                    vein.move(to: CGPoint(x: x, y: 0))
                    vein.addCurve(to: CGPoint(x: x + CGFloat((i * 13) % 7) - 3, y: size.height),
                                  control1: CGPoint(x: x + 4, y: size.height * 0.33),
                                  control2: CGPoint(x: x - 4, y: size.height * 0.66))
                    let light = i % 4 == 0
                    context.stroke(vein, with: .color(light ? Color(hex: "#FFDCA8").opacity(0.05)
                                                            : Color.black.opacity(0.13)),
                                   lineWidth: light ? 2 : 1)
                }
            case .pellicule where perforated:
                // Bande de film : rangées de perforations sur les deux bords.
                for edge in [CGFloat(4), size.width - 18] {
                    context.fill(Path(CGRect(x: edge, y: 0, width: 14, height: size.height)),
                                 with: .color(Color(hex: "#2A221B")))
                    var y: CGFloat = 6
                    while y < size.height - 8 {
                        context.fill(Path(roundedRect: CGRect(x: edge + 3, y: y, width: 8, height: 9), cornerRadius: 1.5),
                                     with: .color(Color(hex: "#0E0C0A")))
                        y += 18
                    }
                }
            default:
                break
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Bordures des cartes

/// Bordure propre au style (laiton, filets dorés…) ; jamais cliquable.
struct StyleBorder: View {
    let style: AppStyle
    let cornerRadius: CGFloat
    let fallback: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            switch style {
            case .projection:
                shape.strokeBorder(Color(hex: "#7A5424"), lineWidth: 2)
                    .overlay(shape.inset(by: 2).strokeBorder(Color(hex: "#C9974F"), lineWidth: 1))
            case .artDeco:
                shape.strokeBorder(Color(hex: "#6B5530"), lineWidth: 1)
                    .overlay(shape.inset(by: 4).strokeBorder(Color(hex: "#3A3121"), lineWidth: 1))
            case .cabinet:
                shape.strokeBorder(LinearGradient(colors: [Color(hex: "#FFDCA8").opacity(0.25), Color.black.opacity(0.6)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 2)
            case .cinematheque, .pellicule:
                shape.strokeBorder(fallback, lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Titres de colonnes

/// Titre de colonne habillé selon le style : plaque de laiton, éventail Art déco, serif.
struct StyleColumnTitle: View {
    let title: String
    let style: AppStyle
    let text: Color

    var body: some View {
        switch style {
        case .projection, .cabinet:
            HStack(spacing: 7) {
                Rivet()
                Text(title.uppercased())
                    .font(.app(size: 11.5, weight: .semibold, design: .serif))
                    .tracking(1.2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .brassEngraved()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(BrassPlate(cornerRadius: 5))
                Rivet()
            }
            .frame(maxWidth: .infinity, alignment: style == .cabinet ? .center : .leading)
        case .artDeco:
            VStack(spacing: 3) {
                Sunburst().frame(width: 86, height: 30)
                Text(title.uppercased())
                    .font(.custom("Didot", size: 14))
                    .tracking(3.2)
                    .foregroundStyle(Color(hex: "#E6C489"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                LinearGradient(colors: [.clear, Color(hex: "#C9974F"), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 1)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
        case .cinematheque, .pellicule:
            Text(title)
                .font(.app(size: style == .pellicule ? 17 : 15, weight: .regular, design: .serif))
                .foregroundStyle(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Rivet de laiton (petite tête bombée).
struct Rivet: View {
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(hex: "#FFE9C0"), Color(hex: "#9C6B2C")],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 4))
            .frame(width: 6, height: 6)
            .shadow(color: .black.opacity(0.6), radius: 0.5, y: 1)
    }
}

/// Éventail Art déco : rayons dorés en demi-cercle.
struct Sunburst: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height)
            let radius = min(size.width / 2, size.height)
            for i in 0...14 {
                let angle = Double.pi + Double(i) / 14 * Double.pi
                var ray = Path()
                ray.move(to: center)
                ray.addLine(to: CGPoint(x: center.x + radius * CGFloat(cos(angle)),
                                        y: center.y + radius * CGFloat(sin(angle))))
                context.stroke(ray, with: .color(Color(hex: "#C9974F").opacity(i % 2 == 0 ? 0.9 : 0.5)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Fiche

extension AppStyle {
    /// Texte de la fiche : sombre sur l'étiquette crème du cabinet, sinon celui du thème.
    func ficheText(default value: Color) -> Color {
        self == .cabinet ? Color(hex: "#2E2014") : value
    }

    /// Accent de la note et de l'année dans la fiche.
    func ficheAccent(default value: Color) -> Color {
        self == .cabinet ? Color(hex: "#9C5F1C") : value
    }

    /// Police du titre de la fiche.
    func ficheTitleFont(size: CGFloat) -> Font {
        self == .artDeco ? .app(size: size) : .app(size: size, design: .serif)
    }
}

/// Décor posé derrière la fiche (projecteur, étiquette, image de film).
struct StyleFicheBackground: View {
    let style: AppStyle

    var body: some View {
        Group {
            switch style {
            case .projection:
                RadialGradient(colors: [Color(hex: "#FFD696").opacity(0.26), .clear],
                               center: UnitPoint(x: 0.2, y: 0), startRadius: 0, endRadius: 360)
            case .cabinet:
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(hex: "#EFE3CC"))
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 4)
                    .padding(8)
            case .pellicule:
                Rectangle().fill(Color(hex: "#0E0C0A"))
                    .overlay(Rectangle().strokeBorder(Color(hex: "#3A3028"), lineWidth: 1))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            case .cinematheque, .artDeco:
                Color.clear
            }
        }
        .allowsHitTesting(false)
    }
}

/// Cadre de l'affiche dans la fiche.
struct StylePosterFrame: ViewModifier {
    let style: AppStyle
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        switch style {
        case .projection:
            content.overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(hex: "#C9974F"), lineWidth: 3)
            }
            .shadow(color: .black.opacity(0.7), radius: 10, y: 6)
        case .artDeco:
            content.padding(3)
                .background(Color(hex: "#0B0B0C"))
                .overlay(Rectangle().strokeBorder(Color(hex: "#C9974F"), lineWidth: 1))
        default:
            content
        }
    }
}
