@testable import Aere_Browser
import Foundation
import XCTest

/// The rules that keep Cue's tips rare (docs/features/tips.md). Bug class: a card that comes back after "Not Now", a third card
/// on one day, a tip about something the person already does, anything but counts and dates in what is stored.
final class TipBookUnitTests: AereUnitTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }
    /// Noon of a day.
    private var start: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))! }
    private func day(_ days: Double) -> Date { start.addingTimeInterval(days * 86400) }

    private func allows(_ book: TipBook, _ tip: AereTip, _ now: Date, isUsed: Bool = false) -> Bool {
        book.allows(tip, isUsed: isUsed, at: now, calendar: calendar)
    }

    func testTwoCardsADayInTheFirstWeekThenOne() {
        var book = TipBook()
        book.noteShown(.split, at: day(0))
        XCTAssertTrue(allows(book, .fold, day(0.01)))
        book.noteShown(.fold, at: day(0.01))
        XCTAssertFalse(allows(book, .pin, day(0.02)), "No third one that day")
        XCTAssertTrue(allows(book, .pin, day(0.6)), "After midnight")
        book.noteShown(.pin, at: day(8))
        XCTAssertFalse(allows(book, .reader, day(8.01)), "One a day after the first week")
        XCTAssertTrue(allows(book, .reader, day(9)))
    }

    func testEachCardIsShownTwiceAtMost() {
        var book = TipBook()
        book.noteShown(.split, at: day(0))
        XCTAssertTrue(allows(book, .split, day(1)), "Leaving it is not a no")
        book.noteShown(.split, at: day(1))
        XCTAssertFalse(allows(book, .split, day(40)))
    }

    func testACardNobodyCouldReadIsNoShowing() {
        var book = TipBook()
        book.noteMissed(.split)
        XCTAssertEqual(book, TipBook())
        book.noteShown(.fold, at: day(0))
        for _ in 0..<2 {
            book.noteShown(.split, at: day(0.01))
            book.noteMissed(.split)
            XCTAssertTrue(allows(book, .split, day(0.02)))
            XCTAssertTrue(allows(book, .pin, day(0.02)), "The day has one left")
        }
        book.noteShown(.split, at: day(0.03))
        book.noteMissed(.split)
        XCTAssertFalse(allows(book, .split, day(0.04)), "It doesn't flash up for ever")
    }

    func testNotNowRestsTwoWeeksAndTheSecondIsForGood() {
        var book = TipBook()
        book.noteRefused(.split, at: day(0))
        XCTAssertFalse(allows(book, .split, day(13.9)))
        XCTAssertTrue(allows(book, .split, day(14.1)))
        XCTAssertTrue(allows(book, .fold, day(0.1)), "Only that one")
        book.noteUsed(.fold)
        book.noteRefused(.split, at: day(15))
        XCTAssertFalse(allows(book, .split, day(300)))
    }

    func testThreeRefusalsInARowAreAQuietMonth() {
        var book = TipBook()
        book.noteRefused(.split, at: day(0))
        book.noteRefused(.fold, at: day(1))
        XCTAssertTrue(allows(book, .reader, day(1.1)))
        book.noteRefused(.pin, at: day(2))
        XCTAssertFalse(allows(book, .reader, day(31)))
        XCTAssertTrue(allows(book, .reader, day(32.1)))

        // One that was wanted in between starts the count again.
        var other = TipBook()
        other.noteRefused(.split, at: day(0))
        other.noteRefused(.fold, at: day(1))
        other.noteUsed(.pin)
        other.noteRefused(.group, at: day(2))
        XCTAssertTrue(allows(other, .reader, day(2.1)))
    }

    func testWhatIsKnownIsNeverSuggested() {
        var book = TipBook()
        XCTAssertFalse(allows(book, .split, day(0), isUsed: true))
        book.noteUsed(.fold)
        XCTAssertFalse(allows(book, .fold, day(0)))
        book.reset(at: day(1))
        XCTAssertTrue(allows(book, .split, day(1), isUsed: true), "Show All Tips Again means all")
        XCTAssertTrue(allows(book, .fold, day(1), isUsed: true))
        book.noteUsed(.split)
        XCTAssertFalse(allows(book, .split, day(1), isUsed: true), "…until it is used again")
    }

    func testTheHourAfterTheFiveMovesIsQuiet() {
        var book = TipBook()
        book.rest(until: day(0).addingTimeInterval(TipBook.afterFiveMoves))
        XCTAssertFalse(allows(book, .split, day(0).addingTimeInterval(3500)))
        XCTAssertTrue(allows(book, .split, day(0).addingTimeInterval(3700)))
        // It never shortens a quiet month.
        for tip in [AereTip.split, .fold, .pin] { book.noteRefused(tip, at: day(0)) }
        book.rest(until: day(1))
        XCTAssertFalse(allows(book, .reader, day(20)))
    }

    func testAKeyShowsAtEveryThirdClickAndStopsOnceItIsUsed() {
        var book = TipBook()
        XCTAssertEqual((1...12).map { _ in book.noteClick(on: "newTab") },
                       [false, false, true, false, false, true, false, false, true, false, false, false], "Three times at most")
        book.notePress(of: "reload")
        XCTAssertEqual((1...3).map { _ in book.noteClick(on: "reload") }, [false, false, true], "Once may be chance")
        book.notePress(of: "reload")
        XCTAssertFalse((1...9).contains { _ in book.noteClick(on: "reload") })
    }

    @MainActor
    func testOnlyCountsAndDatesAreStored() throws {
        var book = TipBook()
        book.noteShown(.pin, at: day(0))
        book.noteRefused(.pin, at: day(0))
        book.noteUsed(.split)
        _ = book.noteClick(on: KeyTag.newTab.rawValue)
        let data = try JSONEncoder().encode(book)
        XCTAssertEqual(try JSONDecoder().decode(TipBook.self, from: data), book)
        let names = Set(AereTip.allCases.map(\.rawValue) + KeyTag.allCases.map(\.rawValue))
        func strings(_ value: Any) -> [String] {
            switch value {
            case let value as String: [value]
            case let value as [Any]: value.flatMap(strings)
            case let value as [String: Any]: value.values.flatMap(strings)
            default: []
            }
        }
        let json = try JSONSerialization.jsonObject(with: data)
        XCTAssertTrue(Set(strings(json)).isSubset(of: names), "\(strings(json))")
        XCTAssertTrue(book.hasHistory)
        XCTAssertFalse(TipBook().hasHistory)
    }
}
