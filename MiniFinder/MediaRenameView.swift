import SwiftUI
import AppKit

/// Renommage média intelligent : propose « Titre (Année).ext » via TMDB,
/// avec aperçu et confirmation avant d'appliquer.
struct MediaRenameView: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    let files: [URL]
    let onDone: () -> Void

    struct Proposal: Identifiable {
        let id = UUID()
        let url: URL
        var newName: String
        var include: Bool
        var status: String        // "" si renommable, sinon raison
    }

    @State private var proposals: [Proposal] = []
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Renommer automatiquement").font(.app(size: 13, weight: .semibold))
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
            }
            .padding(16)
            Divider()

            if proposals.isEmpty && !isLoading {
                Spacer()
                Text("Aucun fichier média à renommer.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($proposals) { $proposal in
                            row($proposal)
                            Divider()
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("\(includedCount) à renommer")
                    .font(.app(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuler") { dismiss() }
                Button("Renommer") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(includedCount == 0)
            }
            .padding(16)
        }
        .frame(width: 580, height: 440)
        .onAppear { load() }
    }

    private func row(_ proposal: Binding<Proposal>) -> some View {
        let p = proposal.wrappedValue
        return HStack(spacing: 10) {
            Toggle("", isOn: proposal.include)
                .labelsHidden()
                .disabled(!isRenamable(p))
            VStack(alignment: .leading, spacing: 2) {
                Text(p.url.lastPathComponent)
                    .font(.app(size: 12))
                    .foregroundStyle(theme.mainText.opacity(0.55))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.app(size: 10))
                        .foregroundStyle(theme.mainText.opacity(0.4))
                    if isRenamable(p) {
                        Text(p.newName)
                            .font(.app(size: 13, weight: .medium))
                            .foregroundStyle(theme.mainText)
                            .lineLimit(1)
                    } else {
                        Text(p.status)
                            .font(.app(size: 12))
                            .foregroundStyle(.orange)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private func isRenamable(_ p: Proposal) -> Bool {
        p.status.isEmpty && p.newName != p.url.lastPathComponent
    }

    private var includedCount: Int {
        proposals.filter { $0.include && isRenamable($0) }.count
    }

    private func load() {
        isLoading = true
        Task {
            var result: [Proposal] = []
            for url in files {
                let title = MediaTitleParser.title(for: url)
                let info  = await TMDBPosterService.shared.mediaInfo(forTitle: title)
                let ext   = url.pathExtension
                let episode = MediaRenamer.episodeTag(fromFileName: url.lastPathComponent)
                if let info, !info.title.isEmpty {
                    let base    = MediaRenamer.proposedName(title: info.title, year: info.year, episodeTag: episode)
                    let newName = ext.isEmpty ? base : "\(base).\(ext)"
                    let already = newName == url.lastPathComponent
                    result.append(Proposal(url: url, newName: newName,
                                           include: !already,
                                           status: already ? "Déjà nommé" : ""))
                } else {
                    result.append(Proposal(url: url, newName: url.lastPathComponent,
                                           include: false, status: "Aucune correspondance"))
                }
            }
            await MainActor.run {
                self.proposals = result
                self.isLoading = false
            }
        }
    }

    private func apply() {
        let targets = proposals.filter { $0.include && isRenamable($0) }
        guard !targets.isEmpty else {
            onDone(); dismiss(); return
        }

        isLoading = true
        // I/O en fond : chaque moveItem peut être lent sur un montage SMB.
        DispatchQueue.global(qos: .userInitiated).async {
            var remaining = targets
            var failures: [(name: String, error: String)] = []

            // Passes successives : un renommage en conflit en chaîne (A→B tant
            // que B n'a pas été renommé en C) est retenté au tour suivant.
            // Au-delà de 3 passes, le conflit est déclaré en échec (« nom
            // déjà pris ») au lieu d'écraser ou d'échouer en silence.
            var passesLeft = 3
            while !remaining.isEmpty && passesLeft >= 0 {
                var stillPending: [Proposal] = []
                for p in remaining {
                    let dest = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
                    let sameTarget = p.url.path.caseInsensitiveCompare(dest.path) == .orderedSame
                    if FileManager.default.fileExists(atPath: dest.path), !sameTarget {
                        if passesLeft == 0 {
                            failures.append((name: p.url.lastPathComponent,
                                             error: "Un fichier « \(p.newName) » existe déjà"))
                        } else {
                            stillPending.append(p)
                        }
                        continue
                    }
                    do {
                        try FileManager.default.moveItem(at: p.url, to: dest)
                    } catch {
                        failures.append((name: p.url.lastPathComponent,
                                         error: error.localizedDescription))
                    }
                }
                remaining = stillPending
                passesLeft -= 1
            }

            DispatchQueue.main.async {
                self.isLoading = false
                if !failures.isEmpty {
                    let alert = NSAlert()
                    alert.messageText     = "Certains renommages ont échoué"
                    alert.informativeText = failures
                        .prefix(20)
                        .map { "\($0.name) : \($0.error)" }
                        .joined(separator: "\n")
                    alert.alertStyle      = .warning
                    alert.runModal()
                }
                self.onDone()
                self.dismiss()
            }
        }
    }
}
