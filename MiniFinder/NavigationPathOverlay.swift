import AppKit
import SwiftUI

// Chaque panneau possède son propre registre, indépendant des états de navigation.
enum NavigationPathRowRole {
    case sidebar, nasHost, share
}

final class NavigationPathPresentation {
    private let markers = NSHashTable<NavigationPathMarkerView>.weakObjects()
    private let tables = NSHashTable<ColumnTableView.KeyAwareTableView>.weakObjects()
    private let geometryViews = NSHashTable<NSView>.weakObjects()
    weak var drawing: NavigationPathDrawingView?

    var sidebarRows: [NavigationPathMarkerView] { markers.allObjects }
    var columnTables: [ColumnTableView.KeyAwareTableView] { tables.allObjects }

    func register(_ marker: NavigationPathMarkerView) {
        markers.add(marker)
        trackGeometry(of: marker)
    }
    func unregister(_ marker: NavigationPathMarkerView) {
        markers.remove(marker)
        invalidate()
    }
    func register(_ table: ColumnTableView.KeyAwareTableView) {
        tables.add(table)
        trackGeometry(of: table)
    }
    func unregister(_ table: ColumnTableView.KeyAwareTableView) {
        tables.remove(table)
        invalidate()
    }

    func trackGeometry(of view: NSView) {
        var ancestor: NSView? = view
        while let current = ancestor {
            if !geometryViews.contains(current) {
                geometryViews.add(current)
                current.postsFrameChangedNotifications = true
                if current is NSClipView { current.postsBoundsChangedNotifications = true }
            }
            ancestor = current.superview
        }
        invalidate()
    }

    func tracks(_ view: NSView) -> Bool { geometryViews.contains(view) }
    func invalidate() { drawing?.needsDisplay = true }
}

extension EnvironmentValues {
    @Entry var navigationPath: NavigationPathPresentation? = nil
}

final class NavigationPathMarkerView: NSView {
    weak var presentation: NavigationPathPresentation?
    var role: NavigationPathRowRole = .sidebar

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        presentation?.trackGeometry(of: self)
    }
    override func layout() {
        super.layout()
        presentation?.invalidate()
    }
}

struct NavigationPathRowMarker: NSViewRepresentable {
    let presentation: NavigationPathPresentation
    let role: NavigationPathRowRole

    func makeNSView(context: Context) -> NavigationPathMarkerView {
        let marker = NavigationPathMarkerView()
        marker.role = role
        marker.presentation = presentation
        marker.setAccessibilityElement(false)
        presentation.register(marker)
        return marker
    }
    func updateNSView(_ marker: NavigationPathMarkerView, context: Context) {
        marker.role = role
        presentation.register(marker)
    }
    static func dismantleNSView(_ marker: NavigationPathMarkerView, coordinator: ()) {
        marker.presentation?.unregister(marker)
    }
}

struct NavigationPathOverlay: NSViewRepresentable {
    let presentation: NavigationPathPresentation
    let mode: BrowserMode
    let root: URL?
    let enabled: Bool

    func makeNSView(context: Context) -> NavigationPathDrawingView {
        let view = NavigationPathDrawingView()
        view.setAccessibilityElement(false)
        view.presentation = presentation
        presentation.drawing = view
        return view
    }
    func updateNSView(_ view: NavigationPathDrawingView, context: Context) {
        view.mode = mode
        view.root = root
        view.enabled = enabled
        view.needsDisplay = true
    }
}

/// Superposition purement visuelle. Les rectangles proviennent des lignes visibles,
/// y compris celles des saisons dépliées dans la table AppKit existante.
final class NavigationPathDrawingView: NSView {
    struct Row {
        let rect: NSRect
        let clip: NSRect
    }
    struct Link {
        let from: Row
        let to: Row
        let nested: Bool
    }
    struct Route {
        var rows: [Row] = []
        var links: [Link] = []
    }

    weak var presentation: NavigationPathPresentation?
    var mode: BrowserMode = .filesystem
    var root: URL?
    var enabled = true
    private let amber = NSColor(srgbRed: 1, green: 181.0 / 255, blue: 71.0 / 255, alpha: 1)
    private let dot = NSColor(srgbRed: 1, green: 210.0 / 255, blue: 123.0 / 255, alpha: 1)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard window != nil else { return }
        for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification,
                     NSTableView.selectionDidChangeNotification] {
            center.addObserver(self, selector: #selector(geometryChanged(_:)), name: name, object: nil)
        }
        needsDisplay = true
    }

    @objc private func geometryChanged(_ notification: Notification) {
        guard let view = notification.object as? NSView, view.window === window,
              view !== self, presentation?.tracks(view) == true else { return }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    private func row(in view: NSView, rect: NSRect) -> Row? {
        guard let window, view.window === window, !view.isHiddenOrHasHiddenAncestor,
              rect.width > 0, rect.height > 0 else { return nil }
        var ancestor: NSView? = view
        while let current = ancestor {
            guard current.alphaValue > 0.05, (current.layer?.opacity ?? 1) > 0.05 else { return nil }
            ancestor = current.superview
        }
        let frame = convert(rect, from: view)
        let clip = convert(view.visibleRect, from: view).intersection(bounds)
        // Pas de trait vers une ligne masquée par un défilement vertical.
        guard !clip.isEmpty, frame.intersects(clip),
              frame.minY >= clip.minY - 0.5, frame.maxY <= clip.maxY + 0.5 else { return nil }
        // Une table peut être plus large que sa colonne visible : fermer quand
        // même le cadre autour de la ligne affichée, au bord du viewport.
        let left = max(frame.minX, clip.minX + 1)
        let right = min(frame.maxX, clip.maxX - 1)
        guard right - left > 8 else { return nil }
        return Row(rect: NSRect(x: left, y: frame.minY, width: right - left, height: frame.height), clip: clip)
    }

    private func marker(_ role: NavigationPathRowRole) -> Row? {
        presentation?.sidebarRows.filter { $0.role == role }
            .compactMap { row(in: $0, rect: $0.bounds.insetBy(dx: 1, dy: 1)) }
            .min { $0.rect.minY < $1.rect.minY }
    }

    func route() -> Route {
        guard enabled, let presentation else { return Route() }
        var result = Route()
        var previous: Row?
        func append(_ next: Row?, nested: Bool = false) {
            if let next {
                result.rows.append(next)
                if let previous { result.links.append(Link(from: previous, to: next, nested: nested)) }
            }
            previous = next
        }

        switch mode {
        case .nasShares:
            append(marker(.nasHost))
            append(marker(.share))
        case .filesystem, .allApps:
            append(marker(.sidebar))
        }

        // Suivre uniquement la branche actuellement ouverte, à partir de sa racine.
        // Une sélection multiple ne désigne pas un chemin unique.
        var directory = root
        var index = 0
        while let current = directory,
              let table = presentation.columnTables.first(where: {
                  $0.window === window && !$0.isHiddenOrHasHiddenAncestor &&
                  $0.coordinator?.columnIndex == index &&
                  $0.coordinator?.directory.standardizedFileURL.path == current.standardizedFileURL.path
              }), let coordinator = table.coordinator,
              table.selectedRowIndexes.count == 1,
              coordinator.items.indices.contains(table.selectedRow) {
            let selected = coordinator.items[table.selectedRow]
            let selectedRect = table.rect(ofRow: table.selectedRow).insetBy(dx: 5, dy: 2)
            if coordinator.isNested(selected),
               let parentIndex = coordinator.items.firstIndex(where: {
                   $0.standardizedFileURL.path == selected.deletingLastPathComponent().standardizedFileURL.path
               }) {
                append(row(in: table, rect: table.rect(ofRow: parentIndex).insetBy(dx: 5, dy: 2)))
                append(row(in: table, rect: selectedRect), nested: true)
            } else {
                append(row(in: table, rect: selectedRect))
            }
            directory = selected
            index += 1
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let route = route()
        for link in route.links { drawLink(link) }
        for row in route.rows {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: row.clip).addClip()
            amber.setStroke()
            let outline = NSBezierPath(roundedRect: row.rect, xRadius: 6, yRadius: 6)
            outline.lineWidth = 1.7
            outline.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawLink(_ link: Link) {
        let a = link.from.rect, b = link.to.rect
        let start: NSPoint, end: NSPoint
        let points: [NSPoint]
        if link.nested {
            // Couloir à gauche des icônes de saison et d'épisode.
            let x = min(a.minX, b.minX) + 6
            start = NSPoint(x: x, y: a.maxY)
            end = NSPoint(x: b.minX, y: b.midY)
            points = [start, NSPoint(x: x, y: end.y), end]
        } else {
            start = NSPoint(x: a.maxX, y: a.midY)
            end = NSPoint(x: b.minX, y: b.midY)
            guard end.x > start.x + 1 else { return }
            let x = (start.x + end.x) / 2
            points = [start, NSPoint(x: x, y: start.y), NSPoint(x: x, y: end.y), end]
        }
        guard link.from.clip.insetBy(dx: -1, dy: -1).contains(start),
              link.to.clip.insetBy(dx: -1, dy: -1).contains(end) else { return }
        let path = NSBezierPath()
        path.move(to: points[0])
        for index in 1..<(points.count - 1) {
            let p = points[index - 1], q = points[index], r = points[index + 1]
            let before = hypot(q.x - p.x, q.y - p.y), after = hypot(r.x - q.x, r.y - q.y)
            guard before > 0.1, after > 0.1 else {
                path.line(to: q)
                continue
            }
            let radius = min(7, before / 2, after / 2)
            let entry = NSPoint(x: q.x + (p.x - q.x) * radius / before, y: q.y + (p.y - q.y) * radius / before)
            let exit = NSPoint(x: q.x + (r.x - q.x) * radius / after, y: q.y + (r.y - q.y) * radius / after)
            path.line(to: entry)
            path.curve(to: exit, controlPoint1: q, controlPoint2: q)
        }
        path.line(to: end)
        path.lineWidth = 2.2
        path.lineCapStyle = .round
        amber.setStroke()
        path.stroke()
        dot.setFill()
        for point in [start, end] {
            NSBezierPath(ovalIn: NSRect(x: point.x - 1.7, y: point.y - 1.7, width: 3.4, height: 3.4)).fill()
        }
    }
}
