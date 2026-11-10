import Foundation
import Combine
import AppKit

enum FileClipboardMode: String {
    case copy
    case cut
}

final class FileClipboard: ObservableObject {
    struct Snapshot {
        let items: [URL]
        let mode: FileClipboardMode
        fileprivate let ownership: UUID?
    }

    @Published private var storedItems: [URL] = []
    private var storedMode: FileClipboardMode = .copy
    private var ownership: UUID?
    private var writtenChangeCount: Int?
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    var items: [URL] { snapshot().items }
    var mode: FileClipboardMode { snapshot().mode }
    var hasItems: Bool { !snapshot().items.isEmpty }

    func setCopy(_ urls: [URL]) {
        write(urls, mode: .copy, ownership: UUID())
    }

    func setCut(_ urls: [URL]) {
        write(urls, mode: .cut, ownership: UUID())
    }

    /// Un ⌘C dans le Finder ou une autre fenêtre prime sur notre copie interne.
    func snapshot() -> Snapshot {
        if writtenChangeCount == pasteboard.changeCount {
            return Snapshot(items: storedItems, mode: storedMode, ownership: ownership)
        }
        let items = (pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return Snapshot(items: items, mode: .copy, ownership: nil)
    }

    /// Retire uniquement les éléments effectivement déplacés de la coupe d'origine.
    func consumeCut(_ snapshot: Snapshot, moved: [URL]) {
        guard snapshot.mode == .cut, let cut = snapshot.ownership, cut == ownership,
              writtenChangeCount == pasteboard.changeCount else { return }
        let paths = Set(moved.map { FileTransferEngine.prepareSource($0).path })
        let remaining = storedItems.filter { !paths.contains(FileTransferEngine.prepareSource($0).path) }
        guard remaining.count < storedItems.count else { return }
        write(remaining, mode: .cut, ownership: cut)
    }

    func image() -> NSImage? { NSImage(pasteboard: pasteboard) }

    private func write(_ urls: [URL], mode: FileClipboardMode, ownership: UUID) {
        pasteboard.clearContents()
        if !urls.isEmpty { pasteboard.writeObjects(urls as [NSURL]) }
        writtenChangeCount = pasteboard.changeCount
        self.ownership = ownership
        storedMode = mode
        storedItems = urls
    }
}
