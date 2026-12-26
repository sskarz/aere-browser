import Foundation
import Testing
@testable import AereBrowserKit

struct PartsTests {
    private let page = URL(string: "https://News.example.com/a%20b/c?x=1")!, other = URL(string: "https://news.example.com/other")!
    private func part(_ selector: String, _ path: String? = nil, frees: Bool = false) -> PhonePart { PhonePart(["selector": selector, "path": path as Any, "frees": frees])! }

    @Test func hiddenOnThePageOrTheWholeSite() {
        var parts = PhoneParts()
        #expect(parts.script(for: page) == nil && !parts.hasAny(on: page))
        parts.hide(part("#promo > p", "/a%20b/c"), on: page)
        #expect(parts.hasAny(on: page) && !parts.hasAny(on: other))
        parts.hide(part("#bar", frees: true), on: page)
        #expect(parts.hasAny(on: other) && parts.of(other).count == 2 && parts.of(URL(string: "https://example.com/")).isEmpty)
        parts.hide(part("#bar", frees: true), on: other)
        #expect(parts.of(page).count == 2, "not twice")
        parts.show(part("#bar", frees: true), on: page)
        parts.show(part("#promo > p", "/a%20b/c"), on: page)
        #expect(parts == PhoneParts())
        parts.hide(part("p"), on: URL(string: "about:blank"))
        #expect(parts == PhoneParts())
    }

    @Test func whatAPageSaysIsChecked() {
        for news: Any in ["x", ["selector": ""], ["selector": 3], ["selector": String(repeating: "a", count: 1001)], ["path": "/"], ["selector": "a", "path": String(repeating: "/", count: 2001)]] { #expect(PhonePart(news) == nil) }
        #expect(PhonePart(nil) == nil && PhonePart(["selector": "a", "path": NSNull()])?.path == nil)
    }

    @Test func aSiteKeepsTheNewestAndCanBeForgotten() throws {
        var parts = PhoneParts()
        for number in 0..<130 { parts.hide(part("#n\(number)"), on: page) }
        #expect(parts.of(page).count == 100 && parts.of(page).last?.selector == "#n129")
        #expect(try JSONDecoder().decode(PhoneParts.self, from: JSONEncoder().encode(parts)) == parts)
        parts.forget { $0 == "news.example.com" }
        #expect(parts == PhoneParts())
    }

    @Test func aStrangeSelectorStaysText() throws {
        var parts = PhoneParts()
        parts.hide(part("a[b=\"</script>\"]\n'"), on: page)
        let script = try #require(parts.script(for: page))
        #expect(script.hasPrefix("window.aereParts?.write([{") && !script.contains("\n"))
    }
}
