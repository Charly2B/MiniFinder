import SwiftUI
import AppKit
import Combine

// MARK: - État propre à chaque panneau

final class BrowserPaneState: ObservableObject {
    let id = UUID().uuidString
    let namespace: String
    let defaults: UserDefaults
    let history = NavigationHistory()
    let search = SpotlightSearchStore()
    let sort: SortStore
    weak var window: NSWindow?

    @Published var rootURL: URL { didSet { if rootURL != oldValue { resetContentWidth() } } }
    @Published var shouldRestoreNavigation: Bool
    @Published var nasRootURL: URL? { didSet { if nasRootURL != oldValue { resetContentWidth() } } }
    @Published var nasResetToken = UUID() { didSet { resetContentWidth() } }
    @Published var mode: BrowserMode = .filesystem { didSet { if mode != oldValue { resetContentWidth() } } }
    @Published private(set) var contentWidth: CGFloat = 288
    @Published private(set) var widthGeneration = UUID()
    private var widthSource: UUID?
    private var searchSubscription: AnyCancellable?

    var effectiveMode: BrowserMode { search.isActive ? .filesystem : mode }
    /// Faux en mode NAS tant qu'aucun partage n'est ouvert (rien à afficher à côté de la liste).
    var showsFiles: Bool {
        if case .nasShares = effectiveMode, nasRootURL == nil { return false }
        return true
    }

    init(namespace: String, defaults: UserDefaults = .standard,
         rootURL: URL = FileManager.default.homeDirectoryForCurrentUser.normalized,
         shouldRestoreNavigation: Bool = true) {
        self.namespace = namespace
        self.defaults = defaults
        self.rootURL = rootURL
        self.shouldRestoreNavigation = shouldRestoreNavigation
        // La session existante appartient au panneau gauche au premier lancement.
        if namespace == "left" {
            for key in ["browserState.columns", "browserState.selections", "manualColumnWidths",
                        "sort.field", "sort.order", "sort.foldersFirst"] {
                let destination = "browserPane.left." + key
                if defaults.object(forKey: destination) == nil, let value = defaults.object(forKey: key) {
                    defaults.set(value, forKey: destination)
                }
            }
        }
        sort = SortStore(namespace: namespace, defaults: defaults)
        searchSubscription = search.$query.map { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .removeDuplicates().dropFirst().sink { [weak self] active in self?.resetContentWidth(searchActive: active) }
    }

    /// Si le volume est ouvert dans ce panneau, libérer son navigateur avant l'éjection.
    func leaveVolumes(_ urls: [URL]) {
        func contains(_ url: URL) -> Bool {
            urls.contains { volume in
                url.path == volume.path || url.path.hasPrefix(volume.path + "/")
            }
        }
        switch mode {
        case .filesystem where contains(rootURL):
            shouldRestoreNavigation = false
            nasRootURL = nil
            rootURL = FileManager.default.homeDirectoryForCurrentUser.normalized
            search.clear()
        case .nasShares:
            if let root = nasRootURL, contains(root) { nasRootURL = nil; search.clear() }
        default:
            break
        }
    }

    /// `searchActive` : valeur à venir (le publieur de la recherche émet avant le changement).
    func resetContentWidth(searchActive: Bool? = nil) {
        widthGeneration = UUID()
        widthSource = nil
        contentWidth = idleContentWidth(searchActive: searchActive ?? search.isActive)
    }

    /// Largeur réservée sans colonne mesurée. Mode NAS sans partage ouvert : aucune
    /// (le panneau s'arrête à la liste des partages, pas de colonne vide à côté).
    private func idleContentWidth(searchActive: Bool) -> CGFloat {
        if !searchActive, case .nasShares = mode, nasRootURL == nil { return 0 }
        return 288
    }

    func reportContentWidth(_ width: CGFloat?, source: UUID, generation: UUID) {
        guard generation == widthGeneration else { return }
        if let width {
            guard width.isFinite, width > 0 else { return }
            widthSource = source
            let rounded = ceil(width)
            if abs(contentWidth - rounded) >= 1 { contentWidth = rounded }
        } else if widthSource == source {
            widthSource = nil
            contentWidth = idleContentWidth(searchActive: search.isActive)
        }
    }
}

// MARK: - Routage et préférences du panneau

struct SeriesMove: Equatable {
    let episode: URL
    let folder: URL
}

struct BrowserPaneContext {
    static let notificationKey = "browserPaneID"
    static let legacy = BrowserPaneContext()

    var id: String? = nil
    var namespace: String? = nil
    var defaults: UserDefaults = .standard
    var sortStore: SortStore = .shared
    var isActive = true
    var acceptsUntargeted: () -> Bool = { true }
    var activate: () -> Void = {}
    var widthGeneration = UUID()
    var reportContentWidth: (CGFloat?, UUID) -> Void = { _, _ in }
    /// La fenêtre à deux panneaux s'agrandit vers la droite quand ce panneau manque de place.
    var growsWindow = false
    var openSeriesOnRight: ((URL) async -> Bool)? = nil
    var seriesMove: SeriesMove? = nil
    var consumeSeriesMove: ((SeriesMove) -> Bool)? = nil

    var allowsWindowResize: Bool { namespace == nil }

    func preferenceKey(_ key: String) -> String {
        namespace.map { "browserPane.\($0).\(key)" } ?? key
    }

    func accepts(_ notification: Notification) -> Bool {
        if let target = notification.userInfo?[Self.notificationKey] as? String {
            return target == id
        }
        return isActive && acceptsUntargeted()
    }

    func post(_ name: Notification.Name, userInfo: [AnyHashable: Any] = [:]) {
        var info = userInfo
        if let id { info[Self.notificationKey] = id }
        NotificationCenter.default.post(name: name, object: nil, userInfo: info)
    }
}

private struct BrowserPaneContextKey: EnvironmentKey {
    static let defaultValue = BrowserPaneContext.legacy
}

extension EnvironmentValues {
    var browserPane: BrowserPaneContext {
        get { self[BrowserPaneContextKey.self] }
        set { self[BrowserPaneContextKey.self] = newValue }
    }
}

// MARK: - Activation sans intercepter les clics des contrôles AppKit

struct BrowserPaneActivationObserver: NSViewRepresentable {
    var onActivate: () -> Void
    var onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ActivationView {
        let view = ActivationView()
        view.onActivate = onActivate
        view.onWindowChange = onWindowChange
        return view
    }

    func updateNSView(_ nsView: ActivationView, context: Context) {
        nsView.onActivate = onActivate
        nsView.onWindowChange = onWindowChange
        onWindowChange(nsView.window)
    }

    final class ActivationView: NSView {
        var onActivate: () -> Void = {}
        var onWindowChange: (NSWindow?) -> Void = { _ in }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange(window)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    let responder = window.firstResponder
                    let view = (responder as? NSTextView)?.delegate as? NSView ?? responder as? NSView
                    if let view {
                        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                        if self.bounds.contains(self.convert(center, from: view)) { self.onActivate() }
                    }
                } else if self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.onActivate()
                }
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

// MARK: - Dimensions partagées des deux panneaux

struct BrowserPaneLayout {
    static let spacing: CGFloat = 14
    static let separatorWidth: CGFloat = 10
    static let shareListWidth: CGFloat = 260
    static let minimumColumnWidth: CGFloat = 260

    let sidebarIconSize: Double
    let leftMode: BrowserMode
    let rightMode: BrowserMode
    /// Faux en mode NAS tant qu'aucun partage n'est ouvert : rien n'est réservé à côté
    /// de la liste des partages (plus de colonne vide « Sélectionne un partage »).
    var leftShowsFiles = true
    var rightShowsFiles = true

    static func sidebarWidth(iconSize: Double) -> CGFloat {
        260 + (CGFloat(iconSize) - 22) * 5
    }

    func minimumWidth(for mode: BrowserMode, showsFiles: Bool = true) -> CGFloat {
        if !showsFiles, case .nasShares = mode { return chromeWidth(for: mode) + Self.spacing }
        return chromeWidth(for: mode) + Self.minimumColumnWidth + 2 * Self.spacing
    }

    var leftMinimumWidth: CGFloat { minimumWidth(for: leftMode, showsFiles: leftShowsFiles) }
    var rightMinimumWidth: CGFloat { minimumWidth(for: rightMode, showsFiles: rightShowsFiles) }

    func chromeWidth(for mode: BrowserMode) -> CGFloat {
        let sidebar = Self.sidebarWidth(iconSize: sidebarIconSize) + Self.spacing
        if case .nasShares = mode {
            return sidebar + Self.shareListWidth + Self.spacing
        }
        return sidebar
    }

    func desiredWidth(contentWidth: CGFloat, mode: BrowserMode, showsFiles: Bool = true) -> CGFloat {
        max(minimumWidth(for: mode, showsFiles: showsFiles), chromeWidth(for: mode) + contentWidth)
    }

    var leftDesiredWidth: (CGFloat) -> CGFloat {
        { desiredWidth(contentWidth: $0, mode: leftMode, showsFiles: leftShowsFiles) }
    }
    var rightDesiredWidth: (CGFloat) -> CGFloat {
        { desiredWidth(contentWidth: $0, mode: rightMode, showsFiles: rightShowsFiles) }
    }

    func desiredWindowWidth(leftContent: CGFloat, rightContent: CGFloat) -> CGFloat {
        max(minimumWindowWidth, leftDesiredWidth(leftContent) + rightDesiredWidth(rightContent)
            + Self.separatorWidth)
    }

    var minimumWindowWidth: CGFloat {
        max(1280, leftMinimumWidth + rightMinimumWidth + Self.separatorWidth)
    }

    func widths(in totalWidth: CGFloat, fraction: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let available = max(0, totalWidth - Self.separatorWidth)
        let minimums = fittingMinimums(available: available)
        let leftMinimum = minimums.left
        let rightMinimum = minimums.right
        let left = min(max(available * fraction, leftMinimum), available - rightMinimum)
        return (left, available - left)
    }

    func allocatedWidths(in totalWidth: CGFloat, leftContent: CGFloat, rightContent: CGFloat,
                         manualFraction: CGFloat? = nil) -> (left: CGFloat, right: CGFloat) {
        if let manualFraction { return widths(in: totalWidth, fraction: manualFraction) }
        let available = max(0, totalWidth - Self.separatorWidth)
        let minimums = fittingMinimums(available: available)
        let leftNeed = leftDesiredWidth(leftContent)
        let rightNeed = rightDesiredWidth(rightContent)
        if leftNeed + rightNeed <= available {
            let left = min(max(available * 0.5, leftNeed), available - rightNeed)
            return (left, available - left)
        }
        let extra = max(0, available - minimums.left - minimums.right)
        let leftDeficit = max(0, leftNeed - minimums.left)
        let rightDeficit = max(0, rightNeed - minimums.right)
        let deficits = leftDeficit + rightDeficit
        let left = minimums.left + (deficits > 0 ? extra * leftDeficit / deficits : extra * 0.5)
        return (left, available - left)
    }

    private func fittingMinimums(available: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let left = leftMinimumWidth
        let right = rightMinimumWidth
        guard left + right > available else { return (left, right) }
        // Un écran plus petit que les minima ne doit pas créer du contenu hors fenêtre.
        let ratio = available / (left + right)
        return (left * ratio, right * ratio)
    }
}

// MARK: - Agrandissement unique, dans la fenêtre du conteneur

struct BrowserWindowSizingView: NSViewRepresentable {
    let minimumWidth: CGFloat
    var desiredWidth: CGFloat? = nil
    var suspendsSizing = false
    /// Navigation : seul le bord droit de la fenêtre bouge (il suit le contenu, dans les
    /// deux sens) ; le bord gauche reste fixe pour que rien de déjà ouvert ne glisse.
    var growsRightOnly = false

    func makeNSView(context: Context) -> SizingView {
        let view = SizingView()
        view.minimumWidth = minimumWidth
        view.desiredWidth = desiredWidth
        view.suspendsSizing = suspendsSizing
        view.growsRightOnly = growsRightOnly
        return view
    }

    func updateNSView(_ nsView: SizingView, context: Context) {
        let changed = nsView.minimumWidth != minimumWidth || nsView.desiredWidth != desiredWidth
        nsView.minimumWidth = minimumWidth
        nsView.desiredWidth = desiredWidth
        nsView.suspendsSizing = suspendsSizing
        nsView.growsRightOnly = growsRightOnly
        nsView.applyMinimumWidth()
        if changed || (!suspendsSizing && nsView.needsFit) { nsView.requestFit() }
    }

    final class SizingView: NSView {
        var minimumWidth: CGFloat = 0
        var desiredWidth: CGFloat?
        var suspendsSizing = false
        var growsRightOnly = false
        private(set) var needsFit = false
        private var updateScheduled = false
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let window {
                for name in [NSWindow.didChangeScreenNotification, NSWindow.didExitFullScreenNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.requestFit() }
                    })
                }
                observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification,
                    object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { if self?.needsFit == true { self?.requestFit() } }
                    })
            }
            requestFit()
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func applyMinimumWidth() {
            guard let window else { return }
            let chrome = window.frame.width - window.contentRect(forFrameRect: window.frame).width
            let screenWidth = (window.screen ?? NSScreen.main)?.visibleFrame.width ?? minimumWidth + chrome
            let width = min(minimumWidth, max(0, screenWidth - chrome))
            if abs(window.contentMinSize.width - width) >= 1 {
                window.contentMinSize = NSSize(width: width, height: window.contentMinSize.height)
            }
        }

        func requestFit() {
            needsFit = true
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                guard let window = self.window, !window.styleMask.contains(.fullScreen),
                      !window.inLiveResize, !self.suspendsSizing else { return }
                self.needsFit = false
                self.applyMinimumWidth()
                let chrome = window.frame.width - window.contentRect(forFrameRect: window.frame).width
                let visible = (window.screen ?? NSScreen.main)?.visibleFrame
                let frame = self.growsRightOnly
                    ? Self.rightwardFrame(current: window.frame, chromeWidth: chrome,
                        minimumContentWidth: self.minimumWidth, desiredContentWidth: self.desiredWidth,
                        visibleFrame: visible)
                    : Self.targetFrame(current: window.frame, chromeWidth: chrome,
                        minimumContentWidth: self.minimumWidth, desiredContentWidth: self.desiredWidth,
                        visibleFrame: visible, adjustsOrigin: window.screen?.visibleFrame.intersects(window.frame) == true)
                guard abs(frame.width - window.frame.width) >= 1 || abs(frame.minX - window.frame.minX) >= 1 else { return }
                window.setFrame(frame, display: true)
            }
        }

        /// Bord gauche fixe : la largeur suit le contenu (agrandit jusqu'au bord droit de
        /// l'écran, resserre jusqu'au minimum) sans jamais décaler la fenêtre.
        static func rightwardFrame(current: NSRect, chromeWidth: CGFloat, minimumContentWidth: CGFloat,
                                   desiredContentWidth: CGFloat?, visibleFrame: NSRect?) -> NSRect {
            guard let desired = desiredContentWidth.map({ ceil($0 + chromeWidth) }) else { return current }
            let room = visibleFrame.map { max(current.width, $0.maxX - current.minX) } ?? desired
            var result = current
            result.size.width = min(max(desired, minimumContentWidth + chromeWidth), room)
            return result
        }

        static func targetFrame(current: NSRect, chromeWidth: CGFloat, minimumContentWidth: CGFloat,
                                desiredContentWidth: CGFloat?, visibleFrame: NSRect?, adjustsOrigin: Bool) -> NSRect {
            let limit = visibleFrame?.width ?? .greatestFiniteMagnitude
            let minimum = min(minimumContentWidth + chromeWidth, limit)
            let desired = desiredContentWidth.map { $0 + chromeWidth } ?? max(current.width, minimum)
            var result = current
            result.size.width = min(max(ceil(desired), minimum), limit)
            if adjustsOrigin, let visibleFrame {
                result.origin.x = max(visibleFrame.minX, min(result.minX, visibleFrame.maxX - result.width))
            }
            return result
        }
    }
}
