import Foundation
import Testing
@testable import AereBrowserKit

/// A Space or folder as a file, and back.
@MainActor struct ShareTests {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).example.com/")! }

    /// One Space with a nested folder and a tab beside it, and in Today a folder and a tab.
    private func garden() throws -> PhoneSidebar {
        var bar = PhoneSidebar()
        bar.renameSpace(bar.current, to: "Garden / 1")
        bar.paintSpace(bar.current, .moss)
        bar.setIcon("leaf", ofSpace: bar.current)
        let beds = bar.makeFolder("Beds", in: bar.current), outer = try #require(beds), north = bar.makeFolder("North", inside: outer), inner = try #require(north)
        bar.pin(bar.open(url("roses"), title: "Roses"), folder: inner)
        bar.pin(bar.open(url("herbs"), title: "Herbs"), folder: outer)
        bar.pin(bar.open(url("shop"), title: "Shop"))
        bar.open(url("weather"), title: "Weather")
        _ = bar.moveToNewFolder(bar.open(url("news"), title: "News <b>&"), "Reading")
        return bar
    }

    private func written(_ share: PhoneShare) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
        try Data(share.page.utf8).write(to: file)
        return file
    }

    /// Names and addresses as an outline.
    private func outline(_ bar: PhoneSidebar, _ section: PhoneItem.Section, in space: UUID, folder: UUID? = nil, depth: Int = 0) -> [String] {
        var lines: [String] = []
        for item in bar.items where item.section == section && item.space == space && item.parent == folder {
            lines.append(String(repeating: " ", count: depth) + [item.shownTitle, item.url?.host()].compactMap { $0 }.joined(separator: " "))
            if item.kind == .folder { lines += outline(bar, section, in: space, folder: item.id, depth: depth + 1) }
        }
        return lines
    }

    @Test func aSpaceGoesIntoAFileAndComesBack() throws {
        let bar = try garden(), share = try #require(bar.share(space: bar.current))
        #expect(share.count == 5 && share.left == 0 && share.isSpace && share.fileName == "Garden - 1")
        let read = try PhoneShare.read(written(share)).get()
        #expect(read == share)
        var other = PhoneSidebar()
        let home = other.current
        other.add(read)
        #expect(other.current != home && other.spaces.count == 2 && other.isSound)
        #expect(other.space.name == "Garden / 1" && other.space.icon == bar.space.icon && other.space.color == bar.space.color && other.space.theme == bar.space.theme)
        #expect(outline(other, .pinned, in: other.current) == outline(bar, .pinned, in: bar.current))
        #expect(outline(other, .today, in: other.current) == outline(bar, .today, in: bar.current))
        #expect(outline(other, .pinned, in: other.current) == ["Beds", " North", "  Roses roses.example.com", " Herbs herbs.example.com", "Shop shop.example.com"])
        // Once more is another one.
        other.add(read)
        #expect(other.space.name == "Garden / 1 2" && other.isSound)
        #expect(share.links.split(separator: "\n").count == 5)
        #expect(share.markdown.contains("- Beds\n  - North\n    - [Roses](https://roses.example.com/)"))
        #expect(!share.page.contains("<b>&"))
    }

    @Test func aFolderGoesIntoAFileAndComesBack() throws {
        let bar = try garden(), folder = try #require(bar.items.first { $0.name == nil && $0.shownTitle == "Beds" }?.id)
        let share = try #require(bar.share(folder: folder))
        #expect(share.isFolder && share.count == 2)
        var same = bar
        same.add(try PhoneShare.read(written(share)).get())
        #expect(outline(same, .pinned, in: same.current).suffix(4) == ["Beds 2", " North", "  Roses roses.example.com", " Herbs herbs.example.com"])
        #expect(same.isSound && same.current == bar.current)
        let today = try #require(bar.items.first { $0.kind == .folder && $0.section == .today }?.id)
        #expect(bar.share(folder: today)?.count == 1)
    }

    @Test func whatIsPrivateOrOfAFeedIsNotInIt() throws {
        var bar = try garden()
        let before = bar.share(space: bar.current)?.count, garden = bar.current
        let feed = bar.makeFolder("Feed", in: bar.current), id = try #require(feed), place = try #require(bar.items.firstIndex { $0.id == id })
        bar.items[place].feed = PhoneFeed(address: url("feed"))
        bar.items.append(PhoneItem(id: UUID(), kind: .tab, section: .pinned, space: bar.current, parent: id, url: url("entry"), title: "Entry", used: Date()))
        #expect(bar.share(space: bar.current)?.count == before && bar.share(folder: id) == nil)
        bar.openPrivate()
        bar.open(url("secret"))
        #expect(bar.share(space: bar.current) == nil)
        #expect(bar.share(space: garden)?.links.contains("secret") == false)
        // What is added while private tabs are up isn't one of them.
        let shared = bar.share(space: garden)
        bar.add(try #require(shared))
        #expect(!bar.isPrivate && bar.space.name.hasPrefix("Garden"))
        // An empty one, and one with nothing but a page of this phone.
        var empty = PhoneSidebar()
        #expect(empty.share(space: empty.current) == nil)
        empty.open(URL(string: "about:blank"))
        #expect(empty.share(space: empty.current) == nil)
    }

    @Test func aBigSpaceIsCutToWhatAFileMayHave() throws {
        var bar = PhoneSidebar()
        for number in 0..<620 { bar.open(url("page\(number)"), behind: true) }
        let share = try #require(bar.share(space: bar.current))
        #expect(share.count == 500 && share.left == 120)
        #expect(try PhoneShare.read(written(share)).get().count == 500)
    }

    /// A file from anybody: nothing but names and web addresses comes out of it.
    @Test func strangeFilesAreTurnedAway() throws {
        func file(_ text: String) throws -> URL {
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
            try Data(text.utf8).write(to: file)
            return file
        }
        func payload(_ text: String) -> String { SharedSpaceCodec.tagOpen + text + SharedSpaceCodec.tagClose }
        for text in ["", "<html>", payload("{"), payload("{}"), payload(#"{"format":"aere-space","version":2,"name":"x"}"#), payload(#"{"format":"aere-space","version":1,"name":"x","pinned":[]}"#)] {
            guard case .failure = PhoneShare.read(try file(text)) else { Issue.record("taken: \(text)"); continue }
        }
        let share = try PhoneShare.read(file(payload(#"""
        {"format":"aere-space","version":1,"kind":"space","name":"\u202Eevil","icon":"sf:trash","theme":"neon","color":"x",
         "today":[{"title":"a","url":"javascript:alert(1)"},{"title":"b","url":"file:///etc/hosts"},{"title":"c","url":"https://me:pw@ok.example.com/"}]}
        """#))).get()
        #expect(share.count == 1 && share.skipped == 2 && share.name == "evil" && share.links == "https://ok.example.com/")
        var bar = PhoneSidebar()
        bar.add(share)
        #expect(bar.space.icon == nil && bar.isSound && bar.space.paint != nil)
        #expect(PhoneShare.read(URL(fileURLWithPath: "/dev/null")) == .failure(.init(words: SharedSpaceError.unreadable.message)))
        #expect(PhoneShare.canBe(URL(fileURLWithPath: "/a/b.HTML")) && !PhoneShare.canBe(url("a.html")))
    }

    /// A Split View from a Mac: its pages, in their order.
    @Test func aSplitViewBecomesTabs() throws {
        var bar = PhoneSidebar()
        let share = try #require(PhoneShare(SharedSpaceDocument(kind: .split, name: "Split View", today: [.tab("One", url("one")), .tab("Two", url("two"))])))
        bar.add(share)
        #expect(outline(bar, .today, in: bar.current) == ["One one.example.com", "Two two.example.com"] && bar.spaces.count == 1)
    }

    @Test func anAddedSpaceReachesTheOtherDevices() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other"), bar = try garden(), share = try #require(bar.share(space: bar.current))
        await phone.join()
        await other.join()
        phone.browser.change { $0.add(share) }
        await phone.sync()
        await other.sync()
        let there = try #require(other.browser.sidebar.spaces.first { $0.name == "Garden / 1" })
        #expect(outline(other.browser.sidebar, .pinned, in: there.id) == outline(bar, .pinned, in: bar.current))
        #expect(outline(other.browser.sidebar, .today, in: there.id).isEmpty)
    }

    @Test func aPinnedTabIsSharedAsItWasPinned() throws {
        var bar = PhoneSidebar()
        let pin = bar.open(URL(string: "https://mail.example.com/"), title: "Mail")
        bar.pin(pin)
        bar.moved(pin, to: URL(string: "https://mail.example.com/inbox/secret-thread?token=1")!, title: "Your test results")
        let share = try #require(bar.share(space: bar.current))
        #expect(share.links == "https://mail.example.com/", "\(share.links)")
        #expect(!share.markdown.contains("test results"), "\(share.markdown)")
    }
}
