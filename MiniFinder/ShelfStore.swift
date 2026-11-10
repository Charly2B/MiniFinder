import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine

// MARK: - Étagère persistante

@MainActor
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()
    private static let key = "sidebar.shelf.v1"

    @Published private(set) var paths: [String] = []
    private init() { load() }

    var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }

    func add(_ urls: [URL]) {
        for url in urls where !paths.contains(url.normalized.path) {
            paths.append(url.normalized.path)
        }
        save()
    }

    func remove(_ url: URL) {
        paths.removeAll { $0 == url.normalized.path }
        save()
    }

    func clear() { paths.removeAll(); save() }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let value = try? JSONDecoder().decode([String].self, from: data) else { return }
        paths = value
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(paths) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

// MARK: - Vue de l'étagère

struct ShelfView: View {
    @EnvironmentObject var theme: ThemeStore
    @ObservedObject private var shelf = ShelfStore.shared
    let iconSize: Double
    let onCopy: ([URL]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if shelf.urls.isEmpty {
                Text("Glisse des fichiers ici")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.sidebarText.opacity(0.35))
                    .frame(maxWidth: .infinity, minHeight: 36)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 5)], spacing: 5) {
                    ForEach(shelf.urls, id: \.path) { url in
                        VStack(spacing: 2) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: CGFloat(iconSize), height: CGFloat(iconSize))
                            Text(url.lastPathComponent)
                                .font(.system(size: 9))
                                .lineLimit(1)
                                .frame(maxWidth: 58)
                        }
                        .help(url.path)
                        .onDrag { NSItemProvider(object: url as NSURL) }
                        .onTapGesture { shelf.remove(url) }
                        .contextMenu {
                            Button("Retirer") { shelf.remove(url) }
                        }
                    }
                }
            }
            Button {
                onCopy(shelf.urls)
            } label: {
                Label("Copier ici", systemImage: "arrow.down.doc")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(shelf.urls.isEmpty)
        }
        .padding(.vertical, 3)
        .background {
            ShelfDropReceiver { urls in shelf.add(urls) }
        }
    }
}

// MARK: - Récepteur de dépôt de l'étagère

struct ShelfDropReceiver: NSViewRepresentable {
    let onDrop: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDrop: onDrop) }
    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.coordinator = context.coordinator
        view.registerForDraggedTypes([.fileURL, .URL, .string])
        return view
    }
    func updateNSView(_ nsView: DropView, context: Context) {}

    final class DropView: NSView {
        weak var coordinator: Coordinator?
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            urls(from: sender.draggingPasteboard).isEmpty ? [] : .link
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let values = urls(from: sender.draggingPasteboard)
            guard !values.isEmpty else { return false }
            coordinator?.onDrop(values)
            return true
        }
        private func urls(from pasteboard: NSPasteboard) -> [URL] {
            (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        }
    }

    final class Coordinator: NSObject {
        let onDrop: ([URL]) -> Void
        init(onDrop: @escaping ([URL]) -> Void) { self.onDrop = onDrop }
    }
}
