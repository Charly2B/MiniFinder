import XCTest
import Combine
@testable import MiniFinder

final class NASConnectionTests: XCTestCase {
    func testMountLookupRequiresServerShareAndAccountAndFindsSuffixedMount() throws {
        let mounts = try [
            ("//alice@192.0.2.28/Films%20en%20cours", "/Volumes/Films en cours"),
            ("//bob@192.0.2.37/Films%20en%20cours", "/Volumes/Films en cours-1"),
            ("//alice@192.0.2.37/Films%20en%20cours", "/Volumes/Films en cours-2")
        ].map { try XCTUnwrap(SMBMountInventory.Entry(source: $0.0, mountPath: $0.1, fileSystem: "smbfs")) }
        let found = SMBMountInventory.volumeURL(host: "192.0.2.37", share: "Films en cours", user: "alice", entries: mounts, resolve: { _ in [] })
        XCTAssertEqual(found?.path, "/Volumes/Films en cours-2")
        XCTAssertNil(SMBMountInventory.volumeURL(host: "192.0.2.48", share: "Films en cours", user: "alice", entries: mounts, resolve: { _ in [] }))
        XCTAssertNil(SMBMountInventory.volumeURL(host: "192.0.2.37", share: "Films", user: "alice", entries: mounts, resolve: { _ in [] }))
    }

    func testMountLookupMatchesBonjourAliasesByAddressIntersection() throws {
        let mount = try XCTUnwrap(SMBMountInventory.Entry(source: "//alice@nas.local./S%C3%A9ries", mountPath: "/Volumes/Séries-1", fileSystem: "smbfs"))
        let found = SMBMountInventory.volumeURL(host: "192.0.2.37", share: "Se\u{301}ries", user: "alice", entries: [mount]) { host in
            host == "nas.local" ? ["192.0.2.37", "2001:db8::37"] : ["192.0.2.37"]
        }
        XCTAssertEqual(found?.lastPathComponent, "Séries-1")
    }

    func testMountInventoryRejectsLocalFoldersAndSubdirectoryMounts() {
        XCTAssertNil(SMBMountInventory.Entry(source: "/dev/disk1s1", mountPath: "/Volumes/Films", fileSystem: "apfs"))
        XCTAssertNil(SMBMountInventory.Entry(source: "//alice@nas.local/Films/Sous-dossier", mountPath: "/Volumes/Films", fileSystem: "smbfs"))
        XCTAssertNil(SMBMountInventory.volumeURL(host: "nas.local", share: "Films", user: "alice", entries: [], resolve: { _ in [] }))
    }

    func testShareDoesNotTreatAnExistingDirectoryAsMountedNAS() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MiniFinderFalseMount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertFalse(NASSession.MountedShare(name: directory.lastPathComponent, mountURL: directory).isMounted)
    }

    func testMountLookupDecodesAccountAndKeepsDistinctUnicodeShareNames() throws {
        let entry = try XCTUnwrap(SMBMountInventory.Entry(source: "//alice%40example.test@nas.local/S%C3%A9ries%20en%20cours", mountPath: "/Volumes/Séries en cours-1", fileSystem: "smbfs"))
        XCTAssertEqual(SMBMountInventory.volumeURL(host: "NAS.LOCAL.", share: "Séries en cours", user: "alice@example.test", entries: [entry], resolve: { _ in [] })?.path, "/Volumes/Séries en cours-1")
        XCTAssertNil(SMBMountInventory.volumeURL(host: "nas.local", share: "Series en cours", user: "alice@example.test", entries: [entry], resolve: { _ in [] }))
        XCTAssertNil(SMBMountInventory.volumeURL(host: "nas.local", share: "Séries en cours", user: "alice", entries: [entry], resolve: { _ in [] }))
    }

    func testMountURLPreservesUnicodeSpacesAndIPv6Authority() throws {
        let url = try XCTUnwrap(NASSession.shareURL(host: "[2001:db8::37]", share: "Séries en cours"))
        XCTAssertEqual(url.absoluteString, "smb://[2001:db8::37]/S%C3%A9ries%20en%20cours")
        XCTAssertNil(url.user)
        XCTAssertNil(url.password)
        XCTAssertNil(NASSession.shareURL(host: "nas.local", share: "Films/Sous-dossier"))
        XCTAssertEqual(NASSession.shareURL(host: "fe80::1%en0", share: "Films")?.absoluteString,
                       "smb://[fe80::1%25en0]/Films")
    }

    func testSMBUtilArgumentsEncodeIPv6ZoneAndUseFreshSession() {
        XCTAssertEqual(NASSession.smbutilArguments(host: "[fe80::1%en0]", user: "alice", password: "fixture"),
                       ["view", "-f", "-N", "//alice:fixture@[fe80::1%25en0]"])
        XCTAssertEqual(NASSession.smbutilArguments(host: "2001:db8::37", user: "alice", password: "fixture")?.last,
                       "//alice:fixture@[2001:db8::37]")
        XCTAssertEqual(NASSession.smbutilArguments(host: "nas.local", user: "alice@example.test", password: "p@ss:word")?.last,
                       "//alice%40example.test:p%40ss:word@nas.local")
    }

    func testMountLookupWithoutAccountRejectsAmbiguousSessions() throws {
        let alice = try XCTUnwrap(SMBMountInventory.Entry(source: "//alice@nas.local/Films", mountPath: "/Volumes/Films", fileSystem: "smbfs"))
        let bob = try XCTUnwrap(SMBMountInventory.Entry(source: "//bob@nas.local/Films", mountPath: "/Volumes/Films-1", fileSystem: "smbfs"))
        XCTAssertNil(SMBMountInventory.volumeURL(host: "nas.local", share: "Films", user: nil, entries: [alice, bob], resolve: { _ in [] }))
        XCTAssertEqual(SMBMountInventory.volumeURL(host: "nas.local", share: "Films", user: nil, entries: [alice], resolve: { _ in [] })?.path, "/Volumes/Films")
    }

    func testDroppedShareReusesFinderMountWithoutSavedCredentials() {
        let stub = NASOperationsStub()
        stub.lookupHandler = { host, share, user in
            host == "nas.local" && share == "Films" && user == "alice" ? URL(fileURLWithPath: "/Volumes/Films-1") : nil
        }
        let found = NASSession.droppedShareURL(host: "nas.local", share: "Films", requestedUser: "alice", credentials: nil, operations: stub.operations)
        XCTAssertEqual(found?.path, "/Volumes/Films-1")
        XCTAssertEqual(stub.mountedCredentials, [])
    }

    func testDroppedShareNeverMountsUsingAnotherSavedAccount() {
        let stub = NASOperationsStub()
        let saved = NASSession.Credentials(user: "ancien", password: "fixture")
        XCTAssertNil(NASSession.droppedShareURL(host: "nas.local", share: "Films", requestedUser: "nouveau", credentials: saved, operations: stub.operations))
        XCTAssertNil(NASSession.droppedShareURL(host: "nas.local", share: "Films", requestedUser: nil, credentials: nil, operations: stub.operations))
        XCTAssertEqual(stub.mountedCredentials, [])
    }

    func testDroppedShareUsesSavedAccountWhenURLHasNoAccount() {
        let stub = NASOperationsStub()
        let saved = NASSession.Credentials(user: "courant", password: "fixture")
        var lookedUpUser: String?
        stub.lookupHandler = { _, _, user in lookedUpUser = user; return nil }
        let found = NASSession.droppedShareURL(host: "nas.local", share: "Films", requestedUser: nil, credentials: saved, operations: stub.operations)
        XCTAssertEqual(found?.path, "/Volumes/Films en cours-1")
        XCTAssertEqual(lookedUpUser, "courant")
        XCTAssertEqual(stub.mountedCredentials.map(\.user), ["courant"])
    }

    @MainActor
    func testSessionUsesUnrememberedCredentialsForMountAndRetry() async throws {
        let stub = NASOperationsStub()
        let session = NASSession(nasName: "NAS", host: "nas.local", operations: stub.operations)
        session.loginAndLoad(user: "nouveau", password: "temporaire", save: false)
        let share = try await readyShares(session).first.unwrap()
        let mounted = expectation(description: "Montage avec le compte courant")
        session.mountShare(share) { url in
            XCTAssertEqual(url?.path, "/Volumes/Films en cours-1")
            mounted.fulfill()
        }
        await fulfillment(of: [mounted], timeout: 2)
        XCTAssertEqual(stub.mountedCredentials.map(\.user), ["nouveau"])
        session.retry()
        _ = try await readyShares(session)
        XCTAssertEqual(stub.listedCredentials.map(\.user), ["nouveau", "nouveau"])
        XCTAssertEqual(stub.savedCredentials, [])
        session.invalidate()
    }

    @MainActor
    func testLogoutRejectsDelayedLoginWithoutSavingOrRevivingSession() async {
        let stub = NASOperationsStub()
        let started = expectation(description: "Connexion démarrée")
        let release = DispatchSemaphore(value: 0)
        stub.listHandler = { _ in started.fulfill(); release.wait(); return ["Films en cours"] }
        let session = NASSession(nasName: "NAS", host: "nas.local", operations: stub.operations)
        let revived = expectation(description: "Ancienne connexion ignorée")
        revived.isInverted = true
        let observer = session.$state.sink { if case .ready = $0 { revived.fulfill() } }
        session.loginAndLoad(user: "ancien", password: "test", save: true)
        await fulfillment(of: [started], timeout: 2)
        session.logout()
        release.signal()
        await fulfillment(of: [revived], timeout: 0.2)
        XCTAssertEqual(stub.savedCredentials, [])
        XCTAssertEqual(stub.deletedNames, ["NAS"])
        if case .needsLogin = session.state {} else { XCTFail("La déconnexion doit rester active") }
        withExtendedLifetime(observer) {}
    }

    @MainActor
    func testNewLoginWinsOverDelayedPreviousLogin() async throws {
        let stub = NASOperationsStub()
        let started = expectation(description: "Première connexion démarrée")
        let release = DispatchSemaphore(value: 0)
        stub.listHandler = { credentials in
            if credentials.user == "ancien" { started.fulfill(); release.wait(); return ["Ancien partage"] }
            return ["Nouveau partage"]
        }
        let session = NASSession(nasName: "NAS", host: "nas.local", operations: stub.operations)
        session.loginAndLoad(user: "ancien", password: "test", save: true)
        await fulfillment(of: [started], timeout: 2)
        session.loginAndLoad(user: "nouveau", password: "test", save: true)
        let currentShares = try await readyShares(session)
        XCTAssertEqual(currentShares.map(\.name), ["Nouveau partage"])
        release.signal()
        try await Task.sleep(for: .milliseconds(100))
        if case .ready(let shares) = session.state { XCTAssertEqual(shares.map(\.name), ["Nouveau partage"]) }
        else { XCTFail("La connexion courante doit rester prête") }
        XCTAssertEqual(stub.savedCredentials.map(\.user), ["nouveau"])
        session.invalidate()
    }

    @MainActor
    func testInvalidatingViewRejectsDelayedMountNavigation() async throws {
        let stub = NASOperationsStub()
        let started = expectation(description: "Montage démarré")
        let release = DispatchSemaphore(value: 0)
        stub.mountHandler = { _ in started.fulfill(); release.wait(); return URL(fileURLWithPath: "/Volumes/Ancien") }
        let session = NASSession(nasName: "NAS", host: "nas.local", operations: stub.operations)
        session.loginAndLoad(user: "courant", password: "test", save: false)
        let share = try await readyShares(session).first.unwrap()
        let navigated = expectation(description: "Navigation périmée ignorée")
        navigated.isInverted = true
        session.mountShare(share) { _ in navigated.fulfill() }
        await fulfillment(of: [started], timeout: 2)
        session.invalidate()
        release.signal()
        await fulfillment(of: [navigated], timeout: 0.2)
        if case .idle = session.state {} else { XCTFail("La vue fermée doit rester inactive") }
    }

    @MainActor
    func testMountFailureIsReportedInsteadOfSilentSuccess() async throws {
        let stub = NASOperationsStub()
        stub.mountHandler = { _ in nil }
        let session = NASSession(nasName: "NAS", host: "nas.local", operations: stub.operations)
        session.loginAndLoad(user: "courant", password: "test", save: false)
        let share = try await readyShares(session).first.unwrap()
        let completed = expectation(description: "Échec du montage signalé")
        session.mountShare(share) { url in XCTAssertNil(url); completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        if case .error(let message) = session.state { XCTAssertFalse(message.isEmpty) }
        else { XCTFail("Un échec doit être visible dans l’état de session") }
        session.invalidate()
    }

    func testShareListPreservesNamesWithSpacesAndIgnoresNonDiskRows() {
        let output = """
        Sharename                                       Type    Comments
        -------------------------------
        Films en cours                                  Disk    Films à regarder
        Series télévisées                               Disk
        IPC$                                            Pipe
        Imprimante                                      Printer
        4 shares listed
        """
        XCTAssertEqual(NASSession.parseShareList(output), ["Films en cours", "Series télévisées"])
    }

    @MainActor
    private func readyShares(_ session: NASSession) async throws -> [NASSession.MountedShare] {
        for _ in 0..<100 {
            if case .ready(let shares) = session.state { return shares }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("La session n’est pas prête")
        throw NSError(domain: "NASConnectionTests", code: 1)
    }
}

private extension Optional {
    func unwrap() throws -> Wrapped { try XCTUnwrap(self) }
}

private final class NASOperationsStub {
    private let lock = NSLock()
    private var listed: [NASSession.Credentials] = []
    private var mounted: [NASSession.Credentials] = []
    private var saved: [NASSession.Credentials] = []
    private var deleted: [String] = []
    var listHandler: (NASSession.Credentials) -> [String] = { _ in ["Films en cours"] }
    var mountHandler: (NASSession.Credentials) -> URL? = { _ in URL(fileURLWithPath: "/Volumes/Films en cours-1") }
    var lookupHandler: (String, String, String?) -> URL? = { _, _, _ in nil }

    var listedCredentials: [NASSession.Credentials] { lock.withLock { listed } }
    var mountedCredentials: [NASSession.Credentials] { lock.withLock { mounted } }
    var savedCredentials: [NASSession.Credentials] { lock.withLock { saved } }
    var deletedNames: [String] { lock.withLock { deleted } }

    var operations: NASSession.Operations {
        NASSession.Operations(
            loadCredentials: { _, _ in .init(user: "mémorisé", password: "ancien") },
            saveCredentials: { _, _, credentials in
                self.lock.withLock { self.saved.append(credentials) }
                return true
            },
            deleteCredentials: { name in self.lock.withLock { self.deleted.append(name) } },
            listShares: { _, credentials in
                self.lock.withLock { self.listed.append(credentials) }
                return self.listHandler(credentials)
            },
            mountedURL: { self.lookupHandler($0, $1, $2) },
            mount: { _, _, credentials in
                self.lock.withLock { self.mounted.append(credentials) }
                return self.mountHandler(credentials)
            }
        )
    }
}
