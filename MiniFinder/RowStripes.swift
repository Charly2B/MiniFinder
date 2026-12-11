import SwiftUI
import AppKit

/// Bandes alternées entre les lignes des listes (colonnes de fichiers et barre latérale,
/// demande du 11/12/2026, d'après #212222 / #2B2C2C).
/// La bande est un voile de la couleur de texte lisible sur le fond (clair sur fond sombre,
/// sombre sur fond clair) : elle suit chaque thème et chaque style sans teinte fixe.
enum RowStripes {
    /// 5 % : sur #212222 donne ≈ #2B2C2C, l'écart de l'image de référence.
    static let opacity: CGFloat = 0.05

    static func color(forBackgroundHex hex: String) -> NSColor {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let lum = 0.299 * Double((v >> 16) & 0xff) / 255
                + 0.587 * Double((v >> 8) & 0xff) / 255
                + 0.114 * Double(v & 0xff) / 255
        return NSColor(deviceWhite: lum > 0.55 ? 0 : 1, alpha: opacity)
    }

    /// Une ligne sur deux (la première comprise), en repartant après chaque en-tête de section ;
    /// sous la dernière ligne, les bandes continuent à la hauteur d'une ligne.
    static func draw(in table: NSTableView, clip: NSRect, color: NSColor) {
        color.setFill()
        let rows = table.numberOfRows
        var tinted = true
        var bottom: CGFloat = 0
        for row in 0..<rows {
            let rect = table.rect(ofRow: row)
            bottom = rect.maxY
            if isHeader(row, in: table) { tinted = true; continue }
            if tinted, rect.intersects(clip) { rect.fill() }
            tinted.toggle()
        }
        let step = table.rowHeight + table.intercellSpacing.height
        guard step > 1 else { return }
        var y = bottom
        while y < clip.maxY {
            if tinted, y + step > clip.minY {
                NSRect(x: clip.minX, y: y, width: clip.width, height: step).fill()
            }
            tinted.toggle()
            y += step
        }
    }

    private static func isHeader(_ row: Int, in table: NSTableView) -> Bool {
        if table.delegate?.tableView?(table, isGroupRow: row) == true { return true }
        return table.rowView(atRow: row, makeIfNecessary: false)?.isGroupRowStyle == true
    }
}

// MARK: - Barre latérale (SwiftUI)

/// La barre latérale est une `List` dont chaque section est UNE ligne (un VStack) : les bandes
/// ne peuvent pas venir de sa table AppKit. Chaque entrée (et chaque sous-dossier déplié) publie
/// son cadre ; la section dessine une bande sur deux derrière, en repartant sous son en-tête.
private struct StripeRowsKey: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Marque une entrée de la barre latérale.
    func stripeRow() -> some View {
        anchorPreference(key: StripeRowsKey.self, value: .bounds) { [$0] }
    }

    /// Dessine une bande sur deux derrière les entrées marquées dedans (`firstTinted` : la
    /// première l'est). Les bandes couvrent la largeur du conteneur et l'espacement entre lignes.
    func stripedRows(_ color: Color, firstTinted: Bool = true) -> some View {
        backgroundPreferenceValue(StripeRowsKey.self) { anchors in
            GeometryReader { proxy in
                let rects = anchors.map { proxy[$0] }.sorted { $0.minY < $1.minY }
                ForEach(Array(rects.enumerated()), id: \.offset) { index, rect in
                    if index.isMultiple(of: 2) == firstTinted {
                        Rectangle().fill(color)
                            .frame(width: proxy.size.width, height: rect.height + 2)
                            .position(x: proxy.size.width / 2, y: rect.midY)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}
