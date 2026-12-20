import XCTest
import AppKit
@testable import MiniFinder

final class ContextMenuOrderTests: XCTestCase {
    @MainActor
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "MiniFinderContextMenuTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @MainActor
    func testOpenWithListStartsWithTheDefaultApplicationAndUsesTheCommonHandlers() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let first = folder.appendingPathComponent("Document 1.txt")
        let second = folder.appendingPathComponent("Document 2.txt")
        try Data().write(to: first)
        try Data().write(to: second)

        let workspace = NSWorkspace.shared
        let defaultApplication = try XCTUnwrap(workspace.urlForApplication(toOpen: first)).standardizedFileURL
        let firstApplications = Set(workspace.urlsForApplications(toOpen: first).map(\.standardizedFileURL))
        let secondApplications = Set(workspace.urlsForApplications(toOpen: second).map(\.standardizedFileURL))
        let offered = FileOpening.applications(for: [first, second])
        XCTAssertTrue(FileOpening.canOpen([first, second]))
        XCTAssertFalse(FileOpening.canOpen([first, folder]))
        XCTAssertFalse(FileOpening.canOpen([]))
        XCTAssertEqual(Set(offered.map(\.url)), firstApplications.intersection(secondApplications))
        if workspace.urlForApplication(toOpen: second)?.standardizedFileURL == defaultApplication {
            XCTAssertEqual(offered.first?.url, defaultApplication)
            XCTAssertEqual(offered.filter(\.isDefault).count, 1)
        }
    }

    @MainActor
    func testDefaultStartsWithCopyPasteAndDeleteWithoutSavingOnRead() async throws {
        try withDefaults { defaults in
            let order = ContextMenuOrder(defaults: defaults)
            XCTAssertEqual(Array(order.actions.prefix(3)), [.copy, .paste, .delete])
            XCTAssertEqual(Set(order.actions), Set(ContextMenuAction.allCases))
            XCTAssertNil(defaults.object(forKey: ContextMenuOrder.storageKey))
        }
    }

    @MainActor
    func testSavedOrderDiscardsUnknownAndDuplicateIDsAndAddsMissingActions() async throws {
        try withDefaults { defaults in
            defaults.set(["compress", "copy", "copy", "obsolete", "paste"], forKey: ContextMenuOrder.storageKey)
            let order = ContextMenuOrder(defaults: defaults)
            XCTAssertEqual(Array(order.actions.prefix(3)), [.compress, .copy, .paste])
            XCTAssertEqual(order.actions.count, ContextMenuAction.allCases.count)
            XCTAssertEqual(Set(order.actions), Set(ContextMenuAction.allCases))
        }
    }

    @MainActor
    func testMovingAnActionPersistsAcrossInstancesAndBothDirections() async throws {
        try withDefaults { defaults in
            let order = ContextMenuOrder(defaults: defaults)
            order.move(.compress, onto: .copy)
            XCTAssertEqual(order.actions.first, .compress)
            order.move(.compress, by: 1)
            XCTAssertEqual(Array(order.actions.prefix(3)), [.copy, .compress, .paste])
            XCTAssertEqual(ContextMenuOrder(defaults: defaults).actions, order.actions)
            order.move(.compress, by: -1)
            XCTAssertEqual(order.actions.first, .compress)
        }
    }

    @MainActor
    func testResetRestoresDefaultWithoutKeepingAnOverride() async throws {
        try withDefaults { defaults in
            defaults.set(["compress", "copy"], forKey: ContextMenuOrder.storageKey)
            let order = ContextMenuOrder(defaults: defaults)
            order.reset()
            XCTAssertEqual(order.actions, ContextMenuAction.allCases)
            XCTAssertNil(defaults.object(forKey: ContextMenuOrder.storageKey))
            XCTAssertEqual(ContextMenuOrder(defaults: defaults).actions, order.actions)
        }
    }

    @MainActor
    func testMovingPastEitherEndIsIgnoredWithoutSaving() async throws {
        try withDefaults { defaults in
            let order = ContextMenuOrder(defaults: defaults)
            order.move(.copy, by: -1)
            order.move(.toggleHidden, by: 1)
            XCTAssertEqual(order.actions, ContextMenuAction.allCases)
            XCTAssertNil(defaults.object(forKey: ContextMenuOrder.storageKey))
        }
    }

    @MainActor
    func testReorderingRealMenuItemsPreservesTargetsDynamicTitlesStatesAndKeys() async throws {
        try withDefaults { defaults in
            defaults.set(["toggleHidden", "compress", "copy", "paste"], forKey: ContextMenuOrder.storageKey)
            let menu = NSMenu()
            let target = NSObject()
            var originals: [ContextMenuAction: NSMenuItem] = [:]
            for action in ContextMenuAction.allCases {
                let item = NSMenuItem(title: action.title, action: action.selector, keyEquivalent: "")
                item.target = target
                menu.addItem(item)
                originals[action] = item
            }
            let hidden = try XCTUnwrap(originals[.toggleHidden])
            hidden.state = .on
            hidden.keyEquivalent = "."
            hidden.keyEquivalentModifierMask = [.command, .shift]
            let compress = try XCTUnwrap(originals[.compress])
            compress.title = "Compresser \"Document.txt\"…"
            compress.isEnabled = false
            let organize = NSMenuItem(title: "Organiser le menu…", action: NSSelectorFromString("menuOrganize:"), keyEquivalent: "")
            menu.addItem(organize)

            let order = ContextMenuOrder(defaults: defaults)
            order.apply(to: menu)

            XCTAssertEqual(menu.items.compactMap { ContextMenuAction(selector: $0.action) }, order.actions)
            XCTAssertTrue(menu.items.first === hidden)
            XCTAssertTrue(menu.items.last === organize)
            XCTAssertTrue(hidden.target === target)
            XCTAssertEqual(hidden.state, .on)
            XCTAssertEqual(hidden.keyEquivalent, ".")
            XCTAssertEqual(hidden.keyEquivalentModifierMask, [.command, .shift])
            XCTAssertEqual(compress.title, "Compresser \"Document.txt\"…")
            XCTAssertFalse(compress.isEnabled)
            XCTAssertTrue(menu.items.contains { $0 === compress })
        }
    }

    @MainActor
    func testUnknownMenuActionIsKeptBeforeTheFixedOrganizer() async throws {
        try withDefaults { defaults in
            let menu = NSMenu()
            let unknown = NSMenuItem(title: "Action future", action: NSSelectorFromString("futureAction:"), keyEquivalent: "")
            let organize = NSMenuItem(title: "Organiser le menu…", action: NSSelectorFromString("menuOrganize:"), keyEquivalent: "")
            let copy = NSMenuItem(title: "Copier", action: ContextMenuAction.copy.selector, keyEquivalent: "")
            menu.addItem(organize)
            menu.addItem(unknown)
            menu.addItem(copy)
            ContextMenuOrder(defaults: defaults).apply(to: menu)
            XCTAssertTrue(menu.items.first === copy)
            XCTAssertTrue(menu.items.last === organize)
            XCTAssertTrue(menu.items.contains { $0 === unknown })
            XCTAssertLessThan(try XCTUnwrap(menu.items.firstIndex(of: unknown)), try XCTUnwrap(menu.items.firstIndex(of: organize)))
        }
    }
}
