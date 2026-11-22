import XCTest
import CryptoKit
@testable import MiniFinder

final class NASPasswordTests: XCTestCase {
    @MainActor
    func testTMDBMigrationFailureKeepsLegacyTokenAvailableAndUnchanged() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let unreadable = Data("fixture illisible".utf8)
        try unreadable.write(to: fixture.fileURL)
        fixture.defaults.set("fixture-tmdb-legacy", forKey: "tmdb.credential")
        let settings = TMDBSettings(database: fixture.database(), defaults: fixture.defaults)

        XCTAssertEqual(settings.credential, "fixture-tmdb-legacy")
        XCTAssertEqual(fixture.defaults.string(forKey: "tmdb.credential"), "fixture-tmdb-legacy")
        XCTAssertEqual(settings.credential, "fixture-tmdb-legacy")
        settings.credential = "nouvelle-fixture-tmdb"
        XCTAssertEqual(fixture.defaults.string(forKey: "tmdb.credential"), "fixture-tmdb-legacy")
        settings.credential = ""
        XCTAssertEqual(fixture.defaults.string(forKey: "tmdb.credential"), "fixture-tmdb-legacy")
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), unreadable)
    }

    @MainActor
    func testTMDBLegacyTokenIsRemovedOnlyAfterEncryptedPersistenceSucceeds() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        fixture.defaults.set("fixture-tmdb-legacy", forKey: "tmdb.credential")
        let settings = TMDBSettings(database: fixture.database(), defaults: fixture.defaults)
        XCTAssertEqual(settings.credential, "fixture-tmdb-legacy")
        XCTAssertNil(fixture.defaults.string(forKey: "tmdb.credential"))
        settings.credential = "  nouvelle-fixture-tmdb  "
        XCTAssertEqual(fixture.database().load(key: "tmdb.credential")?.secret, "nouvelle-fixture-tmdb")
        XCTAssertNil(fixture.defaults.string(forKey: "tmdb.credential"))
        settings.credential = ""
        XCTAssertNil(fixture.database().load(key: "tmdb.credential"))
    }

    func testLegacyDatabaseWithoutMachineUUIDStaysReadableWithoutCreatingBackups() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let legacy = try fixture.writeLegacyDatabase()
        let database = EncryptedCredentialStore(fileURL: fixture.fileURL,
            context: .init(hostName: "Mac de test", userID: "fixture-user", bundleIdentifier: "tt.MiniFinder", machineIdentifier: nil))
        for _ in 0..<3 {
            XCTAssertEqual(database.load(key: "nas.syno-bureau-37")?.secret, "fixture-37")
        }
        XCTAssertFalse(database.save(key: "nas.autre", account: "autre", secret: "autre-fixture"))
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), legacy)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), ["credentials.dat"])
    }

    func testRememberedAccountsSurviveDiskReopenAndBonjourAliases() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let initial = fixture.credentials()
        initial.save(nasName: "Syno-Bureau-28.local.", host: "192.0.2.28", user: "alice", password: "fixture-28")
        initial.save(nasName: "Syno-Bureau-37", host: "192.0.2.37", user: "bob", password: "fixture-37")
        fixture.database().save(key: "tmdb.credential", account: nil, secret: "fixture-tmdb")

        let reopened = fixture.credentials()
        XCTAssertEqual(reopened.findByHost("192.0.2.28", expectedNASName: "SYNO-BUREAU-28")?.password, "fixture-28")
        XCTAssertEqual(reopened.findByHost("Syno-Bureau-37._smb._tcp.local.")?.user, "bob")
        XCTAssertNil(reopened.findByHost("192.0.2.37", expectedNASName: "Autre-NAS"))
        XCTAssertEqual(fixture.database().load(key: "tmdb.credential")?.secret, "fixture-tmdb")
        let bytes = try Data(contentsOf: fixture.fileURL)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("fixture-28"))
    }

    func testMacOrBundleRenameDoesNotForgetRememberedCredentials() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        fixture.database().save(key: "nas.syno-bureau-37", account: "bob", secret: "fixture-37")
        let renamed = fixture.database(host: "Nouveau nom du Mac", bundle: "tt.MiniFinderTests")
        XCTAssertEqual(renamed.load(key: "nas.syno-bureau-37")?.secret, "fixture-37")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.fileURL.path))
    }

    func testUnreadableDatabaseIsNeverArchivedOverwrittenOrPruned() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let unreadable = Data("fixture illisible".utf8)
        try unreadable.write(to: fixture.fileURL)
        for index in 0..<5 {
            try Data([UInt8(index)]).write(to: fixture.directory.appendingPathComponent("credentials.dat.corrupt-\(index)"))
        }
        XCTAssertNil(fixture.database().load(key: "nas.syno-bureau-37"))
        fixture.credentials().save(nasName: "Syno-Bureau-37", host: "192.0.2.37", user: "bob", password: "fixture-37")
        fixture.database().delete(key: "tmdb.credential")
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), unreadable)
        XCTAssertNil(fixture.defaults.dictionary(forKey: "minifinder.nas.hostIndex"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).count, 6)
    }

    func testLegacyDatabaseKeepsEncryptedBackupAndAllSecretsAfterMigration() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let legacy = try fixture.writeLegacyDatabase()

        XCTAssertEqual(fixture.credentials().load(nasName: "Syno-Bureau-28.local.")?.password, "fixture-28")
        let migrated = fixture.database(host: "Mac renommé", bundle: "autre.bundle")
        XCTAssertEqual(migrated.load(key: "nas.syno-bureau-37")?.secret, "fixture-37")
        XCTAssertEqual(migrated.load(key: "tmdb.credential")?.secret, "fixture-tmdb")
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("v1-backup-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), legacy)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fixture.fileURL.path)[.posixPermissions] as? Int, 0o600)
    }

    func testDifferentMachineOrUserCannotReadOrOverwriteDatabase() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        fixture.database().save(key: "nas.syno-bureau-37", account: "bob", secret: "fixture-37")
        let before = try Data(contentsOf: fixture.fileURL)
        for context in [
            EncryptedCredentialStore.KeyContext(hostName: "Mac de test", userID: "autre-user", bundleIdentifier: "tt.MiniFinder"),
            EncryptedCredentialStore.KeyContext(hostName: "Mac de test", userID: "fixture-user", bundleIdentifier: "tt.MiniFinder", machineIdentifier: "autre-machine")
        ] {
            let other = EncryptedCredentialStore(fileURL: fixture.fileURL, context: context)
            XCTAssertNil(other.load(key: "nas.syno-bureau-37"))
            XCTAssertFalse(other.save(key: "nas.autre", account: "autre", secret: "autre-fixture"))
            XCTAssertEqual(try Data(contentsOf: fixture.fileURL), before)
        }
        XCTAssertEqual(fixture.database().load(key: "nas.syno-bureau-37")?.secret, "fixture-37")
    }

    @MainActor
    func testOneLoginIsReusedAfterClosingViewAndRecreatingSession() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        func operations(_ store: NASCredentialStore) -> NASSession.Operations {
            var operations = NASSession.Operations(
                loadCredentials: { host, name in
                    guard let saved = store.findByHost(host, expectedNASName: name) ?? store.load(nasName: name) else { return nil }
                    return .init(user: saved.user, password: saved.password)
                },
                saveCredentials: { name, host, credentials in
                    store.save(nasName: name, host: host, user: credentials.user, password: credentials.password)
                },
                deleteCredentials: { store.delete(nasName: $0) },
                listShares: { _, credentials in credentials == .init(user: "bob", password: "fixture-37") ? ["Films"] : [] },
                mountedURL: { _, _, _ in nil },
                mount: { _, _, _ in URL(fileURLWithPath: "/Volumes/Films-37") }
            )
            operations.alreadyMountedShares = { _ in [] }
            return operations
        }
        let initial = NASSession(nasName: "Syno-Bureau-37.local.", host: "192.0.2.37", operations: operations(fixture.credentials()))
        initial.loginAndLoad(user: "bob", password: "fixture-37", save: true)
        _ = try await readyShares(initial)
        initial.invalidate()
        let reopenedStore = NASCredentialStore(database: fixture.database(host: "Mac renommé", bundle: "autre.bundle"), defaults: fixture.defaults)
        let reopened = NASSession(nasName: "SYNO-BUREAU-37", host: "192.0.2.37", operations: operations(reopenedStore))
        reopened.load()
        let shares = try await readyShares(reopened)
        let completed = expectation(description: "Montage après réouverture")
        reopened.mountShare(try XCTUnwrap(shares.first)) { url in
            XCTAssertEqual(url?.path, "/Volumes/Films-37")
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 2)
        reopened.invalidate()
    }

    @MainActor
    func testFailedNewAccountIsNotReplacedByOldRememberedAccountOnRetry() async throws {
        var operations = NASSession.Operations(
            loadCredentials: { _, _ in .init(user: "ancien", password: "fixture-ancien") },
            saveCredentials: { _, _, _ in true }, deleteCredentials: { _ in },
            listShares: { _, credentials in
                guard credentials.user == "ancien" else { throw NASSession.ShareListError.authentication }
                return ["Films ancien compte"]
            },
            mountedURL: { _, _, _ in nil }, mount: { _, _, _ in nil }
        )
        operations.alreadyMountedShares = { _ in
            [NASSession.MountedShare(name: "Films ancien compte", mountURL: URL(fileURLWithPath: "/Volumes/Films-ancien"))]
        }
        let session = NASSession(nasName: "NAS", host: "192.0.2.37", operations: operations)
        session.loginAndLoad(user: "nouveau", password: "fixture-refusée", save: false)
        for _ in 0..<100 {
            if case .needsLogin = session.state { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<2 {
            session.retry()
            for _ in 0..<100 {
                if case .loading = session.state { try await Task.sleep(for: .milliseconds(10)); continue }
                break
            }
            if case .needsLogin = session.state {} else { XCTFail("L’ancien compte ne doit pas remplacer la connexion refusée") }
        }
        session.invalidate()
    }

    @MainActor
    func testFailedPersistenceIsVisibleButCurrentConnectionRemainsUsable() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.fileURL, withIntermediateDirectories: true)
        let store = fixture.credentials()
        var operations = NASSession.Operations(
            loadCredentials: { _, _ in nil },
            saveCredentials: { name, host, credentials in
                store.save(nasName: name, host: host, user: credentials.user, password: credentials.password)
            },
            deleteCredentials: { _ in }, listShares: { _, _ in ["Films"] },
            mountedURL: { _, _, _ in nil },
            mount: { _, _, credentials in
                credentials == .init(user: "nouveau", password: "fixture-37") ? URL(fileURLWithPath: "/Volumes/Films-37") : nil
            }
        )
        operations.alreadyMountedShares = { _ in [] }
        let session = NASSession(nasName: "Syno-Bureau-37", host: "192.0.2.37", operations: operations)
        session.loginAndLoad(user: "nouveau", password: "fixture-37", save: true)
        let shares = try await readyShares(session)
        XCTAssertNotNil(session.credentialSaveError)
        XCTAssertNil(store.findByHost("192.0.2.37"))
        let completed = expectation(description: "Compte actif disponible malgré l’échec disque")
        session.mountShare(try XCTUnwrap(shares.first)) { url in
            XCTAssertEqual(url?.path, "/Volumes/Films-37")
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 2)
        session.invalidate()
    }

    func testConcurrentNASAndTMDBWritesKeepEverySecretAndHostMapping() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        DispatchQueue.concurrentPerform(iterations: 30) { index in
            switch index % 3 {
            case 0: fixture.credentials().save(nasName: "Syno-Bureau-28", host: "192.0.2.28", user: "alice", password: "fixture-28")
            case 1: fixture.credentials().save(nasName: "Syno-Bureau-37", host: "192.0.2.37", user: "bob", password: "fixture-37")
            default: fixture.database().save(key: "tmdb.credential", account: nil, secret: "fixture-tmdb")
            }
        }
        XCTAssertEqual(fixture.credentials().findByHost("192.0.2.28")?.password, "fixture-28")
        XCTAssertEqual(fixture.credentials().findByHost("192.0.2.37")?.password, "fixture-37")
        XCTAssertEqual(fixture.database().load(key: "tmdb.credential")?.secret, "fixture-tmdb")
    }

    @MainActor
    func testAlreadyMountedShareOpensWithoutAskingForPassword() async throws {
        var operations = NASSession.Operations(
            loadCredentials: { _, _ in nil }, saveCredentials: { _, _, _ in true }, deleteCredentials: { _ in },
            listShares: { _, _ in XCTFail("Aucun appel SMB nécessaire"); return [] },
            mountedURL: { _, _, _ in URL(fileURLWithPath: "/Volumes/Films-37") },
            mount: { _, _, _ in XCTFail("Aucun nouveau montage nécessaire"); return nil }
        )
        operations.alreadyMountedShares = { _ in [NASSession.MountedShare(name: "Films", mountURL: URL(fileURLWithPath: "/Volumes/Films-37"))] }
        let session = NASSession(nasName: "Syno-Bureau-37", host: "192.0.2.37", operations: operations)
        session.load()
        let shares = try await readyShares(session)
        let completed = expectation(description: "Ouverture sans reconnexion")
        session.mountShare(try XCTUnwrap(shares.first)) { url in
            XCTAssertEqual(url?.path, "/Volumes/Films-37")
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 2)
        if case .ready = session.state {} else { XCTFail("Aucune demande de connexion attendue") }
        session.invalidate()
    }

    @MainActor
    private func readyShares(_ session: NASSession) async throws -> [NASSession.MountedShare] {
        for _ in 0..<100 {
            if case .ready(let shares) = session.state { return shares }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("La session doit être prête sans nouvelle saisie")
        throw NSError(domain: "NASPasswordTests", code: 1)
    }
}

private struct StoreFixture {
    let directory: URL
    let fileURL: URL
    let defaults: UserDefaults
    private let domain: String

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MiniFinderNASPassword-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("credentials.dat")
        domain = "MiniFinderNASPassword.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
    }

    func database(host: String = "Mac de test", bundle: String = "tt.MiniFinder") -> EncryptedCredentialStore {
        EncryptedCredentialStore(fileURL: fileURL, context: .init(hostName: host, userID: "fixture-user", bundleIdentifier: bundle, machineIdentifier: "fixture-machine"))
    }

    func credentials() -> NASCredentialStore { NASCredentialStore(database: database(), defaults: defaults) }

    func writeLegacyDatabase() throws -> Data {
        let salt = "minifinder.v1.encrypted-store.salt"
        let material = Data("Mac de test|fixture-user|tt.MiniFinder|\(salt)".utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                                       salt: Data(salt.utf8), info: Data("MiniFinder-CredentialKey-v1".utf8), outputByteCount: 32)
        let plaintext = Data(#"{"nas.syno-bureau-28.local":{"account":"alice","secret":"fixture-28"},"nas.syno-bureau-37":{"account":"bob","secret":"fixture-37"},"tmdb.credential":{"secret":"fixture-tmdb"}}"#.utf8)
        let legacy = try XCTUnwrap(AES.GCM.seal(plaintext, using: key).combined)
        try legacy.write(to: fileURL)
        return legacy
    }

    func remove() {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: directory)
    }
}
