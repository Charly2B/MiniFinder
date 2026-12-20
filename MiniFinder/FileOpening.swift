import AppKit
import UniformTypeIdentifiers

enum FileOpening {
    struct Application: Identifiable {
        let url: URL
        let isDefault: Bool
        let name: String
        var id: URL { url }
        var title: String { isDefault ? "\(name) (par défaut)" : name }

        init(url: URL, isDefault: Bool) {
            self.url = url
            self.isDefault = isDefault
            let displayName = FileManager.default.displayName(atPath: url.path)
            name = displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
        }
    }

    static func canOpen(_ files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy { url in
            guard url.isFileURL, !url.isApplication else { return false }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory
            if isDirectory == false { return true }
            return isDirectory == true && (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        }
    }

    static func applications(for files: [URL]) -> [Application] {
        guard let first = files.first else { return [] }
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: first)?.standardizedFileURL
        var common = Set(workspace.urlsForApplications(toOpen: first).map(\.standardizedFileURL))
        var sharedDefault = preferred
        for file in files.dropFirst() where !common.isEmpty {
            common.formIntersection(workspace.urlsForApplications(toOpen: file).map(\.standardizedFileURL))
            if sharedDefault != workspace.urlForApplication(toOpen: file)?.standardizedFileURL {
                sharedDefault = nil
            }
        }
        return common.map { Application(url: $0, isDefault: $0 == sharedDefault) }
            .sorted { first, second in
                if first.isDefault != second.isDefault { return first.isDefault }
                let comparison = first.name.localizedStandardCompare(second.name)
                return comparison == .orderedSame ? first.url.path < second.url.path : comparison == .orderedAscending
            }
    }

    static func open(_ files: [URL], with application: URL) {
        guard !files.isEmpty else { return }
        NSWorkspace.shared.open(files, withApplicationAt: application, configuration: .init()) { _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                let alert = NSAlert(error: error)
                alert.messageText = "Impossible d’ouvrir les fichiers"
                alert.runModal()
            }
        }
    }

    static func chooseApplication(for files: [URL]) {
        guard !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Ouvrir avec"
        panel.prompt = "Ouvrir"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let application = panel.url else { return }
        open(files, with: application)
    }
}
