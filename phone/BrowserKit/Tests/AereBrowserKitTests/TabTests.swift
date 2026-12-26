import Foundation
import Testing
@testable import AereBrowserKit

/// What the menus do with tabs, folders and Spaces (`PhoneTabs`).
@MainActor struct TabTests {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).example.com/")! }

    @Test func aTabMovesToAnotherSpace() throws {
        var sidebar = PhoneSidebar()
        let home = sidebar.current, work = sidebar.makeSpace()
        let old = sidebar.open(url("old"))
        sidebar.pin(old)
        let there = sidebar.open(url("there"))
        sidebar.go(to: home)
        let one = sidebar.open(url("one")), two = sidebar.open(url("two")), pinned = sidebar.open(url("pinned")), star = sidebar.open(url("star"))
        sidebar.pin(pinned)
        sidebar.moveToNewFolder(pinned)
        sidebar.moveToNewFolder(one)
        sidebar.favorite(star)
        sidebar.show(two)
        #expect(sidebar.otherSpaces(for: sidebar[two]!).map(\.id) == [work])
        sidebar.move(two, toSpace: work)
        #expect(sidebar.today(in: work).map(\.id) == [two, there])
        #expect(sidebar.space(home)?.selected == nil)
        sidebar.move(one, toSpace: work)
        #expect(sidebar[one]?.parent == nil)
        #expect(!sidebar.items.contains { $0.kind == .folder && $0.section == .today }, "its folder was only there for it")
        sidebar.move(pinned, toSpace: work)
        #expect(sidebar.pinned(in: work).map(\.id) == [pinned, old])
        sidebar.move(star, toSpace: work)
        #expect(sidebar[star]?.section == .today && sidebar[star]?.space == work)
        #expect(sidebar.today(in: work).map(\.id) == [star, one, two, there])
        sidebar.move(two, toSpace: UUID())
        #expect(sidebar[two]?.space == work)
        sidebar.openPrivate()
        let secret = sidebar.open(url("secret"))
        #expect(sidebar.otherSpaces(for: sidebar[secret]!).isEmpty)
        #expect(!sidebar.otherSpaces(for: sidebar[two]!).contains { sidebar.isPrivate(space: $0.id) })
        #expect(sidebar.isSound)
    }

    @Test func aTabIsThereTwice() throws {
        var sidebar = PhoneSidebar()
        let last = sidebar.open(url("last")), first = sidebar.open(url("first"), title: "First")
        let folder = sidebar.moveToNewFolder(first)!
        let copy = sidebar.duplicate(first)!
        #expect(sidebar.today(in: sidebar.current, folder: folder).map(\.id) == [first, copy])
        #expect(sidebar[copy]?.shownTitle == "First" && sidebar.selected?.id == copy)
        sidebar.pin(last)
        sidebar.moved(last, to: url("elsewhere"), title: "Elsewhere")
        let page = sidebar.duplicate(last)!
        #expect(sidebar[page]?.section == .today && sidebar[page]?.url == url("elsewhere"), "the page that is there, not the pinned one")
        #expect(sidebar[last]?.section == .pinned)
        let empty = sidebar.open(nil), none = sidebar.duplicate(empty)
        #expect(none == nil)
    }

    @Test func aFolderInAFolder() throws {
        var sidebar = PhoneSidebar()
        let tab = sidebar.open(url("a"))
        let today = sidebar.moveToNewFolder(tab)!
        let none = sidebar.makeFolder(inside: today)
        #expect(!sidebar.canHoldFolder(sidebar[today]!) && none == nil)
        let outer = sidebar.makeFolder("Outer", in: sidebar.current)!, inner = sidebar.makeFolder(inside: outer)!
        #expect(sidebar.pinned(in: sidebar.current, folder: outer).map(\.id) == [inner])
        #expect(sidebar.syncEntities().first { $0.id == inner.uuidString }?["parent"] == outer.uuidString)
    }

    @Test func aSpaceWithItsOwnSignIns() throws {
        var sidebar = PhoneSidebar()
        let first = sidebar.profiles[0].id, own = sidebar.makeSpaceWithProfile()
        let profile = try #require(sidebar.space(own)?.profile)
        #expect(profile != first && sidebar.isSound)
        sidebar.renameSpace(own, to: "Studio")
        sidebar.nameProfile(asSpace: own)
        #expect(sidebar.profile(profile)?.name == "Studio")
        let same = sidebar.makeSpace(profile: first)
        #expect(sidebar.space(same)?.profile == first)
        sidebar.renameSpace(same, to: "Other")
        sidebar.nameProfile(asSpace: same)
        #expect(sidebar.profile(first)?.name == "Personal", "it is not only this Space\u{2019}s")
        sidebar.openPrivate()
        #expect(sidebar.keptProfiles.map(\.id) == [first, profile])
    }

    @Test func whatOtherDevicesAreOffered() {
        func address(_ text: String) -> String? { PhoneHandoff.address(URL(string: text))?.absoluteString }
        #expect(address("https://example.com/a?b=c#d") == "https://example.com/a?b=c#d")
        #expect(address("https://me:secret@example.com/") == "https://example.com/")
        for own in ["http://192.168.1.1/", "http://localhost:3000/", "http://printer/", "http://nas.local/", "file:///etc/hosts", "about:blank", "http://[::1]/"] { #expect(address(own) == nil, "\(own)") }
    }
}
