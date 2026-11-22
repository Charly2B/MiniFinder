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
    /// Largeur du panneau gauche une fois figée (calcul automatique ou glisser la séparation).
    /// En navigation, seul le panneau qui manque de place s'élargit : l'autre ne bouge pas.
    @State private var frozenLeft: CGFloat = 0
    /// Calcul automatique de la largeur (fenêtre + séparation selon le contenu) : actif à
    /// l'ouverture (lancement, nouveau dossier racine, mode, partage NAS), puis figé dès que
    /// le contenu ne bouge plus. Pendant la navigation dans les colonnes, rien ne bouge.
    @State private var autoSizing = true
    @State private var freezeTask: Task<Void, Never>?
    @State private var areaWidth: CGFloat = 0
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
            let widths = autoSizing
                ? layout.allocatedWidths(in: geometry.size.width,
                                         leftContent: left.contentWidth, rightContent: right.contentWidth)
                : layout.widths(in: geometry.size.width,
                                fraction: frozenLeft / max(1, geometry.size.width - BrowserPaneLayout.separatorWidth))
            let available = widths.left + widths.right
            let leftWidth = widths.left
            HStack(spacing: 0) {
                BrowserPaneView(state: left, side: .leading)
                    .environment(\.browserPane, context(for: left))
                    .frame(width: leftWidth)
                separator
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            freezeTask?.cancel()
                            autoSizing = false
                            let origin = dragOrigin ?? leftWidth
                            dragOrigin = origin
                            guard available > 0 else { return }
                            frozenLeft = layout.widths(in: geometry.size.width,
                                fraction: (origin + value.translation.width) / available).left
                        }
                        .onEnded { _ in dragOrigin = nil })
                BrowserPaneView(state: right, side: .leading, showsSharedToolbarControls: false)
                    .environment(\.browserPane, context(for: right))
                    .frame(width: widths.right)
            }
            .onAppear { areaWidth = geometry.size.width }
            .onChange(of: geometry.size.width) { _, width in areaWidth = width }
        }
        .background { ThemeSurfaceBackground(theme: theme, key: .col0) }
        .frame(minHeight: 300)
        // Demande explicite : largeur calculée automatiquement à l'ouverture, puis fixe.
        // Avant, fenêtre et séparation suivaient chaque colonne ouverte et faisaient
        // glisser la colonne de la série (deux sauts par clic sur un épisode).
        .background(BrowserWindowSizingView(minimumWidth: layout.minimumWindowWidth,
            desiredWidth: autoSizing
                ? layout.desiredWindowWidth(leftContent: left.contentWidth, rightContent: right.contentWidth)
                : frozenDesiredWidth,
            suspendsSizing: dragOrigin != nil,
            growsRightOnly: !autoSizing))
        .onAppear { scheduleFreeze() }
        .onChange(of: left.contentWidth) { _, _ in
            if autoSizing { scheduleFreeze() } else { widenFrozenLeftIfNeeded() }
        }
        .onChange(of: right.contentWidth) { _, _ in if autoSizing { scheduleFreeze() } }
        .onChange(of: left.widthGeneration) { _, _ in restartAutoSizing() }
        .onChange(of: right.widthGeneration) { _, _ in restartAutoSizing() }
        .onChange(of: sidebarIconSize) { _, _ in restartAutoSizing() }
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

    private func restartAutoSizing() {
        guard dragOrigin == nil else { return }
        autoSizing = true
        scheduleFreeze()
    }

    /// Fige la largeur une fois le contenu stable (plus de nouvelle mesure pendant 0,9 s).
    private func scheduleFreeze() {
        freezeTask?.cancel()
        freezeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, autoSizing else { return }
            frozenLeft = layout.allocatedWidths(in: areaWidth,
                leftContent: left.contentWidth, rightContent: right.contentWidth).left
            autoSizing = false
        }
    }

    /// Largeur voulue une fois figée : jamais moins que l'actuelle ; chaque panneau
    /// garde sa largeur et seul celui qui manque de place réclame le supplément.
    private var frozenDesiredWidth: CGFloat {
        let separator = BrowserPaneLayout.separatorWidth
        let rightNow = max(0, areaWidth - separator - frozenLeft)
        let leftNeed = layout.desiredWidth(contentWidth: left.contentWidth, mode: left.effectiveMode)
        let rightNeed = layout.desiredWidth(contentWidth: right.contentWidth, mode: right.effectiveMode)
        return max(areaWidth, max(frozenLeft, leftNeed) + separator + max(rightNow, rightNeed))
    }

    /// Le panneau gauche manque de place : il s'élargit, le droit garde sa largeur (décalé à droite).
    private func widenFrozenLeftIfNeeded() {
        let leftNeed = layout.desiredWidth(contentWidth: left.contentWidth, mode: left.effectiveMode)
        if leftNeed > frozenLeft { frozenLeft = leftNeed }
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
                           },
                           growsWindow: true)
    }
}
