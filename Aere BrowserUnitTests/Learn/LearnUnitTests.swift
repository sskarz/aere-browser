@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Unit tier, Learn Aere 2026-12-21) The moves and their words, the search, what is kept of what was used, where Cue's card
/// and its red line go, and the steps of the five quick moves. The windows are in `LearnE2ETests`.
@MainActor
final class LearnUnitTests: AereUnitTestCase {
    /// The classes before this one use moves too, and the whole target shares one app.
    override func setUpWithError() throws {
        try super.setUpWithError()
        UnitTestDefaults.remove([AereMoveLog.key])
    }

    override func tearDownWithError() throws {
        UnitTestDefaults.remove([AereMoveLog.key])
        try super.tearDownWithError()
    }

    override class func tearDown() {
        MainActor.assumeIsolated { UnitTestDefaults.removeLaunchSuite() }
        super.tearDown()
    }

    // MARK: The moves

    func testEveryMoveIsInOneGroupAndSaysWhatToDo() {
        XCTAssertEqual(AereMove.allCases.count, 42)
        XCTAssertEqual(AereMoveGroup.allCases.flatMap(\.moves), AereMove.allCases, "The page's order is the groups' order")
        XCTAssertEqual(Set(AereMove.allCases.map(\.title)).count, AereMove.allCases.count, "No two moves have the same name")
        XCTAssertEqual(AereMoveGroup.start.moves, AereMove.quickMoves)
        for move in AereMove.allCases {
            XCTAssertFalse(move.title.isEmpty || move.caption.isEmpty, "\(move)")
            XCTAssertFalse(move.steps.isEmpty || move.steps.contains(""), "\(move)")
            let words = ([move.title, move.caption] + move.steps).joined(separator: " ")
            for name in ["Arc ", "Zen ", "Dia ", "Easel"] { XCTAssertFalse(words.contains(name), "\(move) says \(name): \(words)") }
        }
    }

    func testTheSearchFindsAMoveByTheWordsPeopleUse() {
        func found(_ query: String) -> [AereMove] { AereMove.allCases.filter { $0.matches(query) } }
        let cases: [(String, AereMove)] = [
            ("split view", .split), ("two pages", .split), ("screenshot", .capture), ("How do I take a screenshot?", .capture),
            ("group tabs", .group), ("tidy", .group), ("incognito", .privateLock), ("picture in picture", .video), ("SUMMARIZE", .summary),
            ("hide the sidebar", .hide), ("whiteboard", .sketchbook), ("localhost", .developer), ("reopen closed", .reopen),
        ]
        for (query, move) in cases { XCTAssertTrue(found(query).contains(move), "“\(query)” finds \(found(query))") }
        XCTAssertEqual(found("").count, 42, "Nothing typed: everything")
        XCTAssertEqual(found("   ").count, 42)
        XCTAssertEqual(found("qwxz"), [])
        XCTAssertEqual(found("split qwxz"), [], "Every word has to be there")
        XCTAssertFalse(found("creen").contains(.capture), "A word is found from its start")
    }

    /// "Learn", "help" and "tips" are everyday words: alone they find Learn Aere, with other words they are a search.
    func testTheCommandBarFindsLearnAereWithoutTakingSearches() {
        func first(_ text: String) -> AppCommand? {
            let row = CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: "https://search.test/?q=%s",
                                                       commands: AppCommand.allCases).first
            if case .command(let command) = row?.action { return command }
            return nil
        }
        for text in ["Learn Aere", "help", "tutorial", "learn", "keyboard shortcuts"] { XCTAssertEqual(first(text), .learnAere, text) }
        XCTAssertEqual(first("five quick moves"), .fiveMoves)
        for text in ["learn spanish", "help desk jobs", "tips for rome", "tutorial knitting", "le", "hel"] {
            XCTAssertFalse([.learnAere, .fiveMoves].contains(first(text)), text)
        }
    }

    func testKeysAreCutIntoCapsAndSpoken() {
        XCTAssertEqual(CueCard.caps("⇧⌘2"), ["⇧", "⌘", "2"])
        XCTAssertEqual(CueCard.caps("⌃⌥ hold"), ["⌃", "⌥", "hold"])
        XCTAssertEqual(CueCard.caps("⇧ click"), ["⇧", "click"])
        XCTAssertEqual(CueCard.caps(""), [])
        XCTAssertEqual(CueCard.spoken("⇧⌘2"), "Shift Command 2")
    }

    // MARK: What was used

    func testAMoveIsNotedOnceWithItsFirstDateAndToldEveryTime() throws {
        var told: [AereMove] = [], changes = 0
        let center = NotificationCenter.default
        let used = center.addObserver(forName: AereMoveLog.didUseNotification, object: nil, queue: nil) { note in
            let move = note.userInfo?["move"] as? AereMove
            MainActor.assumeIsolated { told.append(contentsOf: [move].compactMap { $0 }) }
        }
        let changed = center.addObserver(forName: AereMoveLog.didChangeNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { changes += 1 }
        }
        defer { [used, changed].forEach(center.removeObserver) }

        XCTAssertEqual(AereMoveLog.usedCount, 0)
        AereMoveLog.note(.split)
        let first = try XCTUnwrap(AereMoveLog.firstUses["split"])
        AereMoveLog.note(.split)
        AereMoveLog.note(.capture)
        XCTAssertEqual(AereMoveLog.firstUses["split"], first, "The first use stays")
        XCTAssertEqual(told, [.split, .split, .capture])
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(AereMoveLog.usedCount, 2)
        XCTAssertTrue(AereMoveLog.isUsed(.capture))
        XCTAssertFalse(AereMoveLog.isUsed(.group))
        XCTAssertEqual(Set(AereMoveLog.firstUses.keys), ["split", "capture"], "Only which move and when is kept")
    }

    func testStoredNamesOfMovesThatAreGoneAreNotCounted() {
        AereSettings.shared.defaults.set(["split": 1.0, "someOldMove": 2.0], forKey: AereMoveLog.key)
        XCTAssertEqual(AereMoveLog.usedCount, 1)
    }

    // MARK: Cue's card and the red line

    func testTheCardStaysInTheWindowAndOffWhatItIsAbout() {
        let size = CGSize(width: 304, height: 170)
        for window in [CGSize(width: 1280, height: 800), CGSize(width: 980, height: 660), CGSize(width: 2400, height: 1200)] {
            let bounds = CGRect(origin: .zero, size: window), page = CGRect(x: 240, y: 10, width: window.width - 250, height: window.height - 20)
            let targets: [CGRect?] = [
                nil,
                CGRect(x: 12, y: 120, width: 210, height: 34),                                  // a tab, sidebar on the left
                CGRect(x: window.width - 222, y: 120, width: 210, height: 34),                  // … on the right
                CGRect(x: 12, y: window.height - 40, width: 30, height: 30),                    // the foot of the sidebar
                CGRect(x: 90, y: 6, width: 24, height: 24),                                     // the sidebar button
                CGRect(x: 0, y: 0, width: window.width, height: 60),                            // as wide as the window
            ]
            for target in targets {
                let card = CueInk.place(size, target: target, page: page, in: bounds)
                XCTAssertTrue(bounds.contains(card), "\(card) in \(bounds) for \(String(describing: target))")
                XCTAssertGreaterThanOrEqual(card.minY - CueTeacherView.rise, 0, "Cue looks over the card's top, in the window")
                if let target { XCTAssertFalse(card.intersects(target), "\(card) covers \(target)") }
            }
        }
    }

    /// A small button of the sidebar: the card is on the page, not over the rest of the sidebar.
    func testTheCardOfASidebarButtonIsOnThePage() {
        let bounds = CGRect(x: 0, y: 0, width: 1100, height: 720), size = CGSize(width: 304, height: 140)
        let onRight = CGRect(x: 260, y: 8, width: 832, height: 704), onLeft = CGRect(x: 8, y: 8, width: 832, height: 704)
        let left = CueInk.place(size, target: CGRect(x: 90, y: 16, width: 28, height: 28), page: onRight, in: bounds)
        XCTAssertTrue(onRight.contains(left), "\(left)")
        let right = CueInk.place(size, target: CGRect(x: 1060, y: 16, width: 28, height: 28), page: onLeft, in: bounds)
        XCTAssertTrue(onLeft.contains(right), "\(right)")
    }

    func testTheLineGoesRoundTheThingAndEndsAsTheCardsRule() {
        let target = CGRect(x: 12, y: 120, width: 210, height: 34), card = CGRect(x: 300, y: 150, width: 304, height: 170)
        let line = CueInk.path(target: target, card: card)
        XCTAssertTrue(line.boundingBoxOfPath.insetBy(dx: -0.1, dy: -0.1).contains(target), "It goes all the way round")
        XCTAssertEqual(line.currentPoint.x, card.maxX, accuracy: 0.01)
        XCTAssertEqual(line.currentPoint.y, card.minY + CueInk.ruleY, accuracy: 1)
        // Nothing of the line lies on the thing's own middle, where its words are.
        XCTAssertFalse(line.copy(strokingWithWidth: 2.5, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(CGPoint(x: target.midX, y: target.midY)))

        let left = CueInk.path(target: CGRect(x: 900, y: 120, width: 210, height: 34), card: card)
        XCTAssertEqual(left.currentPoint.x, card.minX, accuracy: 0.01, "From the right it ends on the left")

        let alone = CueInk.path(target: nil, card: card).boundingBoxOfPath
        XCTAssertTrue(alone.width == card.width && alone.height < 3, "Without a thing it is only the rule")
    }

    // MARK: The five quick moves

    func testTheWalkHasFiveMovesOrFourWithoutSorting() {
        XCTAssertEqual(PracticeWalk.Step.all(canSort: true), [.go, .split, .sort, .shot, .hide, .end])
        XCTAssertEqual(PracticeWalk.Step.all(canSort: false), [.go, .split, .shot, .hide, .end])
        XCTAssertEqual(PracticeWalk.Step.all(canSort: true).compactMap(\.move), AereMove.quickMoves)

        for canSort in [true, false] {
            let steps = PracticeWalk.Step.all(canSort: canSort), count = canSort ? 5 : 4
            for (index, step) in steps.dropLast().enumerated() {
                let card = step.card(in: steps)
                XCTAssertEqual(card.pips, .init(count: count, now: index))
                XCTAssertEqual(card.title, step.move?.title)
                XCTAssertNil(card.button, "Only doing it goes on")
            }
            let end = PracticeWalk.Step.end.card(in: steps)
            XCTAssertEqual([end.button, end.other], ["Start Browsing", "See Them All"])
            XCTAssertTrue(end.text.contains("\(42 - count) more moves"), end.text)
        }
    }

    func testTheSortCardSaysWhenOnDeviceAIIsStillOff() {
        let steps = PracticeWalk.Step.all(canSort: true)
        XCTAssertTrue(PracticeWalk.Step.sort.card(in: steps, needsAI: true).text.contains("turn on On\u{2011}Device AI"))
        XCTAssertFalse(PracticeWalk.Step.sort.card(in: steps).text.contains("Device AI"))
        XCTAssertEqual(PracticeWalk.Step.go.card(in: steps, needsAI: true), PracticeWalk.Step.go.card(in: steps), "Only that card")
    }

    // MARK: The practice pages

    func testPracticePagesAreAnsweredOnlyInAPracticeSpace() throws {
        let practice = UUID(), other = UUID()
        PracticePage.profiles.insert(practice)
        defer { PracticePage.profiles.remove(practice) }
        for page in PracticePage.all {
            XCTAssertEqual(page.url.host()?.hasSuffix(".example"), true, "Never a real site: \(page.url)")
            XCTAssertNotNil(PracticePage.html(for: page.url, profileID: practice))
            XCTAssertNil(PracticePage.html(for: page.url, profileID: other), "A person's own tab loads what it asks for")
        }
        XCTAssertNil(PracticePage.html(for: try XCTUnwrap(URL(string: "https://example.com/")), profileID: practice))
        XCTAssertEqual(Set(PracticePage.groups.flatMap(\.pages).map(\.url)).isSubset(of: Set(PracticePage.all.map(\.url))), true)
    }
}
