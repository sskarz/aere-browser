@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a forwarded message the thread refuses (too many waiting) still left copies of the person's files in the
/// thread's folder.
@MainActor
final class ForwardedFilesUnitTests: AereUnitTestCase {
    func testARefusedForwardLeavesNoCopyBehind() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("forwarded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let source = scratch.appendingPathComponent("notes.txt")
        try Data("hi\n".utf8).write(to: source)
        let chat = AgentPaneChat(choice: AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil,
                                                              models: []), workplace: .sameFolder(scratch))
        addTeardownBlock {
            MainActor.assumeIsolated {
                chat.close()
                try? FileManager.default.removeItem(at: scratch)
            }
        }
        let file = AgentPaneAttachment(id: UUID(), name: "notes.txt", mimeType: "text/plain", byteCount: 3, fileURL: source)
        func forward(_ n: Int) -> AgentPaneForward { AgentPaneForward(note: nil, files: [file], key: "test|\(n)") }

        // A chat that hasn't started keeps them; each gets its own copy, in the chat's folder.
        for n in 0..<AgentPaneChat.maxQueuedMessages {
            XCTAssertTrue(chat.deliver("message \(n)", from: AgentPaneChat.forwardedSource, forward: forward(n)))
        }
        let copies = chat.queuedMessages.compactMap { $0.forward?.files.first?.fileURL }
        XCTAssertEqual(copies.count, AgentPaneChat.maxQueuedMessages)
        XCTAssertFalse(copies.contains(source), "the person's own file is never what the thread holds")
        let folder = try XCTUnwrap(copies.first).deletingLastPathComponent()
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).count
        XCTAssertEqual(before, AgentPaneChat.maxQueuedMessages)

        XCTAssertFalse(chat.deliver("one too many", from: AgentPaneChat.forwardedSource, forward: forward(99)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}
