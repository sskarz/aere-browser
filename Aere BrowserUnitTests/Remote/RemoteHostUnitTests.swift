//
//  RemoteHostUnitTests.swift
//  Aere BrowserUnitTests
//

@testable import Aere_Browser
import Darwin
import Foundation
import XCTest

/// Bug class: an agent on the Mac that is shared logs in to it over SSH and lets a device in as if it were the person.
final class RemoteHostUnitTests: XCTestCase {
    private func login(_ here: String, _ there: String) -> RemoteLoginOrigin.Connection { .init(here: here, there: there) }

    func testOnlyALoginFromAnotherMachineCounts() {
        let own: Set<String> = ["192.168.1.4", "100.90.1.2", "fe80::4", "127.0.0.1", "::1"]
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7")], own: own))
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("fe80::4", "fe80::7%en0")], own: own))
        for (here, there) in [("127.0.0.1", "127.0.0.1"), ("::1", "::1"), ("::ffff:127.0.0.1", "::ffff:127.0.0.1"), ("192.168.1.4", "192.168.1.4"),
                              ("192.168.1.4", "100.90.1.2"), ("::ffff:192.168.1.4", "::ffff:100.90.1.2"), ("fe80::4%en0", "fe80::4%en0")] {
            XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login(here, there)], own: own), "\(here) from \(there)")
        }
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([], own: own), "nothing could be read: not let in")
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7"), login("127.0.0.1", "127.0.0.1")], own: own), "one login inside another")
    }

    /// The ends of a real connection of this process, as the check reads them from `sshd`.
    func testTheEndsOfAConnectionAreRead() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server); close(client) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isJoined = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { name in
                Darwin.bind(server, name, length) == 0 && listen(server, 1) == 0 && getsockname(server, name, &length) == 0 && connect(client, name, length) == 0
            }
        }
        XCTAssertTrue(isJoined)
        let found = RemoteLoginOrigin.connections(of: getpid())
        XCTAssertTrue(found.contains(login("127.0.0.1", "127.0.0.1")), "\(found)")
        XCTAssertTrue(RemoteLoginOrigin.ownAddresses().contains("127.0.0.1"))
    }
}
