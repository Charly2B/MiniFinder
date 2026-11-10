import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - SidebarDropReceiver
// NSViewRepresentable qui reçoit les drops AppKit (NSTableView → NSPasteboard)
// ET les drops SwiftUI (Finder → NSItemProvider).
// Remplace le .onDrop SwiftUI qui ne voyait pas les drags venant de NSTableView.

struct SidebarDropReceiver: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDrop: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isTargeted: $isTargeted, onDrop: onDrop)
    }

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.coordinator = context.coordinator
        // Accepte tous les types pertinents : fileURL (Finder + NSTableView), string, URL
        view.registerForDraggedTypes([
            .fileURL,
            .string,
            NSPasteboard.PasteboardType("public.url"),
            NSPasteboard.PasteboardType("public.file-url"),
        ])
        return view
    }

    func updateNSView(_ nsView: DropView, context: Context) {}

    // MARK: - DropView

    final class DropView: NSView {
        weak var coordinator: Coordinator?

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let urls = extractURLs(from: sender.draggingPasteboard), !urls.isEmpty else {
                return []
            }
            // On accepte seulement les dossiers
            let hasDir = urls.contains { url in
                if url.scheme == "smb" { return true }  // partage NAS → ok
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                return isDir.boolValue
            }
            if hasDir {
                coordinator?.isTargeted = true
                return .link
            }
            return []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            coordinator?.isTargeted = false
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            coordinator?.isTargeted = false
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            coordinator?.isTargeted = false
            guard let urls = extractURLs(from: sender.draggingPasteboard) else { return false }
            var accepted = false
            for url in urls {
                var isDir: ObjCBool = false
                let isSmb = url.scheme?.lowercased() == "smb"
                if isSmb {
                    coordinator?.onDrop(url)
                    accepted = true
                } else {
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    if isDir.boolValue {
                        coordinator?.onDrop(url)
                        accepted = true
                    }
                }
            }
            return accepted
        }

        // Extrait les URLs depuis un NSPasteboard en gérant tous les formats
        private func extractURLs(from pb: NSPasteboard) -> [URL]? {
            var result: [URL] = []

            // 1. NSURL objects (Finder, NSTableView via .fileURL)
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
                result.append(contentsOf: urls)
            }

            // 2. Strings qui ressemblent à des chemins ou URLs
            if result.isEmpty, let strings = pb.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
                for s in strings {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.hasPrefix("file://"), let u = URL(string: t) { result.append(u) }
                    else if t.hasPrefix("/") { result.append(URL(fileURLWithPath: t)) }
                    else if t.hasPrefix("smb://"), let u = URL(string: t) { result.append(u) }
                }
            }

            // 3. Data représentant une fileURL (format de NSTableView pasteboardWriterForRow)
            if result.isEmpty {
                for type in [NSPasteboard.PasteboardType.fileURL,
                             NSPasteboard.PasteboardType("public.file-url")] {
                    if let data = pb.data(forType: type),
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        result.append(url)
                    }
                }
            }

            return result.isEmpty ? nil : result
        }

        // Nécessaire pour que le drop fonctionne
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
        override var acceptsFirstResponder: Bool { false }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject {
        @Binding var isTargeted: Bool
        let onDrop: (URL) -> Void

        init(isTargeted: Binding<Bool>, onDrop: @escaping (URL) -> Void) {
            self._isTargeted = isTargeted
            self.onDrop = onDrop
        }
    }
}
