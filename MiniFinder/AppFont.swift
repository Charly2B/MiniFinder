import SwiftUI
import AppKit

/// Police de l'app : système (San Francisco) partout — retour demandé le 15/12/2026 après un essai
/// d'Avenir Next. Tout le texte passe par `.app(size:)` / `AppFont.nsFont` : changer la police de
/// toute l'app se fait ici seulement. Les titres de colonnes Art déco gardent leur Didot.
nonisolated enum AppFont {
    /// Équivalent AppKit (listes NSTableView, mesure des largeurs).
    static func nsFont(size: CGFloat) -> NSFont { .systemFont(ofSize: size) }
}

extension Font {
    nonisolated static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size, weight: weight, design: design)
    }
}
