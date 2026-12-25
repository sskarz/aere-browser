import Foundation
import Testing
@testable import AereBrowserKit

struct PagesTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func aLinkToAnotherSiteOpensOverAPinnedTab() {
        let mail = url("https://mail.example.com/inbox")
        #expect(PhoneFold.opens(url("https://news.org/1"), from: mail, home: mail))
        #expect(!PhoneFold.opens(url("https://docs.example.com/1"), from: mail, home: mail), "the same site")
        #expect(!PhoneFold.opens(url("https://mail.example.com/2"), from: url("https://login.other.net/"), home: mail), "back home")
        #expect(PhoneFold.opens(url("https://b.github.io/"), from: url("https://a.github.io/"), home: nil))
        for other in ["mailto:a@b.c", "about:blank", "blob:https://news.org/1", "javascript:void(0)"] { #expect(!PhoneFold.opens(url(other), from: mail, home: mail)) }
        #expect(!PhoneFold.opens(nil, from: mail, home: mail) && !PhoneFold.opens(mail, from: nil, home: nil))
    }

    @Test func aSignInComesBack() {
        let app = url("https://app.example.com/"), link = url("https://accounts.id.net/auth?redirect_uri=https%3A%2F%2Fwww.example.com%2Fdone&x=1")
        let sites = PhoneFold.returns(of: link, to: [app, nil])
        #expect(sites == ["example.com"] && PhoneFold.isReturn(url("https://example.com/done?code=1"), to: sites) && !PhoneFold.isReturn(link, to: sites) && !PhoneFold.isReturn(nil, to: sites))
        #expect(PhoneFold.returns(of: url("https://accounts.id.net/auth"), to: [app]).isEmpty)
        #expect(PhoneFold.returns(of: url("https://example.com/?next=https://example.com/"), to: [app]).isEmpty)
    }

    @Test func twoPages() throws {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(PhonePair(left: a, right: a) == nil)
        var pair = try #require(PhonePair(left: a, right: b))
        #expect(pair.has(a) && !pair.has(c) && pair.other(than: a) == b && pair.other(than: b) == a)
        #expect(pair.letGo(at: 0.43) == nil && pair.cut == 0.4)
        #expect(pair.letGo(at: 0.1) == b && pair.letGo(at: 0.95) == a)
        pair.put(c, onLeft: true)
        #expect(pair.left == c && pair.right == b)
        pair.put(c, onLeft: false)
        #expect(pair.left == b && pair.right == c, "they change places")
        pair.put(c, onLeft: false)
        #expect(pair.left == b && pair.right == c)
    }

    @Test func aPageKeepsItsCard() {
        let a = UUID(), b = UUID(), c = UUID()
        var cards = PhoneCards()
        cards.arrange([a])
        let first = cards.card(of: a)
        cards.arrange([c])
        #expect(cards.card(of: c) == first, "another tab is in the same place")
        cards.arrange([c, b])
        #expect(cards.card(of: c) == first && cards.card(of: b) == 1 - first)
        cards.arrange([b, c])
        #expect(cards.card(of: c) == first, "only the person is in the other one")
        cards.arrange([b])
        #expect(cards.card(of: b) == 1 - first)
        cards.arrange([a])
        #expect(cards.card(of: a) == 1 - first)
        cards.arrange([c, a])
        #expect(cards.card(of: a) == 1 - first && cards.card(of: c) == first, "put beside it, and the person is in the new one")
        cards.arrange([])
        #expect(cards.card(of: nil) == first)
    }

    @Test func whatLiesOverAPinnedTabGoesBackToIt() throws {
        var sidebar = PhoneSidebar()
        let home = sidebar.current, pinned = sidebar.open(url("https://mail.example.com/")), other = sidebar.open(url("https://other.org/"))
        sidebar.pin(pinned)
        let top = sidebar.open(url("https://news.org/"))
        #expect(sidebar.isTogether(try #require(sidebar[top]), try #require(sidebar[pinned])))
        let space = sidebar.makeSpace()
        #expect(sidebar.current == space)
        sidebar.close(top, over: pinned)
        #expect(sidebar[top] == nil && sidebar.space(home)?.selected == pinned && sidebar.current == space, "also in a Space that isn't on screen")
        let far = sidebar.open(url("https://far.org/"))
        #expect(!sidebar.isTogether(try #require(sidebar[far]), try #require(sidebar[pinned])))
        sidebar.show(other)
        sidebar.delete(pinned)
        #expect(sidebar.space.selected == other)
    }
}
