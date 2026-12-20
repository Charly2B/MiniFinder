import AppKit
import Combine
import Darwin

/// Une éjection ne s'adresse qu'à des points de montage confirmés par macOS.
nonisolated enum SidebarEjectTarget: Sendable {
    case volume(URL)
    case nas(String)
}

nonisolated struct SidebarEjectVolume: Equatable, Sendable {
    let url: URL
    let smb: SMBMountInventory.Entry?
}

final class SidebarVolumeEjector: ObservableObject {
    static let shared = SidebarVolumeEjector()
    @Published private(set) var isEjecting = false

    nonisolated struct Operations: Sendable {
        let resolve: @Sendable (SidebarEjectTarget) -> [SidebarEjectVolume]
        let eject: @Sendable (SidebarEjectVolume) -> String?

        static let live = Operations(resolve: { target in
            SidebarVolumeEjector.volumes(for: target, mountedPaths: NASSession.allVolumesPaths(), smb: SMBMountInventory.entries())
        }, eject: SidebarVolumeEjector.ejectMountedVolume)
    }

    private let operations: Operations

    init(operations: Operations = .live) { self.operations = operations }

    nonisolated static func volumes(for target: SidebarEjectTarget, mountedPaths: [String], smb: [SMBMountInventory.Entry],
                                    resolve: ((String) -> Set<String>)? = nil) -> [SidebarEjectVolume] {
        switch target {
        case .volume(let url):
            guard url.path != "/", mountedPaths.contains(url.path),
                  !smb.contains(where: { $0.mountURL.path == url.path }) else { return [] }
            return [SidebarEjectVolume(url: url, smb: nil)]
        case .nas(let host):
            var seen = Set<String>()
            return SMBMountInventory.matchingEntries(host: host, entries: smb, resolve: resolve)
                .filter { $0.mountURL.path != "/" && seen.insert($0.mountURL.path).inserted }
                .map { SidebarEjectVolume(url: $0.mountURL, smb: $0) }
        }
    }

    /// L'éjection reste non forcée, même si un autre programme conserve le volume ouvert.
    nonisolated private static func ejectMountedVolume(_ volume: SidebarEjectVolume) -> String? {
        let isStillMounted = {
            if let entry = volume.smb { return SMBMountInventory.entries().contains(entry) }
            return NASSession.allVolumesPaths().contains(volume.url.path)
                && !SMBMountInventory.entries().contains { $0.mountURL.path == volume.url.path }
        }
        guard isStillMounted() else { return nil }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
        } catch {
            guard isStillMounted() else { return nil }
            // Certains montages SMB peuvent être démontés mais ne sont pas des
            // périphériques éjectables. Le démontage ordinaire respecte les fichiers ouverts.
            if volume.smb != nil {
                if volume.url.path.withCString({ Darwin.unmount($0, 0) }) == 0 { return nil }
                guard isStillMounted() else { return nil }
            }
            return "\(volume.url.lastPathComponent) : \(error.localizedDescription)"
        }
        return isStillMounted() ? "\(volume.url.lastPathComponent) est encore monté." : nil
    }

    func eject(_ target: SidebarEjectTarget, transferProgress: FileTransferProgress) async -> String? {
        guard !isEjecting else { return "Une éjection est déjà en cours." }
        guard !transferProgress.isRunning else { return "Attendez la fin du transfert avant d’éjecter le volume." }
        isEjecting = true
        defer { isEjecting = false }
        let operations = operations
        // Le rapprochement des alias NAS peut déclencher une résolution DNS.
        let volumes = await Task.detached(priority: .userInitiated) { operations.resolve(target) }.value
        guard !volumes.isEmpty else { return "Aucun volume correspondant n’est monté." }
        guard !transferProgress.isRunning else { return "Attendez la fin du transfert avant d’éjecter le volume." }
        NotificationCenter.default.post(name: .sidebarWillEjectVolumes, object: volumes.map(\.url))
        // Laisser AppKit relâcher les tables, les aperçus et les surveillances de dossiers.
        try? await Task.sleep(for: .milliseconds(150))
        guard !transferProgress.isRunning else { return "Attendez la fin du transfert avant d’éjecter le volume." }
        let errors = await Task.detached(priority: .userInitiated) {
            volumes.compactMap(operations.eject)
        }.value
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}
