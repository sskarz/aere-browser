@testable import Aere_Browser
import AppKit
import XCTest

/// Bug class: a state dump that is wrong (agents and failure reports would be misled) or that gives a private window away.
@MainActor
final class StateDumpE2ETests: AereE2ETestCase {
    func testTheDumpSaysWhatIsOpenAndLeavesPrivateWindowsOut() async throws {
        let browser = try browser
        let sleeping = try await openTabAndWait(fixtureURL("/page-b")).id
        let pinned = try await openTabAndWait(fixtureURL("/page-a")).id
        browser.workspace.pin(pinned)
        let note = try XCTUnwrap(browser.workspace.newNote(in: browser.currentSpace)).id
        browser.workspace.updateNote(note, document: NoteDocument(blocks: [.init(runs: [.init(text: "Shopping")]), .init(runs: [.init(text: "a secret line")])]))
        browser.workspace.hibernationSweep(now: Date().addingTimeInterval(3600))
        let slept = await waitUntil(timeout: 5) { browser.workspace.items[sleeping]?.tab?.isLoaded != true }
        XCTAssertTrue(slept)
        let incognito = AereAppController.shared.openIncognitoWindow()
        incognito.openTab(url: fixtureURL("/page-c"))

        let windows = AereAppController.shared.orderedBrowserControllers
        let json = StateDump.json(windows: windows, workspace: AereAppController.shared.workspace)
        let report = try JSONDecoder().decode(StateDump.Report.self, from: json)
        XCTAssertEqual(report.privateWindows, 1)
        XCTAssertEqual(report.windows.map(\.selected), [pinned])
        XCTAssertEqual(report.windows.map(\.shown), [[pinned]])
        let shown = try XCTUnwrap(report.items.first { $0.id == pinned })
        XCTAssertEqual(shown.section, "pinned")
        XCTAssertEqual(shown.page, fixtureURL("/page-a").absoluteString)
        XCTAssertTrue(shown.isLoaded)
        let asleep = try XCTUnwrap(report.items.first { $0.id == sleeping })
        XCTAssertFalse(asleep.isLoaded)
        XCTAssertNil(asleep.page)
        XCTAssertEqual(asleep.url, fixtureURL("/page-b").absoluteString)
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(text.contains("/page-c"), "A private tab is in the dump")
        XCTAssertFalse(text.contains("a secret line"), "A note's text is in the dump")
        XCTAssertFalse(text.contains("Shopping"), "A note's title is its first line")
    }
}
