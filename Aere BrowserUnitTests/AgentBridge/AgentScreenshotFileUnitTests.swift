import AereAgentKit
import Foundation
import XCTest

/// (Security audit SEC-G6) `aere screenshot --out` writes only a .png name, never through a symbolic link and never over
/// anything but a regular file; a new file is created, an existing regular .png replaced.
final class AgentScreenshotFileUnitTests: AereUnitTestCase {
    private var folder: URL!
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-shot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    func testANewPngIsWritten() throws {
        let target = path("shot.png")
        XCTAssertNil(AgentScreenshotFile.refusal(forOutPath: target))
        try AgentScreenshotFile.write(png, toOutPath: target)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), png)
        XCTAssertNil(AgentScreenshotFile.refusal(forOutPath: path("UPPER.PNG")))
    }

    func testAnExistingRegularPngIsReplaced() throws {
        let target = path("old.png")
        try Data(repeating: 7, count: 100).write(to: URL(fileURLWithPath: target))
        try AgentScreenshotFile.write(png, toOutPath: target)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), png, "replaced, not appended to")
    }

    func testANameNotEndingInPngIsRefused() throws {
        for name in ["notes.txt", "shot", "shot.png.txt", ".png", ""] {
            let target = name.isEmpty ? "" : path(name)
            XCTAssertNotNil(AgentScreenshotFile.refusal(forOutPath: target), name)
            XCTAssertThrowsError(try AgentScreenshotFile.write(png, toOutPath: target), name)
            if !name.isEmpty { XCTAssertFalse(FileManager.default.fileExists(atPath: target), name) }
        }
        // An existing file of another kind keeps its bytes.
        let notes = path("keep.txt")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: notes))
        XCTAssertThrowsError(try AgentScreenshotFile.write(png, toOutPath: notes))
        XCTAssertEqual(try String(contentsOfFile: notes, encoding: .utf8), "keep")
    }

    func testASymbolicLinkIsNeverFollowed() throws {
        let victim = path("victim.txt")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: victim))
        let link = path("link.png")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: victim)
        XCTAssertNotNil(AgentScreenshotFile.refusal(forOutPath: link))
        XCTAssertThrowsError(try AgentScreenshotFile.write(png, toOutPath: link))
        XCTAssertEqual(try String(contentsOfFile: victim, encoding: .utf8), "keep", "the link's target is untouched")

        // A dangling link isn't followed to create its target either.
        let missing = path("created-through-link.png")
        let dangling = path("dangling.png")
        try FileManager.default.createSymbolicLink(atPath: dangling, withDestinationPath: missing)
        XCTAssertThrowsError(try AgentScreenshotFile.write(png, toOutPath: dangling))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
    }

    func testAFolderNamedPngIsRefused() throws {
        let directory = path("folder.png")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
        XCTAssertNotNil(AgentScreenshotFile.refusal(forOutPath: directory))
        XCTAssertThrowsError(try AgentScreenshotFile.write(png, toOutPath: directory))
    }
}
