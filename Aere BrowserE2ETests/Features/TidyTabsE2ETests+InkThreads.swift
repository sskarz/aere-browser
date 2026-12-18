//
//  TidyTabsE2ETests+InkThreads.swift
//  Aere BrowserE2ETests
//
//  (Ink Threads, 2026-12-18) Group Tabs shows its work: threads between the tabs the run finds belong together, inked
//  when the model names them, let go when the plan goes in (the new folders' names typed in, a tick beside "Today"),
//  untangled when nothing moves. "Today"'s underline is the ink trail while it works (motion only).
//

import AppKit
import XCTest
@testable import Aere_Browser

extension TidyTabsE2ETests {
    private func threads() throws -> TidyThreadsView { try browser.rootView.sidebar.tidyThreads }

    private func titles(_ ids: Set<UUID>) -> Set<String> { Set(ids.compactMap { ws.items[$0]?.title }) }

    /// Embedding clusters show as faint threads before the model names anything; the names ink them; the plan going in
    /// lets them go and every new folder's name is typed in; the threads tie exactly the tabs of one topic.
    func testInkThreadsFollowTheRunAndLetGoWhenItGoesIn() async throws {
        try await scenario("clusters, then names, then applied") {
            tidyFreshEmbeddings()
            try addTodayTabs()
            let controller = try browser
            let threads = try threads()
            XCTAssertTrue(threads.isHidden)
            fakeAI.setDelay(.milliseconds(900), for: .tidyName)
            fakeAI.setDelay(.milliseconds(900), for: .tidyRefine)
            controller.tidyToday()
            let found = await waitUntil(timeout: 5) { threads.threadCount == 3 }
            XCTAssertTrue(found, "Three clusters, three threads")
            XCTAssertEqual(threads.namedCount, 0, "Nothing is named before the model answers")
            XCTAssertFalse(threads.isHidden)
            XCTAssertEqual(threads.accessibilityValue() as? String, "3 found, 0 named")
            let tied = threads.shownThreads.map { titles($0.ids) }
            XCTAssertTrue(tied.contains(["Flights to Rome", "Kyoto hotel booking"]), "\(tied)")
            XCTAssertTrue(tied.contains(["Noodle recipe", "Weeknight dinner ideas"]), "\(tied)")
            XCTAssertTrue(tied.contains(["Swift docs: Observation", "Xcode release notes"]), "\(tied)")
            XCTAssertFalse(tied.contains { $0.contains("Cat pictures") }, "A tab with no match has no thread")
            let named = await waitUntil(timeout: 5) { threads.namedCount == 3 }
            XCTAssertTrue(named, "The naming answer inks every thread")
            XCTAssertEqual(threads.threadCount, 3, "Naming reuses the threads, it doesn't add new ones")
            XCTAssertEqual(Set(threads.shownThreads.compactMap(\.name)), ["Travel", "Cooking", "Swift Coding"])
            XCTAssertTrue(controller.tidy.isRunning)
            let done = await waitUntil(timeout: 5) { !controller.tidy.isRunning }
            XCTAssertTrue(done)
            XCTAssertEqual(controller.tidy.lastResult, .applied(groups: 3, grouped: 6))
            XCTAssertEqual(threads.threadCount, 0, "The threads let go when the plan goes in")
            XCTAssertEqual(threads.letGoCount, 1)
            XCTAssertEqual(threads.untangleCount, 0)
            XCTAssertTrue(threads.isHidden)
            let space = try controller.currentSpace
            let folders = Set(ws.todayTree(in: space, visibleOnly: false).map(\.item).filter { $0.kind == .folder }.map(\.id))
            let typed = await waitUntil(timeout: 3) { Set(threads.typedFolders) == folders }
            XCTAssertTrue(typed, "Every new folder's name is typed in: \(threads.typedFolders) vs \(folders)")
        }
    }

    /// Cancelling, a malformed answer and the model-only pipeline: threads untangle when nothing moves, and a group named
    /// without a cluster first draws straight in ink.
    func testInkThreadsUntangleWhenNothingMovesAndDrawInkedWithoutClusters() async throws {
        try await scenario("cancel untangles") {
            tidyFreshEmbeddings()
            try addTodayTabs()
            let controller = try browser
            let threads = try threads()
            let before = try todaySnapshot()
            fakeAI.setDelay(.seconds(5), for: .tidyName)
            controller.tidyToday()
            let found = await waitUntil(timeout: 5) { threads.threadCount == 3 }
            XCTAssertTrue(found)
            controller.cancelTidy()
            XCTAssertEqual(threads.threadCount, 0)
            XCTAssertEqual(threads.untangleCount, 1)
            XCTAssertTrue(threads.isHidden, "Without motion they go at once")
            XCTAssertEqual(try todaySnapshot(), before)
        }
        try await scenario("a malformed naming answer untangles") {
            tidyFreshEmbeddings()
            try addTodayTabs()
            let threads = try threads()
            fakeAI.respond(to: .tidyName, with: .json("oops"))
            let result = try await runTidy()
            XCTAssertEqual(result, .failed("malformedOutput"))
            XCTAssertEqual(threads.drawnCount, 3, "The clusters showed before the answer")
            XCTAssertEqual(threads.threadCount, 0)
            XCTAssertEqual(threads.untangleCount, 1)
            XCTAssertEqual(threads.letGoCount, 0)
            XCTAssertTrue(threads.typedFolders.isEmpty)
        }
        try await scenario("model-only pipeline: named groups draw inked") {
            tidyFresh()
            try addTodayTabs()
            let threads = try threads()
            let result = try await runTidy()
            XCTAssertEqual(result, .applied(groups: 3, grouped: 6))
            XCTAssertEqual(threads.drawnCount, 3)
            XCTAssertEqual(threads.inkedCount, 3, "Every thread came in already named")
            XCTAssertEqual(threads.threadCount, 0)
            XCTAssertEqual(threads.letGoCount, 1)
        }
        try await scenario("no groups found: nothing to show, nothing to untangle") {
            tidyFresh()
            try addTodayTabs()
            let threads = try threads()
            script(#"{"groups":[]}"#)
            let result = try await runTidy()
            XCTAssertEqual(result, .noGroupsFound)
            XCTAssertEqual(threads.drawnCount, 0)
            XCTAssertTrue(threads.isHidden)
        }
    }

    /// With motion: "Today" stays and its underline is the ink trail (the status label gives way), the × still stops
    /// it; the plan going in types each new folder's name behind a mask and shows the done mark beside "Today".
    func testInkThreadsHeaderInksAndTheFinishTypesTheNames() async throws {
        try await scenario("motion on") {
            tidyFreshEmbeddings()
            AereMotion.durationOverride = 0.2
            defer { AereMotion.durationOverride = nil }
            try addTodayTabs()
            let controller = try browser
            let sidebar = controller.rootView.sidebar
            let win = try window()
            let header = try XCTUnwrap(sidebar.todaySection.subviews.first { $0 is SectionHeaderView } as? SectionHeaderView)
            fakeAI.setDelay(.seconds(5), for: .tidyName)
            controller.tidyToday()
            XCTAssertTrue(sidebar.tidyHeaderIsInking, "The underline is the ink trail while it works")
            XCTAssertTrue(header.isFeedAnimating)
            XCTAssertEqual(header.alphaValue, 1, "\"Today\" stays")
            XCTAssertEqual(header.accessibilityValue() as? String, "Grouping…")
            let status = try XCTUnwrap(driver.findView(identifier: "aere.tidyTabsStatus", in: win))
            XCTAssertTrue(status.isHidden, "No words while the ink says it")
            let cancel = try XCTUnwrap(driver.findView(identifier: "aere.tidyTabsCancel", in: win))
            XCTAssertFalse(cancel.isHidden, "The × still stops it")
            controller.cancelTidy()
            XCTAssertFalse(sidebar.tidyHeaderIsInking)
            XCTAssertFalse(header.isFeedAnimating)
            XCTAssertNil(header.accessibilityValue() as? String)

            fakeAI.setDelay(.zero, for: .tidyName)
            let result = try await runTidy()
            XCTAssertEqual(result, .applied(groups: 3, grouped: 6))
            XCTAssertTrue(header.layer?.sublayers?.contains { $0.name == TidyDoneMark.name } ?? false, "The tick beside \"Today\"")
            let space = try controller.currentSpace
            let folderIDs = ws.todayTree(in: space, visibleOnly: false).map(\.item).filter { $0.kind == .folder }.map(\.id)
            let rows = folderIDs.compactMap { sidebar.row(for: $0) as? FolderRowView }
            XCTAssertEqual(rows.count, 3)
            let threads = try threads()
            XCTAssertEqual(threads.settleCount, 1, "The plan waited for the threads named in the last answer to ink in")
            XCTAssertEqual(Set(threads.typingPlayed), Set(folderIDs), "Each new folder's name is typed in")
            let typed = await waitUntil(timeout: 3) { rows.allSatisfy { $0.layer?.mask == nil } }
            XCTAssertTrue(typed, "The mask goes once the name is typed")
            let gone = await waitUntil(timeout: 3) { !(header.layer?.sublayers?.contains { $0.name == TidyDoneMark.name } ?? false) }
            XCTAssertTrue(gone, "The tick fades and goes")
        }
    }

    /// The typing's pure parts: its length is bounded and its stops grow to the name's width.
    func testInkThreadsTypingStops() {
        XCTAssertEqual(TidyNameTyping.duration(for: "AI"), AereMotion.Timing.TidyThreads.typeMinimum)
        XCTAssertEqual(TidyNameTyping.duration(for: String(repeating: "x", count: 40)), AereMotion.Timing.TidyThreads.typeMaximum)
        let font = AereTheme.nsBodyFont(size: 13, weight: .medium)
        let stops = TidyNameTyping.stops(for: "graph DB", font: font, width: 500)
        XCTAssertEqual(stops.count, 9)
        XCTAssertEqual(stops.first, 0)
        XCTAssertEqual(stops, stops.sorted())
        XCTAssertEqual(TidyNameTyping.stops(for: "graph DB", font: font, width: 20).last, 20, "Clamped to the label")
    }
}
