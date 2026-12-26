import Foundation
import Testing
@testable import AereBrowserKit

/// What Spotlight finds, and what a Focus does.
@MainActor struct FindingTests {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).example.com/")! }

    @Test func pinnedTabsFavoritesAndNotesAreFound() throws {
        var bar = PhoneSidebar(), shelf = PhoneShelf()
        bar.renameSpace(bar.current, to: "Garden")
        let profile = bar.space.profile, pin = bar.open(url("www.roses"), title: "Roses"), star = bar.open(url("herbs"), title: "Herbs"), note = UUID()
        bar.pin(pin)
        bar.favorite(star)
        bar.open(url("weather"), title: "Weather")
        shelf.write(NoteDocument.fromPlainText("Seeds\nsecret words").encoded(), to: note, profile: profile)
        shelf.write(NoteDocument.fromPlainText("Of a profile that is gone").encoded(), to: UUID(), profile: UUID())
        bar.openPrivate()
        bar.open(url("private"))
        let found = PhoneFinding.all(of: bar, shelf)
        #expect(Set(found.map(\.title)) == ["Roses", "Herbs", "Seeds"])
        #expect(!found.contains { "\($0)".contains("secret") || "\($0)".contains("private.") })
        let roses = try #require(found.first { $0.title == "Roses" }), key = PhoneFinding.parse(roses.id)
        #expect(key?.kind == .pinned && key?.item == pin && roses.detail.hasSuffix(" \u{00B7} Garden") && roses.url == url("www.roses"))
        #expect(found.first { $0.title == "Herbs" }?.detail.hasSuffix("Favorite") == true)
        for wrong in ["", "aere/x/pinned/y", "aere/\(profile)/folder/\(pin)", "aere/\(profile)/pinned", "other/\(profile)/pinned/\(pin)"] { #expect(PhoneFinding.parse(wrong) == nil) }

        // Only what is different is told.
        let old = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        bar.rename(pin, to: "My roses")
        bar.unpin(star)
        let new = PhoneFinding.changes(from: old, to: PhoneFinding.all(of: bar, shelf))
        #expect(new.changed.map(\.title) == ["My roses"] && new.gone.count == 1 && PhoneFinding.parse(new.gone[0])?.item == star)
        #expect(PhoneFinding.changes(from: old, to: found) == ([], []))
    }

    /// Bug class: a page that is only on its way changes the name of a pinned tab all the time, but not where it is pinned.
    @Test func aPinnedTabIsFoundWhereItIsPinned() throws {
        var bar = PhoneSidebar()
        let pin = bar.open(url("roses"), title: "Roses")
        bar.pin(pin)
        bar.moved(pin, to: URL(string: "https://roses.example.com/pruning")!, title: "Pruning")
        let found = PhoneFinding.all(of: bar, PhoneShelf())
        #expect(found.map(\.url) == [url("roses")] && found.map(\.title) == ["Roses"])
    }

    @Test func aFocusShowsItsSpaceAndGoesBack() {
        var bar = PhoneSidebar()
        let home = bar.current, work = bar.makeSpace(), other = bar.makeSpace()
        bar.go(to: home)
        var focus = bar.follow(focus: work, after: nil)
        #expect(bar.current == work && focus != nil)
        // It says so again after a restart, and another one follows it.
        focus = bar.follow(focus: work, after: focus)
        focus = bar.follow(focus: other, after: focus)
        #expect(bar.current == other)
        focus = bar.follow(focus: nil, after: focus)
        #expect(bar.current == home && focus == nil)
        // Who went somewhere else stays there.
        focus = bar.follow(focus: work, after: nil)
        bar.go(to: other)
        focus = bar.follow(focus: nil, after: focus)
        #expect(bar.current == other && focus == nil)
        // One that is over already, a Space that is gone, and one that goes meanwhile.
        #expect(bar.follow(focus: nil, after: nil) == nil && bar.follow(focus: UUID(), after: nil) == nil && bar.current == other)
        focus = bar.follow(focus: work, after: nil)
        bar.deleteSpace(other)
        focus = bar.follow(focus: nil, after: focus)
        #expect(bar.current == work && bar.isSound)
    }

    @Test func aFocusLeavesPrivateTabsAlone() {
        var bar = PhoneSidebar()
        let home = bar.current, work = bar.makeSpace()
        bar.go(to: home)
        bar.openPrivate()
        let hidden = bar.current, focus = bar.follow(focus: work, after: nil)
        #expect(bar.current == hidden && bar.keptSpace.id == work)
        #expect(bar.follow(focus: hidden, after: nil) == nil)
        _ = bar.follow(focus: nil, after: focus)
        #expect(bar.current == hidden && bar.keptSpace.id == home)
    }
}
