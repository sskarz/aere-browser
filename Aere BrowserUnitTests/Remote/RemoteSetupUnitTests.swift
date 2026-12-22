//
//  RemoteSetupUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Your Machines, step 1) The setup link, Aere's own SSH keys and its lines in authorized_keys.
//

import AereAgentKit
import Foundation
import XCTest

final class RemoteSetupUnitTests: XCTestCase {
    private let hostKey = RemoteSSHKey().publicLine
    private let host = Data(repeating: 7, count: 32).base64EncodedString()

    private func link(addresses: [String] = ["mini.local", "192.168.1.20"], user: String = "sam", hostKey: String? = nil,
                      expires: Date = Date().addingTimeInterval(600), helperPath: String? = nil) -> RemoteSetupLink {
        RemoteSetupLink(name: "Mac mini", host: host, user: user, addresses: addresses, hostKey: hostKey ?? self.hostKey,
                        secret: RemoteSSHKey().secret, expires: expires, helperPath: helperPath)
    }

    func testALinkComesBackAsItWas() throws {
        let made = link(expires: Date(timeIntervalSince1970: 2_000_000_000), helperPath: "/Applications/Aere Browser Dev.app/Contents/Helpers/aere")
        XCTAssertTrue(made.text.hasPrefix("aere-setup:"))
        XCTAssertFalse(made.text.contains(where: { "+/= \n".contains($0) }), "it has to survive a chat app")
        XCTAssertEqual(try RemoteSetupLink.read(made.text, now: Date(timeIntervalSince1970: 1_999_999_900)).get(), made)
    }

    func testAPasteWithLineBreaksAndWordsBeforeItWorks() throws {
        let made = link(expires: Date(timeIntervalSince1970: 2_000_000_000))
        let half = made.text.index(made.text.startIndex, offsetBy: 60)
        let pasted = "Here: \n" + made.text[..<half] + "\n  " + made.text[half...] + "\n"
        XCTAssertEqual(try RemoteSetupLink.read(pasted, now: Date(timeIntervalSince1970: 1_999_999_900)).get(), made)
    }

    func testBadLinksSayWhy() {
        XCTAssertEqual(RemoteSetupLink.read("https://example.com"), .failure(.unreadable))
        XCTAssertEqual(RemoteSetupLink.read(String(link().text.dropLast(20))), .failure(.unreadable))
        XCTAssertEqual(RemoteSetupLink.read(link(expires: Date().addingTimeInterval(-120)).text), .failure(.expired))
        let newer = Data(#"{"v":2,"x":1}"#.utf8).base64EncodedString()
        XCTAssertEqual(RemoteSetupLink.read("aere-setup:" + newer), .failure(.newer))
    }

    func testNothingInALinkReachesSshAsAnOption() throws {
        XCTAssertEqual(RemoteSetupLink.read(link(addresses: ["-oProxyCommand=touch"]).text), .failure(.unreadable))
        XCTAssertEqual(RemoteSetupLink.read(link(user: "-l").text), .failure(.unreadable))
        XCTAssertEqual(RemoteSetupLink.read(link(hostKey: hostKey + "\n* " + hostKey).text), .failure(.unreadable))
        XCTAssertEqual(RemoteSetupLink.read(link(helperPath: "/a'; rm -rf ~").text), .failure(.unreadable))
        let mixed = try RemoteSetupLink.read(link(addresses: ["-v", "mini.local", "a b"]).text).get()
        XCTAssertEqual(mixed.addresses, ["mini.local"])
    }

    func testTheKeyIsTheSameFromItsSecret() throws {
        let key = RemoteSSHKey()
        XCTAssertEqual(try XCTUnwrap(RemoteSSHKey(secret: key.secret)), key)
        XCTAssertNil(RemoteSSHKey(secret: Data(repeating: 1, count: 31)))
        XCTAssertEqual(RemoteSSHKey.cleanedPublicLine(key.publicLine + " me@mac"), key.publicLine)
        XCTAssertNil(RemoteSSHKey.cleanedPublicLine("command=\"x\" " + key.publicLine))
        XCTAssertNil(RemoteSSHKey.cleanedPublicLine(key.publicLine + "\n" + key.publicLine))
        XCTAssertNil(RemoteSSHKey.cleanedPublicLine("ssh-ed25519 AAAA"))
        XCTAssertTrue(key.privateFile.split(separator: "\n").allSatisfy { $0.count <= 64 })
    }

    func testAuthorizedKeysLinesComeAndGoAndTheRestStays() throws {
        let mine = "# mine\r\nssh-rsa AAAAB3 me@mac\n\nrestrict ssh-ed25519 AAAAC3 aere-setup-notes"
        let key = RemoteSSHKey().publicLine
        let setup = try XCTUnwrap(RemoteAuthorizedKeys.line(key: key, helperPath: "/Applications/Aere Browser.app/Contents/Helpers/aere",
                                                           expires: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(setup, "restrict,expiry-time=\"20270115080000Z\",command=\"'/Applications/Aere Browser.app/Contents/Helpers/aere' attach\" \(key) aere-setup")
        let device = try XCTUnwrap(RemoteAuthorizedKeys.line(key: key, helperPath: "/a/aere", device: "one"))
        let other = try XCTUnwrap(RemoteAuthorizedKeys.line(key: key, helperPath: "/a/aere", device: "two"))
        XCTAssertFalse(device.contains("expiry-time"))
        var text = [setup, device, other].reduce(mine) { RemoteAuthorizedKeys.adding($1, to: $0) }
        text = RemoteAuthorizedKeys.removingSetup(from: text)
        XCTAssertEqual(text, mine + "\n" + device + "\n" + other + "\n")
        text = RemoteAuthorizedKeys.removing(device: "one", from: text)
        XCTAssertEqual(text, mine + "\n" + other + "\n")
        XCTAssertNil(RemoteAuthorizedKeys.line(key: key, helperPath: "/a\" ssh-rsa/aere"))
        XCTAssertNil(RemoteAuthorizedKeys.line(key: "nonsense", helperPath: "/a/aere"))
    }

    func testTheRouteUsesOnlyItsOwnKeyAndHostKey() throws {
        let route = RemoteOwnKeyRoute(user: "sam", addresses: ["mini.local"], hostKey: hostKey)
        let arguments = try XCTUnwrap(route.arguments(address: "mini.local", keyFile: "/a b/key", knownHostsFile: "/a b/hosts"))
        for part in ["none", "IdentitiesOnly=yes", "IdentityAgent=none", "StrictHostKeyChecking=yes", "BatchMode=yes",
                     "UserKnownHostsFile=\"/a b/hosts\"", "HostKeyAlias=aere-machine"] {
            XCTAssertTrue(arguments.contains(part), part)
        }
        XCTAssertEqual(arguments.dropLast().suffix(2), ["--", "sam@mini.local"])
        XCTAssertEqual(route.knownHosts, "aere-machine \(hostKey)\n")
        XCTAssertNil(route.arguments(address: "-x", keyFile: "/a/key", knownHostsFile: "/a/hosts"))
    }

    func testThisMacsTailscaleAddresses() {
        let on = #"{"BackendState":"Running","Self":{"DNSName":"mini.tail1.ts.net.","TailscaleIPs":["100.1.2.3","fd7a::1"]}}"#
        XCTAssertEqual(RemoteSSH.tailscaleSelf(inStatus: Data(on.utf8)), ["mini.tail1.ts.net", "100.1.2.3"])
        let off = #"{"BackendState":"Stopped","Self":{"DNSName":"mini.tail1.ts.net.","TailscaleIPs":["100.1.2.3"]}}"#
        XCTAssertNil(RemoteSSH.tailscaleSelf(inStatus: Data(off.utf8)))
        XCTAssertNil(RemoteSSH.tailscaleSelf(inStatus: Data("no".utf8)))
    }

    /// (Cloud and Mac) OpenSSH itself reads the private key and finds the same public one in it.
    func testOpenSSHReadsTheKey() throws {
        let key = RemoteSSHKey()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("aere-key-\(UUID().uuidString)")
        try Data(key.privateFile.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = ["-y", "-P", "", "-f", file.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(RemoteSSHKey.cleanedPublicLine(said.trimmingCharacters(in: .whitespacesAndNewlines)), key.publicLine)
    }
}
