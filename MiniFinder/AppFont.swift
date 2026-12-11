import SwiftUI
import AppKit

/// Police de l'app (demande du 09/12/2026) : Avenir Next, finesse UltraLight pour le texte
/// courant, graisses plus marquées de la même famille pour les titres et boutons.
/// Le chiffre (`design: .monospaced`) et les titres à empattements des styles restent système ;
/// les titres de colonnes Art déco gardent leur Didot (`StyleColumnTitle`).
nonisolated enum AppFont {
    static func face(for weight: Font.Weight) -> String {
        switch weight {
        case .medium:           return "AvenirNext-Regular"
        case .semibold:         return "AvenirNext-Medium"
        case .bold:             return "AvenirNext-DemiBold"
        case .heavy, .black:    return "AvenirNext-Bold"
        default:                return "AvenirNext-UltraLight"
        }
    }

    /// Équivalent AppKit (listes NSTableView, mesure des largeurs).
    static func nsFont(size: CGFloat) -> NSFont {
        NSFont(name: face(for: .regular), size: size) ?? .systemFont(ofSize: size)
    }
}

extension Font {
    nonisolated static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        if design == .monospaced || design == .serif {
            return .system(size: size, weight: weight, design: design)
        }
        return .custom(AppFont.face(for: weight), size: size)
    }
}
