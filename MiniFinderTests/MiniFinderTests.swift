import XCTest
import SwiftUI
import Combine
import AppKit
import Darwin
@testable import MiniFinder

@MainActor
private final class NavigationTestState: ObservableObject {
    @Published var rootURL: URL
    @Published var showsBrowser = true
    @Published var shouldRestoreNavigation = true

    init(rootURL: URL) { self.rootURL = rootURL }
}

private struct NavigationTestHarness: View {
    @ObservedObject var state: NavigationTestState
    @StateObject private var theme = ThemeStore()
    @StateObject private var clipboard = FileClipboard()
    @StateObject private var transferProgress = FileTransferProgress()

    var body: some View {
        Group {
            if state.showsBrowser {
                ColumnBrowserView(rootURL: $state.rootURL, shouldRestoreNavigation: $state.shouldRestoreNavigation)
                    .id(state.rootURL.path)
            }
            else { Color.clear }
        }
        .environmentObject(theme)
        .environmentObject(clipboard)
        .environmentObject(transferProgress)
    }
}

final class MiniFinderTests: XCTestCase {
    func testPathNavigationResolvesFoldersAndRevealsExactFiles() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("Dossier d’essai", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent()) }
        let file = folder.appendingPathComponent("L'Institut - épisode 6.mp4")
        let hidden = folder.appendingPathComponent(".masqué")
        let symbolicLink = folder.appendingPathComponent("raccourci.mp4")
        try Data().write(to: file)
        try Data().write(to: hidden)
        try fm.createSymbolicLink(at: symbolicLink, withDestinationURL: file)

        let directory = try XCTUnwrap(BrowserPathDestination.resolve(folder.path, relativeTo: folder))
        XCTAssertEqual(directory.directory.path, folder.normalized.path)
        XCTAssertNil(directory.file)

        for path in [file.path, file.absoluteString, file.lastPathComponent] {
            let result = try XCTUnwrap(BrowserPathDestination.resolve(path, relativeTo: folder))
            XCTAssertEqual(result.directory.path, folder.normalized.path)
            XCTAssertEqual(result.file?.lastPathComponent, file.lastPathComponent)
        }
        XCTAssertEqual(BrowserPathDestination.resolve(hidden.path, relativeTo: folder)?.file?.lastPathComponent,
                       hidden.lastPathComponent)
        XCTAssertEqual(BrowserPathDestination.resolve(symbolicLink.path, relativeTo: folder)?.file?.lastPathComponent,
                       symbolicLink.lastPathComponent)
        XCTAssertNil(BrowserPathDestination.resolve("absent.txt", relativeTo: folder))
    }


    // MARK: - Navigation réelle dans une fenêtre SwiftUI

    @MainActor
    func testSidebarDropReceiverDoesNotInterceptMouseClicks() async throws {
        let defaults = UserDefaults.standard
        let keys = [ColumnBrowserView.savedColumnsKey, ColumnBrowserView.savedSelectionsKey, "sidebar.selectedVolumes"]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defaults.removeObject(forKey: ColumnBrowserView.savedColumnsKey)
        defaults.removeObject(forKey: ColumnBrowserView.savedSelectionsKey)
        defaults.set("[]", forKey: "sidebar.selectedVolumes")
        let hosting = NSHostingView(rootView: ContentView().environmentObject(ThemeStore()))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer {
            window.close()
            for key in keys {
                if let value = previous[key] ?? nil { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        await waitForRenderedDirectories(in: hosting, count: 1)
        func findDropReceiver(in view: NSView) -> SidebarDropReceiver.DropView? {
            if let drop = view as? SidebarDropReceiver.DropView { return drop }
            return view.subviews.lazy.compactMap { findDropReceiver(in: $0) }.first
        }
        let drop = try XCTUnwrap(findDropReceiver(in: hosting))
        XCTAssertGreaterThan(drop.bounds.width, 0)
        XCTAssertGreaterThan(drop.bounds.height, 0)
        let parent = try XCTUnwrap(hosting.superview)
        let point = parent.convert(NSPoint(x: drop.bounds.midX, y: drop.bounds.midY), from: drop)
        XCTAssertFalse(hosting.hitTest(point) is SidebarDropReceiver.DropView)
    }

    /// Barre de titre masquée (comme dans l'app) : la barre d'outils vide qui centre les boutons
    /// de fenêtre ne doit pas voler les clics de la rangée des favoris placée dessous.
    @MainActor
    func testFavoritesUnderHiddenTitleBarReceiveMouseClicks() async throws {
        let hosting = NSHostingView(rootView: ContentView().environmentObject(ThemeStore()))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1400, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }
        for _ in 0..<50 where window.toolbar == nil {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(window.toolbar, "Pas de barre d'outils propre à la fenêtre")
        XCTAssertNotEqual(window.toolbar?.identifier, "", "Identifiant partagé : barres synchronisées entre fenêtres")
        hosting.layoutSubtreeIfNeeded()
        let frameView = try XCTUnwrap(hosting.superview)
        // Centre du premier favori : juste après les boutons de fenêtre, au milieu de la barre.
        let point = NSPoint(x: ContentView.windowButtonsWidth + 18,
                            y: frameView.bounds.height - ContentView.titleBarHeight / 2)
        let hit = frameView.hitTest(point)
        XCTAssertTrue(hit.map { $0 === hosting || $0.isDescendant(of: hosting) } ?? false,
                      "La barre de titre vole le clic des favoris : \(String(describing: hit))")
    }

    /// Bouton étoile : un clic masque les favoris, un second au même endroit les fait revenir.
    @MainActor
    func testStarButtonHidesAndRestoresFavorites() async throws {
        let suite = "MiniFinderTests.favoris.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let size = NSSize(width: 900, height: ContentView.titleBarHeight)
        let hosting = NSHostingView(rootView: FavoritesBar().frame(width: size.width, height: size.height)
            .environmentObject(ThemeStore()).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer {
            window.close()
            defaults.removePersistentDomain(forName: suite)
        }
        func click() async throws {
            try? await Task.sleep(for: .milliseconds(300))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 20, y: size.height / 2), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        try await click()
        XCTAssertEqual(defaults.object(forKey: FavoritesBar.showsFavoritesKey) as? Bool, false, "Le clic ne masque pas")
        try await click()
        XCTAssertEqual(defaults.object(forKey: FavoritesBar.showsFavoritesKey) as? Bool, true, "Le clic ne réaffiche pas")
    }

    @MainActor
    func testColumnBrowserRestoresOnceAndDisplaysRequestedRootsAcrossRecreation() async throws {
        let defaults = UserDefaults.standard
        let keys = [ColumnBrowserView.savedColumnsKey, ColumnBrowserView.savedSelectionsKey]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MiniFinderNavigation-\(UUID().uuidString)").normalized
        let restored = root.appendingPathComponent("Restauré")
        let child = restored.appendingPathComponent("Enfant")
        let requested = root.appendingPathComponent("Demandé")
        let requestedChild = requested.appendingPathComponent("Sous-dossier")
        let initial = root.appendingPathComponent("Initial")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: requestedChild, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: initial, withIntermediateDirectories: true)
        defaults.set([restored.path, child.path], forKey: ColumnBrowserView.savedColumnsKey)
        defaults.set(["0": child.path], forKey: ColumnBrowserView.savedSelectionsKey)
        let state = NavigationTestState(rootURL: initial)
        let hosting = NSHostingView(rootView: NavigationTestHarness(state: state))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 1400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer {
            window.close()
            for key in keys {
                if let value = previous[key] ?? nil { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            try? FileManager.default.removeItem(at: root)
        }

        await waitForRenderedDirectories(in: hosting, count: 2)
        XCTAssertEqual(renderedDirectories(in: hosting), [restored.path, child.path])
        XCTAssertEqual(state.rootURL.path, restored.path)

        // Re-cliquer la racine initiale doit réellement remplacer la chaîne restaurée.
        state.rootURL = initial
        await waitForRenderedDirectories(in: hosting, firstPath: initial.path)
        XCTAssertEqual(renderedDirectories(in: hosting), [initial.path])
        state.rootURL = requested
        await waitForRenderedDirectories(in: hosting, firstPath: requested.path)
        XCTAssertEqual(renderedDirectories(in: hosting), [requested.path])

        // Un passage par la recherche ou le NAS détruit puis recrée le navigateur.
        state.showsBrowser = false
        await waitForRenderedDirectories(in: hosting, count: 0)
        defaults.set([restored.path, child.path], forKey: ColumnBrowserView.savedColumnsKey)
        state.showsBrowser = true
        await waitForRenderedDirectories(in: hosting, firstPath: requested.path)
        XCTAssertEqual(renderedDirectories(in: hosting), [requested.path])

        // La chaîne courante reste récupérable si seule la recherche masque la vue.
        let coordinator = try XCTUnwrap(renderedCoordinators(in: hosting).first)
        coordinator.onOpen(requestedChild)
        await waitForRenderedDirectories(in: hosting, count: 2)
        XCTAssertEqual(renderedDirectories(in: hosting), [requested.path, requestedChild.path])
        // Le rendu AppKit peut précéder le callback SwiftUI qui persiste la chaîne.
        for _ in 0..<50 {
            if defaults.stringArray(forKey: ColumnBrowserView.savedColumnsKey) == [requested.path, requestedChild.path] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(defaults.stringArray(forKey: ColumnBrowserView.savedColumnsKey), [requested.path, requestedChild.path])
        state.showsBrowser = false
        await waitForRenderedDirectories(in: hosting, count: 0)
        // L'app hôte (fenêtre réelle sur /Users/remyj) peut réécrire
        // browserState.columns pendant le test (UserDefaults partagés) —
        // on réécrit la chaîne attendue au dernier moment avant remontage.
        defaults.set([requested.path, requestedChild.path], forKey: ColumnBrowserView.savedColumnsKey)
        state.showsBrowser = true
        await waitForRenderedDirectories(in: hosting, count: 2)
        XCTAssertEqual(renderedDirectories(in: hosting), [requested.path, requestedChild.path])
    }

    @MainActor
    private func renderedDirectories(in view: NSView) -> [String] {
        renderedCoordinators(in: view).map { $0.directory.path }
    }

    @MainActor
    private func renderedCoordinators(in view: NSView) -> [ColumnTableView.Coordinator] {
        let own = (view as? NSTableView)?.dataSource as? ColumnTableView.Coordinator
        return (own.map { [$0] } ?? []) + view.subviews.flatMap { renderedCoordinators(in: $0) }
    }

    @MainActor
    private func waitForRenderedDirectories(in view: NSView, count: Int? = nil, firstPath: String? = nil) async {
        for _ in 0..<50 {
            view.layoutSubtreeIfNeeded()
            let paths = renderedDirectories(in: view)
            if let count, paths.count == count { return }
            if let firstPath, paths.first == firstPath { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Ordre des partages NAS

    func testShareOrderKeepsSavedOrderAndAppendsNewShares() {
        XCTAssertEqual(ShareOrder.arranged(["A", "B", "C", "D"], savedOrder: ["C", "A"]), ["C", "A", "B", "D"])
    }

    func testShareOrderMovesDraggedOntoTargetInBothDirections() {
        XCTAssertEqual(ShareOrder.moved(["A", "B", "C"], dragged: "C", onto: "A"), ["C", "A", "B"])
        XCTAssertEqual(ShareOrder.moved(["A", "B", "C"], dragged: "A", onto: "C"), ["B", "C", "A"])
        XCTAssertEqual(ShareOrder.moved(["A", "B"], dragged: "A", onto: "A"), ["A", "B"])
        XCTAssertEqual(ShareOrder.moved(["A", "B"], dragged: "Parti", onto: "A"), ["A", "B"])
    }

    func testShareOrderIgnoresRemovedAndDuplicateNames() {
        XCTAssertEqual(ShareOrder.arranged(["A", "B"], savedOrder: ["Parti", "B", "B"]), ["B", "A"])
        XCTAssertEqual(ShareOrder.arranged(["A", "B"], savedOrder: []), ["A", "B"])
    }

    // MARK: - Temps restant

    @MainActor
    func testRemainingSecondsUsesBytesAndSpeedWhenKnown() {
        let progress = FileTransferProgress()
        progress.start(title: "Copie")
        XCTAssertNil(progress.remainingSeconds())
        progress.reportTotal(1000)
        progress.update(fraction: 0.5, bytesPerSecond: 100)
        XCTAssertEqual(progress.remainingSeconds() ?? -1, 5, accuracy: 0.001)
        progress.update(fraction: 1, bytesPerSecond: 100)
        XCTAssertNil(progress.remainingSeconds())
    }

    @MainActor
    func testRemainingSecondsExtrapolatesElapsedTimeWithoutSpeed() {
        let progress = FileTransferProgress()
        progress.start(title: "Extraction")
        progress.update(fraction: 0.25, bytesPerSecond: 0)
        let remaining = progress.remainingSeconds(now: Date().addingTimeInterval(10)) ?? -1
        XCTAssertEqual(remaining, 30, accuracy: 1)
    }

    // MARK: - Time Machine

    func testTimeMachineBackupPathsIgnoreToolMessages() {
        let output = "Backup in progress\n/Volumes/.timemachine/ID/a.backup/a.backup\n\n/Volumes/.timemachine/ID/b.backup/b.backup\n"
        XCTAssertEqual(TimeMachineBackups.backupPaths(fromListOutput: output),
                       ["/Volumes/.timemachine/ID/a.backup/a.backup", "/Volumes/.timemachine/ID/b.backup/b.backup"])
    }

    func testTimeMachineRootRequiresVolumeRoot() {
        XCTAssertFalse(TimeMachineBackups.isDestinationRoot(URL(fileURLWithPath: "/Users")))
        XCTAssertFalse(TimeMachineBackups.isDestinationRoot(URL(fileURLWithPath: "/Volumes/Inexistant")))
    }

    func testTimeMachineSnapshotURLDetection() {
        XCTAssertTrue(TimeMachineBackups.isSnapshotURL(
            URL(fileURLWithPath: "/Volumes/.timemachine/UUID/2026-10-05-030438.backup/2026-10-05-030438.backup")))
        XCTAssertTrue(TimeMachineBackups.isSnapshotURL(
            URL(fileURLWithPath: "/Users/x/Library/Caches/MiniFinder/TimeMachine/2026-10-05-030438.backup/2026-10-05-030438.backup")))
        XCTAssertFalse(TimeMachineBackups.isSnapshotURL(URL(fileURLWithPath: "/Volumes/Sauvegarde-Imac")))
        XCTAssertFalse(TimeMachineBackups.isSnapshotURL(URL(fileURLWithPath: "/Users/x/Documents")))
    }

    // MARK: - Sélection des volumes de la sidebar

    func testSidebarVolumesMigrateOnlyOrderedNamesAndExcludeHiddenNames() {
        let selection = SidebarVolumeSelection(
            savedJSON: nil,
            legacyOrder: ["Disque A", "Masqué", "Disque B", "Disque A"],
            legacyHidden: ["Masqué"]
        )
        let mounted = ["Disque B", "Nouveau", "Masqué", "Disque A"].map {
            URL(fileURLWithPath: "/Volumes/\($0)")
        }

        XCTAssertEqual(selection.names, ["Disque A", "Disque B"])
        XCTAssertEqual(selection.visibleVolumes(in: mounted).map(\.lastPathComponent), ["Disque A", "Disque B"])
    }

    func testSidebarVolumesDoNotAddNewMountsOrNumberedDuplicates() {
        let selection = SidebarVolumeSelection(savedJSON: "[\"Disque A\"]", legacyOrder: [], legacyHidden: [])
        let mounted = ["Documents-1", "Disque A", "Disque A-1", "Films-4K", "Series en cours-1"].map {
            URL(fileURLWithPath: "/Volumes/\($0)")
        }

        XCTAssertEqual(selection.visibleVolumes(in: mounted).map(\.lastPathComponent), ["Disque A"])
    }

    func testSidebarVolumesKeepExplicitEmptySelectionAfterReload() {
        var selection = SidebarVolumeSelection(savedJSON: nil, legacyOrder: ["Disque A"], legacyHidden: [])
        selection.setSelected(false, name: "Disque A")
        let reloaded = SidebarVolumeSelection(savedJSON: selection.json, legacyOrder: ["Disque A"], legacyHidden: [])

        XCTAssertEqual(reloaded.names, [])
        XCTAssertEqual(reloaded.visibleVolumes(in: [URL(fileURLWithPath: "/Volumes/Disque A")]), [])
    }

    func testSidebarVolumesAllowExplicitlyAddingPreviouslyHiddenName() {
        var selection = SidebarVolumeSelection(savedJSON: nil, legacyOrder: ["Disque A"], legacyHidden: ["Disque A"])
        selection.setSelected(true, name: "Disque A")
        selection.setSelected(true, name: "Disque A")
        let reloaded = SidebarVolumeSelection(savedJSON: selection.json, legacyOrder: [], legacyHidden: ["Disque A"])

        XCTAssertEqual(reloaded.visibleVolumes(in: [URL(fileURLWithPath: "/Volumes/Disque A")]).map(\.lastPathComponent), ["Disque A"])
    }

    func testSidebarVolumesKeepOfflineVolumePositionWhenReorderingVisibleVolumes() {
        var selection = SidebarVolumeSelection(savedJSON: "[\"Disque A\",\"Absent\",\"Disque B\"]", legacyOrder: [], legacyHidden: [])
        let mounted = ["Disque A", "Disque B"].map { URL(fileURLWithPath: "/Volumes/\($0)") }
        XCTAssertEqual(selection.visibleVolumes(in: mounted).map(\.lastPathComponent), ["Disque A", "Disque B"])

        selection.reorderVisible(["Disque B", "Disque A"])
        let reloaded = SidebarVolumeSelection(savedJSON: selection.json, legacyOrder: [], legacyHidden: [])
        let returned = ["Disque A", "Disque B", "Absent"].map { URL(fileURLWithPath: "/Volumes/\($0)") }
        XCTAssertEqual(reloaded.visibleVolumes(in: returned).map(\.lastPathComponent), ["Disque B", "Absent", "Disque A"])
    }

    func testSidebarVolumesInvalidSavedSelectionDoesNotRestoreLegacyVolumes() {
        let selection = SidebarVolumeSelection(savedJSON: "invalide", legacyOrder: ["Disque A"], legacyHidden: [])
        XCTAssertEqual(selection.visibleVolumes(in: [URL(fileURLWithPath: "/Volumes/Disque A")]), [])
    }

    // MARK: - ThemeStore

    func testAppKitBackgroundColorIsClearWhenGlassIsEnabled() throws {
        let solid = ThemeStore.appKitBackgroundColor(hex: "#3366CC", usesGlass: false)
        let glass = ThemeStore.appKitBackgroundColor(hex: "#3366CC", usesGlass: true)

        let solidRGB = try XCTUnwrap(solid.usingColorSpace(.sRGB))
        XCTAssertEqual(solidRGB.redComponent, 0.2, accuracy: 0.01)
        XCTAssertEqual(solidRGB.greenComponent, 0.4, accuracy: 0.01)
        XCTAssertEqual(solidRGB.blueComponent, 0.8, accuracy: 0.01)
        XCTAssertEqual(glass.alphaComponent, 0, accuracy: 0.01)
    }

    // MARK: - FileTransferEngine

    @MainActor
    func testTransferPreservesExistingDestinationWhenASourceDisappears() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MiniFinderTransfer-\(UUID().uuidString)")
        let target = root.appendingPathComponent("Cible")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let source = root.appendingPathComponent("nouveau")
        let missing = root.appendingPathComponent("absent.txt")
        let replaced = target.appendingPathComponent("nouveau")
        let preserved = target.appendingPathComponent("absent.txt")
        let newBytes = Data("Nouveau contenu".utf8)
        let oldBytes = Data("Ancien contenu".utf8)
        try newBytes.write(to: source)
        try oldBytes.write(to: replaced)
        try oldBytes.write(to: preserved)

        let recorder = DestinationRecorder()
        let replacements = DestinationRecorder()
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            FileTransferEngine.transfer(items: [source, missing], mode: .copy, into: target,
                uniqueDestination: { target.appendingPathComponent($0.lastPathComponent) },
                progress: FileTransferProgress(), token: TransferToken(),
                completion: { continuation.resume(returning: $0) },
                destinationOverrides: [replaced, preserved],
                replacementRecorded: { replacements.record(source: source, destination: $0) },
                destinationRecorded: { recorder.record(source: $0, destination: $1) })
        }

        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(try Data(contentsOf: replaced), newBytes)
        XCTAssertEqual(try Data(contentsOf: preserved), oldBytes)
        XCTAssertEqual(recorder.snapshot.map { $0.source.lastPathComponent }, ["nouveau"])
        XCTAssertEqual(replacements.snapshot.map(\.destination), [replaced])
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: target.path)), ["nouveau", "absent.txt"])
    }

    @MainActor
    func testReplacingAnAncestorPreservesTheSourceAndItsNeighbors() async throws {
        let fm = FileManager.default
        let target = fm.temporaryDirectory.appendingPathComponent("MiniFinderTransfer-\(UUID().uuidString)")
        let destination = target.appendingPathComponent("Dossier")
        let source = destination.appendingPathComponent("Dossier")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: target) }
        let original = source.appendingPathComponent("original.txt")
        let neighbor = destination.appendingPathComponent("voisin.txt")
        let bytes = Data("À conserver".utf8)
        try bytes.write(to: original)
        try bytes.write(to: neighbor)

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            FileTransferEngine.transfer(items: [source], mode: .copy, into: target,
                uniqueDestination: { target.appendingPathComponent($0.lastPathComponent) },
                progress: FileTransferProgress(), token: TransferToken(),
                completion: { continuation.resume(returning: $0) },
                destinationOverrides: [destination])
        }

        XCTAssertThrowsError(try result.get()) { error in
            XCTAssertEqual(error as? FileTransferError, .destinationInsideSource)
        }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try Data(contentsOf: neighbor), bytes)
    }

    @MainActor
    func testCutOnSameVolumePreservesExtendedAttributes() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MiniFinderTransfer-\(UUID().uuidString)")
        let sourceDir = root.appendingPathComponent("Source")
        let targetDir = root.appendingPathComponent("Target")
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let src = sourceDir.appendingPathComponent("document.txt")
        let expected = Data("deplacement-direct".utf8)
        try Data("contenu".utf8).write(to: src)
        try setExtendedAttribute(expected, named: "com.minifinder.test", on: src)

        let progress = FileTransferProgress()
        let token = TransferToken()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            FileTransferEngine.transfer(
                items: [src],
                mode: .cut,
                into: targetDir,
                uniqueDestination: { targetDir.appendingPathComponent($0.lastPathComponent) },
                progress: progress,
                token: token
            ) { result in
                continuation.resume(with: result)
            }
        }

        let dst = targetDir.appendingPathComponent("document.txt")
        XCTAssertFalse(fm.fileExists(atPath: src.path))
        XCTAssertEqual(try extendedAttribute(named: "com.minifinder.test", on: dst), expected)
    }

    // MARK: - MediaTitleParser

    func testMediaTitleParserClean() {
        XCTAssertEqual(MediaTitleParser.clean("Inception.2010.1080p.BluRay.x264"), "Inception")
        XCTAssertEqual(MediaTitleParser.clean("Breaking.Bad.S01E01.720p.HDTV"), "Breaking Bad")
        XCTAssertEqual(MediaTitleParser.clean("The_Matrix_1999"), "The Matrix")
        XCTAssertEqual(MediaTitleParser.clean("Film [GROUP]"), "Film")
        XCTAssertEqual(MediaTitleParser.clean("Simple Movie"), "Simple Movie")
    }

    func testMediaTitleParserTitleFromFileURL() {
        // Fichier inexistant : title(for:) retombe sur le nom sans extension, puis clean().
        let url = URL(fileURLWithPath: "/tmp/Interstellar.2014.2160p.UHD.mkv")
        XCTAssertEqual(MediaTitleParser.title(for: url), "Interstellar")
    }

    // MARK: - SortStore.sort

    func testSortByNameAscendingThenDescending() {
        let store = SortStore()
        store.foldersFirst = false
        store.field = .name
        store.order = .ascending

        let urls = ["banana.txt", "Apple.txt", "cherry.txt"].map { URL(fileURLWithPath: "/tmp/\($0)") }

        XCTAssertEqual(store.sort(urls).map(\.lastPathComponent),
                       ["Apple.txt", "banana.txt", "cherry.txt"])

        store.order = .descending
        XCTAssertEqual(store.sort(urls).map(\.lastPathComponent),
                       ["cherry.txt", "banana.txt", "Apple.txt"])
    }

    func testSortByKindGroupsExtensions() {
        let store = SortStore()
        store.foldersFirst = false
        store.field = .kind
        store.order = .ascending

        let urls = ["b.zip", "a.txt", "c.txt"].map { URL(fileURLWithPath: "/tmp/\($0)") }

        XCTAssertEqual(store.sort(urls).map(\.lastPathComponent),
                       ["a.txt", "c.txt", "b.zip"])
    }

    func testSortFoldersFirstWithRealFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MiniFinderSortTest-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let folder = root.appendingPathComponent("Zebra")        // dossier (nom en fin d'alphabet)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("alpha.txt")      // fichier (nom en début d'alphabet)
        try Data("x".utf8).write(to: file)

        let store = SortStore()
        store.foldersFirst = true
        store.field = .name
        store.order = .ascending

        let sorted = store.sort([file, folder]).map(\.lastPathComponent)
        XCTAssertEqual(sorted.first, "Zebra",
                       "Avec foldersFirst, le dossier doit passer avant le fichier malgré l'ordre alphabétique")
    }

    // MARK: - Color(hex:)

    func testColorHexParsing() throws {
        let ns = try XCTUnwrap(NSColor(Color(hex: "#3366CC")).usingColorSpace(.sRGB))
        XCTAssertEqual(ns.redComponent,   0.2, accuracy: 0.01)
        XCTAssertEqual(ns.greenComponent, 0.4, accuracy: 0.01)
        XCTAssertEqual(ns.blueComponent,  0.8, accuracy: 0.01)
    }

    func testColorHexWithoutHashPrefix() throws {
        let ns = try XCTUnwrap(NSColor(Color(hex: "FF8000")).usingColorSpace(.sRGB))
        XCTAssertEqual(ns.redComponent,   1.0,    accuracy: 0.01)
        XCTAssertEqual(ns.greenComponent, 0.5019, accuracy: 0.01)
        XCTAssertEqual(ns.blueComponent,  0.0,    accuracy: 0.01)
    }

    func testColorHexStringFormat() {
        let hex = Color(hex: "#D4954A").hexString
        XCTAssertEqual(hex.count, 7)
        XCTAssertTrue(hex.hasPrefix("#"))
    }

    func testColorHexRoundTrip() throws {
        for hex in ["#000000", "#FFFFFF", "#808080", "#D4954A", "#3366CC"] {
            let c = try XCTUnwrap(NSColor(Color(hex: hex)).usingColorSpace(.sRGB))
            let r = Int((c.redComponent   * 255).rounded())
            let g = Int((c.greenComponent * 255).rounded())
            let b = Int((c.blueComponent  * 255).rounded())
            XCTAssertEqual(String(format: "#%02X%02X%02X", r, g, b), hex.uppercased())
        }
    }

    // MARK: - ArchivePathSafety (anti Zip-Slip)

    func testArchivePathSafety() {
        XCTAssertFalse(ArchivePathSafety.isUnsafe("dossier/fichier.txt"))
        XCTAssertFalse(ArchivePathSafety.isUnsafe("a/b/c.png"))
        XCTAssertFalse(ArchivePathSafety.isUnsafe(""))
        XCTAssertFalse(ArchivePathSafety.isUnsafe("fichier..txt"))   // « .. » dans le nom, pas un composant
        XCTAssertTrue(ArchivePathSafety.isUnsafe("../evil.sh"))
        XCTAssertTrue(ArchivePathSafety.isUnsafe("a/../../etc/passwd"))
        XCTAssertTrue(ArchivePathSafety.isUnsafe("/etc/passwd"))
    }

    // MARK: - FileNaming

    func testFileNamingCandidate() {
        XCTAssertEqual(FileNaming.candidate(base: "photo", ext: "png", index: 0), "photo.png")
        XCTAssertEqual(FileNaming.candidate(base: "photo", ext: "png", index: 1), "photo copy.png")
        XCTAssertEqual(FileNaming.candidate(base: "photo", ext: "png", index: 2), "photo copy 2.png")
        XCTAssertEqual(FileNaming.candidate(base: "README", ext: "", index: 0), "README")
        XCTAssertEqual(FileNaming.candidate(base: "README", ext: "", index: 1), "README copy")
    }

    // MARK: - MediaRenamer

    func testMediaRenamerMovie() {
        XCTAssertEqual(MediaRenamer.proposedName(title: "Inception", year: "2010", episodeTag: nil), "Inception (2010)")
        XCTAssertEqual(MediaRenamer.proposedName(title: "Movie", year: nil, episodeTag: nil), "Movie")
        XCTAssertEqual(MediaRenamer.proposedName(title: "Spider-Man: No Way Home", year: "2021", episodeTag: nil), "Spider-Man No Way Home (2021)")
        XCTAssertEqual(MediaRenamer.proposedName(title: "A/B Test", year: nil, episodeTag: nil), "AB Test")
    }

    func testMediaRenamerSeriesKeepsEpisode() {
        XCTAssertEqual(MediaRenamer.proposedName(title: "Day One", year: "2026", episodeTag: "S01E01"), "Day One (2026) - S01E01")
        XCTAssertEqual(MediaRenamer.proposedName(title: "Show", year: nil, episodeTag: "S02E05"), "Show - S02E05")
    }

    func testMediaRenamerEpisodeTag() {
        XCTAssertEqual(MediaRenamer.episodeTag(fromFileName: "Day.One.2026.S01E01.1080p.mkv"), "S01E01")
        XCTAssertEqual(MediaRenamer.episodeTag(fromFileName: "Show.s1e9.mkv"), "S01E09")
        XCTAssertEqual(MediaRenamer.episodeTag(fromFileName: "Show.1x05.mkv"), "S01E05")
        XCTAssertNil(MediaRenamer.episodeTag(fromFileName: "Inception.2010.1080p.mkv"))
    }

    // MARK: - FolderComparator

    func testFolderComparator() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MiniFinderCmp-\(UUID().uuidString)")
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("X".utf8).write(to: a.appendingPathComponent("same.txt"))
        try Data("X".utf8).write(to: b.appendingPathComponent("same.txt"))
        try Data("only".utf8).write(to: a.appendingPathComponent("onlyA.txt"))
        try Data("only".utf8).write(to: b.appendingPathComponent("onlyB.txt"))
        try Data("aa".utf8).write(to: a.appendingPathComponent("diff.txt"))      // 2 octets
        try Data("bbb".utf8).write(to: b.appendingPathComponent("diff.txt"))     // 3 octets → différent

        let result = FolderComparator.compare(a, b)
        XCTAssertEqual(result.onlyA, ["onlyA.txt"])
        XCTAssertEqual(result.onlyB, ["onlyB.txt"])
        XCTAssertEqual(result.different, ["diff.txt"])
    }

    // MARK: - ArchiveNaming

    func testArchiveNamingSingleFile() {
        let url = URL(fileURLWithPath: "/tmp/Photo.jpg")
        XCTAssertEqual(ArchiveNaming.outputName(for: [url], existingNames: []), "Photo.zip")
    }

    func testArchiveNamingSingleDirectory() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("MiniFinderArchiveTest-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        XCTAssertEqual(ArchiveNaming.outputName(for: [dir], existingNames: []), "\(dir.lastPathComponent).zip")
    }

    func testArchiveNamingMultipleItems() {
        let urls = ["/tmp/a.txt", "/tmp/b.txt"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(ArchiveNaming.outputName(for: urls, existingNames: []), "Archive.zip")
    }

    func testArchiveNamingCollision() {
        let urls = ["/tmp/a.txt", "/tmp/b.txt"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(ArchiveNaming.outputName(for: urls, existingNames: ["Archive.zip"]), "Archive (2).zip")
        XCTAssertEqual(
            ArchiveNaming.outputName(for: urls, existingNames: ["Archive.zip", "Archive (2).zip"]),
            "Archive (3).zip"
        )
    }

    // MARK: - Attributs étendus

    private func setExtendedAttribute(_ data: Data, named name: String, on url: URL) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            let result = setxattr(url.path, name, baseAddress, data.count, 0, 0)
            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    private func extendedAttribute(named name: String, on url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        if size < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        var data = Data(count: size)
        try data.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            let result = getxattr(url.path, name, baseAddress, size, 0, 0)
            if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return data
    }
}

// MARK: - Résolution des MKV

/// Lecture de la résolution dans l'en-tête d'un MKV (AVFoundation ne lit pas ce format).
final class MatroskaInfoTests: XCTestCase {
    private func element(_ id: [UInt8], _ payload: [UInt8]) -> [UInt8] {
        let size: [UInt8] = payload.count < 0x7F
            ? [0x80 | UInt8(payload.count)]
            : [0x40 | UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        return id + size + payload
    }

    private var ebmlHeader: [UInt8] { element([0x1A, 0x45, 0xDF, 0xA3], element([0x42, 0x82], Array("matroska".utf8))) }

    private var videoTracks: [UInt8] {
        let video = element([0xE0], element([0xB0], [0x0F, 0x00]) + element([0xBA], [0x08, 0x70]))
        let entry = element([0xAE], element([0xD7], [0x01]) + element([0x83], [0x01]) + video)
        return element([0x16, 0x54, 0xAE, 0x6B], entry)
    }

    func testReadsPixelSizeAfterSeekHeadInUnknownSizeSegment() {
        // SeekHead qui cite l'identifiant de Tracks : ne doit pas tromper le parcours.
        let seekHead = element([0x11, 0x4D, 0x9B, 0x74],
                               element([0x4D, 0xBB], element([0x53, 0xAB], [0x16, 0x54, 0xAE, 0x6B])))
        let audio = element([0x16, 0x54, 0xAE, 0x6B], element([0xAE], element([0x83], [0x02])))
        // Segment de taille inconnue (flux), comme l'écrivent certains enregistreurs.
        let bytes = ebmlHeader + [0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
            + seekHead + audio + videoTracks
        let size = MatroskaInfo.pixelSize(in: bytes)
        XCTAssertEqual(size?.width, 3840)
        XCTAssertEqual(size?.height, 2160)
    }

    func testStopsAtFirstClusterAndRejectsGarbage() {
        let cluster = element([0x1F, 0x43, 0xB6, 0x75], [0x00, 0x01])
        let bytes = ebmlHeader + element([0x18, 0x53, 0x80, 0x67], cluster + videoTracks)
        XCTAssertNil(MatroskaInfo.pixelSize(in: bytes), "Pistes après les données vidéo : on renonce")
        XCTAssertNil(MatroskaInfo.pixelSize(in: [0x00, 0x01, 0x02]))
        XCTAssertNil(MatroskaInfo.pixelSize(in: []))
    }
}
