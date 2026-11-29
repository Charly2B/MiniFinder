import XCTest
import SwiftUI
import AppKit
@testable import MiniFinder

/// Charge réaliste de colonnes, sans NAS ni préférences de l'utilisateur.
private final class TextMeasurementRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var mainCalls = 0
    let delay: TimeInterval

    init(delay: TimeInterval = 0) { self.delay = delay }

    var counts: (total: Int, main: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (calls, mainCalls)
    }

    func measure(_ text: String, _ pointSize: CGFloat) -> CGFloat {
        lock.lock()
        calls += 1
        if Thread.isMainThread { mainCalls += 1 }
        lock.unlock()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: pointSize)]).width
    }
}

@MainActor
private final class LargeDirectoryFixture {
    let suite = "MiniFinderLargeDirectoryTests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let directory: URL
    let coordinator: ColumnTableView.Coordinator
    let table = ColumnTableView.KeyAwareTableView()
    let scroll = NSScrollView()
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
    var selection: URL?

    init(names: [String]) throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        directory = temporary.normalized
        for name in names {
            try Data("Exemple".utf8).write(to: directory.appendingPathComponent(name))
        }
        coordinator = ColumnTableView.Coordinator(
            directory: directory, theme: ThemeStore(), filterCriteria: nil,
            selection: .constant(nil), onOpen: { _ in }, onSelectionChanged: { _ in },
            onDoubleOpen: { _ in }, onMove: { _, _, _ in }, onCopy: { _ in },
            onCut: { _ in }, onPaste: { _ in }, canPaste: { false }, onDelete: { _ in },
            onDeleteImmediately: { _ in }, onDuplicate: { _ in }, onPasteMove: { _ in },
            onNewFolderWithSelection: { _ in }, onSpringOpen: { _, _ in }, columnIndex: 0,
            onRenameRequest: { _ in }, onUndo: {}, onRedo: {}, undoLabelProvider: { nil },
            redoLabelProvider: { nil }, customColumnWidth: nil, onPreferredWidth: { _ in },
            onMoveFocusLeft: {}, onMoveFocusRight: {}, colorThemeKey: .col0)
        coordinator.pane = BrowserPaneContext(id: suite, namespace: suite, defaults: defaults,
                                             sortStore: SortStore(namespace: suite, defaults: defaults))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        table.allowsMultipleSelection = true
        table.rowHeight = 24
        table.dataSource = coordinator
        table.delegate = coordinator
        table.coordinator = coordinator
        scroll.documentView = table
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        window.orderFront(nil)
        coordinator.tableView = table
        coordinator.scrollView = scroll
        coordinator.refreshSelectionBinding(Binding(get: { [weak self] in self?.selection },
                                                    set: { [weak self] in self?.selection = $0 }))
    }

    func close() {
        coordinator.stopDirectoryWatch()
        window.close()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<200 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

final class LargeDirectoryPerformanceTests: XCTestCase {
    @MainActor
    func testSlowMeasurementsStayOffMainAndAreReusedWhenFiltering() async throws {
        let fixture = try LargeDirectoryFixture(names: (0..<120).map { String(format: "Document %03d.txt", $0) })
        defer { fixture.close() }
        let recorder = TextMeasurementRecorder(delay: 0.001)
        fixture.coordinator.measureText = { recorder.measure($0, $1) }
        let loaded = expectation(description: "Listing affiché")
        fixture.coordinator.reload(directory: fixture.directory) { loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 5)
        await fixture.waitUntil { fixture.coordinator.items.count == 120 }
        let initialCount = recorder.counts.total
        XCTAssertGreaterThan(initialCount, 0)
        XCTAssertEqual(recorder.counts.main, 0, "Aucune mesure lente ne doit monopoliser l'interface")

        fixture.coordinator.filter = "Document 01"
        fixture.coordinator.applyFilter()
        await fixture.waitUntil { fixture.coordinator.items.count == 10 }
        XCTAssertEqual(fixture.coordinator.items.count, 10)
        XCTAssertEqual(recorder.counts.total, initialCount, "Une frappe réutilise les mesures du listing")
    }

    @MainActor
    func testSupersededFilterCannotPublishOldRowsOrOldWidth() async throws {
        let fixture = try LargeDirectoryFixture(names: ["A - Un document avec un nom beaucoup plus long.txt", "B.txt"])
        defer { fixture.close() }
        var widths: [CGFloat] = []
        // Une instance sans vue suffit : on teste les notifications réelles de largeur.
        let coordinator = makeCoordinator(directory: fixture.directory, width: { widths.append($0) })
        defer { coordinator.stopDirectoryWatch() }
        coordinator.reload(directory: fixture.directory)
        await fixture.waitUntil { coordinator.items.count == 2 && !widths.isEmpty }
        widths.removeAll()

        coordinator.filter = "A -"
        coordinator.applyFilter()
        coordinator.filter = "B.txt"
        coordinator.applyFilter()
        await fixture.waitUntil { coordinator.items.map(\.lastPathComponent) == ["B.txt"] && !widths.isEmpty }
        // Laisser aussi arriver toute publication du premier filtre déjà en vol.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(coordinator.items.map(\.lastPathComponent), ["B.txt"])
        XCTAssertEqual(widths.count, 1, "Le filtre remplacé ne doit jamais redimensionner la fenêtre")
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 4
        XCTAssertEqual(try XCTUnwrap(widths.last), 160 + scroller, accuracy: 0.01)
    }

    @MainActor
    func testFilteringPreservesSelectedFileAndManualWidth() async throws {
        let fixture = try LargeDirectoryFixture(names: ["Autre.txt", "Conserver.txt"])
        defer { fixture.close() }
        fixture.coordinator.reload(directory: fixture.directory)
        await fixture.waitUntil { fixture.coordinator.items.count == 2 }
        let selected = try XCTUnwrap(fixture.coordinator.items.first { $0.lastPathComponent == "Conserver.txt" })
        let index = try XCTUnwrap(fixture.coordinator.items.firstIndex { $0.path == selected.path })
        // Sélection native, puis réinjection du Binding comme au prochain updateNSView.
        fixture.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        fixture.coordinator.refreshSelectionBinding(Binding(get: { fixture.selection },
                                                           set: { fixture.selection = $0 }))
        XCTAssertEqual(fixture.coordinator.selectedURLs.map(\.path), [selected.path])
        fixture.coordinator.customColumnWidth = 375
        fixture.coordinator.filter = "Conserver"
        fixture.coordinator.applyFilter()
        await fixture.waitUntil { fixture.coordinator.items.count == 1 }
        XCTAssertEqual(fixture.coordinator.selectedURLs.map(\.path), [selected.path])
        XCTAssertEqual(fixture.selection?.path, selected.path)
        await fixture.waitUntil { fixture.table.tableColumns.first?.width == 375 }
        XCTAssertEqual(fixture.table.tableColumns.first?.width, 375)
    }

    @MainActor
    func testRefreshPreparesNewMeasurementsInsteadOfReusingStaleDetails() async throws {
        let fixture = try LargeDirectoryFixture(names: ["Document.txt"])
        defer { fixture.close() }
        let recorder = TextMeasurementRecorder()
        fixture.coordinator.measureText = { recorder.measure($0, $1) }
        fixture.coordinator.pane.sortStore.field = .size
        let first = expectation(description: "Premier listing")
        fixture.coordinator.reload(directory: fixture.directory) { first.fulfill() }
        await fulfillment(of: [first], timeout: 5)
        let count = recorder.counts.total
        try Data(repeating: 65, count: 200_000).write(to: fixture.directory.appendingPathComponent("Document.txt"))
        let refreshed = expectation(description: "Listing actualisé")
        fixture.coordinator.reload(directory: fixture.directory) { refreshed.fulfill() }
        await fulfillment(of: [refreshed], timeout: 5)
        XCTAssertGreaterThan(recorder.counts.total, count)
        XCTAssertEqual(recorder.counts.main, 0)
    }

    @MainActor
    func testPendingCreationStartsRenameAfterDeferredRowsArePublished() async throws {
        let fixture = try LargeDirectoryFixture(names: ["A.txt"])
        defer { fixture.close() }
        let coordinator = fixture.coordinator
        coordinator.reload(directory: fixture.directory)
        await fixture.waitUntil { coordinator.items.count == 1 }
        coordinator.stopDirectoryWatch()
        let first = try XCTUnwrap(coordinator.items.first { $0.lastPathComponent == "A.txt" })
        coordinator.startInlineRename(url: first)
        await fixture.waitUntil { coordinator.renameURL?.path == first.path }
        XCTAssertEqual(coordinator.renameURL?.path, first.path)

        let created = first.deletingLastPathComponent().appendingPathComponent("B.txt")
        try Data().write(to: created)
        let completion = expectation(description: "Création suivie du renommage")
        coordinator.reload(directory: fixture.directory) {
            coordinator.startInlineRename(url: created)
            completion.fulfill()
        }
        coordinator.stopDirectoryWatch()
        await fixture.waitUntil { coordinator.allItems.contains { $0.path == created.path } }
        XCTAssertFalse(coordinator.items.contains { $0.path == created.path }, "L'éditeur A conserve ses lignes")
        XCTAssertTrue(coordinator.control(NSTextField(), textView: NSTextView(),
                                          doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        await fulfillment(of: [completion], timeout: 5)
        await fixture.waitUntil { coordinator.renameURL?.path == created.path }
        XCTAssertEqual(coordinator.renameURL?.path, created.path,
                       "Le rappel attend les lignes de B avant de commencer son renommage")
    }

    @MainActor
    private func makeCoordinator(directory: URL, width: @escaping (CGFloat) -> Void) -> ColumnTableView.Coordinator {
        ColumnTableView.Coordinator(
            directory: directory, theme: ThemeStore(), filterCriteria: nil,
            selection: .constant(nil), onOpen: { _ in }, onSelectionChanged: { _ in },
            onDoubleOpen: { _ in }, onMove: { _, _, _ in }, onCopy: { _ in },
            onCut: { _ in }, onPaste: { _ in }, canPaste: { false }, onDelete: { _ in },
            onDeleteImmediately: { _ in }, onDuplicate: { _ in }, onPasteMove: { _ in },
            onNewFolderWithSelection: { _ in }, onSpringOpen: { _, _ in }, columnIndex: 0,
            onRenameRequest: { _ in }, onUndo: {}, onRedo: {}, undoLabelProvider: { nil },
            redoLabelProvider: { nil }, customColumnWidth: nil, onPreferredWidth: width,
            onMoveFocusLeft: {}, onMoveFocusRight: {}, colorThemeKey: .col0)
    }
}
