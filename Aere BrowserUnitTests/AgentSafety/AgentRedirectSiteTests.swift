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
}
