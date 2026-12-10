@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// QA of Space icons and Space sharing (2026-12-10): the attacks a careless or hostile user would try. Few scenarios,
/// real presses, the real file path.
@MainActor
final class SpacesIconsSharingQAE2ETests: AereE2ETestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-shareqa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        SpaceSharing.resetForTests()
        try? FileManager.default.removeItem(at: scratch)
        try super.tearDownWithError()
    }

    private func shared(_ json: String, name: String) throws -> URL {
        let file = scratch.appendingPathComponent(name)
        try Data("<html><body><script type=\"application/json\" id=\"aere-shared-space\">\(json)</script></body></html>".utf8)
            .write(to: file)
        return file
    }

    /// A Space bigger than the reader's limit exports as a file Aere itself accepts; a link to the file works; Add
    /// pressed twice adds once; the page served over http gets no offer and adds nothing.
    func testBigSpaceExportsWithinTheLimitSymlinkedFileOpensAndAddIsOneShot() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = try workspace.createSpace(name: "Huge", theme: .blue)
        // 100 folders of 5 tabs: 600 tabs, 700 entries.
        workspace.importPinned((0..<100).map { folder in
            .folder("F\(folder)", (0..<5).map { ImportedBookmark(title: "T\(folder)-\($0)", url: URL(string: "https://h\(folder).example.com/\($0)")!, children: []) })
        }, into: space)
        browser.switchToSpace(space.id)
        let target = scratch.appendingPathComponent("huge.html")
        SpaceSharing.savePanelResponder = { _, _ in target }
        try chooseMenuItem("aere.menu.shareSpace", for: .space(space.id), in: browser)
        let summary = try XCTUnwrap(driver.findView(identifier: "aere.shareSpace.summary", in: window) as? NSTextField)
        XCTAssertTrue(summary.stringValue.contains("left out"), summary.stringValue)
        XCTAssertTrue(driver.pressElement(identifier: "aere.shareSpace.saveHTML", in: window))
        let saved = await waitUntil(timeout: 10) { SpaceSharing.savedFiles.contains(target) }
        XCTAssertTrue(saved)
        let document = try SharedSpaceCodec.read(file: target)
        XCTAssertEqual(document.tabCount + document.folderCount, 500, "cut at the reader's limit, which counts folders")

        // A symbolic link to the file (a synced or linked folder) reads like the file.
        let link = scratch.appendingPathComponent("link.html")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(try SharedSpaceCodec.read(file: link), document)
        // A link to a device is refused, not read.
        let device = scratch.appendingPathComponent("zero.html")
        try FileManager.default.createSymbolicLink(at: device, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
        XCTAssertThrowsError(try SharedSpaceCodec.read(file: device))

        // Add twice (a double click / held Return) adds one Space.
        let before = workspace.spaces.count
        XCTAssertTrue(browser.openSharedSpace(file: link))
        let preview = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertTrue(preview)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.sharedSpacePreview", in: window) as? SharedSpacePreviewCard)
        card.addButton.performClick(nil)
        card.addButton.performClick(nil)
        card.onSubmit?()
        XCTAssertEqual(workspace.spaces.count, before + 1)

        // The same file served by a web site: no offer, nothing added, however the page is written.
        fixtureServer.registerRoute("/qa/shared") { _ in
            .html("<html><body><script type=\"application/json\" id=\"aere-shared-space\">{}</script><script>location.href='aere://x'</script></body></html>")
        }
        let tab = try browser.openTab(url: fixtureURL("/qa/shared"))
        _ = await waitForLoad(of: tab, timeout: 10)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(driver.findView(identifier: "aere.sharedSpaceOffer", in: window)?.isHidden ?? true)
        XCTAssertNil(driver.findView(identifier: "aere.sharedSpacePreview", in: window))
        XCTAssertEqual(workspace.spaces.count, before + 1)
    }

    /// Parsers meet parser bombs: deep arrays and objects, many tiny entries, a huge string, bad numbers.
    func testParserBombsAreRefusedWithoutCrashing() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let deepArray = String(repeating: "[", count: 1_000_000) + String(repeating: "]", count: 1_000_000)
        XCTAssertThrowsError(try SharedSpaceCodec.read(file: shared(deepArray, name: "a.html")))
        let deepObject = String(repeating: "{\"a\":", count: 200_000) + "1" + String(repeating: "}", count: 200_000)
        XCTAssertThrowsError(try SharedSpaceCodec.read(file: shared(deepObject, name: "o.html")))
        let hugeTitle = String(repeating: "T", count: 900_000)
        let big = "{\"format\":\"aere-space\",\"version\":1,\"name\":\"\(hugeTitle)\",\"pinned\":[{\"title\":\"\(hugeTitle)\",\"url\":\"https://a.example.com/\"}]}"
        let document = try SharedSpaceCodec.read(file: shared(big, name: "t.html"))
        XCTAssertEqual(document.name.count, Workspace.maxNameLength)
        XCTAssertEqual(document.pinned.first?.title.count, SharedSpaceLimits.maxTitle)
        XCTAssertThrowsError(try SharedSpaceCodec.read(file: shared("{\"format\":\"aere-space\",\"version\":1.5,\"name\":\"x\"}", name: "v.html")))
        XCTAssertThrowsError(try SharedSpaceCodec.read(file: shared("{\"format\":\"aere-space\",\"version\":\"1\",\"name\":\"x\"}", name: "s.html")))
        // Children that are not a list, a folder with a url, a tab with children: dropped or treated as the folder.
        let odd = "{\"format\":\"aere-space\",\"version\":1,\"name\":\"x\",\"pinned\":[{\"title\":\"f\",\"children\":\"no\"},{\"title\":\"g\",\"url\":5}],\"today\":{}}"
        let tolerated = try SharedSpaceCodec.read(file: shared(odd, name: "d.html"))
        XCTAssertEqual(tolerated.tabCount, 0)
    }

    /// Custom… with text that is not an emoji in the icon field must not wipe the Space's icon.
    func testCustomColourWithABadIconKeepsTheIcon() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = workspace.spaces[0]
        XCTAssertTrue(workspace.updateSpaceIcon(home.id, icon: "🌱"))
        browser.showSpaceEditor(editing: home.id)
        let field = try textField("aere.spaceIconEmojiField", in: window)
        field.stringValue = "not an emoji"
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceThemeOption.custom", in: window))
        XCTAssertEqual(home.icon, "🌱", "icon untouched")
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window), "editor stays open with its error")
        XCTAssertEqual((driver.findView(identifier: "aere.spaceEditorError", in: window) as? NSTextField)?.isHidden, false)
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPicker", in: window))
    }
}
