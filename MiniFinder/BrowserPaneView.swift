import SwiftUI
import AppKit

enum BrowserPaneSide {
    case leading, trailing
}

nonisolated struct BrowserPathDestination: Sendable {
    let directory: URL
    let file: URL?

    static func resolve(_ input: String, relativeTo base: URL) -> Self? {
        let path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }

        let url: URL
        if path.hasPrefix("file://") {
            guard let fileURL = URL(string: path), fileURL.isFileURL else { return nil }
            url = fileURL
        } else {
            let expanded = (path as NSString).expandingTildeInPath
            let folder = URL(fileURLWithPath: base.path, isDirectory: true)
            url = URL(fileURLWithPath: expanded, relativeTo: folder).absoluteURL
        }

        if url.isBrowsableDirectory {
            return Self(directory: url.normalized, file: nil)
        }
        let directory = url.deletingLastPathComponent().normalized
        guard FileTransferEngine.entryExists(at: url), directory.isBrowsableDirectory else { return nil }
        return Self(directory: directory, file: directory.appendingPathComponent(url.lastPathComponent))
    }
}

struct BrowserPaneView: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.browserPane) private var pane
    @ObservedObject var state: BrowserPaneState
    @ObservedObject private var search: SpotlightSearchStore
    let side: BrowserPaneSide
    let showsSharedToolbarControls: Bool
    @State private var navigationPath = NavigationPathPresentation()
    @State private var showsPathSheet = false
    @State private var requestedFile: URL?
    @AppStorage("sidebar.iconSize") private var sidebarIconSize: Double = 22

    init(state: BrowserPaneState, side: BrowserPaneSide, showsSharedToolbarControls: Bool = true) {
        self.state = state
        self.side = side
        self.showsSharedToolbarControls = showsSharedToolbarControls
        search = state.search
    }

    private var sidebarWidth: CGFloat { BrowserPaneLayout.sidebarWidth(iconSize: sidebarIconSize) }

    var body: some View {
        VStack(spacing: 0) {
            ShortcutBar(history: state.history,
                        onBack: { pane.activate(); pane.post(.navigateBack) },
                        onForward: { pane.activate(); pane.post(.navigateForward) }, search: search,
                        showsSearch: showsSharedToolbarControls)
                .floatingCard(theme: theme)
                .padding([.horizontal, .top], 14)

            HStack(spacing: 0) {
                if side == .leading { sidebar }
                browser
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if side == .trailing { sidebar }
            }
            .environment(\.navigationPath, navigationPath)
            .overlay {
                NavigationPathOverlay(presentation: navigationPath, mode: state.mode,
                                      root: state.mode == .filesystem ? state.rootURL : state.nasRootURL,
                                      enabled: !search.isActive)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(BrowserPaneActivationObserver(onActivate: pane.activate,
                                                  onWindowChange: { state.window = $0 }))
        .onReceive(NotificationCenter.default.publisher(for: .goToFolder)) { notification in
            guard pane.accepts(notification) else { return }
            showsPathSheet = true
        }
        .sheet(isPresented: $showsPathSheet) {
            GoToPathSheet(base: state.nasRootURL ?? state.rootURL, onGo: navigateToPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateStateChanged)) { notification in
            guard pane.accepts(notification) else { return }
            state.history.update(canBack: notification.userInfo?["back"] as? Bool ?? false,
                                 canForward: notification.userInfo?["forward"] as? Bool ?? false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fileSystemDidMutate)) { notification in
            guard let mutation = notification.object as? FileSystemMutation else { return }
            switch state.mode {
            case .filesystem where mutation.removes(state.rootURL):
                state.rootURL = mutation.survivingParent(of: state.rootURL)
            case .nasShares:
                if let root = state.nasRootURL, mutation.removes(root) { state.nasRootURL = nil }
            default:
                break
            }
        }
        .onChange(of: state.rootURL) { _, _ in search.clear() }
        .onChange(of: state.mode) { _, _ in
            search.clear()
            state.history.update(canBack: false, canForward: false)
        }
        .onDisappear { state.resetContentWidth() }
        .environmentObject(state.history)
    }

    private func navigateToPath(_ destination: BrowserPathDestination) {
        requestedFile = destination.file
        state.shouldRestoreNavigation = false
        state.nasRootURL = nil
        state.mode = .filesystem
        state.rootURL = destination.directory
        search.clear()
    }

    private var sidebar: some View {
        SidebarView(rootURL: $state.rootURL, nasRootURL: $state.nasRootURL,
                    nasResetToken: $state.nasResetToken, mode: $state.mode)
            .environment(\.sidebarTreeScope, showsSharedToolbarControls ? "" : "droite|")   // panneau droit = sans barre partagée (les deux sont .leading)
            .frame(width: sidebarWidth)
            .animation(.spring(duration: 0.2), value: sidebarWidth)
            .padding(side == .leading ? .leading : .trailing, 14)
            .padding(.vertical, 14)
    }

    @ViewBuilder
    private var browser: some View {
        if search.isActive {
            SearchResultsView(search: search) { url in
                if url.isBrowsableDirectory {
                    state.mode = .filesystem
                    state.rootURL = url.normalized
                    search.clear()
                } else {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            switch state.mode {
            case .filesystem:
                ColumnBrowserView(rootURL: $state.rootURL, shouldRestoreNavigation: $state.shouldRestoreNavigation,
                                  requestedFile: $requestedFile)
                    .id(state.rootURL.path)
            case .nasShares(let display, let host):
                NASBrowserView(hostDisplayName: display, host: host, nasRootURL: $state.nasRootURL)
                    .id(display + state.nasResetToken.uuidString)
            case .allApps:
                AllAppsView()
            }
        }
    }
}


private struct GoToPathSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var pathFocused: Bool
    @State private var path = ""
    @State private var resolution: Task<Void, Never>?
    @State private var pathNotFound = false
    let base: URL
    let onGo: (BrowserPathDestination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Aller à un chemin").font(.app(size: 13, weight: .semibold))
            TextField("Chemin du fichier ou du dossier", text: $path)
                .textFieldStyle(.roundedBorder)
                .frame(width: 380)
                .focused($pathFocused)
                .onSubmit(go)
                .onChange(of: path) { pathNotFound = false }
                .disabled(resolution != nil)
            if pathNotFound {
                Text("Chemin introuvable.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Aller", action: go)
                    .keyboardShortcut(.defaultAction)
                    .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || resolution != nil)
            }
        }
        .padding(16)
        .onAppear { pathFocused = true }
        .onDisappear { resolution?.cancel() }
    }

    private func go() {
        guard resolution == nil, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let input = path
        let base = base
        pathNotFound = false
        resolution = Task {
            let result = await Task.detached(priority: .userInitiated) {
                BrowserPathDestination.resolve(input, relativeTo: base)
            }.value
            guard !Task.isCancelled else { return }
            resolution = nil
            guard let result else {
                pathNotFound = true
                pathFocused = true
                return
            }
            onGo(result)
            dismiss()
        }
    }
}
