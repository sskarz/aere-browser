import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// The mobile Artifacts index (`a28`, Option C Quiet Ink Index).
final class PhoneArtifactIndexTests: XCTestCase {
    private let mini = UUID(), mbp = UUID(), project = UUID(), chat = UUID()

    private func item(_ title: String, kind: String = "design", changed: TimeInterval, number: Int = 1) -> RemoteArtifactItem {
        RemoteArtifactItem(id: UUID(), number: number, title: title, kind: kind, by: "t1", chat: chat, changed: Date(timeIntervalSince1970: changed))
    }

    private func entry(_ item: RemoteArtifactItem, machine: UUID? = nil, name: String = "Mac mini", isOnline: Bool = true, projectName: String = "home") -> PhoneArtifactEntry {
        PhoneArtifactEntry(item: item, machineID: machine ?? mini, machineName: name, isOnline: isOnline, projectID: project, projectName: projectName)
    }

    func testNewestFirstAcrossMachinesAndProjects() {
        let miniOld = item("Mini old", changed: 1_000)
        let miniNew = item("Mini new", changed: 4_000)
        let awayNew = item("Laptop newer", changed: 5_000)
        let awayOld = item("Laptop old", changed: 2_000)
        let entries = [
            entry(miniOld),
            entry(awayOld, machine: mbp, name: "MacBook Pro", isOnline: false, projectName: "Portfolio Site"),
            entry(miniNew),
            entry(awayNew, machine: mbp, name: "MacBook Pro", isOnline: false, projectName: "Portfolio Site"),
        ]
        XCTAssertEqual(PhoneArtifactIndex.newestFirst(entries).map(\.item.title), ["Laptop newer", "Mini new", "Laptop old", "Mini old"])
    }

    func testSameChangeUsesNumberThenID() {
        let low = item("Low", changed: 1_000, number: 3)
        let high = item("High", changed: 1_000, number: 9)
        XCTAssertEqual(PhoneArtifactIndex.newestFirst([entry(low), entry(high)]).map(\.item.title), ["High", "Low"])
    }

    func testSameArtifactIDOnTwoMachinesStaysDistinct() {
        let shared = item("Shared", changed: 1_000)
        XCTAssertNotEqual(entry(shared, machine: mini).id, entry(shared, machine: mbp, name: "MacBook Pro", isOnline: false).id)
    }

    func testOnlineMachinesComeBeforeAwayOnesInOrder() {
        let awayOne = PhoneArtifactMachine(id: UUID(), name: "Away One", isOnline: false)
        let onlineOne = PhoneArtifactMachine(id: UUID(), name: "Online One", isOnline: true)
        let awayTwo = PhoneArtifactMachine(id: UUID(), name: "Away Two", isOnline: false)
        let onlineTwo = PhoneArtifactMachine(id: UUID(), name: "Online Two", isOnline: true)
        XCTAssertEqual(PhoneArtifactIndex.orderedMachines([awayOne, onlineOne, awayTwo, onlineTwo]).map(\.name), ["Online One", "Online Two", "Away One", "Away Two"])
    }

    func testFiltersAllMachineAndKind() {
        let page = item("Home page", kind: "page", changed: 6)
        let design = item("Poster", kind: "design", changed: 5)
        let doc = item("Notes", kind: "doc", changed: 4)
        let slides = item("Deck", kind: "slides", changed: 3)
        let diagram = item("Map", kind: "diagram", changed: 2)
        let image = item("Photo", kind: "image", changed: 1)
        let entries = [
            entry(page),
            entry(design),
            entry(doc, machine: mbp, name: "MacBook Pro", isOnline: false),
            entry(slides),
            entry(diagram),
            entry(image),
        ]
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .all).count, 6)
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .machine(mbp)).map(\.item.title), ["Notes"])
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .machine(mini)).count, 5)
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .kind(.design)).map(\.item.title), ["Home page", "Poster"])
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .kind(.doc)).map(\.item.title), ["Notes"])
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .kind(.slides)).map(\.item.title), ["Deck"])
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .kind(.diagram)).map(\.item.title), ["Map"])
        XCTAssertEqual(PhoneArtifactIndex.filter(entries, by: .kind(.image)).map(\.item.title), ["Photo"])
        XCTAssertEqual(PhoneArtifactIndex.kinds(in: entries), [.design, .doc, .slides, .diagram, .image])
        XCTAssertEqual(PhoneArtifactKind("page"), .design)
        XCTAssertEqual(PhoneArtifactKind("whiteboard"), .other("whiteboard"))
        XCTAssertEqual(PhoneArtifactKind("whiteboard").title, "Whiteboard")
    }

    func testRecencySectionsFollowCalendarDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 15)))
        func at(_ hoursAgo: Double) -> TimeInterval { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 }
        let lateToday = item("Late today", changed: at(1))
        let earlyToday = item("Early today", changed: at(10))
        let yesterday = item("Yesterday", changed: at(16))
        let lastWeek = item("Last week", changed: at(96))
        let entries = [entry(earlyToday), entry(lastWeek), entry(lateToday), entry(yesterday)]
        let sections = PhoneArtifactIndex.sections(entries, now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.recency), [.today, .earlier])
        XCTAssertEqual(sections.map(\.recency.title), ["Today", "Earlier"])
        XCTAssertEqual(sections[0].entries.map(\.item.title), ["Late today", "Early today"])
        XCTAssertEqual(sections[1].entries.map(\.item.title), ["Yesterday", "Last week"])
        XCTAssertEqual(PhoneArtifactRecency.group(for: lateToday.changed, now: now, calendar: calendar), .today)
        XCTAssertEqual(PhoneArtifactRecency.group(for: yesterday.changed, now: now, calendar: calendar), .earlier)
        XCTAssertEqual(PhoneArtifactIndex.sections([entry(yesterday)], now: now, calendar: calendar).map(\.recency), [.earlier])
        XCTAssertTrue(PhoneArtifactIndex.sections([], now: now, calendar: calendar).isEmpty)
    }
}
