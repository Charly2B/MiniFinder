import SwiftUI
import AppKit

/// Compare deux dossiers : fichiers seulement à gauche, seulement à droite, ou différents.
struct FolderCompareView: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    let folderA: URL

    @State private var folderB: URL? = nil
    @State private var onlyA: [String] = []
    @State private var onlyB: [String] = []
    @State private var different: [String] = []
    @State private var isLoading = false
    @State private var didCompare = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Comparer les dossiers").font(.app(size: 13, weight: .semibold))
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
            }
            .padding(16)
            Divider()

            HStack(spacing: 10) {
                tag("A", folderA.lastPathComponent)
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(theme.mainText.opacity(0.5))
                if let folderB {
                    tag("B", folderB.lastPathComponent)
                    Button { pickB() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.plain)
                        .help("Choisir un autre dossier B")
                } else {
                    Button("Choisir le dossier B…") { pickB() }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if folderB == nil {
                Spacer()
                Text("Choisis un second dossier à comparer.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("Seulement dans A (\(onlyA.count))", onlyA, "minus.circle", .orange)
                        section("Seulement dans B (\(onlyB.count))", onlyB, "plus.circle", .blue)
                        section("Différents (\(different.count))", different, "exclamationmark.triangle", .red)
                        if didCompare && onlyA.isEmpty && onlyB.isEmpty && different.isEmpty {
                            Text("Les deux dossiers sont identiques ✅")
                                .foregroundStyle(.secondary)
                                .padding(16)
                        }
                    }
                }
            }

            Divider()
            HStack { Spacer(); Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction) }
                .padding(16)
        }
        .frame(width: 580, height: 480)
    }

    private func tag(_ letter: String, _ name: String) -> some View {
        HStack(spacing: 5) {
            Text(letter)
                .font(.app(size: 10, weight: .bold))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(theme.mainText.opacity(0.1))
                .clipShape(Capsule())
            Text(name).font(.app(size: 12)).foregroundStyle(theme.mainText).lineLimit(1)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String], _ icon: String, _ color: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.app(size: 11, weight: .semibold))
                    .foregroundStyle(theme.mainText.opacity(0.55))
                    .padding(.horizontal, 16).padding(.vertical, 6)
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 8) {
                        Image(systemName: icon).font(.app(size: 11)).foregroundStyle(color)
                        Text(item).font(.app(size: 12)).foregroundStyle(theme.mainText).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 3)
                }
            }
        }
    }

    private func pickB() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Comparer"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folderB = url
        compare(folderA, url)
    }

    private func compare(_ a: URL, _ b: URL) {
        isLoading = true
        didCompare = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = FolderComparator.compare(a, b)
            DispatchQueue.main.async {
                onlyA = result.onlyA
                onlyB = result.onlyB
                different = result.different
                isLoading = false
                didCompare = true
            }
        }
    }
}
