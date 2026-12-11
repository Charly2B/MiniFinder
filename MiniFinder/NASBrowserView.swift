import SwiftUI

struct NASBrowserView: View {
    @EnvironmentObject var theme: ThemeStore
    @EnvironmentObject var clipboard: FileClipboard
    @EnvironmentObject var transferProgress: FileTransferProgress

    let hostDisplayName: String
    let host: String
    @Binding var nasRootURL: URL?
    @State private var shareOpening = UUID()

    private struct ShareRoot: Hashable {
        let path: String
        let opening: UUID
    }

    private var selectedShare: Binding<URL?> {
        Binding(get: { nasRootURL }, set: { root in
            nasRootURL = root
            // Le même chemin peut être réassigné avant que SwiftUI retire l’ancien navigateur.
            if root != nil { shareOpening = UUID() }
        })
    }

    var body: some View {
        HStack(spacing: 0) {
            ShareListView(
                hostDisplayName: hostDisplayName,
                host: host,
                nasRootURL: selectedShare
            )
            .id(NASHostIdentity.normalizedHost(host))
            .environmentObject(theme)
            .frame(width: BrowserPaneLayout.shareListWidth)
            .floatingCard(theme: theme)
            .padding(.leading, BrowserPaneLayout.spacing)
            .padding(.vertical, 14)

            if let root = nasRootURL {
                // Le clic sur un partage ouvre sa racine, même si une série y était mémorisée.
                ColumnBrowserView(rootURL: .constant(root), restoresSavedColumns: false)
                    .environmentObject(theme)
                    .environmentObject(clipboard)
                    .environmentObject(transferProgress)
                    .id(ShareRoot(path: root.path, opening: shareOpening))
            } else {
                // Sans partage ouvert, rien à côté de la liste : pas de colonne vide.
                Spacer(minLength: 0)
            }
        }
    }
}
