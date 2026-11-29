import XCTest
import AppKit
@testable import MiniFinder

/// Tous les fichiers sont temporaires ; les délais SMB sont simulés.
final class NASPreviewPerformanceTests: XCTestCase {
    @MainActor
    func testSlowLocalPreviewReadRunsOutsideTheInterfaceThread() async {
        let loader = FilePreviewLocalLoader { url in
            XCTAssertFalse(Thread.isMainThread, "Lecture de l’affiche et des métadonnées hors interface")
            Thread.sleep(forTimeInterval: 0.15)
            return FilePreviewLocalData(url: url)
        }
        let url = URL(fileURLWithPath: "/preview-test/Film.mkv")

        let request = await loader.load(url)

        XCTAssertNotNil(request)
        XCTAssertEqual(loader.data?.url, url)
    }

    @MainActor
    func testSlowPreviousFileCannotReplaceTheCurrentPreview() async throws {
        let started = expectation(description: "Première lecture commencée")
        let oldURL = URL(fileURLWithPath: "/preview-test/Ancien.mkv")
        let currentURL = URL(fileURLWithPath: "/preview-test/Courant.mkv")
        let loader = FilePreviewLocalLoader { url in
            if url == oldURL {
                started.fulfill()
                Thread.sleep(forTimeInterval: 0.2)
            }
            return FilePreviewLocalData(url: url)
        }
        let previous = Task { await loader.load(oldURL) }
        await fulfillment(of: [started], timeout: 2)
        let current = await loader.load(currentURL)

        let previousRequest = await previous.value
        XCTAssertNil(previousRequest)
        XCTAssertEqual(loader.data?.url, currentURL)
        XCTAssertTrue(current.map(loader.isCurrent) ?? false)
    }

    @MainActor
    func testClosingPreviewDiscardsTheLateReadAndItsCallbackToken() async {
        let started = expectation(description: "Lecture en cours lors de la fermeture")
        let loader = FilePreviewLocalLoader { url in
            started.fulfill()
            Thread.sleep(forTimeInterval: 0.2)
            return FilePreviewLocalData(url: url)
        }
        let task = Task { await loader.load(URL(fileURLWithPath: "/preview-test/Film.mkv")) }
        await fulfillment(of: [started], timeout: 2)
        loader.invalidate()

        let request = await task.value
        XCTAssertNil(request)
        XCTAssertNil(loader.data)
    }

    @MainActor
    func testCancelledViewTaskDiscardsItsLocalPreviewResult() async {
        let started = expectation(description: "Lecture avant annulation de la vue")
        let loader = FilePreviewLocalLoader { url in
            started.fulfill()
            Thread.sleep(forTimeInterval: 0.15)
            return FilePreviewLocalData(url: url)
        }
        let task = Task { await loader.load(URL(fileURLWithPath: "/preview-test/Film.mkv")) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()

        let request = await task.value
        XCTAssertNil(request)
        XCTAssertNil(loader.data)
    }

    @MainActor
    func testTaskCancelledBeforeStartingCannotInvalidateTheCurrentPreview() async throws {
        let loader = FilePreviewLocalLoader { FilePreviewLocalData(url: $0) }
        let currentURL = URL(fileURLWithPath: "/preview-test/Courant.mkv")
        let currentResult = await loader.load(currentURL)
        let currentRequest = try XCTUnwrap(currentResult)
        let obsolete = Task { await loader.load(URL(fileURLWithPath: "/preview-test/Ancien.mkv")) }
        obsolete.cancel()

        let obsoleteResult = await obsolete.value

        XCTAssertNil(obsoleteResult)
        XCTAssertEqual(loader.data?.url, currentURL)
        XCTAssertTrue(loader.isCurrent(currentRequest), "Une tâche déjà annulée ne doit pas remplacer le jeton de l’aperçu actuel")
    }

    @MainActor
    func testOldThumbnailTokenIsRejectedAfterFileChangeAndClosing() async throws {
        let loader = FilePreviewLocalLoader { FilePreviewLocalData(url: $0) }
        let firstResult = await loader.load(URL(fileURLWithPath: "/preview-test/Ancien.mkv"))
        let secondResult = await loader.load(URL(fileURLWithPath: "/preview-test/Courant.mkv"))
        let first = try XCTUnwrap(firstResult)
        let second = try XCTUnwrap(secondResult)

        XCTAssertFalse(loader.isCurrent(first))
        XCTAssertTrue(loader.isCurrent(second))
        loader.invalidate()
        XCTAssertFalse(loader.isCurrent(second), "Les callbacks miniatures/TMDB ne doivent plus pouvoir modifier une vue fermée")
    }

    @MainActor
    func testLocalReadProvidesDecodedPosterAndMetadataForTheDisplayedFile() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("Film.mkv")
        try Data("video fixture".utf8).write(to: video)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<2 { for y in 0..<2 { bitmap.setColor(.red, atX: x, y: y) } }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("Film.png"))
        let loader = FilePreviewLocalLoader()

        _ = await loader.load(video)
        let local = try XCTUnwrap(loader.data)
        XCTAssertEqual(local.url, video)
        XCTAssertFalse(local.isDirectory)
        XCTAssertFalse(local.fileSize.isEmpty)
        XCTAssertNotEqual(local.dateModified, "—")
        XCTAssertNotNil(local.icon)
        let poster = try XCTUnwrap(local.poster)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Film.png"))
        XCTAssertEqual(poster.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width, 2,
                       "L’affiche doit être lisible en mémoire sans retourner au fichier NAS")
    }

    func testMissingPosterUsesOneDirectoryReadWithoutProbingEachCandidate() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = PosterFileManagerSpy()

        XCTAssertNil(MediaPosterFinder.posterURL(for: folder.appendingPathComponent("Film.mkv"), fileManager: manager))

        XCTAssertEqual(manager.directoryReads, 1)
        XCTAssertEqual(manager.candidateProbes, 0, "Un dossier sans affiche ne doit pas provoquer 105 allers-retours SMB")
    }

    func testPosterRetainsSpecificNameAndExtensionPriority() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try touch(["Film.png", "Film-poster.jpg", "poster.jpg", "Film.jpg"], in: folder)
        let video = folder.appendingPathComponent("Film.mkv")

        XCTAssertEqual(MediaPosterFinder.posterURL(for: video)?.lastPathComponent, "Film.jpg")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Film.jpg"))
        XCTAssertEqual(MediaPosterFinder.posterURL(for: video)?.lastPathComponent, "Film.png")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Film.png"))
        XCTAssertEqual(MediaPosterFinder.posterURL(for: video)?.lastPathComponent, "Film-poster.jpg")
    }

    func testFolderAndNormalizedFallbackPostersRemainSupported() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mediaFolder = folder.appendingPathComponent("Un film", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaFolder, withIntermediateDirectories: true)
        try touch(["Un.Film.HEIC", "notes.txt"], in: mediaFolder)

        XCTAssertEqual(MediaPosterFinder.posterURL(for: mediaFolder)?.lastPathComponent, "Un.Film.HEIC")
        try touch(["cover.webp", "poster.tiff"], in: mediaFolder)
        XCTAssertEqual(MediaPosterFinder.posterURL(for: mediaFolder)?.lastPathComponent, "poster.tiff")
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NASPreviewPerformanceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func touch(_ names: [String], in folder: URL) throws {
        for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
    }
}

private final class PosterFileManagerSpy: FileManager, @unchecked Sendable {
    var directoryReads = 0
    var candidateProbes = 0

    override func fileExists(atPath path: String) -> Bool {
        candidateProbes += 1
        return super.fileExists(atPath: path)
    }

    override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        directoryReads += 1
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
