import XCTest
import Foundation
@testable import MiniFinder

/// Rangement par saison : plan calculé sur un dossier temporaire (aucun NAS touché).
final class SeasonFoldersTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeasonFoldersTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Dossier temporaire créé par le test lui-même.
        try? FileManager.default.removeItem(at: root)
    }

    private func touch(_ names: [String]) {
        for name in names {
            FileManager.default.createFile(atPath: root.appendingPathComponent(name).path, contents: Data())
        }
    }

    func testFolderNames() {
        XCTAssertEqual(SeasonFolders.seasonNumber(folderName: "Saison 01"), 1)
        XCTAssertEqual(SeasonFolders.seasonNumber(folderName: "Season 2"), 2)
        XCTAssertEqual(SeasonFolders.seasonNumber(folderName: "S03"), 3)
        XCTAssertNil(SeasonFolders.seasonNumber(folderName: "Sandokan"))
        XCTAssertEqual(SeasonFolders.folderName(season: 4), "Saison 04")
    }

    func testSingleSeasonIsLeftAlone() {
        touch(["Show.S01E01.mkv", "Show.S01E02.mkv"])
        XCTAssertNil(SeasonFolders.plan(for: root))
    }

    func testTwoSeasonsMoveVideosAndSubtitles() throws {
        touch(["Show.S01E01.mkv", "Show.S01E02.srt", "Show.S01E02.mkv", "Show.2x01.mkv", "poster.jpg"])
        let plan = try XCTUnwrap(SeasonFolders.plan(for: root))
        XCTAssertEqual(plan.seasons, [1, 2])
        XCTAssertEqual(Set(plan.newFolders.map(\.lastPathComponent)), ["Saison 01", "Saison 02"])
        let moves = Dictionary(uniqueKeysWithValues: plan.moves.map {
            ($0.source.lastPathComponent, $0.destination.deletingLastPathComponent().lastPathComponent)
        })
        XCTAssertEqual(moves, ["Show.S01E01.mkv": "Saison 01", "Show.S01E02.srt": "Saison 01",
                               "Show.S01E02.mkv": "Saison 01", "Show.2x01.mkv": "Saison 02"])
    }

    func testExistingSeasonFolderCountsAndIsReused() throws {
        let existing = root.appendingPathComponent("Season 1", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        touch(["Show.S02E01.mkv"])
        let plan = try XCTUnwrap(SeasonFolders.plan(for: root))
        XCTAssertEqual(plan.seasons, [1, 2])
        XCTAssertEqual(plan.newFolders.map(\.lastPathComponent), ["Saison 02"])
    }

    func testAlreadySortedSeriesHasNoPlan() throws {
        for name in ["Saison 01", "Saison 02"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        XCTAssertNil(SeasonFolders.plan(for: root))
    }
}
