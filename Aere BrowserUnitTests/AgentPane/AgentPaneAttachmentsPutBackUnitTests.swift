@testable import Aere_Browser
import AppKit
import XCTest

/// (Review) Files going back into the chat box (a stopped Codex turn's queue, a deleted chat brought back, a wake that
/// failed) are capped at the box's 10: those past it are answered and named, never dropped unsaid.
@MainActor
final class AgentPaneAttachmentsPutBackUnitTests: AereUnitTestCase {
    private func files(_ store: AgentPaneAttachmentStore, _ count: Int, prefix: String) throws -> [AgentPaneAttachment] {
        for index in 1...count {
            try store.add(data: Data("\(prefix) \(index)".utf8), name: "\(prefix) \(index).txt", mimeType: "text/plain")
        }
        return store.takePending()
    }

    func testPutBackAnswersTheFilesPastTheBoxsTen() throws {
        let store = AgentPaneAttachmentStore()
        addTeardownBlock { MainActor.assumeIsolated { store.removeAll() } }
        let queued = try files(store, 8, prefix: "queued")
        let typed = try files(store, 4, prefix: "typed")
        XCTAssertTrue(store.putBack(typed).isEmpty, "four fit")

        let left = store.putBack(queued)
        XCTAssertEqual(store.pending.count, AgentPaneAttachmentStore.maxFiles)
        XCTAssertEqual(store.pending.map(\.id), (queued + typed).prefix(AgentPaneAttachmentStore.maxFiles).map(\.id),
                       "what comes back goes first")
        XCTAssertEqual(left.map(\.name), ["typed 3.txt", "typed 4.txt"], "the two that don't fit are answered")
        XCTAssertTrue(left.allSatisfy { FileManager.default.fileExists(atPath: $0.fileURL.path) }, "and still on disk")
    }

    func testGiveBackAnswersTheFilesPastTheBoxsTen() throws {
        let store = AgentPaneAttachmentStore()
        addTeardownBlock { MainActor.assumeIsolated { store.removeAll() } }
        let unsent = try files(store, 6, prefix: "unsent")
        let added = try files(store, 6, prefix: "added")
        store.putBack(added)
        let left = store.giveBack(unsent)
        XCTAssertEqual(store.pending.count, AgentPaneAttachmentStore.maxFiles)
        XCTAssertEqual(left.map(\.name), ["added 5.txt", "added 6.txt"])
        XCTAssertTrue(store.giveBack(unsent).isEmpty, "files already in the box aren't given back twice")
    }

    func testTheNoticeNamesEveryFileLeftOut() throws {
        XCTAssertNil(AgentPaneAttachmentStore.leftOutNotice([]))
        let store = AgentPaneAttachmentStore()
        addTeardownBlock { MainActor.assumeIsolated { store.removeAll() } }
        let two = try files(store, 2, prefix: "shot")
        let one = try XCTUnwrap(AgentPaneAttachmentStore.leftOutNotice([two[0]]))
        XCTAssertTrue(one.contains("shot 1.txt"), one)
        let both = try XCTUnwrap(AgentPaneAttachmentStore.leftOutNotice(two))
        XCTAssertTrue(both.contains("2 files") && both.contains("shot 1.txt, shot 2.txt"), both)
    }
}
