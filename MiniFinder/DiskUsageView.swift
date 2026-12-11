import SwiftUI
import AppKit

/// Analyse d'espace disque : enfants d'un dossier triés par taille, avec barres
/// proportionnelles et navigation par niveau (repérer les gros fichiers à purger).
struct DiskUsageView: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    let root: URL

    struct Entry: Identifiable {
        let id = UUID()
        let url: URL
        let size: Int64
        let isDirectory: Bool
    }

    @State private var stack: [URL] = []
    @State private var entries: [Entry] = []
    @State private var total: Int64 = 0
    @State private var isLoading = true

    private var current: URL { stack.last ?? root }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { goUp() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .disabled(stack.isEmpty)
                Text(current.lastPathComponent)
                    .font(.app(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
                        .font(.app(size: 11))
                        .foregroundStyle(theme.mainText.opacity(0.7))
                }
            }
            .padding(16)
            Divider()

            if entries.isEmpty && !isLoading {
                Spacer()
                Text("Dossier vide.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            row(entry)
                            Divider()
                        }
                    }
                }
            }

            Divider()
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 620, height: 500)
        .onAppear { load(current) }
    }

    private func row(_ entry: Entry) -> some View {
        let fraction = total > 0 ? Double(entry.size) / Double(total) : 0
        return Button {
            if entry.isDirectory { stack.append(entry.url); load(entry.url) }
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                    .resizable().frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(entry.url.lastPathComponent)
                            .font(.app(size: 12))
                            .foregroundStyle(theme.mainText)
                            .lineLimit(1)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                            .font(.app(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(theme.mainText.opacity(0.8))
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(theme.mainText.opacity(0.08))
                                .frame(height: 5)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(theme.selection)
                                .frame(width: max(2, geo.size.width * fraction), height: 5)
                        }
                    }
                    .frame(height: 5)
                }
                if entry.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.app(size: 9))
                        .foregroundStyle(theme.mainText.opacity(0.4))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func goUp() {
        guard !stack.isEmpty else { return }
        stack.removeLast()
        load(current)
    }

    private func load(_ dir: URL) {
        isLoading = true
        entries = []
        total = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            var list: [Entry] = []
            var sum: Int64 = 0
            for child in children {
                let size = DiskUsage.size(of: child)
                sum += size
                list.append(Entry(url: child, size: size, isDirectory: child.isDirectory))
            }
            list.sort { $0.size > $1.size }

            DispatchQueue.main.async {
                guard self.current == dir else { return }
                self.entries = list
                self.total = sum
                self.isLoading = false
            }
        }
    }
}
