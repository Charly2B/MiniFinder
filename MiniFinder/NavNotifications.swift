import Foundation

extension Notification.Name {
    static let focusBrowserFilter = Notification.Name("MiniFinder.focusBrowserFilter")
    static let navigateBack         = Notification.Name("MiniFinder.navigateBack")
    static let navigateForward      = Notification.Name("MiniFinder.navigateForward")
    static let navigateStateChanged = Notification.Name("MiniFinder.navigateStateChanged")
    static let refreshColumns       = Notification.Name("MiniFinderRefreshColumns")
    static let sidebarWillEjectVolumes = Notification.Name("MiniFinder.sidebarWillEjectVolumes")
    static let fileSystemDidMutate  = Notification.Name("MiniFinder.fileSystemDidMutate")
    /// Contenu d'un dossier modifié hors de MiniFinder (surveillance du dossier) ; objet : URL du dossier.
    static let directoryContentsChanged = Notification.Name("MiniFinder.directoryContentsChanged")
    static let sortChanged          = Notification.Name("MiniFinderSortChanged")
    static let goToFolder             = Notification.Name("MiniFinder.goToFolder")
    static let renameMediaRequested   = Notification.Name("MiniFinder.renameMediaRequested")
    static let analyzeDiskRequested   = Notification.Name("MiniFinder.analyzeDiskRequested")
    static let compareFolderRequested = Notification.Name("MiniFinder.compareFolderRequested")
    static let compressRequested      = Notification.Name("MiniFinder.compressRequested")
    static let savedSearchRequested   = Notification.Name("MiniFinder.savedSearchRequested")
    static let shelfCopyRequested     = Notification.Name("MiniFinder.shelfCopyRequested")
}

/// Résultat d'une opération sur disque, transmis aux navigateurs qui montrent ces chemins.
struct FileSystemMutation {
    private let directories: Set<String>
    private let removedPaths: Set<String>

    init(directories: [URL], removed: [URL] = []) {
        self.directories = Set(directories.map { $0.normalized.path })
        removedPaths = Set(removed.map { FileTransferEngine.prepareSource($0).path })
    }

    func refreshes(_ directory: URL) -> Bool { directories.contains(directory.normalized.path) }

    func removes(_ url: URL) -> Bool {
        guard !removedPaths.isEmpty else { return false }
        let path = FileTransferEngine.prepareSource(url).path
        return removedPaths.contains { removed in
            path == removed || path.hasPrefix(removed == "/" ? "/" : removed + "/")
        }
    }

    func survivingParent(of url: URL) -> URL {
        var parent = url.deletingLastPathComponent()
        while removes(parent) {
            let next = parent.deletingLastPathComponent()
            guard next.path != parent.path else { break }
            parent = next
        }
        return parent
    }

    func publish() {
        guard !directories.isEmpty || !removedPaths.isEmpty else { return }
        NotificationCenter.default.post(name: .fileSystemDidMutate, object: self)
    }
}
