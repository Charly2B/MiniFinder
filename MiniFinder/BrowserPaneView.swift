import SwiftUI
import AppKit

enum BrowserPaneSide {
    case leading, trailing
}

struct BrowserPaneView: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.browserPane) private var pane
    @ObservedObject var state: BrowserPaneState
    @ObservedObject private var search: SpotlightSearchStore
    let side: BrowserPaneSide
    let showsSharedToolbarControls: Bool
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(BrowserPaneActivationObserver(onActivate: pane.activate,
                                                  onWindowChange: { state.window = $0 }))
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
                ColumnBrowserView(rootURL: $state.rootURL, shouldRestoreNavigation: $state.shouldRestoreNavigation)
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
