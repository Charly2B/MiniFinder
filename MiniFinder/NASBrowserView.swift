import SwiftUI

struct NASBrowserView: View {
    @EnvironmentObject var theme: ThemeStore
    @EnvironmentObject var clipboard: FileClipboard
    @EnvironmentObject var transferProgress: FileTransferProgress

    let hostDisplayName: String
    let host: String
    @Binding var nasRootURL: URL?

    var body: some View {
        HStack(spacing: 0) {
            ShareListView(
                hostDisplayName: hostDisplayName,
                host: host,
                nasRootURL: $nasRootURL
            )
            .id(NASHostIdentity.normalizedHost(host))
            .environmentObject(theme)
            .frame(width: BrowserPaneLayout.shareListWidth)
            .floatingCard(theme: theme)
            .padding(.leading, BrowserPaneLayout.spacing)
            .padding(.vertical, 14)

            if let root = nasRootURL {
                ColumnBrowserView(rootURL: .constant(root))
                    .environmentObject(theme)
                    .environmentObject(clipboard)
                    .environmentObject(transferProgress)
                    .id(root.path)
            } else {
                // Sans partage ouvert, rien à côté de la liste : pas de colonne vide.
                Spacer(minLength: 0)
            }
        }
    }
}
