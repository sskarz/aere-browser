//
//  ProjectPluginIconsUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Context tab redesign, 2026-12-26) The marketplaces' pictures of their plugins: which are taken from where, how one is made
//  small, and that a project keeps the ones its plugins have. No network.
//

import AppKit
import Foundation
import XCTest
@testable import Aere_Browser

@MainActor
final class ProjectPluginIconsUnitTests: AereUnitTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        ProjectPluginIcons.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { ProjectPluginIcons.resetForTests() } }
    }

    private func svg(_ body: String, size: String = "24") -> Data {
        Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 24 24\">\(body)</svg>".utf8)
    }

    private func png(_ side: Int, inset: Int = 0) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
    }

    func testOnlyPicturesOfTheMarketplacesAreAskedFor() {
        for logo in ["https://www.gstatic.com/antigravity/plugins/a/logo.svg", "https://www.gstatic.com/a/b.PNG?v=1",
                     "https://raw.githubusercontent.com/openai/plugins/HEAD/plugins/a/assets/logo.png"] {
            XCTAssertTrue(ProjectPluginIcons.isWeb(logo), logo)
        }
        for logo in ["http://www.gstatic.com/a.png", "https://www.gstatic.com.evil.com/a.png", "https://x@www.gstatic.com/a.png", "https://www.gstatic.com:8443/a.png",
                     "https://www.gstatic.com/a.html", "https://www.gstatic.com/../a.png", "https://evil.com/a.png", "/a.png", "file:///a.png", "",
                     "https://raw.githubusercontent.com/someone/else/HEAD/a.png", "https://raw.githubusercontent.com/openai/plugins/HEAD/../../../someone/else/HEAD/a.png",
                     "https://raw.githubusercontent.com/openai/plugins/HEAD/a.html"] {
            XCTAssertFalse(ProjectPluginIcons.isWeb(logo), logo)
        }
        XCTAssertTrue(ProjectPluginIcons.isFile("/x/logo.png"))
        XCTAssertTrue(ProjectPluginIcons.isFile("/x/logo.svg"))
        for logo in ["logo.png", "/x/logo.pdf", "https://www.gstatic.com/a.png"] { XCTAssertFalse(ProjectPluginIcons.isFile(logo), logo) }
    }

    func testAPictureIsMadeSmallAndSaysWhetherItFillsItsTile() throws {
        let full = try XCTUnwrap(ProjectPluginIcons.made(try png(400)))
        XCTAssertEqual(full.image.width, ProjectPluginIcons.side)
        XCTAssertTrue(full.fillsTile)
        XCTAssertEqual(try XCTUnwrap(ProjectPluginIcons.made(try png(400, inset: 80))).fillsTile, false)
        // A drawing.
        XCTAssertEqual(ProjectPluginIcons.made(svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>"))?.fillsTile, true)
        XCTAssertEqual(ProjectPluginIcons.made(svg("<circle cx=\"12\" cy=\"12\" r=\"6\"/>"))?.fillsTile, false)
        // Nothing to see, or no picture at all.
        XCTAssertNil(ProjectPluginIcons.made(svg("")))
        XCTAssertNil(ProjectPluginIcons.made(Data("<html>not found</html>".utf8)))
        XCTAssertNil(ProjectPluginIcons.made(Data()))
    }

    func testOneFromTheWebComesOnceAndIsKept() async throws {
        let logo = "https://www.gstatic.com/antigravity/a.png", picture = try png(64)
        var asked: [URL] = []
        ProjectPluginIcons.testFetch = { url in
            asked.append(url)
            return picture
        }
        XCTAssertNil(ProjectPluginIcons.icon("https://evil.com/a.png"))
        let came = expectation(forNotification: ProjectPluginIcons.didLoad, object: nil) { $0.object as? String == logo }
        XCTAssertNil(ProjectPluginIcons.icon(logo), "on its way")
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        await fulfillment(of: [came], timeout: 5)
        XCTAssertNotNil(ProjectPluginIcons.icon(logo))
        XCTAssertEqual(asked.map(\.absoluteString), [logo])
    }

    func testAMarketplaceSaysWhoseItIs() {
        XCTAssertEqual(ProjectMarket.claude.agent, "claude")
        XCTAssertEqual(ProjectMarket.directory.agent, "claude")
        XCTAssertEqual(ProjectMarket.codex.agent, "codex")
        XCTAssertEqual(ProjectMarket.antigravity.agent, "antigravity")
        XCTAssertEqual(ProjectMarket.own("codex", "mine").agent, "codex")
        XCTAssertNil(ProjectMarket.repo("me/market").agent, "the person added it to Aere")
    }

    func testWhenANoteWasEditedIsShort() {
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        func when(_ seconds: Double) -> String { ProjectContextListRowView.when(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual(when(5), "Now")
        XCTAssertEqual(when(130), "2m ago")
        XCTAssertEqual(when(3 * 3600 + 60), "3h ago")
        XCTAssertEqual(when(90_000), now.addingTimeInterval(-90_000).formatted(.dateTime.month(.abbreviated).day()))
        XCTAssertEqual(when(500 * 86_400), now.addingTimeInterval(-500 * 86_400).formatted(.dateTime.month(.abbreviated).day().year()))
    }
}
