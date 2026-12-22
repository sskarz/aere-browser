@testable import Aere_Browser
import Foundation
import XCTest

/// (M18 Phase 2, grants-enforcement) The pure rules: origins, hard-blocked addresses, watch-mode hosts, the words the
/// audit log may hold, strict mode's rule list.
extension AgentSafetyUnitTests {
    func testOriginSpelling() {
        func origin(_ text: String) -> String? { URL(string: text).flatMap { AgentOrigin.string(of: $0) } }
        XCTAssertEqual(origin("HTTP://Example.COM:80/x?y#z"), "http://example.com")
        XCTAssertEqual(origin("https://example.com:443/"), "https://example.com")
        XCTAssertEqual(origin("https://example.com:8443/a"), "https://example.com:8443")
        XCTAssertEqual(origin("http://[::1]:8080/"), "http://[::1]:8080")
        XCTAssertEqual(origin("http://127.0.0.1:3000/a/b"), "http://127.0.0.1:3000")
        XCTAssertEqual(origin("https://example.com./"), "https://example.com")
        XCTAssertEqual(origin("https://user:pw@example.com/"), "https://example.com", "credentials are not part of an origin")
        XCTAssertNil(origin("ftp://example.com/"))
        XCTAssertNil(origin("file:///etc/passwd"))
        XCTAssertNil(origin("about:blank"))
        XCTAssertNotEqual(origin("https://a.example.com/"), origin("https://example.com/"), "exact origins, no subdomain wildcards")
        XCTAssertNotEqual(origin("http://example.com/"), origin("https://example.com/"))
        XCTAssertEqual(AgentOrigin.normalized("https://Example.com:443/path"), "https://example.com")
        XCTAssertNil(AgentOrigin.normalized("not a url"))
        XCTAssertEqual(AgentOrigin.display("http://127.0.0.1:8080"), "127.0.0.1:8080")
        XCTAssertEqual(AgentOrigin.host(of: "http://[::1]:8080"), "::1")
        XCTAssertTrue(AgentGrantLevel.act.covers(.read))
        XCTAssertFalse(AgentGrantLevel.read.covers(.act))
    }

    /// (2026-12-22) What the person may allow order by order: a shop's checkout, and nothing another rule has too.
    func testCheckoutsAreToldFromOtherPaymentPages() {
        for text in ["https://shop.example/checkout", "https://shop.example/en/checkout/shipping", "https://shop.example/checkout/billing",
                     "https://shop.example/checkouts/cn/abc", "https://shop.example/checkout/payment", "https://checkout.stripe.com/c/pay/abc",
                     "https://shop.example/checkout;jsessionid=1", "http://127.0.0.1:9/cart/checkout"] {
            XCTAssertTrue(AgentHardBlocks.isCheckout(URL(string: text)!), text)
        }
        for text in ["https://shop.example/cart", "https://shop.example/payment", "https://shop.example/account/payment/methods",
                     "https://shop.example/pay/me/bob", "https://shop.example/billing/checkout", "https://shop.example/payments/checkout",
                     "https://shop.example/billing", "https://shop.example/account/payments",
                     "https://pay.google.com/checkout", "https://www.paypal.com/checkoutnow?token=1", "https://www.chase.com/checkout",
                     "https://shop.example/checkout/oauth/authorize", "https://shop.example/checkout/settings/security",
                     "https://appleid.apple.com/checkout", "file:///checkout", "https://shop.example/checkout-guide"] {
            XCTAssertFalse(AgentHardBlocks.isCheckout(URL(string: text)!), text)
        }
        XCTAssertFalse(AgentSafety.isPlainText("text/html") || AgentSafety.isPlainText("image/svg+xml") || AgentSafety.isPlainText("text/xml")
            || AgentSafety.isPlainText("application/xhtml+xml") || AgentSafety.isPlainText(nil))
        XCTAssertTrue(AgentSafety.isPlainText("text/csv") && AgentSafety.isPlainText("application/json"))
    }

    /// An Allow lasts for its checkout, not for one that never opened.
    func testACheckoutPassRunsOut() {
        let now = Date()
        var pass = AgentCheckoutPass(session: AgentSessionID(rawValue: "s"), origin: "https://shop.example", allowedAt: now,
                                     openBy: now.addingTimeInterval(60))
        let page = URL(string: "https://shop.example/checkout")!
        XCTAssertTrue(pass.opens(page, now: now.addingTimeInterval(59)))
        XCTAssertFalse(pass.opens(page, now: now.addingTimeInterval(61)))
        pass.enter(page)
        XCTAssertTrue(pass.opens(page, now: now.addingTimeInterval(600)))
        XCTAssertTrue(pass.covers(page, .act, now: now.addingTimeInterval(600)))
        XCTAssertFalse(pass.covers(page, .read, now: now.addingTimeInterval(16 * 60)))
    }

    /// One Allow is one order: after the confirmation page only that page is still covered, for reading, and another checkout's
    /// address never is.
    func testACheckoutPassCoversOneOrder() {
        func url(_ text: String) -> URL { URL(string: text)! }
        func pass() -> AgentCheckoutPass {
            AgentCheckoutPass(session: AgentSessionID(rawValue: "s"), origin: "https://shop.example", allowedAt: Date(),
                              openBy: Date().addingTimeInterval(60))
        }
        var order = pass()
        order.enter(url("https://shop.example/checkout"))
        order.enter(url("https://shop.example/checkout/payment"))
        XCTAssertTrue(order.covers(url("https://shop.example/checkout/payment"), .act))
        let thanks = url("https://shop.example/checkout/order-received/12")
        order.enter(thanks)
        XCTAssertTrue(order.covers(thanks, .read))
        XCTAssertFalse(order.covers(thanks, .act), "an offer on the confirmation page is another order")
        XCTAssertFalse(order.covers(url("https://shop.example/checkout"), .read))
        XCTAssertFalse(order.opens(url("https://shop.example/checkout")))

        // An Allow for an offer on a confirmation page is over with that page.
        var offer = pass()
        offer.enter(thanks)
        XCTAssertTrue(offer.covers(thanks, .act))
        offer.enter(url("https://shop.example/checkout"))
        XCTAssertFalse(offer.covers(url("https://shop.example/checkout"), .act))

        // The form that places the order is on its way: read, but don't press again; a confirmation opens, a new checkout doesn't.
        var sent = pass()
        sent.enter(url("https://shop.example/checkout"))
        sent.leavingSince = Date()
        XCTAssertTrue(sent.covers(url("https://shop.example/checkout"), .read))
        XCTAssertFalse(sent.covers(url("https://shop.example/checkout"), .act))
        XCTAssertTrue(sent.opens(thanks))
        XCTAssertFalse(sent.opens(url("https://shop.example/checkout")))

        var shopify = pass()
        shopify.enter(url("https://shop.example/checkout"))
        shopify.enter(url("https://shop.example/checkouts/cn/aaaaaaaaaaaaaaaaaaaaaaaa/information"))
        XCTAssertTrue(shopify.opens(url("https://shop.example/checkouts/cn/aaaaaaaaaaaaaaaaaaaaaaaa/payment")))
        XCTAssertFalse(shopify.opens(url("https://shop.example/checkouts/cn/bbbbbbbbbbbbbbbbbbbbbbbb")))
        var stripe = pass()
        stripe.enter(url("https://buy.stripe.com/one"))
        XCTAssertFalse(stripe.covers(url("https://buy.stripe.com/two"), .read), "another shop's payment page")
    }

    func testOrderConfirmationAddresses() {
        for path in ["order-received/12", "thank-you", "thank_you", "thankyou.php", "success.html", "order-success", "finish", "thanks", "done",
                     "order-complete", "onepage/success"] {
            XCTAssertTrue(AgentHardBlocks.isOrderConfirmation(URL(string: "https://shop.example/checkout/\(path)")!), path)
        }
        for path in ["", "shipping", "payment", "complete-order", "review", "confirm", "information"] {
            XCTAssertFalse(AgentHardBlocks.isOrderConfirmation(URL(string: "https://shop.example/checkout/\(path)")!), path)
        }
    }

    /// What Aere does to an address before it loads (https first, tracking parameters out) keeps it the agent's own load.
    func testTheAgentsOwnLoadIsRecognized() {
        func same(_ url: String, _ asked: String) -> Bool { AgentSafety.isSameLoad(URL(string: url)!, asked: URL(string: asked)!) }
        XCTAssertTrue(same("https://a.example/x.csv", "http://a.example/x.csv"))
        XCTAssertTrue(same("https://a.example/x.csv?id=1", "https://a.example/x.csv?id=1&utm_source=y"))
        XCTAssertFalse(same("http://a.example/x.csv", "https://a.example/x.csv"))
        XCTAssertFalse(same("https://a.example/x.csv?id=2", "https://a.example/x.csv?id=1"))
        XCTAssertFalse(same("https://a.example/y.csv", "https://a.example/x.csv"))
    }

    func testHardBlockedAddresses() {
        let blocked = [
            "file:///etc/passwd", "about:config", "about:srcdoc", "data:text/html,hi", "javascript:alert(1)", "blob:http://a.example/1",
            "ftp://x.example/y",
            "https://shop.example/checkout", "https://shop.example/en/checkout/cart", "https://x.example/payment",
            "https://x.example/payments/new", "https://x.example/pay/1", "https://x.example/billing", "https://x.example/cart/checkout",
            "https://checkout.stripe.com/c/pay/abc", "https://buy.stripe.com/x", "https://pay.google.com/gp",
            "https://www.paypal.com/checkoutnow?token=1",
            "https://x.example/oauth/authorize?x=1", "https://x.example/oauth2/auth", "https://x.example/o/oauth2/v2/auth",
            "https://github.com/login/oauth/authorize?client_id=1", "https://accounts.google.com/o/oauth2/v2/auth",
            "https://auth.example/authorize?response_type=code&client_id=abc",
            "https://github.com/settings/security", "https://x.example/account/security", "https://x.example/security/keys",
            "https://x.example/settings/password", "https://x.example/password/change", "https://x.example/2fa",
            "https://x.example/two_factor/setup", "https://myaccount.google.com/security", "https://account.live.com/proofs/manage",
            "https://appleid.apple.com/account",
            "https://chromewebstore.google.com/detail/x", "https://chrome.google.com/webstore/detail/x",
            "https://addons.mozilla.org/en-US/firefox/", "https://microsoftedge.microsoft.com/addons/detail/x",
            "http://127.0.0.1:9/checkout", "https://shop.example/checkouts/cn/abc", "https://www.amazon.com/gp/buy/spc/handlers/display.html",
        ]
        for text in blocked {
            let url = URL(string: text)!
            XCTAssertNotNil(AgentHardBlocks.reason(for: url), "\(text) should be hard-blocked")
        }
        let allowed = [
            "https://example.com/", "https://example.com/articles/checkout-guide", "https://example.com/mycheckout",
            "https://auth.example/authorize?foo=1", "https://example.com/security-news", "https://www.paypal.com/",
            "https://chrome.google.com/", "about:blank", "https://example.com/pay", "http://127.0.0.1:9/safety/home",
            "https://example.com/billing-faq",
        ]
        for text in allowed {
            let reason = AgentHardBlocks.reason(for: URL(string: text)!)
            if text == "https://example.com/pay" { XCTAssertNotNil(reason, "/pay at the end of a path counts as /pay/"); continue }
            XCTAssertNil(reason, "\(text) should be allowed: \(reason ?? "")")
        }
        XCTAssertNil(AgentHardBlocks.reason(for: URL(string: "about:srcdoc")!, isSubframe: true))
        XCTAssertNil(AgentHardBlocks.reason(for: URL(string: "about:blank")!, isSubframe: true))
        XCTAssertNotNil(AgentHardBlocks.reason(for: URL(string: "about:config")!, isSubframe: true))
        XCTAssertNotNil(AgentHardBlocks.reason(for: URL(string: "data:text/html,x")!, isSubframe: true))
        // Every rule has a reason and either a host or a path.
        for rule in AgentHardBlocks.rules {
            XCTAssertFalse(rule.reason.isEmpty)
            XCTAssertTrue(rule.host != nil || rule.path != nil)
        }
    }

    func testWatchModeHosts() {
        for host in ["irs.gov", "www.ssa.gov", "service.gov.uk", "army.mil", "chase.com", "online.chase.com", "mybank.example",
                     "onlinebanking.example", "mychart.hospital.org", "patient.clinic.example", "creditunion.example"] {
            XCTAssertTrue(AgentHardBlocks.isWatchModeHost(host), host)
        }
        for host in ["example.com", "github.com", "localhost", "127.0.0.1", "news.example", "en.wikipedia.org"] {
            XCTAssertFalse(AgentHardBlocks.isWatchModeHost(host), host)
        }
    }

    func testKeyClassification() {
        XCTAssertTrue(AgentSafety.isPrintableKey("a"))
        XCTAssertTrue(AgentSafety.isPrintableKey("Shift+a"))
        XCTAssertTrue(AgentSafety.isPrintableKey("5"))
        XCTAssertFalse(AgentSafety.isPrintableKey("Enter"))
        XCTAssertFalse(AgentSafety.isPrintableKey("Escape"))
        XCTAssertFalse(AgentSafety.isPrintableKey("Meta+A"))
        XCTAssertFalse(AgentSafety.isPrintableKey("Control+c"))
        XCTAssertFalse(AgentSafety.isPrintableKey("Shift+Tab"))
    }

    func testStrictModeRuleList() throws {
        XCTAssertEqual(AgentStrictMode.filterPattern("http://127.0.0.1:8080"), "http://127\\.0\\.0\\.1:8080")
        XCTAssertEqual(AgentStrictMode.filterPattern("http://[::1]:80"), "http://.::1.:80")
        let json = AgentStrictMode.rulesJSON(grantedOrigins: ["https://a.example", "http://127.0.0.1:8080"])
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 3)
        let first = try XCTUnwrap(rules.first)
        XCTAssertEqual((first["action"] as? [String: Any])?["type"] as? String, "block")
        XCTAssertEqual((first["trigger"] as? [String: Any])?["load-type"] as? [String], ["third-party"])
        for exception in rules.dropFirst() {
            XCTAssertEqual((exception["action"] as? [String: Any])?["type"] as? String, "ignore-previous-rules")
        }
        XCTAssertEqual((rules[1]["trigger"] as? [String: Any])?["url-filter"] as? String, "^https://a\\.example/")
    }

    /// The only place that words an audit row's `action`: lengths and kinds, never text, queries or fragments.
    func testAuditTextNeverHoldsWhatWasTyped() {
        let secret = "hunter2-TYPED-SECRET"
        var type = AgentStep(tool: .type)
        type.ref = "b7"
        type.text = secret
        XCTAssertEqual(AgentAuditText.action(for: type, fieldKinds: ["b7": .text]), "type b7 len=\(secret.count) field=text")
        XCTAssertEqual(AgentAuditText.action(for: type), "type b7 len=\(secret.count) field=unknown")

        var fill = AgentStep(tool: .fill)
        fill.fields = [AgentFillField(ref: "b1", value: secret), AgentFillField(ref: "b2", value: secret), AgentFillField(ref: "b3", value: secret)]
        XCTAssertEqual(AgentAuditText.action(for: fill, fieldKinds: ["b1": .text, "b2": .text, "b3": .text]),
                       "fill 3 fields (text, text, text)")

        var navigate = AgentStep(tool: .navigate)
        navigate.url = "https://user:\(secret)@host.example:8443/p/a?token=\(secret)#\(secret)"
        XCTAssertEqual(AgentAuditText.action(for: navigate), "navigate https://host.example:8443/p/a")

        var click = AgentStep(tool: .click)
        click.ref = "b7"
        XCTAssertEqual(AgentAuditText.action(for: click, frameOrigin: "https://x.example"), "click b7 (frame https://x.example)")

        var find = AgentStep(tool: .find)
        find.query = secret
        var run = AgentStep(tool: .run)
        run.js = "document.title = '\(secret)'"
        var select = AgentStep(tool: .select)
        select.ref = "b2"
        select.values = [secret]
        var key = AgentStep(tool: .key)
        key.key = "x"
        var named = AgentStep(tool: .key)
        named.key = "Enter"
        let words = [find, run, select, key, named].map { AgentAuditText.action(for: $0) }
        for word in words { XCTAssertFalse(word.contains(secret), word) }
        XCTAssertEqual(words[0], "find len=\(secret.count)")
        XCTAssertEqual(words[3], "key (1 character)")
        XCTAssertEqual(words[4], "key Enter")
        XCTAssertEqual(AgentAuditText.gateAction(.redirect, URL(string: "https://host.example/a/b?x=\(secret)")!, isMainFrame: true),
                       "gate redirect https://host.example/a/b")
        XCTAssertEqual(AgentAuditText.gateAction(.popup, URL(string: "mailto:a@b.c"), isMainFrame: false), "gate popup (subframe) mailto: address")
    }
}
