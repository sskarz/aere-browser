@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-25) Aere's own copies of the chats outside projects (`ChatCopies`).
@MainActor
final class ChatCopiesUnitTests: AereUnitTestCase {
    private typealias Entry = ProjectChatRecord.Entry
    private let (home, work) = (UUID(), UUID())
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("copies-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        MainActor.assumeIsolated {
            ChatCopies.resetForTests()
            ChatCopies.folderOverride = folder
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ChatCopies.resetForTests()
                ChatCopies.folderOverride = nil
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func file(_ key: UUID, _ profile: UUID) -> URL {
        root.appendingPathComponent(profile.uuidString).appendingPathComponent("\(key.uuidString).json")
    }

    @discardableResult
    private func keep(_ text: String, of key: UUID = UUID(), profile: UUID, daysAgo: Double? = nil) throws -> UUID {
        ChatCopies.save(ChatCopy(entries: [Entry(type: "user", text: text)]), of: key, profile: profile)
        ChatCopies.flushNow()
        if let daysAgo {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysAgo * 86_400)], ofItemAtPath: file(key, profile).path)
        }
        return key
    }

    func testAProfileReadsOnlyItsOwn() async throws {
        let key = try keep("Two days in Porto", profile: home)
        let its = await ChatCopies.copy(of: key, profile: home)
        XCTAssertEqual(its?.entries.map(\.text), ["Two days in Porto"])
        let others = await ChatCopies.copy(of: key, profile: work), nobodys = await ChatCopies.copy(of: key, profile: nil)
        XCTAssertNil(others)
        XCTAssertNil(nobodys)
        XCTAssertTrue(ChatCopies.has(key, profile: home))
        XCTAssertFalse(ChatCopies.has(key, profile: work))
        // Whole conversations: only the person's account may read them.
        func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        XCTAssertEqual(try mode(file(key, home)), 0o600)
        XCTAssertEqual(try mode(file(key, home).deletingLastPathComponent()), 0o700)
    }

    /// A write that comes after the delete doesn't bring the chat back.
    func testItGoesWithItsChatAndWithItsProfile() throws {
        let (gone, stays) = (try keep("One", profile: home), try keep("Two", profile: home))
        ChatCopies.forget([gone])
        try keep("One, once more", of: gone, profile: home)
        XCTAssertFalse(ChatCopies.has(gone, profile: home))
        XCTAssertTrue(ChatCopies.has(stays, profile: home))

        let other = try keep("Three", profile: work)
        ChatCopies.profileWasDeleted(home)
        try keep("Two, once more", of: stays, profile: home)
        XCTAssertFalse(ChatCopies.has(stays, profile: home))
        XCTAssertTrue(ChatCopies.has(other, profile: work))
    }

    func testTheyDoNotGrowWithoutLimit() throws {
        let listed = try keep("Listed", profile: home, daysAgo: 200)
        let left = try keep("Left", profile: home, daysAgo: 100)
        let recent = try keep("Closed a week ago", profile: work, daysAgo: 7)
        ChatCopies.tidy(listed: [listed])
        ChatCopies.flushNow()
        XCTAssertTrue(ChatCopies.has(listed, profile: home), "still in the list, however old")
        XCTAssertFalse(ChatCopies.has(left, profile: home))
        XCTAssertTrue(ChatCopies.has(recent, profile: work))

        // Too much of all: the oldest go, listed or not.
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file(recent, work).path)[.size] as? Int)
        ChatCopies.tidy(listed: [listed, recent], maxBytes: size)
        ChatCopies.flushNow()
        XCTAssertFalse(ChatCopies.has(listed, profile: home))
        XCTAssertTrue(ChatCopies.has(recent, profile: work))
    }

    func testOneChatKeepsItsEnd() {
        let long = String(repeating: "a", count: ChatCopy.maxCharacters / 2)
        let copy = ChatCopy(entries: [Entry(type: "user", text: "first"), Entry(type: "agent", text: long), Entry(type: "user", text: long)])
        XCTAssertEqual(copy.trimmed().entries.map(\.type), ["agent", "user"])
    }

    private func told(_ rows: String...) -> [AgentPaneEntry] {
        rows.enumerated().map { index, row in
            // "< ": another project's coordinator wrote it.
            var entry = AgentPaneEntry(id: index, kind: row.hasPrefix("> ") || row.hasPrefix("< ") ? .user(text: String(row.dropFirst(2)), context: nil) : .agent(text: row))
            if row.hasPrefix("< ") { entry.from = "the coordinator of “Site”" }
            return entry
        }
    }

    /// The copy and what was told, joined; nil: what was told is all of it.
    private func joined(_ copy: ChatCopy, _ told: [AgentPaneEntry], isWhole: Bool = true, wentOn: Bool = false) -> [String]? {
        copy.join(told, isWhole: isWhole, wentOn: wentOn)?.flatMap { part -> [String] in
            switch part {
            case .copy(let rows): copy.entries[rows].map(\.text)
            case .told(let rows): told[rows].map { if case .user(let text, _) = $0.kind { text } else if case .agent(let text) = $0.kind { text } else { "" } }
            }
        }
    }

    /// What the agent told and the copy make one chat: nothing is lost, and nothing stands there twice.
    func testAnAgentThatToldOnlyAPartIsFilledIn() {
        let copy = ChatCopy(entries: [Entry(type: "user", text: "Porto?"), Entry(type: "agent", text: "Two days."),
                                      Entry(type: "user", text: "With rain?"), Entry(type: "agent", text: "Museums.")])
        let all = copy.entries.map(\.text)
        // All of it, in the agent's own words, and with what was written elsewhere since.
        XCTAssertNil(joined(copy, told("> Porto?", "Two days, by the river.", "> With  rain?\nhttps://example.com", "Museums.", "> Thanks", "Any time.")))
        // Nothing, or it didn't get to the end.
        XCTAssertEqual(joined(copy, []), all)
        XCTAssertEqual(joined(copy, told("> Porto?", "Two days."), isWhole: false), all)
        // Only the end: as it is here, and with more.
        XCTAssertEqual(joined(copy, told("> With rain?", "Museums.")), all)
        XCTAssertEqual(joined(copy, told("> With rain?", "Museums.", "> Which?", "Serralves.")), all + ["Which?", "Serralves."])
        // Aere ended before the last answer came, or while it came.
        for last in [[], [Entry(type: "agent", text: "Mus")]] {
            let cut = ChatCopy(entries: copy.entries.dropLast() + last)
            XCTAssertEqual(joined(cut, told("> With rain?", "Museums.")), all)
            XCTAssertEqual(joined(cut, told("> With rain?")), cut.entries.map(\.text))
        }
        // One that begins with a command is known by the first real message.
        let commanded = ChatCopy(entries: [Entry(type: "user", text: "/model")] + copy.entries)
        XCTAssertNil(joined(commanded, told("> Porto?", "Two days.", "> With rain?", "Museums.")))
    }

    /// (Mini, 2026-12-26) Codex keeps nothing of an answer that Aere's end or Stop cut off: the chat came back without it, and so did the copy.
    func testAnAnswerThatWasCutOffStaysThoughTheAgentHasTheRest() {
        func user(_ text: String) -> Entry { Entry(type: "user", text: text) }
        func agent(_ text: String) -> Entry { Entry(type: "agent", text: text) }
        let first = ChatCopy(entries: [user("Count"), agent("one, two")])
        XCTAssertEqual(joined(first, told("> Count")), ["Count", "one, two"])
        XCTAssertEqual(joined(first, told("> Count", "one,")), ["Count", "one, two"])
        XCTAssertNil(joined(first, told("> Count", "one, two, three")), "it went on without Aere")
        XCTAssertEqual(joined(first, told("> Count", "> And now?", "Three.")), ["Count", "one, two", "And now?", "Three."])
        XCTAssertEqual(joined(first, told("> Count", "> /review", "Two bugs.")), ["Count", "one, two", "/review", "Two bugs."])
        XCTAssertEqual(joined(first, told("> Older", "Yes.", "> Count")), ["Older", "Yes.", "Count", "one, two"])

        // It isn't the last answer any more.
        let later = ChatCopy(entries: first.entries + [user("Go on"), agent("three")])
        XCTAssertEqual(joined(later, told("> Count", "> Go on", "three")), ["Count", "one, two", "Go on", "three"])
        XCTAssertEqual(joined(later, told("> Count", "> Go on", "three, four")), ["Count", "one, two", "Go on", "three, four"])
        XCTAssertNil(joined(later, told("> Count", "> Go on", "one, two three")), "nothing twice")
        // The agent tells the later message in other words, or has one from elsewhere.
        XCTAssertEqual(joined(later, told("> Count", "> <page>Porto</page> Go on", "three")), ["Count", "one, two", "<page>Porto</page> Go on", "three"])
        XCTAssertEqual(joined(later, told("> Count", "> By hand", "Yes.", "> Go on", "three")), ["Count", "one, two", "By hand", "Yes.", "Go on", "three"])
        XCTAssertEqual(joined(later, told("> Count", "> Go on", "three", "> Go on", "four")), ["Count", "one, two", "Go on", "three", "Go on", "four"])
        // Only what it did was there yet. The line comes back from the copy as Aere's own.
        for steps in [Entry(type: "activity", text: "Read 3 files"), Entry(type: "notice", text: ProjectChatStore.savedStepsPrefix + "Read 3 files")] {
            XCTAssertEqual(joined(ChatCopy(entries: [user("Count"), steps]), told("> Count")), ["Count", steps.text])
        }
    }

    /// (Review) An answer on a card, a command, and what the agent did are told in ways of their own.
    func testACutAnswerIsKnownAfterACardACommandAndSteps() {
        let card = [Entry(type: "user", text: "Plan it"), Entry(type: "agent", text: "Sun or rain?"), Entry(type: "user", text: "Sun", from: "your answer"), Entry(type: "agent", text: "Half of")]
        XCTAssertEqual(joined(ChatCopy(entries: card), told("> Plan it", "Sun or rain?", "> Sun")), card.map(\.text))
        for text in ["/review", "/Users/me/a.txt what is this?"] {
            let copy = ChatCopy(entries: [Entry(type: "user", text: "Hi"), Entry(type: "agent", text: "Hello."), Entry(type: "user", text: text), Entry(type: "agent", text: "Half of")])
            XCTAssertEqual(joined(copy, told("> Hi", "Hello.", "> " + text)), copy.entries.map(\.text))
        }
        // Its steps stay as the agent tells them.
        let steps = ChatCopy(entries: [Entry(type: "user", text: "Fix it"), Entry(type: "agent", text: "I'll look."), Entry(type: "activity", text: "Read 3 files"),
                                       Entry(type: "agent", text: "The fault")])
        var rows = told("> Fix it", "I'll look.")
        rows.append(AgentPaneEntry(id: 2, kind: .activity(AgentPaneActivity())))
        XCTAssertEqual(joined(steps, rows), ["Fix it", "I'll look.", "", "The fault"])
        XCTAssertEqual(joined(steps, [rows[0], rows[2]]), ["Fix it", "", "I'll look.", "The fault"])
    }

    /// (Review) Messages written into a running answer: the agent tells all of it in one place.
    func testAnAnswerThatMessagesWereWrittenIntoIsThereOnce() {
        let copy = ChatCopy(entries: ["> Q1", "one", "> Q2", "two", "> Q3", "three"].map { $0.hasPrefix("> ") ? Entry(type: "user", text: String($0.dropFirst(2))) : Entry(type: "agent", text: $0) })
        XCTAssertNil(joined(copy, told("> Q1", "> Q2", "> Q3", "one two three")))
        XCTAssertNil(joined(ChatCopy(entries: Array(copy.entries.prefix(4))), told("> Q1", "one two", "> Q2")))
    }

    /// The agent has nothing of a message at all: Aere ended before it got there, or it left it out.
    func testAMessageThatTheAgentLeftOutStays() {
        func chat(_ rows: String...) -> ChatCopy {
            ChatCopy(entries: rows.map { $0.hasPrefix("> ") ? Entry(type: "user", text: String($0.dropFirst(2))) : Entry(type: "agent", text: $0) })
        }
        XCTAssertEqual(joined(chat("> Count", "one, two", "> Go on", "three"), told("> Count", "one, two")), ["Count", "one, two", "Go on", "three"])
        XCTAssertEqual(joined(chat("> Go on", "Step 1 done.", "> Go on"), told("> Go on", "Step 1 done.")), ["Go on", "Step 1 done.", "Go on"])
        XCTAssertEqual(joined(chat("> Go on", "Step 1 done.", "> Go on", "Step 2"), told("> Go on", "Step 1 done.")), ["Go on", "Step 1 done.", "Go on", "Step 2"])
        XCTAssertEqual(joined(chat("> A", "aa", "> B", "half", "> C", "cc"), told("> A", "aa", "> C", "cc", "> D", "dd")), ["A", "aa", "B", "half", "C", "cc", "D", "dd"])
        XCTAssertEqual(joined(chat("> Rain?", "The rain stops at 5.", "> And wind?", "The"), told("> Rain?", "The rain stops at 5.")), ["Rain?", "The rain stops at 5.", "And wind?", "The"])
        // A chat that was summed up, and began with the same words.
        let summed = chat("> Go on", "step 1", "> Fix X", "fixed", "> Go on", "step 2")
        XCTAssertEqual(joined(summed, told("> Go on", "step 2")), summed.entries.map(\.text))
        // The same words twice.
        let twice = chat("> Count", "one, two", "> Count", "one, two, three")
        XCTAssertEqual(joined(twice, told("> Count", "> Count", "one, two, three")), nil, "all of the first is in the second")
        XCTAssertNil(joined(twice, told("> Count", "one, two", "> Count", "one, two, three")))
        // Two that the agent took as one, and a message that it has somewhere else.
        XCTAssertNil(joined(chat("> A", "aa", "> B", "> C", "cc"), told("> A", "aa", "> B\n\nC", "cc")))
        XCTAssertNil(joined(chat("> A", "aa", "> B", "bb", "> ok", "x"), told("> A", "aa", "> ok", "y", "> B", "bb", "> ok", "x")))
        XCTAssertNil(joined(chat("> A", "aa", "> B", "bb"), told("> A", "aa", "> What about B?", "bb")))
    }

    /// The same in a session that the chat went on in.
    func testACutAnswerStaysInAChatThatWentOn() {
        let note = "\(EarlierChats.noteStart)Hi\" (Codex). \(AgentPickUp.messageFollows)"
        let copy = ChatCopy(entries: [Entry(type: "user", text: "Count"), Entry(type: "agent", text: "None."), Entry(type: "user", text: note, from: "your chat with Codex"),
                                      Entry(type: "user", text: "Count"), Entry(type: "agent", text: "one, two")])
        let all = copy.entries.map(\.text)
        XCTAssertEqual(joined(copy, told("> " + note, "> Count"), wentOn: true), all)
        XCTAssertEqual(joined(copy, told("> " + note), wentOn: true), all)
        XCTAssertEqual(joined(copy, told("> " + note, "> Count", "one, two, three"), wentOn: true), all.dropLast() + ["one, two, three"])
        XCTAssertEqual(joined(copy, told("> " + note, "> Count", "> More", "three"), wentOn: true), all + ["More", "three"])
    }

    /// (Review 2026-12-29) What another project's coordinator wrote is a message like the person's: known where the agent has it, filled in
    /// with its answer where it doesn't, and never there twice.
    func testACoordinatorsMessageIsNeitherLostNorDoubled() {
        func chat(_ rows: String...) -> ChatCopy {
            ChatCopy(entries: rows.map { row in
                row.hasPrefix("< ") ? Entry(type: "user", text: String(row.dropFirst(2)), from: "the coordinator of “Site”")
                    : row.hasPrefix("> ") ? Entry(type: "user", text: String(row.dropFirst(2))) : Entry(type: "agent", text: row)
            })
        }
        let copy = chat("> Ask", "Asked.", "< Red", "Noted.")
        let all = copy.entries.map(\.text)
        XCTAssertNil(joined(copy, told("> Ask", "Asked.", "< Red", "Noted.")))
        XCTAssertNil(joined(copy, told("> Ask", "Asked.", "< Red", "Noted.", "> Thanks", "Any time.")))
        XCTAssertEqual(joined(copy, told("> Ask", "Asked.")), all, "its agent ended before it had the message")
        XCTAssertEqual(joined(copy, told("> Ask", "Asked.", "< Red")), all, "or before its answer")
        // In the middle, and in one that the agent summed up.
        let longer = chat("> Ask", "Asked.", "< Red", "Noted.", "> Go on", "Going.")
        XCTAssertEqual(joined(longer, told("> Ask", "Asked.", "> Go on", "Going.")), longer.entries.map(\.text))
        XCTAssertEqual(joined(longer, told("< Red", "Noted.", "> Go on", "Going.")), longer.entries.map(\.text))
        // A chat that went on in a new session, whose agent doesn't tell the note, with an answer cut short.
        let wentOn = chat("> Hi", "Hello.", "> Ask", "Asked, and more.", "< Red", "Noted.")
        XCTAssertEqual(joined(wentOn, told("> Ask", "Asked,", "< Red", "Noted."), wentOn: true), wentOn.entries.map(\.text))
    }

    /// (Review) A chat that the agent told in full stays the agent's, however it writes the messages down.
    func testAWholeChatIsKnownThoughItIsToldInOtherWays() {
        func chat(_ first: String, _ rest: Entry...) -> ChatCopy {
            ChatCopy(entries: [Entry(type: "user", text: first), Entry(type: "agent", text: "Yes.")] + rest)
        }
        XCTAssertNil(joined(chat("Look at this"), told("> Look at this[@a.txt](file:///a.txt)", "Yes.")))
        XCTAssertNil(joined(chat("Look\u{200B} at\u{2028}th\u{AD}is"), told("> Look at\nthis", "Yes.")))
        XCTAssertNil(joined(chat("Look at this"), told("> <page>Porto</page> Look at this", "Yes.")), "not known at all, but there are as many")
        // The first was stopped while it waited.
        let stopped = ChatCopy(entries: [Entry(type: "user", text: "Never mind"), Entry(type: "notice", text: AgentPaneChat.stoppedBeforeItStarted)]
            + chat("Look at this").entries)
        XCTAssertNil(joined(stopped, told("> Look at this", "Yes.")))
        // The agent tells more than the copy still has.
        XCTAssertNil(joined(chat("With rain?"), told("> Porto?", "Two days.", "> With rain?", "Yes.")))
        // One that sums chats up: the next message only begins as the first one did.
        let greeting = chat("Hi", Entry(type: "user", text: "Hi again"), Entry(type: "agent", text: "Hello again."))
        XCTAssertEqual(joined(greeting, told("> Hi again", "Hello again.")), greeting.entries.map(\.text))
        XCTAssertEqual(joined(greeting, told("> Hi again", "Hello again.", "> More", "More.")), greeting.entries.map(\.text) + ["More", "More."])
    }

    /// A chat that went on in a new session: its agent never has the beginning, whatever the messages say.
    func testAChatThatWentOnKeepsItsBeginning() {
        let note = "\(EarlierChats.noteStart)Hi\" (Claude Code). \(AgentPickUp.messageFollows)"
        let before = [Entry(type: "user", text: "Hi"), Entry(type: "agent", text: "Hello.")]
        let copy = ChatCopy(entries: before + [Entry(type: "user", text: note, from: "your chat with Claude Code"), Entry(type: "user", text: "Hi"),
                                               Entry(type: "agent", text: "Hel")])
        XCTAssertEqual(joined(copy, told("> " + note, "> Hi", "Hello again."), wentOn: true), ["Hi", "Hello.", note, "Hi", "Hello again."])
        // An agent that doesn't tell the note.
        XCTAssertEqual(joined(copy, told("> Hi", "Hello again."), wentOn: true), ["Hi", "Hello.", note, "Hi", "Hello again."])
        // Aere has nothing of the new session yet.
        XCTAssertEqual(joined(ChatCopy(entries: before), told("> " + note, "> And rain?", "Museums."), wentOn: true), ["Hi", "Hello.", note, "And rain?", "Museums."])
        // Only a command in it.
        XCTAssertEqual(joined(ChatCopy(entries: before + [Entry(type: "user", text: "/compact")]), told("> /compact", "Done."), wentOn: true),
                       ["Hi", "Hello.", "/compact", "Done."])
        XCTAssertEqual(joined(copy, [], wentOn: true), copy.entries.map(\.text))
    }

    /// What a deleted profile's chats kept of earlier ones isn't in its folder, and goes too.
    func testADeletedProfileLeavesNothingInTheEarlierChats() async {
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = root.appendingPathComponent("Earlier Chats", isDirectory: true)
        AgentPaneRecentChats.clear()
        defer {
            EarlierChats.resetForTests()
            EarlierChats.folderOverride = nil
            AgentPaneRecentChats.clear()
        }
        func chat(_ id: String, of profile: UUID) -> UUID {
            var chat = AgentPaneLastChat(kind: .claude, sessionID: id, cwd: nil, title: id)
            chat.profileID = profile
            AgentPaneRecentChats.record(chat)
            EarlierChats.carry([Entry(type: "user", text: "Porto?")], key: chat.wireKey, kind: .claude, title: id, isInProject: false, to: chat.wireKey)
            return chat.wireKey
        }
        let (gone, stays) = (chat("one", of: home), chat("two", of: work))
        ChatCopies.profileWasDeleted(home)
        EarlierChats.flushNow()
        let its = await EarlierChats.record(gone), others = await EarlierChats.record(stays)
        XCTAssertNil(its)
        XCTAssertNotNil(others)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["two"])
    }

    /// The session another chat went on from is opened again on its own: it doesn't take that chat's key.
    func testASessionThatWasLeftGetsAKeyOfItsOwn() {
        AgentPaneRecentChats.clear()
        defer { AgentPaneRecentChats.clear() }
        let key = ArtifactCards.chatKey(.claude, sessionID: "old")
        XCTAssertEqual(AgentPaneRecentChats.freeKey(of: "old", kind: .claude), key)
        var on = AgentPaneLastChat(kind: .claude, sessionID: "new", cwd: nil, title: "Porto")
        on.key = key
        AgentPaneRecentChats.record(on)
        XCTAssertNotEqual(AgentPaneRecentChats.freeKey(of: "old", kind: .claude), key)
    }
}
