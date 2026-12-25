@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Your Machines) What the sidebar lists under a machine. Bug class: something that waits for the person behind a fold with
/// nothing that says so, and a sidebar with one Mac that changed.
@MainActor
final class MachineRowsUnitTests: AereUnitTestCase {
    private let icon = ProjectIcon.stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0])

    private func machine(chats: Int, waiting: Set<Int> = [], projectNeeds: Int = 0) -> ProjectSectionModel.MachineGroup {
        .init(id: UUID(), name: "Mac mini", isOn: true, status: "", projects: [.init(id: UUID(), name: "Notes", icon: icon, needsYou: projectNeeds, isOpen: false)],
              chats: (0..<chats).map { .init(id: UUID(), title: "Chat \($0)", agent: "claude", at: nil, needsYou: waiting.contains($0), isOpen: false) })
    }

    func testAMachineListsFourChatsAndTheRestBehindShowMore() {
        var group = machine(chats: 4)
        XCTAssertFalse(group.hasMore)
        group = machine(chats: 9, waiting: [1, 5, 8], projectNeeds: 2)
        XCTAssertEqual(group.shownChats.map(\.title), ["Chat 0", "Chat 1", "Chat 2", "Chat 3"])
        XCTAssertTrue(group.hasMore)
        XCTAssertEqual(group.hiddenNeeds, 2, "those behind it")
        group.showsAll = true
        XCTAssertEqual(group.shownChats.count, 9)
        XCTAssertTrue(group.hasMore, "to show less")
        XCTAssertEqual(group.hiddenNeeds, 0)
        group.isFolded = true
        XCTAssertTrue(group.shownChats.isEmpty && group.shownProjects.isEmpty)
        XCTAssertFalse(group.hasMore)
        XCTAssertEqual(group.hiddenNeeds, 5, "all of it")
    }

    func testOneMacAloneListsEveryChatAndNeverFolds() {
        var model = ProjectSectionModel(spaceID: nil, name: "", folderLine: "", folderMissing: false)
        model.projects = [.init(id: UUID(), name: "Notes", icon: icon, needsYou: 1, isOpen: false)]
        model.archivedCount = 1
        model.chats = (0..<9).map { index in
            var saved = AgentPaneLastChat(kind: .claude, sessionID: "s\(index)", cwd: nil, title: "Chat \(index)")
            saved.savedAt = Date(timeIntervalSinceNow: -Double(index))
            return .init(id: .recent(saved), kind: .claude, title: "Chat \(index)", at: saved.savedAt ?? .now, needsYou: index == 6, isSelected: false)
        }
        model.isThisMacFolded = true
        XCTAssertEqual(model.shownChatCount, 9, "folded once, and the other machine was removed since")
        XCTAssertEqual(model.shownProjects.count, 1)
        XCTAssertTrue(model.showsArchived)
        XCTAssertFalse(model.hasMoreChats)

        model.machines = [machine(chats: 0)]
        XCTAssertEqual(model.shownChatCount, 0)
        XCTAssertTrue(model.shownProjects.isEmpty)
        XCTAssertFalse(model.showsArchived || model.hasMoreChats)
        XCTAssertEqual(model.hiddenNeeds, 2)
        model.isThisMacFolded = false
        XCTAssertEqual(model.shownChatCount, 4)
        XCTAssertTrue(model.hasMoreChats)
        XCTAssertEqual(model.hiddenNeeds, 1)
        model.showsAllChats = true
        XCTAssertEqual(model.shownChatCount, 9)
    }

    /// The name folds; what is wrong with the machine still does what helps, also when there is something to fold.
    func testTheNameFoldsAndWhatIsWrongHelps() throws {
        var group = machine(chats: 1)
        (group.isOn, group.status) = (false, "asleep or off")
        func press(_ heading: MachineHeadingView, atX x: CGFloat) throws -> [String] {
            var pressed: [String] = []
            heading.onPress = { pressed.append("help") }
            heading.onFold = { pressed.append("fold") }
            heading.frame = NSRect(x: 0, y: 0, width: 240, height: MachineHeadingView.height)
            heading.layout()
            heading.mouseUp(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: x, y: 13), modifierFlags: [], timestamp: 0,
                                                                   windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
            return pressed
        }
        XCTAssertEqual(try press(MachineHeadingView(group, identifier: "m", folds: true), atX: 60), ["fold"])
        XCTAssertEqual(try press(MachineHeadingView(group, identifier: "m", folds: true), atX: 225), ["help"])
        XCTAssertEqual(try press(MachineHeadingView(group, identifier: "m"), atX: 60), ["help"], "nothing under it")
        let folded = MachineHeadingView({ var folded = group; folded.isFolded = true; return folded }(), identifier: "m", folds: true, badge: 2)
        XCTAssertEqual(folded.accessibilityValue() as? String, "asleep or off, collapsed, 2 need you")
    }

    func testFoldsAreKeptAndGoWithTheirMachine() {
        let gone = UUID()
        defer { AereSettings.shared.defaults.removeObject(forKey: MachineFolds.key) }
        XCTAssertTrue(MachineFolds.set(MachineFolds.thisMac, folded: true))
        XCTAssertFalse(MachineFolds.set(MachineFolds.thisMac, folded: true), "it is already")
        XCTAssertTrue(MachineFolds.set(gone, folded: true))
        XCTAssertTrue(MachineFolds.contains(gone) && MachineFolds.contains(MachineFolds.thisMac))
        MachineFolds.set(MachineFolds.thisMac, folded: false)
        XCTAssertFalse(MachineFolds.contains(gone), "no machine has that id any more")
    }

    /// What goes with a part that closes isn't counted twice.
    func testAPartThatClosesTakesTheOneInsideWithIt() {
        let id = UUID(), body = MachinePart.body(id), rest = MachinePart.rest(id)
        let was = [body: NSRect(x: 0, y: 10, width: 100, height: 90), rest: NSRect(x: 0, y: 40, width: 100, height: 30)]
        XCTAssertEqual(MachineCurtain.gone(was, will: [body]).map(\.height), [30])
        XCTAssertEqual(MachineCurtain.gone(was, will: []).map(\.height), [90])
        XCTAssertEqual(MachineCurtain.gone(was, will: [body, rest]), [])
    }
}
