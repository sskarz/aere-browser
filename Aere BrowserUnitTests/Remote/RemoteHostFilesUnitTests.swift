@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (iPhone) Photos and files a phone sends with a message (docs/features/chat-media.md, "From the iPhone").
@MainActor
final class RemoteHostFilesUnitTests: AereUnitTestCase {
    private let desk = RemoteHostFiles.shared, phone = "phone-\(UUID().uuidString)"

    override func tearDown() async throws {
        desk.forget(device: phone)
        try await super.tearDown()
    }

    private func part(_ file: UUID, _ name: String = "a.jpg", of all: Data, from: Int, count: Int) -> RemoteFilePart {
        RemoteFilePart(file: file, name: name, total: all.count, from: from, data: Data(all.dropFirst(from).prefix(count)))
    }

    func testPartsComeInAnyWayAndTheFileIsWholeOnce() throws {
        let file = UUID(), all = Data((0..<1_000).map { UInt8(truncatingIfNeeded: $0) })
        XCTAssertEqual(desk.take(part(file, of: all, from: 400, count: 100), from: phone).have, 0, "Aere was started again meanwhile")
        XCTAssertEqual(desk.take(part(file, of: all, from: 0, count: 400), from: phone).have, 400)
        XCTAssertEqual(desk.take(part(file, of: all, from: 0, count: 400), from: phone).have, 400, "sent twice")
        XCTAssertNil(desk.files([file], of: phone), "not whole yet")
        XCTAssertEqual(desk.take(part(file, of: all, from: 700, count: 300), from: phone).have, 400, "one got lost")
        XCTAssertEqual(desk.take(part(file, of: all, from: 400, count: 600), from: phone), RemoteFileState(have: 1_000))
        XCTAssertNil(desk.files([file], of: "another phone"))
        let whole = try XCTUnwrap(desk.files([file], of: phone)?.first)
        XCTAssertEqual(whole.id, file, "the phone knows it by its own id")
        XCTAssertEqual(whole.mimeType, "image/jpeg")
        XCTAssertEqual(try Data(contentsOf: whole.fileURL), all)

        desk.areDone([file], of: phone)
        XCTAssertNil(desk.files([file], of: phone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: whole.fileURL.path))
    }

    func testWhatIsTooBigOrBadlyNamedStaysInItsPlace() throws {
        let file = UUID(), bad = UUID()
        XCTAssertNotNil(desk.take(RemoteFilePart(file: file, name: "a", total: RemoteWire.maxSentFileBytes + 1, from: 0, data: Data()), from: phone).problem)
        XCTAssertNotNil(desk.take(RemoteFilePart(file: file, name: "a", total: 3, from: 0, data: Data([1, 2, 3, 4])), from: phone).problem, "more than it said")
        XCTAssertEqual(desk.take(part(bad, "../../.zshrc", of: Data([1]), from: 0, count: 1), from: phone).have, 1)
        let kept = try XCTUnwrap(desk.files([bad], of: phone)?.first)
        XCTAssertTrue(kept.fileURL.standardizedFileURL.path.hasPrefix(AgentPaneAttachmentStore.rootFolder.standardizedFileURL.path + "/From Phones/"))
        XCTAssertFalse(kept.name.contains("/"))
        XCTAssertFalse(kept.name.hasPrefix("."))
        XCTAssertNil(desk.files([bad, bad], of: phone))
        XCTAssertEqual(desk.files(nil, of: phone), [])
    }

    func testAnEmptyFileAndRoomForTheNext() {
        var all: [UUID] = []
        for _ in 0...RemoteHostFiles.maxFiles {
            let file = UUID()
            all.append(file)
            XCTAssertEqual(desk.take(part(file, "empty.txt", of: Data(), from: 0, count: 0), from: phone), RemoteFileState(have: 0))
        }
        XCTAssertNil(desk.files([all[0]], of: phone), "the oldest made room")
        XCTAssertEqual(desk.files(Array(all.suffix(2)), of: phone)?.map(\.id), Array(all.suffix(2)))
    }

    func testAMessageWithoutItsFilesIsntSent() async {
        let problem = await RemoteHostActions.perform(.send(id: "1", project: RemoteWire.noProject, chat: UUID(), text: "Look", files: [UUID()]), device: phone, isPhone: true)
        XCTAssertEqual(problem, RemoteHostFiles.notThere)
    }

    /// A chat that failed is closed before the next one goes on with its message.
    func testFilesOutliveTheChatThatCouldntTakeThem() throws {
        let failed = AgentPaneAttachmentStore(), next = AgentPaneAttachmentStore()
        defer { next.removeAll() }
        let one = try failed.add(data: Data("a".utf8), name: "a.txt", mimeType: "text/plain")
        let aside = failed.setAside(failed.takePending())
        failed.removeAll()
        let copies = next.copies(of: aside)
        XCTAssertEqual(copies.map(\.id), [one.id])
        AgentPaneAttachmentStore.discardSetAside(aside)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside[0].fileURL.path))
        AgentPaneAttachmentStore.discardSetAside(copies)
        XCTAssertEqual(try Data(contentsOf: copies[0].fileURL), Data("a".utf8), "only what was set aside goes")
    }
}
