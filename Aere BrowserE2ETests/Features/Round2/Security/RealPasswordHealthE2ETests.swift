//
//  RealPasswordHealthE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Security round 2026-12-10) Opt-in: the real Pwned Passwords range service (api.pwnedpasswords.com). Runs only
//  with `tools/e2e.sh --real-sites` (TEST_RUNNER_AERE_REAL_SITES=1 → AERE_REAL_SITES=1 in the host). Only the first 5
//  characters of each password's SHA-1 leave the Mac; the passwords are public test words and a random string made
//  here. No account, no sign-in, nothing else contacted.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
final class RealPasswordHealthE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        PwnedPasswords.setBaseForTests(nil)
        try super.tearDownWithError()
    }

    func testTheRealServiceFindsKnownBreachedPasswordsAndNotARandomOne() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Opt-in: run with tools/e2e.sh --real-sites")
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        PwnedPasswords.setBaseForTests(nil)
        XCTAssertEqual(PwnedPasswords.base, PwnedPasswords.realBase, "The opt-in run reaches the real service")
        let manager = try pwManager
        let profileID = try browser.currentSpace.profileID
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_!$")
        let random = String((0..<32).map { _ in alphabet.randomElement()! })
        try await pwSave("one", "password", origin: "https://one.example")
        try await pwSave("two", "P@ssw0rd", origin: "https://two.example")
        try await pwSave("three", random, origin: "https://three.example")

        let sentBefore = PwnedPasswords.requestsSent
        let started = Date()
        let ok = await manager.checkPasswords(profileID: profileID)
        let seconds = Date().timeIntervalSince(started)
        if !ok, let error = manager.health.profiles[profileID]?.lastError,
           ["you seem to be offline", "the check timed out"].contains(error) {
            throw XCTSkip("Network trouble: \(error)")
        }
        XCTAssertTrue(ok, "The check ran: \(manager.health.profiles[profileID]?.lastError ?? "")")
        let card = try await pwOpenPasswordsCard(in: window)
        let markers = pwMarkers(card)
        print("REAL-HIBP requests=\(PwnedPasswords.requestsSent - sentBefore) seconds=\(String(format: "%.2f", seconds)) "
              + "password=\(markers["one@one.example"] ?? "-") P@ssw0rd=\(markers["two@two.example"] ?? "-") "
              + "random32=\(markers["three@three.example"] ?? "-")")
        XCTAssertEqual(PwnedPasswords.requestsSent - sentBefore, 3, "One range request per password")
        XCTAssertTrue(markers["one@one.example"]?.contains("compromised") == true, "'password' is compromised")
        XCTAssertTrue(markers["two@two.example"]?.contains("compromised") == true, "'P@ssw0rd' is compromised")
        XCTAssertFalse(markers["three@three.example"]?.contains("compromised") == true, "A random 32-character password isn't")
        try pwAssertNoLeak(["password", "P@ssw0rd", random].filter { $0.count > 8 }, in: window)
    }
}
