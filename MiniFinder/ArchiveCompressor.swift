import Foundation

// MARK: - Accès sûr aux tableaux

extension Array {
    /// Élément d'index donné, nil si hors bornes (aucun crash possible).
    subscript(safe index: Int) -> Element? {
        index >= 0 && index < count ? self[index] : nil
    }
}

// MARK: - Nommage d'archive

/// Calcule le nom de fichier .zip proposé pour une compression, façon Finder :
/// nom de l'élément unique, ou "Archive.zip" pour une sélection multiple,
/// avec incrémentation "(2)", "(3)"… en cas de collision.
enum ArchiveNaming {
    static func outputName(for urls: [URL], existingNames: Set<String>) -> String {
        let base: String
        if urls.count == 1, let only = urls.first {
            base = only.isDirectory ? only.lastPathComponent : only.deletingPathExtension().lastPathComponent
        } else {
            base = "Archive"
        }

        var candidate = "\(base).zip"
        var index = 2
        while existingNames.contains(candidate) {
            candidate = "\(base) (\(index)).zip"
            index += 1
        }
        return candidate
    }
}

// MARK: - Erreur

enum ArchiveCompressionError: Error, LocalizedError {
    case zipFailed(String)

    var errorDescription: String? {
        switch self {
        case .zipFailed(let message):
            return message.isEmpty ? "La compression a échoué." : message
        }
    }
}

// MARK: - Compression

enum ArchiveCompressor {
    /// Compresse `items` en un .zip nommé selon ArchiveNaming, dans `destDir`.
    /// `items` doivent tous être des enfants directs de `destDir` (garanti par
    /// l'appelant : ils viennent tous de la même colonne).
    static func compress(items: [URL],
                          into destDir: URL,
                          progress: FileTransferProgress,
                          completion: @escaping (Result<URL, Error>) -> Void) {
        guard !items.isEmpty else { return }

        let existingNames = Set((try? FileManager.default.contentsOfDirectory(atPath: destDir.path)) ?? [])
        let outputName = ArchiveNaming.outputName(for: items, existingNames: existingNames)
        let destURL = destDir.appendingPathComponent(outputName)

        DispatchQueue.main.async {
            MainActor.assumeIsolated { progress.start(title: "Compression…") }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.currentDirectoryURL = destDir
            task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            // -r : récursif (dossiers) ; -y : stocke les liens symboliques tels
            // quels au lieu de suivre leur cible (comportement Finder) ;
            // -0 : stockage sans compression — le contenu de cette app est
            // presque toujours déjà compressé (vidéo, photo), donc DEFLATE
            // ne réduit quasiment pas la taille mais coûte tout le CPU ;
            // sur un partage NAS ça peut multiplier le temps de compression
            // par 5-7x pour un gain de taille proche de zéro.
            task.arguments = ["-r", "-y", "-0", "-q", outputName] + items.map(\.lastPathComponent)

            let errPipe = Pipe()
            task.standardError  = errPipe
            task.standardOutput = Pipe()   // silence la liste des fichiers zippés

            do {
                try task.run()
            } catch {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { progress.finish() }
                    completion(.failure(error))
                }
                return
            }
            // Lecture du stderr AVANT waitUntilExit : un sous-processus qui
            // dépasse le buffer du pipe resterait bloqué en écriture et
            // waitUntilExit ne reviendrait jamais (deadlock).
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()

            if task.terminationStatus == 0 {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { progress.finish() }
                    completion(.success(destURL))
                }
            } else {
                let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? "Code d'erreur \(task.terminationStatus)"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { progress.finish() }
                    completion(.failure(ArchiveCompressionError.zipFailed(msg)))
                }
            }
        }
    }
}
