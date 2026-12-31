@testable import Aere_Browser
import AppKit
import XCTest

/// Bug class: a page on the public web makes Aere ask a machine on the person's own network, by a public name that leads there.
final class WebAppFetcherUnitTests: AereUnitTestCase {
    /// `mixed`: names with a public and a private address.
    private func leadsInside(_ address: String, from page: String?, inside: Set<String>, mixed: Set<String> = []) throws -> Bool {
        WebAppFetcher.leadsToPrivateAddress(try XCTUnwrap(URL(string: address)), from: page,
                                            isPublic: { !inside.contains($0) && !mixed.contains($0) }, isInside: { inside.contains($0) })
    }

    func testAPublicNameWithAPrivateAddressIsRefusedOnlyForAPublicPage() throws {
        XCTAssertTrue(try leadsInside("https://sneaky.example.com/icon.png", from: "example.org", inside: ["sneaky.example.com"]))
        XCTAssertFalse(try leadsInside("https://cdn.example.com/icon.png", from: "example.org", inside: []))
        // A page can't buy its way in with a private address beside its public one.
        XCTAssertTrue(try leadsInside("https://sneaky.example.com/icon.png", from: "example.org", inside: ["sneaky.example.com"], mixed: ["example.org"]))
        // A company's site on its own network keeps its icons, from itself and from its other names.
        XCTAssertFalse(try leadsInside("https://app.example.com/icon.png", from: "app.example.com", inside: ["app.example.com"]))
        XCTAssertFalse(try leadsInside("https://cdn.example.com/icon.png", from: "app.example.com", inside: ["app.example.com", "cdn.example.com"]))
        // A local page may ask anywhere, as before.
        XCTAssertFalse(try leadsInside("http://sneaky.example.com/icon.png", from: "localhost", inside: ["sneaky.example.com"]))
        XCTAssertFalse(try leadsInside("http://sneaky.example.com/icon.png", from: nil, inside: ["sneaky.example.com"]))
    }

    private static func makePNG(side: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testBoundedIconReadingAndOffMainThreadDecoding() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("aere-webapp-icon-unit-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let validURL = dir.appendingPathComponent("valid.png")
        try Self.makePNG(side: 128).write(to: validURL)

        let offMain = await Task.detached {
            (Thread.isMainThread,
             WebAppCenter.readAndDecodeIconImage(at: validURL),
             WebAppCenter.readAndDecodeChosenIcon(at: validURL))
        }.value
        XCTAssertFalse(offMain.0, "Icon reading and decoding run off the main thread")
        XCTAssertEqual(offMain.1?.size, NSSize(width: 128, height: 128))
        let chosenPNG = try XCTUnwrap(offMain.2)
        let chosenRep = try XCTUnwrap(NSBitmapImageRep(data: chosenPNG))
        XCTAssertEqual(chosenRep.pixelsWide, WebAppFetcher.iconPixels)
        XCTAssertEqual(chosenRep.pixelsHigh, WebAppFetcher.iconPixels)

        // Corrupt bytes fail cleanly.
        let corruptURL = dir.appendingPathComponent("corrupt.png")
        try Data("not a png at all".utf8).write(to: corruptURL)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: corruptURL))
        XCTAssertNil(WebAppCenter.readAndDecodeChosenIcon(at: corruptURL))

        // SVG disguised as .png is rejected (never decodes vector formats).
        let svgURL = dir.appendingPathComponent("evil.png")
        try Data("<svg xmlns='http://www.w3.org/2000/svg' width='64' height='64'></svg>".utf8).write(to: svgURL)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: svgURL))
        XCTAssertNil(WebAppCenter.readAndDecodeChosenIcon(at: svgURL))

        // Directory URL is rejected.
        let subDir = dir.appendingPathComponent("folder.png", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: subDir))
        XCTAssertNil(WebAppCenter.readAndDecodeChosenIcon(at: subDir))

        // Oversized file is rejected before decoding.
        let hugeURL = dir.appendingPathComponent("huge.png")
        try Data(repeating: 0x41, count: WebAppCenter.maxStoredIconBytes + 1).write(to: hugeURL)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: hugeURL))
        XCTAssertNil(WebAppCenter.readAndDecodeChosenIcon(at: hugeURL, maxBytes: WebAppCenter.maxStoredIconBytes))

        // Oversized pixel dimensions are rejected.
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: validURL, maxPixels: 64))

        // Symlink refused for stored icons, allowed for user-chosen regular targets.
        let linkURL = dir.appendingPathComponent("link.png")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: validURL)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: linkURL))
        XCTAssertNotNil(WebAppCenter.readAndDecodeChosenIcon(at: linkURL))

        // Empty file is rejected.
        let emptyURL = dir.appendingPathComponent("empty.png")
        try Data().write(to: emptyURL)
        XCTAssertNil(WebAppCenter.readAndDecodeIconImage(at: emptyURL))
        XCTAssertNil(WebAppCenter.readAndDecodeChosenIcon(at: emptyURL))
    }
}
