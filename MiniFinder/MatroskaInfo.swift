import Foundation

/// Résolution d'une vidéo Matroska (.mkv, .webm) lue dans son en-tête EBML.
/// AVFoundation ne lit pas ces fichiers : sans ce lecteur, la résolution ne venait que du nom
/// (« 2160p »), absente pour un épisode nommé « Serie.S01E01.mkv ».
/// Seul le début du fichier est lu : les pistes (`Tracks`) précèdent les données vidéo
/// (`Cluster`), en général dans les premiers Ko, donc rapide même sur un NAS.
nonisolated enum MatroskaInfo {
    static let extensions: Set<String> = ["mkv", "webm", "mk3d"]
    /// Lecture maximale : au-delà, on renonce (pistes placées en fin de fichier, rare).
    static let maxBytes = 2 * 1024 * 1024

    private static let segment: UInt32 = 0x1853_8067
    private static let tracks: UInt32 = 0x1654_AE6B
    private static let trackEntry: UInt32 = 0xAE
    private static let video: UInt32 = 0xE0
    private static let pixelWidth: UInt32 = 0xB0
    private static let pixelHeight: UInt32 = 0xBA
    private static let cluster: UInt32 = 0x1F43_B675

    /// Largeur et hauteur de la première piste vidéo, ou nil (pas un MKV, en-tête illisible).
    static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard extensions.contains(url.pathExtension.lowercased()),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes) else { return nil }
        return pixelSize(in: [UInt8](data))
    }

    /// Parcourt les éléments EBML : Segment → Tracks → TrackEntry → Video → PixelWidth/Height.
    static func pixelSize(in bytes: [UInt8]) -> (width: Int, height: Int)? {
        Reader(bytes: bytes).find(in: 0..<bytes.count, path: [segment, tracks, trackEntry, video])
    }

    private struct Reader {
        let bytes: [UInt8]

        /// Descend le long de `path`, puis lit les dimensions dans l'élément Video.
        func find(in range: Range<Int>, path: [UInt32]) -> (width: Int, height: Int)? {
            var position = range.lowerBound
            while position < range.upperBound {
                guard let (id, idLength) = vint(at: position, keepsMarker: true),
                      let (size, sizeLength) = vint(at: position + idLength, keepsMarker: false) else { return nil }
                let start = position + idLength + sizeLength
                // Taille inconnue (Segment en flux) : l'élément s'étend jusqu'à la fin de la zone.
                let unknown = size == (UInt64(1) << (7 * UInt64(sizeLength))) - 1
                let end = unknown ? range.upperBound : min(range.upperBound, start + Int(clamping: size))
                guard start <= end else { return nil }
                if id == cluster { return nil }   // données vidéo atteintes : pas de pistes avant
                if let next = path.first, id == next {
                    if path.count == 1 {
                        if let size = dimensions(in: start..<end) { return size }
                    } else if let found = find(in: start..<end, path: Array(path.dropFirst())) {
                        return found
                    }
                }
                if unknown { return nil }
                position = end
            }
            return nil
        }

        private func dimensions(in range: Range<Int>) -> (width: Int, height: Int)? {
            var width = 0, height = 0
            var position = range.lowerBound
            while position < range.upperBound {
                guard let (id, idLength) = vint(at: position, keepsMarker: true),
                      let (size, sizeLength) = vint(at: position + idLength, keepsMarker: false) else { break }
                let start = position + idLength + sizeLength
                let end = start + Int(clamping: size)
                guard end <= range.upperBound, size <= 8 else { break }
                let value = bytes[start..<end].reduce(0) { $0 << 8 | Int($1) }
                if id == pixelWidth { width = value }
                if id == pixelHeight { height = value }
                position = end
            }
            return width > 0 && height > 0 ? (width, height) : nil
        }

        /// Entier EBML de longueur variable : la position du premier bit à 1 donne la longueur.
        /// Les identifiants gardent ce bit de marque, les tailles non.
        private func vint(at position: Int, keepsMarker: Bool) -> (UInt64, Int)? {
            guard position < bytes.count else { return nil }
            let first = bytes[position]
            guard first != 0 else { return nil }
            let length = first.leadingZeroBitCount + 1
            guard length <= 8, position + length <= bytes.count else { return nil }
            var value = UInt64(keepsMarker ? first : first & (0xFF >> length))
            for index in 1..<length { value = value << 8 | UInt64(bytes[position + index]) }
            return (value, length)
        }
    }
}
