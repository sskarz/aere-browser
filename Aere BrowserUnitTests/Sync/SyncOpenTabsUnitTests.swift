@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// What is open on one Mac, as a list on another (docs/features/sync-design.md, "Open tabs"). The rules of when it is sent are in
/// `OpenTabsTests` of phone/BrowserKit, which the phone shares.
final class SyncOpenTabsUnitTests: SyncMacsTestCase {
    @discardableResult
    private func open(_ page: String, on mac: SyncMac, in space: Space? = nil) -> SidebarItem {
        mac.workspace.openTab(url: URL(string: "https://\(page).example/")!, in: space ?? mac.home, after: nil, load: false)
    }

    /// Everybody's clock goes on, and what waited is sent.
    private func later(_ seconds: TimeInterval = 130) {
        rounds(1)
        macs.forEach { $0.clockError += seconds }
        rounds(2)
    }

    private func hosts(_ mac: SyncMac, of name: String) -> [String] {
        mac.center.others.first { $0.name == name }?.tabs.compactMap { $0.url.host?.replacingOccurrences(of: ".example", with: "") }.sorted() ?? []
    }

    func testWhatIsOpenOnOneMacIsAListOnTheOther() async throws {
        let (a, b) = try await pair()
        let work = try a.workspace.createSpace(name: "Work", theme: SpaceTheme.allCases[2], profileID: a.home.profileID)
        let bread = open("bread", on: a), agents = open("robot", on: a)
        open("tickets", on: a, in: work)
        open("soup", on: b)
        a.pin("pinned")
        a.center.agentTabs = { [agents.id] }
        let here = b.workspace.items.count
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["bread", "tickets"])
        XCTAssertEqual(hosts(a, of: "Mac mini"), ["soup"])
        XCTAssertEqual(b.workspace.items.count, here + 1, "only the pinned one came")
        let far = b.center.others
        XCTAssertEqual(far.open(in: b.home.id.uuidString, of: b.workspace.visibleSpaces.map(\.id.uuidString)).first?.tabs.map(\.url.host), ["bread.example"])
        XCTAssertEqual(far.first?.tabs.first { $0.url.host == "tickets.example" }?.space, b.space("Work")?.id.uuidString, "this Mac's id of the Space")

        a.workspace.closeItem(bread.id)
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["tickets"])
        XCTAssertNotNil(b.item("soup"))
    }

    func testSharingNoneTakesTheListBackAndShowsNone() async throws {
        let (a, b) = try await pair()
        open("bread", on: a)
        open("soup", on: b)
        later()
        a.center.setSharesTabs(false)
        rounds(2)
        XCTAssertEqual(a.center.others, [])
        XCTAssertEqual(b.center.others, [])
        try await a.relaunch()
        later()
        XCTAssertFalse(a.center.sharesTabs)
        XCTAssertEqual(b.center.others, [])
        a.center.setSharesTabs(true)
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["bread"])
        XCTAssertEqual(hosts(a, of: "Mac mini"), ["soup"])
        // Off and on again keeps the choice.
        a.center.setSharesTabs(false)
        await a.center.turnOff()
        XCTAssertFalse(a.center.sharesTabs)
        try await a.turnOn()
        later()
        XCTAssertFalse(a.center.sharesTabs)
        XCTAssertEqual(b.center.others, [])
    }

    func testAMacThatLeavesTakesItsListAlong() async throws {
        let (a, b) = try await pair()
        open("bread", on: a)
        open("soup", on: b)
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["bread"])
        await a.center.turnOff()
        rounds(2)
        XCTAssertEqual(a.center.others, [])
        XCTAssertEqual(b.center.others, [])
        XCTAssertNotNil(a.item("bread"))
        let left = cloud.changes(since: 0).records.compactMap(\.payload).flatMap(\.fields.values).compactMap(\.value)
        XCTAssertFalse(left.contains { $0.contains("bread.example") }, "nothing of it stays in iCloud")

        try await a.turnOn()
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["bread"])
        b.center.remove(mac: a.center.macID)
        XCTAssertEqual(b.center.others, [])
        rounds(2)
        XCTAssertFalse(a.center.isOn)
        XCTAssertEqual(a.center.others, [])
        XCTAssertNotNil(a.item("bread"))
    }

    /// A Mac nobody used for a month isn't shown any more; it is again when it comes back.
    func testAMacThatIsAwayForLongGoesAndComesBack() async throws {
        let (a, b) = try await pair()
        open("bread", on: a)
        later()
        b.clockError += 31 * 24 * 3600
        b.sync()
        XCTAssertEqual(b.center.others, [])
        a.clockError = b.clockError
        later()
        XCTAssertEqual(hosts(b, of: "MacBook Pro"), ["bread"])
    }
}
