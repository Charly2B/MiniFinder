import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Les récepteurs d'ajout de raccourcis sont distincts des récepteurs de transfert.
// Leur opération ne déplace ni ne copie le contenu du dossier.
class SidebarPinDropView: NSView {
    var isTargeted: Binding<Bool> = .constant(false)
    var onDrop: (URL) -> Void = { _ in }
    private var hasDirectory = false

    func registerDropTypes() {
        registerForDraggedTypes([.fileURL, .string, NSPasteboard.PasteboardType("public.url")])
    }

    private func directories(from pasteboard: NSPasteboard) -> [URL] {
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        if urls.isEmpty, let strings = pasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            urls = strings.compactMap { value in
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("/") { return URL(fileURLWithPath: text) }
                return URL(string: text)
            }
        }
        if urls.isEmpty, let data = pasteboard.data(forType: .fileURL),
           let url = URL(dataRepresentation: data, relativeTo: nil) { urls = [url] }
        return urls.filter { url in
            if url.scheme?.lowercased() == "smb" { return true }
            return url.isFileURL && url.isBrowsableDirectory
        }
    }

    private func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        // NSTableView propose copie/déplacement. Finder peut aussi proposer un lien.
        // Jamais .move : la source doit rester exactement à sa place.
        let offered = sender.draggingSourceOperationMask
        if offered.contains(.link) { return .link }
        return offered.intersection(.copy)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasDirectory = !directories(from: sender.draggingPasteboard).isEmpty
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = hasDirectory ? operation(for: sender) : []
        isTargeted.wrappedValue = !operation.isEmpty
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isTargeted.wrappedValue = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isTargeted.wrappedValue = false }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !operation(for: sender).isEmpty && !directories(from: sender.draggingPasteboard).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted.wrappedValue = false
        guard !operation(for: sender).isEmpty else { return false }
        let urls = directories(from: sender.draggingPasteboard)
        for url in urls { onDrop(url) }
        return !urls.isEmpty
    }

    override var acceptsFirstResponder: Bool { false }
}

/// Dépôt global de la barre latérale, conservé pour l'ajout aux raccourcis.
struct SidebarDropReceiver: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDrop: (URL) -> Void

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.registerDropTypes()
        return view
    }

    func updateNSView(_ view: DropView, context: Context) {
        view.isTargeted = $isTargeted
        view.onDrop = onDrop
    }

    final class DropView: SidebarPinDropView {}
}

/// Cible de dépôt au niveau de l'en-tête (et du texte si la section est vide).
/// Les lignes de dossiers restent des destinations de transfert.
struct SidebarSectionDropTarget: ViewModifier {
    let section: String
    let onDrop: (URL) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                Receiver(section: section, isTargeted: $isTargeted, onDrop: onDrop)
                    .allowsHitTesting(false)
            }
            .help("Déposer un dossier pour l’ajouter à la liste")
    }

    private struct Receiver: NSViewRepresentable {
        let section: String
        @Binding var isTargeted: Bool
        let onDrop: (URL) -> Void

        func makeNSView(context: Context) -> DropView {
            let view = DropView()
            view.registerDropTypes()
            return view
        }

        func updateNSView(_ view: DropView, context: Context) {
            view.section = section
            view.isTargeted = $isTargeted
            view.onDrop = onDrop
        }
    }

    final class DropView: SidebarPinDropView {
        var section = ""
    }
}

/// Les dossiers et la Corbeille de la barre latérale reçoivent les glissements des colonnes.
struct SidebarFolderDropTarget: ViewModifier {
    enum Destination: Equatable {
        case folder(URL)
        case trash
    }

    let destination: Destination?
    @State private var isTargeted = false

    init(destination: Destination?) { self.destination = destination }
    init(directory: URL) { self.init(destination: .folder(directory)) }

    func body(content: Content) -> some View {
        content
            .background {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.2))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if let destination {
                    Receiver(destination: destination, isTargeted: $isTargeted)
                        .allowsHitTesting(false)
                }
            }
    }

    private struct Receiver: NSViewRepresentable {
        let destination: Destination
        @Binding var isTargeted: Bool

        func makeNSView(context: Context) -> DropView {
            let view = DropView()
            view.registerForDraggedTypes([.fileURL])
            return view
        }

        func updateNSView(_ view: DropView, context: Context) {
            view.destination = destination
            view.isTargeted = $isTargeted
        }
    }

    final class DropView: NSView {
        var destination: Destination?
        var isTargeted: Binding<Bool> = .constant(false)

        var directory: URL? {
            guard case .folder(let url) = destination else { return nil }
            return url
        }

        private func source(_ drag: NSDraggingInfo) -> ColumnTableView.Coordinator? {
            (drag.draggingSource as? ColumnTableView.KeyAwareTableView)?.coordinator
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            var operation = source(sender)?.fileDropOperation(for: sender) ?? []
            if destination == .trash { operation.formIntersection(.move) }
            isTargeted.wrappedValue = !operation.isEmpty
            return operation
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { isTargeted.wrappedValue = false }
        override func draggingEnded(_ sender: NSDraggingInfo) { isTargeted.wrappedValue = false }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            switch destination {
            case .folder(let url): return url.isBrowsableDirectory
            case .trash: return source(sender)?.fileDropOperation(for: sender) == .move
            case nil: return false
            }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            isTargeted.wrappedValue = false
            guard let source = source(sender) else { return false }
            switch destination {
            case .folder(let url): return source.acceptFileDrop(sender, into: url)
            case .trash: return source.acceptTrashDrop(sender)
            case nil: return false
            }
        }
    }
}
