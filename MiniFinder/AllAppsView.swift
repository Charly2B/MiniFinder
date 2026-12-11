import SwiftUI
import AppKit

/// Vue "Toutes les apps" — liste plate de toutes les applications installées,
/// trouvées via Spotlight (mdfind). Même résultat que Launchpad mais navigable.
struct AllAppsView: View {
    @EnvironmentObject var theme: ThemeStore

    @State private var apps: [AppEntry] = []
    @State private var searchText: String = ""
    @State private var isLoading = true

    struct AppEntry: Identifiable, Hashable {
        let id = UUID()
        let name: String
        let path: String
        let bundleID: String
    }

    var filtered: [AppEntry] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // ── Barre de recherche ─────────────────────────────────────────
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.mainText.opacity(0.5))
                TextField("Rechercher une app…", text: $searchText)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.mainText)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.mainText.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                ThemeSurfaceBackground(theme: theme, key: .col0)
            }

            Divider()

            if isLoading {
                Spacer()
                ProgressView("Chargement…")
                    .foregroundStyle(theme.mainText.opacity(0.7))
                Spacer()
            } else {
                // ── Grille d'icônes ────────────────────────────────────────
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90, maximum: 110), spacing: 12)],
                              spacing: 16) {
                        ForEach(filtered) { entry in
                            AppTile(entry: entry, theme: theme)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background {
            ThemeSurfaceBackground(theme: theme, key: .col0)
        }
        .onAppear { loadApps() }
    }

    private func loadApps() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = fetchAllApps()
            DispatchQueue.main.async {
                self.apps = result
                self.isLoading = false
            }
        }
    }

    private func fetchAllApps() -> [AppEntry] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError  = Pipe()

        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        var seen = Set<String>()
        var entries: [AppEntry] = []

        for path in output.components(separatedBy: "\n") where !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            guard url.pathExtension == "app" else { continue }
            guard let bundle   = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier,
                  !seen.contains(bundleID) else { continue }
            seen.insert(bundleID)
            let name = bundle.infoDictionary?["CFBundleDisplayName"] as? String
                ?? bundle.infoDictionary?["CFBundleName"] as? String
                ?? url.deletingPathExtension().lastPathComponent
            entries.append(AppEntry(name: name, path: path, bundleID: bundleID))
        }

        return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Tuile d'app

private struct AppTile: View {
    let entry: AllAppsView.AppEntry
    let theme: ThemeStore

    @State private var icon: NSImage? = nil
    @State private var isHovered = false

    var body: some View {
        Button {
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: entry.path),
                configuration: NSWorkspace.OpenConfiguration()
            )
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: "app.dashed")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(theme.mainText.opacity(0.3))
                    }
                }
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 2)
                .scaleEffect(isHovered ? 1.08 : 1.0)
                .animation(.easeOut(duration: 0.12), value: isHovered)

                Text(entry.name)
                    .font(.app(size: 10))
                    .foregroundStyle(theme.mainText.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 84)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isHovered
                          ? theme.mainText.opacity(0.08)
                          : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onAppear { loadIcon() }
        .contextMenu {
            Button("Afficher dans le Finder") {
                NSWorkspace.shared.selectFile(entry.path, inFileViewerRootedAtPath: "")
            }
            Button("Informations (⌘I)") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
            }
        }
    }

    private func loadIcon() {
        let path = entry.path
        DispatchQueue.global(qos: .utility).async {
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 56, height: 56)
            DispatchQueue.main.async { self.icon = img }
        }
    }
}
