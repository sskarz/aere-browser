@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (docs/features/zoom.md) ⌘+, ⌘− and ⌘0 on what is in front that is no website in a browser window's tab: a file on this Mac, a
/// Fold, a Paper Plane; and from the View menu. (Websites: `BrowserShellE2ETests.testFindZoomAndReader`. Web apps: `WebAppsE2ETests`.
/// Chats: `AgentPaneE2ETests`.) Bug class: the keys beep, or zoom the page behind.
@MainActor
final class ZoomE2ETests: AereE2ETestCase {
    private func zoomKey(_ characters: String, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: .command, in: window), "⌘\(characters) is taken")
    }

    private func shownZoom(in root: NSView) -> String? {
        root.subviews.lazy.compactMap { $0 as? ZoomIndicatorView }.first { !$0.isHidden }?.accessibilityValue() as? String
    }

    private func menuItem(_ title: String) throws -> NSMenuItem {
        try XCTUnwrap(menuItem(titled: title, in: try XCTUnwrap(NSApp.mainMenu), leavesOnly: true), title)
    }

    /// A page saved on this Mac zooms too, by itself, and keeps its size until Aere quits.
    func testAFileOnThisMacZooms() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-zoom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ["One", "Two"].map { name in
            let file = folder.appendingPathComponent("\(name).html")
            try Data("<!doctype html><title>\(name)</title><h1 id=\"top\">\(name)</h1>".utf8).write(to: file)
            return file
        }
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let beeps = AereSound.silencedBeeps
        let one = try await openTabAndWait(files[0])
        zoomKey("=", in: window)
        zoomKey("=", in: window)
        XCTAssertEqual(try webView(of: one).pageZoom, 1.25, accuracy: 0.001)
        XCTAssertEqual(browser.rootView.zoomIndicator.accessibilityValue() as? String, "125 %")
        let two = try await openTabAndWait(files[1])
        XCTAssertEqual(try webView(of: two).pageZoom, 1, accuracy: 0.001, "another file has its own size")
        let again = try await openTabAndWait(files[0])
        XCTAssertEqual(try webView(of: again).pageZoom, 1.25, accuracy: 0.001)
        zoomKey("0", in: window)
        XCTAssertEqual(try webView(of: again).pageZoom, 1, accuracy: 0.001)
        XCTAssertEqual(try webView(of: one).pageZoom, 1, accuracy: 0.001)
        XCTAssertEqual(AereSound.silencedBeeps, beeps)
    }

    /// The page in the Fold is what the person looks at: the one behind it stays as it is.
    func testAFoldZoomsAndNotThePageBehindIt() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let behind = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertTrue(browser.showPeek(fixtureURL("/zoom/measure", secondary: true)))
        let peek = try XCTUnwrap(browser.peek)
        let loaded = await waitUntil(timeout: 10) { !peek.tab.state.isLoading && peek.tab.state.url != nil }
        XCTAssertTrue(loaded)
        zoomKey("=", in: window)
        XCTAssertEqual(peek.tab.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(behind.pageZoom, 1, accuracy: 0.001)
        XCTAssertEqual(shownZoom(in: peek.card), "110 %", "said over the Fold")
        zoomKey("-", in: window)
        zoomKey("-", in: window)
        XCTAssertEqual(peek.tab.pageZoom, 0.9, accuracy: 0.001)
        zoomKey("0", in: window)
        XCTAssertEqual(peek.tab.pageZoom, 1, accuracy: 0.001)
    }

    /// The keys and the menu zoom the Paper Plane in front, not the browser window's page.
    func testAPaperPlaneZoomsByKeyAndMenu() async throws {
        let behind = try await openTabAndWait(fixtureURL("/page-a", secondary: true))
        let plane = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/zoom/measure")))
        let loaded = await waitUntil(timeout: 10) { !plane.tab.state.isLoading && plane.tab.state.url != nil }
        XCTAssertTrue(loaded)
        let window = try XCTUnwrap(plane.window)
        zoomKey("=", in: window)
        XCTAssertEqual(plane.tab.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(shownZoom(in: try XCTUnwrap(window.contentView)), "110 %")
        app.zoomFrontWindow(.zoomIn, keyWindow: window)
        XCTAssertEqual(plane.tab.pageZoom, 1.25, accuracy: 0.001)
        app.zoomFrontWindow(.zoomReset, keyWindow: window)
        XCTAssertEqual(plane.tab.pageZoom, 1, accuracy: 0.001)
        zoomKey("-", in: window)
        XCTAssertEqual(plane.tab.pageZoom, 0.9, accuracy: 0.001)
        XCTAssertEqual(behind.pageZoom, 1, accuracy: 0.001)
    }

    /// Every way the keys arrive, sent as the keyboard would send them.
    func testTheKeysOfOtherKeyboardsAndTheNumberPad() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/zoom/measure"))
        for (name, characters, code, flags) in [
            ("⇧⌘+", "+", 24, [.command, .shift]), ("number pad", "+", 69, [.command, .numericPad]), ("German", "+", 30, .command), ("Swedish", "+", 27, .command),
        ] as [(String, String, UInt16, NSEvent.ModifierFlags)] {
            driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: code, in: window)
            XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001, name)
            zoomKey("0", in: window)
            XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001, name)
        }
        for (name, characters, code, flags) in [
            ("⇧⌘−", "_", 27, [.command, .shift]), ("number pad", "-", 78, [.command, .numericPad]), ("German", "-", 44, .command),
        ] as [(String, String, UInt16, NSEvent.ModifierFlags)] {
            driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: code, in: window)
            XCTAssertEqual(tab.pageZoom, 0.9, accuracy: 0.001, name)
            zoomKey("0", in: window)
        }
        // With the caret in a field of the page.
        XCTAssertTrue(window.makeFirstResponder(try webView(of: tab)))
        zoomKey("=", in: window)
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
    }

    /// In a split the side with the focus is zoomed, and the percentage stands over that side.
    func testASideOfASplitZoomsAndSaysSoThere() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let left = try await openTabAndWait(fixtureURL("/page-a"))
        let right = try await openTabAndWait(fixtureURL("/zoom/measure", secondary: true))
        browser.selectTab(id: left.id)
        XCTAssertTrue(browser.addToSplit(right.id))
        for (tab, other) in [(left, right), (right, left)] {
            browser.selectTab(id: tab.id)
            window.layoutIfNeeded()
            zoomKey("=", in: window)
            browser.rootView.layoutSubtreeIfNeeded()
            XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
            XCTAssertEqual(other.pageZoom, 1, accuracy: 0.001)
            let page = try webView(of: tab), place = browser.rootView.convert(page.bounds, from: page)
            XCTAssertEqual(browser.rootView.zoomIndicator.frame.midX, place.midX, accuracy: 2)
            zoomKey("0", in: window)
        }
    }

    /// A card over the page keeps the keys from what is behind it. Reader's own words grow.
    func testNothingHiddenBehindACardIsZoomed() async throws {
        defer { AereSettings.shared.defaults.removeObject(forKey: ReaderCard.zoomKey) }
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/article"))
        browser.showHistory()
        XCTAssertNotNil(browser.rootView.overlay)
        XCTAssertFalse(browser.canZoom)
        zoomKey("=", in: window)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
        XCTAssertTrue(browser.rootView.zoomIndicator.isHidden, "and nothing says that something was")
        browser.dismissOverlay()

        let isArticle = await waitUntil { tab.state.isReaderAvailable }
        XCTAssertTrue(isArticle)
        browser.showReader()
        let isOpen = await waitUntil { browser.rootView.overlay?.card is ReaderCard }
        XCTAssertTrue(isOpen)
        let reader = try XCTUnwrap(browser.rootView.overlay?.card as? ReaderCard)
        func size() -> CGFloat { (reader.textView.textStorage?.attribute(.font, at: reader.textView.string.count / 2, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }
        let usual = size()
        zoomKey("=", in: window)
        zoomKey("=", in: window)
        XCTAssertEqual(size(), usual * 1.25, accuracy: 0.01)
        XCTAssertEqual(shownZoom(in: reader), "125 %")
        zoomKey("0", in: window)
        XCTAssertEqual(size(), usual, accuracy: 0.01)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
    }

    /// The menu in front of a window without a page never zooms the browser window behind it; a sign-in window zooms its own page.
    func testOtherWindowsKeepTheMenuToThemselves() async throws {
        let tab = try await openTabAndWait(fixtureURL("/zoom/measure"))
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        app.zoomFrontWindow(.zoomIn, keyWindow: sheet)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200)), content = NSView(frame: page.frame)
        content.addSubview(page)
        let signIn = AppSignInPanel(size: NSSize(width: 300, height: 200), minSize: .zero, identifier: "aere.zoomTest", isTesting: true, contentView: content)
        app.zoomFrontWindow(.zoomIn, keyWindow: signIn)
        zoomKey("=", in: signIn)
        XCTAssertEqual(page.pageZoom, 1.25, accuracy: 0.001)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
    }

    /// With the address bar open the keys zoom the page under it, and what was typed stays.
    func testTheKeysZoomThePageUnderTheOpenAddressBar() async throws {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/zoom/measure"))
        browser.showCommandBar(.currentTab)
        let panel = try XCTUnwrap(commandBarPanel())
        browser.commandBar.input.stringValue = "some words"
        zoomKey("=", in: panel)
        driver.sendKeyEquivalent(characters: "+", modifierFlags: [.command, .numericPad], keyCode: 69, in: panel)
        XCTAssertEqual(tab.pageZoom, 1.25, accuracy: 0.001)
        XCTAssertNotNil(commandBarPanel(), "it stays open")
        XCTAssertEqual(browser.commandBar.input.stringValue, "some words")
        zoomKey("0", in: panel)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
        browser.commandBar.dismiss()
    }

    func testTheViewMenuZoomsAndShowsTheKeys() async throws {
        let tab = try await openTabAndWait(fixtureURL("/zoom/measure"))
        for (title, key) in [("Zoom In", "="), ("Zoom Out", "-"), ("Actual Size", "0")] {
            let item = try menuItem(title)
            XCTAssertEqual(item.keyEquivalent, key, title)
            XCTAssertEqual(item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask), .command, title)
        }
        app.zoomFrontWindow(.zoomIn, keyWindow: try browser.window)
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
        app.zoomFrontWindow(.zoomOut, keyWindow: try browser.window)
        app.zoomFrontWindow(.zoomOut, keyWindow: try browser.window)
        XCTAssertEqual(tab.pageZoom, 0.9, accuracy: 0.001)
        app.zoomFrontWindow(.zoomReset, keyWindow: try browser.window)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
    }
}
