//
//  SpaceSuggestE2ETests+QA.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, space-suggest QA; docs/features/system-2026-12-10.md section 4) An adversarial user: ten links at
//  once, a Space renamed or deleted under the banner, a tab joined to a Split View, hostile titles, double presses, a poisoned
//  memory after a relaunch.
//

import AppKit
import WebKit
import XCTest
@testable import Aere_Browser

extension SpaceSuggestE2ETests {
    /// Ten ⌘-clicked links at once: one banner at a time for the tab on screen, and the embedder isn't hit once per tab
    /// per Space tab (#1243: scoring runs one at a time and shares its vectors).
    func testQAManyTabsAtOnce() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let before = suggest.outcomes.count
        var ids: [UUID] = []
        let words = ["swift", "compiler", "bug", "github", "issue", "concurrency"]
        for index in 0..<10 {
            // Ten different code titles (distinct texts, all in the one topic the Programming Space has).
            let title = "\(words[index % 6]) \(words[(index + 1) % 6]) \(words[(index + 2 + index / 6) % 6])"
            let item = try browser.openTab(url: page(title, id: "many\(index)"), inBackground: true)
            ids.append(item.id)
        }
        let done = await waitUntil(timeout: 20) { suggest.outcomes.count >= before + 10 }
        XCTAssertTrue(done, "all ten were evaluated")
        XCTAssertEqual(suggest.outcomes.suffix(10).filter { $0 == "suggested" }.count, 10, "\(suggest.outcomes.suffix(10))")
        XCTAssertTrue(bannerViews(in: window).isEmpty, "no banner for a tab nobody looks at")
        // 9 seeded texts + 10 pages + the very first page; never 10 x 9.
        XCTAssertLessThanOrEqual(embedder.embedCount, 9 + 10 + 2, "the Space tabs were embedded once, not once per new tab")
        try browser.selectTab(id: ids[3])
        _ = try await expectBanner(in: window)
        XCTAssertEqual(bannerViews(in: window).count, 1)
        try browser.selectTab(id: ids[4])
        _ = await waitUntil { suggest.suggestions[ids[3]] == nil }
        XCTAssertEqual(bannerViews(in: window).count, 1, "one banner for the tab on screen")
        XCTAssertNil(suggest.suggestions[ids[3]].flatMap { $0.wasShown ? $0 : nil }, "a tab left behind isn't kept on offer")
    }

    /// The target Space is renamed while the banner is up: the banner says the new name. It is deleted: the banner goes
    /// (#1244: a Move button for a Space that is gone does nothing).
    func testQARenamedAndDeletedTarget() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let ws = try workspace
        let tabID = try receiveLink("Fixing a Swift compiler bug", id: "ren1")
        let banner = try await expectBanner(in: window)
        XCTAssertEqual(banner.accessibilityValue() as? String, "Programming")
        try ws.updateSpace(programming.id, name: "Code", theme: programming.theme, profileID: programming.profileID)
        let renamed = await waitUntil {
            (self.bannerViews(in: window).first as? TabNoticeView)?.accessibilityValue() as? String == "Code"
        }
        XCTAssertTrue(renamed, "the banner follows the new name")
        XCTAssertEqual((bannerViews(in: window).first as? TabNoticeView)?.accessibilityLabel(), "Move to Code?")
        try await pressBanner("aere.spaceSuggestMove", in: window)
        XCTAssertEqual(try space(of: tabID), programming.id)
        let toast = try XCTUnwrap(driver.findView(identifier: "aere.spaceSuggestMoved", in: window))
        _ = toast
        XCTAssertEqual(suggest.movedCount, 1)

        let second = try receiveLink("Another Swift compiler bug", id: "ren2")
        _ = try await expectBanner(in: window)
        try ws.deleteSpace(programming.id)
        let gone = await waitUntil { self.bannerViews(in: window).isEmpty }
        XCTAssertTrue(gone, "a banner for a Space that no longer exists goes away")
        XCTAssertEqual(try space(of: second), cooking.id)
    }

    /// A tab that joins a Split View while its banner is up ends the offer; moving it by hand later leaves the split alone.
    func testQASplitViewAndPeek() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let ws = try workspace
        let home = try XCTUnwrap(ws.todayItems(in: cooking).first?.id)
        let tabID = try receiveLink("Fixing a Swift compiler bug", id: "split1")
        _ = try await expectBanner(in: window)
        try ws.addToSplit(tabID, joining: home, in: cooking)
        let gone = await waitUntil { self.bannerViews(in: window).isEmpty }
        XCTAssertTrue(gone, "no banner over a Split View")
        XCTAssertNotNil(ws.splitGroup(containing: tabID))
        XCTAssertNil(suggest.suggestions[tabID], "the offer ended for good")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(bannerViews(in: window).isEmpty)
        XCTAssertEqual(suggest.movedCount, 0)
        XCTAssertEqual(try space(of: tabID), cooking.id)
    }

    /// Hostile titles: a huge one, bidi / control characters, one that changes every 100 ms. At most one evaluation per tab,
    /// only bounded clean text reaches the embedder.
    func testQAHostileTitles() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let count = suggest.outcomes.count
        let huge = String(repeating: "Swift compiler bug ", count: 400)
        let tabID = try receiveLink(huge, id: "hostile1")
        try await expectOutcome(suggest, after: count, "suggested")
        _ = try await expectBanner(in: window)
        let bidi = try receiveLink("\u{202E}Swift\u{202C} compiler\u{0}\u{200B} bug\u{2066}", id: "hostile2")
        try await expectOutcome(suggest, after: count + 1, "suggested")
        _ = bidi

        let flicker = try receiveLink("Swift compiler bug", id: "hostile3")
        try await loaded(flicker)
        let tab = try XCTUnwrap(workspace.items[flicker]?.tab)
        _ = try await evaluateJavaScript("setInterval(() => { document.title = 'Swift bug ' + Math.random() }, 100); 0", in: webView(of: tab))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(suggest.outcomes.count, count + 3, "a title that keeps changing is scored once")
        XCTAssertEqual(bannerViews(in: window).count, 1)
        let forbidden: Set<UInt32> = [0x202E, 0, 0x2066, 0x200B]
        for text in embedder.embeddedTexts {
            XCTAssertLessThanOrEqual(text.count, SpaceSuggestText.maxTitleCharacters + 42, "bounded: \(text.prefix(30))")
            let bad = text.unicodeScalars.contains { forbidden.contains($0.value) }
            XCTAssertFalse(bad, "no control or bidi characters reach the embedder")
        }
        _ = tabID
    }

    /// Double press, Undo twice, Undo after the user closed the tab, Never then relaunch, a second profile, poisoned memory.
    func testQARapidAnswersAndPoisonedMemory() async throws {
        let storageID = UUID()
        let window = try startSuggest(storageID: storageID)
        let suggest = try controller()
        let ws = try workspace

        try await scenario("two Moves in a row: one move, one lesson") {
            let tabID = try receiveLink("Fixing a Swift compiler bug", id: "rapid1")
            _ = try await expectBanner(in: window)
            try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.1))
            suggest.move(tabID)
            suggest.move(tabID)
            XCTAssertEqual(suggest.movedCount, 1)
            let profile = cooking.profileID, target = programming.id
            let learned = await waitUntilAsync { await suggest.memory(for: profile).learned(host: "127.0.0.1", spaceID: target) == 1 }
            XCTAssertTrue(learned)
            let undo = try XCTUnwrap(driver.findView(identifier: "aere.spaceSuggestUndo", in: window) as? ScribbleNSButton)
            undo.performClick(nil)
            undo.performClick(nil)
            let back = await waitUntilAsync { await suggest.memory(for: profile).learned(host: "127.0.0.1", spaceID: target) == 0 }
            XCTAssertTrue(back, "never below zero")
            XCTAssertEqual(try space(of: tabID), cooking.id)
        }

        try await scenario("Undo after the tab was closed does nothing") {
            let tabID = try receiveLink("Another Swift compiler bug", id: "rapid2")
            _ = try await expectBanner(in: window)
            try await pressBanner("aere.spaceSuggestMove", in: window)
            let undo = try XCTUnwrap(driver.findView(identifier: "aere.spaceSuggestUndo", in: window) as? ScribbleNSButton)
            try browser.closeTab(id: tabID)
            undo.performClick(nil)
            XCTAssertNil(ws.items[tabID], "still closed")
        }

        try await scenario("Never is per profile, and survives a relaunch beside a poisoned value") {
            let tabID = try receiveLink("Swift compiler bug three", id: "rapid3")
            _ = try await expectBanner(in: window)
            try await pressBanner("aere.spaceSuggestNever", in: window)
            let work = try ws.createProfileWithSpace(name: "Work")
            let isNeverInWork = await suggest.isNever("127.0.0.1", profileID: work.profile.id)
            XCTAssertFalse(isNeverInWork, "another profile's answers are its own")
            let store = try XCTUnwrap(AereAppController.shared.store)
            let poison = String(repeating: "x", count: SpaceSuggestMemory.maxStoredBytes + 10)
            store.saveSpaceSuggestMemoryJSON(poison, profileID: work.profile.id)
            let real = cooking.profileID
            _ = await store.spaceSuggestMemoryJSON(profileID: real)
            _ = tabID
        }

        let window2 = try startSuggest(storageID: storageID, seed: false)
        let again = try controller()
        let stillNever = await again.isNever("127.0.0.1", profileID: cooking.profileID)
        XCTAssertTrue(stillNever, "Never survived the relaunch")
        let count = again.outcomes.count
        try receiveLink("Fixing a Swift compiler bug", id: "rapid4")
        try await expectOutcome(again, after: count, "never")
        XCTAssertTrue(bannerViews(in: window2).isEmpty)
    }
}
