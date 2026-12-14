@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Unit tier) The origin normalizer against hostile input and PKCE against RFC 7636. From `AgentSettingsE2ETests+UIQA`
/// and `+CredentialsQA`, whose settings-window and saved-key tests stay in the E2E tier.
@MainActor
final class AgentSettingsUnitTests: AereUnitTestCase {
    /// Typed origins: hostile, malformed and international input.
    ///
    /// Guards: #1518.
    func testQAOriginNormalizerRefusesHostileInput() {
        let bad = [
            "javascript:alert(1)", "file:///etc/passwd", "data:text/html,<b>", "ftp://example.com", "https://user:pw@evil.com",
            "https://google.com@evil.com", "a:b@c.com", "https://.", "https://a..b", "https://-", "https://-a.com", "https://a-.com",
            "https://exa_mple.com", "example.com:0", "example.com:99999", "example.com:-1", "https://:80", "https://",
            "//example.com", "two words", "a\nb.com", "", "   ", "https://[::1", "https://[zzzz::1]", "https://[::1]x",
            "https://" + String(repeating: "a", count: 64) + ".com", String(repeating: "a", count: 400) + ".com",
            "https://a.com:8o", "https://a.com\u{202E}", "https://exa mple.com",
        ]
        for text in bad { XCTAssertNil(AgentSettingsOrigin.normalize(text), "Refuse \(text.debugDescription)") }
        let good: [(String, String)] = [
            ("https://münchen.de", "https://xn--mnchen-3ya.de"), ("xn--mnchen-3ya.de", "https://xn--mnchen-3ya.de"),
            ("[::1]", "https://[::1]"), ("http://[::1]:8080/x", "http://[::1]:8080"), ("https://[2001:db8::1]", "https://[2001:db8::1]"),
            ("http://127.0.0.1:3000", "http://127.0.0.1:3000"), ("https://example.com./", "https://example.com"),
            ("HTTPS://EXAMPLE.COM:443/x?y#z", "https://example.com"), ("example.com:", "https://example.com"),
            ("https://a.com:80", "https://a.com:80"), ("http://a.com:80", "http://a.com"), ("example.com:65535", "https://example.com:65535"),
            ("https://" + String(repeating: "a", count: 63) + ".com", "https://" + String(repeating: "a", count: 63) + ".com"),
        ]
        for (text, expected) in good { XCTAssertEqual(AgentSettingsOrigin.normalize(text), expected, text) }
    }

    func testPKCEMeetsRFC7636() async throws {
        scenario("the RFC's own test vector") {
            XCTAssertEqual(AgentPKCE.challenge(forVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                           "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        }
        scenario("verifiers: 43–128 unreserved characters, never repeated; challenges have no padding") {
            var seen = Set<String>()
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            for _ in 0..<2000 {
                let pkce = AgentPKCE()
                XCTAssertTrue((43...128).contains(pkce.verifier.count))
                XCTAssertTrue(pkce.verifier.unicodeScalars.allSatisfy(allowed.contains))
                XCTAssertEqual(pkce.challenge.count, 43)
                XCTAssertFalse(pkce.challenge.contains("="))
                XCTAssertFalse(pkce.challenge.contains("+") || pkce.challenge.contains("/"))
                XCTAssertTrue(seen.insert(pkce.verifier).inserted)
            }
        }
    }
}
