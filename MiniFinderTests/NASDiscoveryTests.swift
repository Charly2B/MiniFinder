import XCTest
import Foundation
@testable import MiniFinder

private final class DiscoveryTestBrowser: NetServiceBrowser {
    var searches = 0
    override func searchForServices(ofType type: String, inDomain domainString: String) { searches += 1 }
    override func stop() {}
}

private final class DiscoveryTestService: NetService {
    override func resolve(withTimeout timeout: TimeInterval) {}
    override func stop() {}
}

@MainActor
final class NASDiscoveryTests: XCTestCase {
    func testHostAliasesUseTheSameCanonicalIdentity() {
        XCTAssertEqual(NASHostIdentity.normalizedHost(" Syno-Bureau-37._smb._tcp.local. "), "syno-bureau-37.local")
        XCTAssertEqual(NASHostIdentity.normalizedHost("Syno-Bureau-37.LOCAL."), "syno-bureau-37.local")
        XCTAssertEqual(NASHostIdentity.normalizedName(" Syno-Bureau-37.local. "), "syno-bureau-37")
        XCTAssertNotEqual(NASHostIdentity.normalizedHost("192.168.1.37"), NASHostIdentity.normalizedHost("192.168.1.370"))
        let index = NASCredentialStore.HostIndex(["192.168.1.37": "Syno-Bureau-37"])
        XCTAssertEqual(index.name(forHost: "Syno-Bureau-37._smb._tcp.local."), "Syno-Bureau-37")
    }

    func testSavingNewAddressRemovesOnlyThatNASOldAliases() {
        var index = NASCredentialStore.HostIndex([
            "192.168.1.36": "Syno.local.",
            "syno.local.": "SYNO",
            "192.168.1.48": "Autre"
        ])
        index.setNASName("Syno", forHost: "192.168.1.37")
        XCTAssertEqual(index.entries, ["192.168.1.37": "Syno", "192.168.1.48": "Autre"])
        XCTAssertNil(index.name(forHost: "192.168.1.36"))
        XCTAssertEqual(index.name(forHost: "192.168.1.37", expectedNASName: "Syno.local."), "Syno")
        XCTAssertNil(index.name(forHost: "192.168.1.37", expectedNASName: "Autre"))
    }

    func testForgettingNASRemovesAllAliasesButKeepsOtherServers() {
        var index = NASCredentialStore.HostIndex([
            "192.168.1.36": "Syno.local.",
            "syno.local": "SYNO",
            "192.168.1.48": "Autre"
        ])
        index.removeNASName("syno.local")
        XCTAssertEqual(index.entries, ["192.168.1.48": "Autre"])
    }

    func testLateDNSResultDoesNotReviveRemovedService() async {
        let browser = DiscoveryTestBrowser()
        var pending: [(String?) -> Void] = []
        let discovery = NetworkDiscovery(makeBrowser: { browser }) { _, completion in pending.append(completion) }
        let service = DiscoveryTestService(domain: "local.", type: "_smb._tcp.", name: "Syno", port: 445)
        discovery.start()
        discovery.netServiceBrowser(browser, didFind: service, moreComing: false)
        discovery.netServiceDidResolveAddress(service)
        XCTAssertEqual(pending.count, 1)
        discovery.netServiceBrowser(browser, didRemove: service, moreComing: false)
        pending.first?("192.168.1.37")
        await drainMainQueue()
        XCTAssertTrue(discovery.nas.isEmpty)
        discovery.stop()
    }

    func testStopInvalidatesPendingDNSAndStartIsIdempotent() async {
        let browser = DiscoveryTestBrowser()
        let nextBrowser = DiscoveryTestBrowser()
        let retryBrowser = DiscoveryTestBrowser()
        var browsers = [browser, nextBrowser, retryBrowser]
        var pending: [(String?) -> Void] = []
        let discovery = NetworkDiscovery(makeBrowser: { browsers.removeFirst() }) { _, completion in pending.append(completion) }
        let service = DiscoveryTestService(domain: "local.", type: "_smb._tcp.", name: "Syno", port: 445)
        discovery.start()
        discovery.start()
        XCTAssertEqual(browser.searches, 1)
        discovery.netServiceBrowser(browser, didFind: service, moreComing: false)
        discovery.netServiceDidResolveAddress(service)
        discovery.stop()
        pending.first?("192.168.1.37")
        await drainMainQueue()
        XCTAssertTrue(discovery.nas.isEmpty)
        discovery.start()
        discovery.netServiceBrowser(browser, didFind: service, moreComing: false)
        discovery.netServiceDidResolveAddress(service)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(nextBrowser.searches, 1)
        discovery.netServiceBrowser(nextBrowser, didNotSearch: [:])
        discovery.start()
        XCTAssertEqual(retryBrowser.searches, 1)
        discovery.stop()
    }

    func testNewResolutionReplacesServiceWithoutChangingItsID() async throws {
        let browser = DiscoveryTestBrowser()
        var pending: [(String?) -> Void] = []
        let discovery = NetworkDiscovery(makeBrowser: { browser }) { _, completion in pending.append(completion) }
        let service = DiscoveryTestService(domain: "local.", type: "_smb._tcp.", name: "Syno", port: 445)
        discovery.start()
        discovery.netServiceBrowser(browser, didFind: service, moreComing: false)
        discovery.netServiceDidResolveAddress(service)
        try XCTUnwrap(pending.first)("192.168.1.37")
        await drainMainQueue()
        let id = try XCTUnwrap(discovery.nas.first).id
        discovery.netServiceDidResolveAddress(service)
        discovery.netServiceDidResolveAddress(service)
        try XCTUnwrap(pending.last)("192.168.1.38")
        await drainMainQueue()
        XCTAssertEqual(discovery.nas.count, 1)
        XCTAssertEqual(discovery.nas.first?.id, id)
        XCTAssertEqual(discovery.nas.first?.ipAddress, "192.168.1.38")
        pending[1]("192.168.1.37")
        await drainMainQueue()
        XCTAssertEqual(discovery.nas.first?.ipAddress, "192.168.1.38")
        discovery.stop()
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
