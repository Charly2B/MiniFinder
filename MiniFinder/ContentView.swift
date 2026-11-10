import SwiftUI
import AppKit

enum BrowserMode: Equatable {
    case filesystem
    case nasShares(hostDisplayName: String, host: String)
    case allApps
}

struct ContentView: View {
    @EnvironmentObject private var theme: ThemeStore
    @StateObject private var clipboard: FileClipboard
    @StateObject private var transferProgress = FileTransferProgress()
    @StateObject private var left: BrowserPaneState
    @StateObject private var right: BrowserPaneState
    @State private var activePaneID: String
    @State private var splitFraction: CGFloat?
    @State private var dragOrigin: CGFloat?
    @AppStorage("sidebar.iconSize") private var sidebarIconSize: Double = 22

    private var layout: BrowserPaneLayout {
        BrowserPaneLayout(sidebarIconSize: sidebarIconSize, leftMode: left.effectiveMode, rightMode: right.effectiveMode)
    }

    init(left: BrowserPaneState = BrowserPaneState(namespace: "left"),
         right: BrowserPaneState = BrowserPaneState(namespace: "right"),
         clipboard: FileClipboard = FileClipboard()) {
        _left = StateObject(wrappedValue: left)
        _right = StateObject(wrappedValue: right)
        _clipboard = StateObject(wrappedValue: clipboard)
        _activePaneID = State(initialValue: left.id)
    }

    var body: some View {
        GeometryReader { geometry in
            let widths = layout.allocatedWidths(in: geometry.size.width,
                leftContent: left.contentWidth, rightContent: right.contentWidth, manualFraction: splitFraction)
            let available = widths.left + widths.right
            let leftWidth = widths.left
            HStack(spacing: 0) {
                BrowserPaneView(state: left, side: .leading)
                    .environment(\.browserPane, context(for: left))
                    .frame(width: leftWidth)
                separator
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let origin = dragOrigin ?? leftWidth
                            dragOrigin = origin
                            guard available > 0 else { return }
                            splitFraction = layout.widths(in: geometry.size.width,
                                fraction: (origin + value.translation.width) / available).left / available
                        }
                        .onEnded { _ in dragOrigin = nil })
                BrowserPaneView(state: right, side: .leading, showsSharedToolbarControls: false)
                    .environment(\.browserPane, context(for: right))
                    .frame(width: widths.right)
            }
        }
        .background { ThemeSurfaceBackground(theme: theme, key: .col0) }
        .frame(minHeight: 300)
        .background(BrowserWindowSizingView(minimumWidth: layout.minimumWindowWidth,
            desiredWidth: layout.desiredWindowWidth(leftContent: left.contentWidth, rightContent: right.contentWidth),
            suspendsSizing: dragOrigin != nil))
        .onChange(of: left.contentWidth) { _, _ in if dragOrigin == nil { splitFraction = nil } }
        .onChange(of: right.contentWidth) { _, _ in if dragOrigin == nil { splitFraction = nil } }
        .onChange(of: left.widthGeneration) { _, _ in if dragOrigin == nil { splitFraction = nil } }
        .onChange(of: right.widthGeneration) { _, _ in if dragOrigin == nil { splitFraction = nil } }
        .onChange(of: sidebarIconSize) { _, _ in if dragOrigin == nil { splitFraction = nil } }
        .background {
            // Un seul porteur de chaque raccourci pour toute la fenêtre.
            Group {
                Button("") { activeContext.post(.navigateBack) }
                    .keyboardShortcut("[", modifiers: .command)
                Button("") { activeContext.post(.navigateForward) }
                    .keyboardShortcut("]", modifiers: .command)
                Button("") { activeContext.post(.focusBrowserFilter) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("") { activeContext.post(.goToFolder) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .hidden()
            .frame(width: 0, height: 0)
        }
        .overlay { TransferProgressOverlay() }
        .environmentObject(clipboard)
        .environmentObject(transferProgress)
    }

    private var separator: some View {
        Rectangle()
            .fill(theme.mainText.opacity(0.13))
            .overlay {
                Capsule()
                    .fill(theme.mainText.opacity(0.35))
                    .frame(width: 3, height: 42)
            }
            .frame(width: BrowserPaneLayout.separatorWidth)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .help("Faire glisser pour répartir les deux panneaux")
    }

    private var activeContext: BrowserPaneContext {
        context(for: activePaneID == right.id ? right : left)
    }

    private func context(for state: BrowserPaneState) -> BrowserPaneContext {
        let generation = state.widthGeneration
        return BrowserPaneContext(id: state.id, namespace: state.namespace, defaults: state.defaults,
                           sortStore: state.sort, isActive: activePaneID == state.id,
                           acceptsUntargeted: { state.window?.isKeyWindow == true },
                           activate: { if activePaneID != state.id { activePaneID = state.id } },
                           widthGeneration: generation,
                           reportContentWidth: { width, source in
                               state.reportContentWidth(width, source: source, generation: generation)
                           })
    }
}
