//
//  RemoteConnectUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Your Machines, simpler, 2026-12-23) What the Your Machines page says about machines it found and about ones it can't reach. The
//  connecting itself: AgentPaneE2ETests+ConnectMachines.
//

@testable import Aere_Browser
import AereAgentKit
import Foundation
import Network
import XCTest

final class RemoteConnectUnitTests: XCTestCase {
    private let a = RemoteDirect.sign(of: "a"), b = RemoteDirect.sign(of: "b"), own = RemoteDirect.sign(of: "me")

    private func found(_ name: String, sign: String?, _ addresses: [String] = [], tailscale: Bool = false) -> RemoteNearbyFinder.Found {
        .init(name: name, kind: .mac, sign: sign, route: .init(addresses: addresses, port: 47_370), isOverTailscale: tailscale)
    }

    @MainActor
    func testAMacThatIsFoundTwiceIsShownOnce() {
        let list = RemoteNearbyFinder.merged(nearby: [found("mini", sign: a), found("me", sign: own)],
                                             tailscale: [found("mini", sign: a, ["100.64.0.2"], tailscale: true), found("MINI", sign: nil, ["100.64.0.2"], tailscale: true),
                                                         found("book", sign: nil, ["100.64.0.3"], tailscale: true), found("studio", sign: b, ["100.64.0.4"], tailscale: true)],
                                             ownSign: own)
        XCTAssertEqual(list.map(\.name), ["mini", "studio", "book"], "not this Mac, and those that can be connected first")
        XCTAssertEqual(list.first?.route.addresses, ["100.64.0.2"], "its Tailscale address is kept for later")
        XCTAssertFalse(list.first?.isOverTailscale ?? true, "but it is reached here")
        XCTAssertEqual(list.map(\.isReady), [true, true, false])
    }

    /// One that didn't answer yet is the one that answers now, whichever way it was found.
    @MainActor
    func testAMacIsKnownAgainOnceItAnswers() {
        let silent = found("Mac mini", sign: nil, ["mini.tail1.ts.net", "100.64.0.2"], tailscale: true)
        XCTAssertTrue(found("Sam's", sign: a, ["100.64.0.2"]).isSame(as: silent), "its number")
        XCTAssertFalse(found("Mac mini", sign: a).isSame(as: silent), "a name alone is no reason to connect by itself")
        XCTAssertFalse(found("Studio", sign: b, ["100.64.0.3"]).isSame(as: silent))
        XCTAssertFalse(found("Mac mini", sign: a).isSame(as: found("Mac mini", sign: b)), "two of a name")
        // A colleague's of the same name doesn't hide the person's own.
        XCTAssertEqual(RemoteNearbyFinder.merged(nearby: [found("Mac mini", sign: a, ["100.64.0.9"])], tailscale: [silent], ownSign: own).count, 2)
        XCTAssertEqual(RemoteNearbyFinder.merged(nearby: [found("Mac mini", sign: a, ["100.64.0.2"])], tailscale: [silent], ownSign: own).count, 1)
        XCTAssertEqual(RemoteNearbyFinder.merged(nearby: [], tailscale: [silent, found("Mac mini", sign: nil, ["100.64.0.9"], tailscale: true)], ownSign: own).count, 2)
    }

    /// Whoever knocks often doesn't start a program each time, and a Tailscale that says nothing makes nobody the person's own.
    @MainActor
    func testTailscaleIsAskedOnceForManyWhoKnock() async {
        let center = RemoteDirectCenter.shared, real = RemoteDirectCenter.tailscaleStatus
        defer {
            RemoteDirectCenter.tailscaleStatus = real
            center.resetForTests()
        }
        var asked = 0
        center.resetForTests()
        RemoteDirectCenter.tailscaleStatus = {
            asked += 1
            return Data(#"{"BackendState":"Running","Self":{"UserID":7,"TailscaleIPs":["100.64.0.1"]},"Peer":{"a":{"UserID":7,"DNSName":"mini.tail1.ts.net.","TailscaleIPs":["100.64.0.2"]},"b":{"UserID":8,"TailscaleIPs":["100.64.0.3"]}}}"#.utf8)
        }
        for _ in 0..<5 {
            let mine = await center.ownMachine("100.64.0.2", reaching: "100.64.0.1"), other = await center.ownMachine("100.64.0.3", reaching: "100.64.0.1")
            XCTAssertEqual(mine, "mini")
            XCTAssertNil(other)
        }
        XCTAssertEqual(asked, 1)
        center.resetForTests()
        RemoteDirectCenter.tailscaleStatus = { nil }
        let unknown = await center.ownMachine("100.64.0.2", reaching: "100.64.0.1")
        XCTAssertNil(unknown)
    }

    /// While macOS asks about the local network, or after Don't Allow, only Bonjour is left out: Tailscale needs no such permission.
    func testABonjourThatIsRefusedIsNotATakenPort() {
        for code in [RemoteDialer.policyDenied, -65_563] {
            XCTAssertTrue(RemoteDirectCenter.isRefusedByBonjour(.failed(.dns(code))))
            XCTAssertTrue(RemoteDirectCenter.isRefusedByBonjour(.waiting(.dns(code))))
        }
        for state: NWListener.State in [.setup, .ready, .cancelled, .failed(.posix(.EADDRINUSE)), .waiting(.posix(.ENETDOWN))] {
            XCTAssertFalse(RemoteDirectCenter.isRefusedByBonjour(state))
        }
        XCTAssertEqual([1, 2, 3, 7, 50].map(RemoteDirectCenter.pauseOfBonjour), [30, 60, 120, 1800, 1800])
    }

    /// On one address of this Mac and no other.
    func testItListensOnOneAddressAlone() async throws {
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: 47_399)), queue = DispatchQueue(label: "one address")
        let listener = try XCTUnwrap(RemoteDirectCenter.listener(RemoteTCP.parameters, on: port, at: "127.0.0.1"))
        defer { listener.cancel() }
        let ready = expectation(description: "listens"), came = expectation(description: "came in")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.cancel()
            came.fulfill()
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertEqual(listener.port, port)
        let here = NWConnection(host: "127.0.0.1", port: port, using: .tcp), elsewhere = NWConnection(host: "::1", port: port, using: .tcp)
        let refused = expectation(description: "nobody there")
        elsewhere.stateUpdateHandler = { if case .waiting(.posix(.ECONNREFUSED)) = $0 { refused.fulfill() } }
        refused.assertForOverFulfill = false
        for one in [here, elsewhere] { one.start(queue: queue) }
        await fulfillment(of: [came, refused], timeout: 10)
        for one in [here, elsewhere] { one.cancel() }
    }

    @MainActor
    func testWhoComesOverTailscale() {
        XCTAssertEqual(RemoteMac.tailscaleNumber("100.64.0.2"), "100.64.0.2")
        XCTAssertEqual(RemoteMac.tailscaleNumber("::ffff:100.64.0.2"), "100.64.0.2")
        XCTAssertEqual(RemoteMac.tailscaleNumber("fd7a:115c:a1e0::2"), "fd7a:115c:a1e0::2")
        for other in ["192.168.1.7", "100.1.1.1", "fe80::1", "fd00::2"] { XCTAssertNil(RemoteMac.tailscaleNumber(.init(other)), other) }
    }

    /// Its record says where it is on Tailscale, and Tailscale's own list knows its name there too. Aere's port is the one it answered on.
    @MainActor
    func testBothWaysToAMacAreKept() {
        var seen = found("mini", sign: a, ["100.64.0.2"])
        seen.route.port = 47_370
        var asked = found("mini", sign: a, ["mini.tail1.ts.net", "100.64.0.2"], tailscale: true)
        asked.route.port = 47_371
        let list = RemoteNearbyFinder.merged(nearby: [seen], tailscale: [asked], ownSign: own)
        XCTAssertEqual(list.map(\.route), [.init(addresses: ["100.64.0.2", "mini.tail1.ts.net"], port: 47_371)])
        XCTAssertEqual(RemoteNearbyFinder.merged(nearby: [seen], tailscale: [], ownSign: own).map(\.route), [seen.route], "without Tailscale's command")
    }

    /// While it is being connected: a Wi-Fi that keeps devices apart is the usual reason, and what helps depends on where Tailscale is on.
    @MainActor
    func testApartSaysWhereTailscaleIsMissing() {
        defer { RemoteMac.resetForTests() }
        for (there, here, word, help) in [([], false, "on both, or", .tryAgain), ([], true, "Turn it on there too", .tryAgain), (["100.64.0.2"], false, "Turn it on here too", .tailscale(isInstalled: true)),
                                          (["100.64.0.2"], true, "same Tailscale account", .tryAgain)] as [([String], Bool, String, RemoteTroubleText.Help)] {
            RemoteMac.tailscaleOverride = here
            let words = RemoteTroubleText(.unreachable, machine: RemoteMachine(name: "mini", direct: .init(addresses: there, port: 47_370)), isPairing: true)
            XCTAssertTrue(words.detail.contains(word), words.detail)
            XCTAssertEqual(words.help, help)
        }
    }

    /// Which Mac answers at an address is proven, for this one line only: its mark can be read off the network by anybody.
    func testOnlyTheMacItselfCanSayItIsThere() {
        let mac = RemoteIdentity(), other = RemoteIdentity(), proof = mac.presence(on: "line")
        XCTAssertTrue(RemoteIdentity.isPresence(proof, of: mac.id, on: "line"))
        XCTAssertFalse(RemoteIdentity.isPresence(proof, of: mac.id, on: "another line"))
        XCTAssertFalse(RemoteIdentity.isPresence(other.presence(on: "line"), of: mac.id, on: "line"))
        XCTAssertFalse(RemoteIdentity.isPresence("", of: mac.id, on: "line"))
        XCTAssertFalse(RemoteIdentity.isPresence(proof, of: "no key", on: "line"))
    }

    /// A program on this Mac can't come in as if it were another one.
    @MainActor
    func testThisMacKnowsItsOwnAddresses() {
        for own in ["127.0.0.1", "127.9.9.9", "::1", "::ffff:127.0.0.1"] + RemoteMac.localAddresses().dropFirst() {
            XCTAssertTrue(RemoteMac.isOwn(.init(own)), own)
        }
        for other in ["192.0.2.1", "2001:db8::1", "fe80::ffff:1", "mini.local"] { XCTAssertFalse(RemoteMac.isOwn(.init(other)), other) }
    }

    /// The other Macs look every few seconds while their page is open: a listener that takes only so many in all is deaf within minutes.
    /// (Only on this Mac's own loopback address: macOS asks nobody about that.)
    func testItGoesOnListeningAfterManyConnections() async throws {
        let parameters = RemoteTCP.parameters
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try XCTUnwrap(RemoteDirectCenter.listener(parameters, on: .any)), queue = DispatchQueue(label: "listener")
        defer { listener.cancel() }
        let ready = expectation(description: "listens"), all = expectation(description: "every one of them came in")
        all.expectedFulfillmentCount = 100
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.cancel()
            all.fulfill()
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let connections = (0..<100).map { _ in NWConnection(host: .ipv4(.loopback), port: port, using: .tcp) }
        connections.forEach { $0.start(queue: queue) }
        await fulfillment(of: [all], timeout: 20)
        connections.forEach { $0.cancel() }
    }

    /// Two Macs of the same name are two Macs.
    @MainActor
    func testMacsWithTheSameNameAreBothThere() {
        XCTAssertEqual(RemoteNearbyFinder.merged(nearby: [found("Mac mini", sign: a), found("Mac mini", sign: b)], tailscale: [], ownSign: own).count, 2)
    }

    @MainActor
    func testAConnectedMacIsNotOfferedAgain() {
        let route = RemoteDirectRoute(addresses: ["100.64.0.2"], port: 47_370)
        let direct = RemoteMachine(name: "mini", host: "a", direct: route), overSSH = RemoteMachine(name: "studio", host: "b", address: "studio")
        let all = [found("mini", sign: a), found("studio", sign: b), found("other name", sign: nil, ["100.64.0.2"])]
        XCTAssertEqual(RemoteSettingsView.connectable(all, machines: [direct]).map(\.name), ["studio"])
        XCTAssertEqual(RemoteSettingsView.connectable(all, machines: [overSSH]).map(\.name), ["mini", "studio", "other name"], "one over SSH can be connected both ways")
        XCTAssertEqual(RemoteSettingsView.connectable(all, machines: [direct], oneWay: [direct.id]).map(\.name), ["mini", "studio"], "one that can't open this Mac, once: where it answers")
        XCTAssertEqual(RemoteSettingsView.connectable((0..<20).map { found("m\($0)", sign: RemoteDirect.sign(of: "\($0)")) }, machines: []).count, 8)
    }

    func testWhyAMacIsntReachable() {
        func why(_ there: [String], own: [String], tailscale: Bool = false) -> RemoteWhere.Why {
            RemoteWhere.why(.init(addresses: there, port: 47_370), own: own, hasTailscale: tailscale)
        }
        XCTAssertEqual(why(["mini.local", "192.168.1.20"], own: ["192.168.1.7"]), .asleep)
        XCTAssertEqual(why(["mini.local", "192.168.1.20"], own: ["10.0.0.7"]), .elsewhere)
        XCTAssertEqual(why(["192.168.1.20", "100.64.0.2"], own: ["10.0.0.7"]), .tailscaleOff)
        XCTAssertEqual(why(["192.168.1.20", "mini.tail1.ts.net"], own: ["10.0.0.7"], tailscale: true), .asleep)
        XCTAssertEqual(why(["mini.local"], own: ["10.0.0.7"]), .asleep, "nothing is known against it")
        XCTAssertEqual(why(["192.168.1.20"], own: []), .asleep)
        XCTAssertFalse(RemoteWhere.isTailscale("100.128.0.1"))
        XCTAssertFalse(RemoteWhere.isTailscale("192.168.1.300"))
    }

    /// The reason that helps most is the one that is said.
    @MainActor
    func testTheBestReasonOfSeveralPlaces() {
        XCTAssertEqual(RemoteDialer.best([.unreachable, .nothingAnswers, .unreachable]), .nothingAnswers)
        XCTAssertEqual(RemoteDialer.best([.nothingAnswers, .hostNeedsUpdate]), .hostNeedsUpdate)
        XCTAssertEqual(RemoteDialer.best([.unreachable, .localNetworkOff]), .localNetworkOff)
        XCTAssertEqual(RemoteDialer.best([.unreachable]), .unreachable)
        XCTAssertEqual(RemoteDialer.best([]), .unreachable)
    }

    /// Every trouble has words for a Mac connected directly, while it is being connected and later, and none speaks of SSH.
    @MainActor
    func testNoTroubleOfADirectMacSpeaksOfSSH() {
        let machine = RemoteMachine(name: "mini", host: "a", direct: .init(addresses: ["192.168.1.20"], port: 47_370))
        let all: [RemoteTrouble] = [.unreachable, .nothingAnswers, .hostNeedsUpdate, .thisMacNeedsUpdate, .agentsOff, .denied, .unanswered, .tryLater, .removed, .notLooking,
                                    .localNetworkOff, .offline, .otherMachine(name: "x"), .lost, .aereNotOpen, .other(nil)]
        for trouble in all {
            for isPairing in [true, false] {
                let words = RemoteTroubleText(trouble, machine: machine, isPairing: isPairing)
                XCTAssertFalse(words.title.isEmpty || words.detail.isEmpty, "\(trouble)")
                for word in ["SSH", "ssh", "Remote Login", "Terminal", "link"] { XCTAssertFalse((words.title + words.detail).contains(word), "\(trouble): \(words)") }
                if isPairing { XCTAssertFalse(words.detail.contains("keeps trying"), "a first connection isn't tried again by itself: \(trouble)") }
            }
            XCTAssertLessThanOrEqual(RemoteTroubleText.short(trouble, machine: machine).count, 20, "it stands beside a name")
        }
    }

    @MainActor
    func testTheWayToAFolder() {
        func way(_ path: String) -> [String] { RemoteFolderSheet.way(to: path, home: "/Users/me").map(\.name) }
        XCTAssertEqual(way("/Users/me"), ["Home"])
        XCTAssertEqual(way("/Users/me/code/app"), ["Home", "code", "app"])
        XCTAssertEqual(way("/Volumes/Disk"), ["Disk", "Volumes", "Disk"])
        XCTAssertEqual(way("/Users/me2"), ["Disk", "Users", "me2"])
        XCTAssertEqual(way("/"), ["Disk"])
        XCTAssertEqual(RemoteFolderSheet.way(to: "/Users/me/code", home: "/Users/me").map(\.path), ["/Users/me", "/Users/me/code"])
    }

    /// Six boxes, not a seventh for the space in the middle.
    func testTheNumberHasOneBoxForEachDigit() {
        XCTAssertEqual(String(RemoteDigitsView("482 913").boxes), "482913")
    }
}
