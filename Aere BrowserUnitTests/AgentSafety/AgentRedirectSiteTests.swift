@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-18, redirects) Which redirect hops stay on the site an agent tab was let go to (covered by its grant) and
/// which go to another site (asked on a card).
final class AgentRedirectSiteTests: XCTestCase {
    private func stays(_ from: String, _ to: String) -> Bool { AgentSafety.redirectStaysOnSite(from: from, to: to) }

    func testSameRegistrableDomainStays() {
        XCTAssertTrue(stays("https://iana.org", "https://www.iana.org"))
        XCTAssertTrue(stays("https://www.example.com", "https://example.com"))
        XCTAssertTrue(stays("https://news.bbc.co.uk", "https://www.bbc.co.uk"), "a two-label public suffix")
        XCTAssertTrue(stays("http://a.agents.localhost:8080", "http://b.agents.localhost:8080"))
        XCTAssertTrue(stays("http://www.example.com", "https://www.example.com"), "the scheme's own ports, upgraded")
        XCTAssertTrue(stays("http://example.com", "https://www.example.com"), "http → https is stronger")
    }

    func testOtherSitesAndWeakerSchemesDont() {
        XCTAssertFalse(stays("https://iana.org", "https://example.com"))
        XCTAssertFalse(stays("https://example.com", "https://example.com.evil.net"), "a look-alike prefix")
        XCTAssertFalse(stays("https://alice.github.io", "https://bob.github.io"), "github.io is a public suffix")
        XCTAssertFalse(stays("https://bbc.co.uk", "https://other.co.uk"))
        XCTAssertFalse(stays("https://www.example.com", "http://www.example.com"), "never https → http")
        XCTAssertFalse(stays("http://127.0.0.1:1", "http://127.0.0.2:1"), "an IP address is its own site")
        XCTAssertFalse(stays("http://127.0.0.1:1", "http://localhost:1"))
        XCTAssertFalse(stays("https://example.com", "ftp://example.com"), "only http(s)")
        XCTAssertFalse(stays("not an origin", "https://example.com"))
        XCTAssertFalse(stays("http://localhost:3000", "http://localhost:8080"), "one host, another port: another service")
        XCTAssertFalse(stays("https://192.168.1.1", "https://192.168.1.1:8443"))

    }

    /// (Security audit SEC-G1) A redirect carries act only to the same host apart from "www."; a sibling host on the
    /// site gets read at most, so act there asks on a card.
    func testRedirectCarriesActOnlyToTheSameHost() throws {
        final class Session: AgentSessionContext {
            let id = AgentSessionID(rawValue: UUID().uuidString), taskID = UUID(), usesSignedInSessions = false
            let agent = AgentIdentity(displayName: "Unit", clientID: "unit", kind: .mcp)
            let profileID = UUID()
        }
        // A safety of its own, so nothing of the app's is left changed.
        let appSafety = AgentSafety.swapForTests()
        defer { AgentSafety.putBackForTests(appSafety) }
        let safety = try XCTUnwrap(AgentSafety.shared), grants = safety.grants
        let session = Session()

        grants.add(origin: "https://a.example.com", level: .act, scope: .session, session: session)
        let sibling = try XCTUnwrap(safety.carryGrant(from: "https://a.example.com", to: "https://b.example.com", session: session))
        XCTAssertEqual(sibling.level, .read)
        XCTAssertNotEqual(grants.heldLevel(origin: "https://b.example.com", session: session), .act, "act on a sibling host asks")
        XCTAssertEqual(grants.heldLevel(origin: "https://b.example.com", session: session), .read)

        grants.add(origin: "https://www.example.org", level: .act, scope: .session, session: session)
        let bare = try XCTUnwrap(safety.carryGrant(from: "https://www.example.org", to: "https://example.org", session: session))
        XCTAssertEqual(bare.level, .act)
        XCTAssertEqual(grants.heldLevel(origin: "https://example.org", session: session), .act, "www.x → x keeps act")

        XCTAssertTrue(AgentSafety.redirectKeepsHost(from: "http://example.com", to: "https://www.example.com"))
        XCTAssertTrue(AgentSafety.redirectKeepsHost(from: "https://WWW.Example.com", to: "https://example.com"))
        XCTAssertFalse(AgentSafety.redirectKeepsHost(from: "https://www.google.com", to: "https://mail.google.com"))
        XCTAssertFalse(AgentSafety.redirectKeepsHost(from: "https://example.com", to: "https://www.www.example.com"))
        XCTAssertFalse(AgentSafety.redirectKeepsHost(from: "https://www.example.com", to: "https://example.com:8443"))
    }
}
