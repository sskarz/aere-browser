@testable import Aere_Browser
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
        XCTAssertNil(its?.startsEarlier)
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
        let copy = ChatCopy(entries: [Entry(type: "user", text: "first"), Entry(type: "agent", text: long), Entry(type: "user", text: long)], startsEarlier: true)
        XCTAssertEqual(copy.trimmed().entries.map(\.type), ["agent", "user"])
        XCTAssertEqual(copy.trimmed().startsEarlier, true)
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
