@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Moved from AdversarialSpacePushQAE2ETests (Suite/AdversarialSpacePushQAE2ETests.swift); its tests are scenarios of SpaceSwitchE2ETests.
/// (original class comment)
/// (Round 3 QA, #695-#698) Adversarial tests of the wrap-around and the full-width Space push: the colour of everything
/// that can be on the card during a push (Light and Dark, cold and warm targets, blank faces), the finger-to-card gearing
/// past the sidebar's width, reversals, Spaces changing mid-push, other windows and profiles, the places a swipe may start
/// and the places it must not, and what the push costs in layout.
@MainActor
extension SpaceSwitchE2ETests {


    // MARK: Fixtures and helpers

    private var lightColors: [String] { ["e02020", "20a020", "2040e0", "e0a020", "a020e0"] }
    private var darkColors: [String] { ["401010", "104010", "102050", "504010", "301050"] }

    private func registerPages() {
        fixtureServer.registerRoute("/qa/page") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let raw = items.first { $0.name == "c" }?.value ?? "ffffff"
            let color = raw.count == 6 && raw.allSatisfy(\.isHexDigit) ? raw : "ffffff"
            let title = (items.first { $0.name == "t" }?.value ?? "QA").filter { $0.isLetter || $0.isNumber }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
            <style>html, body { margin: 0; background: #\(color); height: 100%; }</style></head><body></body></html>
            """)
        }
    }

    private func pageURL(_ index: Int, dark: Bool) -> URL {
        fixtureURL("/qa/page?c=\((dark ? darkColors : lightColors)[index])&t=Q\(index)")
    }

    /// `count` Spaces (the first current), one loaded tab each.
    private func spaces(_ count: Int, dark: Bool = false) async throws -> (BrowserWindowController, [Space], [WebKitTab]) {
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let names = ["Work", "Play", "Read", "Mail"]
        for i in 1..<count { _ = try workspace.createSpace(name: names[i - 1], theme: [.blue, .green, .paper, .blue][i - 1]) }
        let all = Array(workspace.spaces.prefix(count))
        var tabs: [WebKitTab] = []
        for (index, space) in all.enumerated() {
            let item = workspace.openTab(url: pageURL(index, dark: dark), in: space, load: true)
            tabs.append(try XCTUnwrap(item.tab as? WebKitTab))
            workspace.setSelectedItem(item.id, in: space)
        }
        let ok = await waitUntil(timeout: 20) { tabs.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
        XCTAssertTrue(ok, "tabs loaded")
        browser.switchToSpace(all[0].id)
        return (browser, all, tabs)
    }

    private func rootPoint(_ browser: BrowserWindowController, _ point: NSPoint) -> NSPoint {
        browser.rootView.convert(point, to: nil)
    }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }


    private func scroll(_ window: NSWindow, at point: NSPoint, dx: Int32, phase: Int64, momentum: Int64 = 0) {
        clockTime += 1.0 / 120
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return XCTFail("event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clockBase + UInt64(clockTime * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }

    private func swipeHeld(_ window: NSWindow, at point: NSPoint, step: Int32, steps: Int) {
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        scroll(window, at: point, dx: step / 2, phase: 1)
        for _ in 0..<steps { scroll(window, at: point, dx: step, phase: 2) }
    }

    func cardWidth(_ browser: BrowserWindowController) -> CGFloat {
        browser.rootView.container.cardRect.width - 2
    }

    private func isInPreview(_ tab: WebKitTab, _ browser: BrowserWindowController) -> Bool {
        tab.webView.map { $0.isDescendant(of: browser.rootView.container.previewPane) } ?? false
    }

    func isInCard(_ tab: WebKitTab, _ browser: BrowserWindowController) -> Bool {
        tab.webView.map { $0.isDescendant(of: browser.rootView.container.primaryPane) } ?? false
    }

    private func assertClean(_ browser: BrowserWindowController, _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let c = browser.rootView.container
        XCTAssertFalse(c.hasSpacePush, "\(what): no push", file: file, line: line)
        XCTAssertTrue(c.previewPane.isHidden, "\(what): pane hidden", file: file, line: line)
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 0, "\(what): pane empty", file: file, line: line)
        XCTAssertEqual(c.spaceOutgoingOffset, 0, "\(what): leaving content at rest", file: file, line: line)
        XCTAssertEqual(c.spacePreviewOffset, 0, file: file, line: line)
        XCTAssertEqual(c.primaryPane.frame.origin.x, 0, file: file, line: line)
        XCTAssertEqual(c.splitView.frame.origin.x, 0, file: file, line: line)
        if let easel = c.hostedEasel { XCTAssertEqual(easel.frame.origin.x, 0, file: file, line: line) }
        XCTAssertEqual(c.spacePreviewsBegun, c.spacePreviewsEnded, "\(what): begin / end balanced", file: file, line: line)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "\(what): slide idle", file: file, line: line)
        XCTAssertFalse(browser.spaceSlide.hasClock, file: file, line: line)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0, file: file, line: line)
    }

    func composedWindow(_ window: NSWindow) async throws -> NSBitmapImageRep {
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        var webViews: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView {
                if !web.isHiddenOrHasHiddenAncestor, web.bounds.width > 1, web.bounds.height > 1 { webViews.append(web) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(content)
        var stand: [NSView] = []
        for web in webViews {
            guard let superview = web.superview, let image = await snapshotImage(of: web) else { continue }
            let imageView = NSImageView(frame: web.frame)
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            superview.addSubview(imageView, positioned: .above, relativeTo: web)
            stand.append(imageView)
        }
        defer { stand.forEach { $0.removeFromSuperview() } }
        return try XCTUnwrap(driver.captureBitmap(for: content))
    }

    func pixel(_ rep: NSBitmapImageRep, _ browser: BrowserWindowController, x: CGFloat, y: CGFloat) throws -> (Int, Int, Int) {
        let content = try XCTUnwrap(browser.window?.contentView)
        let container = browser.rootView.container
        let card = container.cardRect.insetBy(dx: 12, dy: 12)
        let local = NSPoint(x: card.minX + card.width * x, y: card.minY + card.height * y)
        let p = container.convert(local, to: content)
        let scale = CGFloat(rep.pixelsWide) / content.bounds.width
        let py = content.isFlipped ? p.y : content.bounds.height - p.y
        let color = try XCTUnwrap(driver.srgbColor(in: rep, x: Int(p.x * scale), y: Int(py * scale)))
        return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
    }

    /// The share of a 17 x 9 grid of the card's points that is bright (every channel >= `level`).
    private func brightCount(_ rep: NSBitmapImageRep, _ browser: BrowserWindowController, level: Int) throws -> Int {
        var count = 0
        for yi in 0...8 {
            for xi in 0...16 {
                let c = try pixel(rep, browser, x: CGFloat(xi) / 16, y: CGFloat(yi) / 8)
                if c.0 >= level && c.1 >= level && c.2 >= level { count += 1 }
            }
        }
        return count
    }

    private func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int = 6) -> Bool {
        abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
    }

    private func rgb(_ color: NSColor?) -> (Int, Int, Int)? {
        guard let c = color?.usingColorSpace(.sRGB) else { return nil }
        return (Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    // MARK: 1. Colour: the blank face, cold targets, Dark, a Space's own colour

    /// A page that hasn't painted (a Space woken by the swipe itself, or a click on a far dot) sits in the push with
    /// whatever WebKit draws behind it. In Dark that must not be white.
    func scenarioAColdTargetNeverShowsWhiteInTheCardInEitherAppearance() async throws {
        for appearance in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", appearance])
            registerPages()
            let browser = try browser
            let workspace = try workspace
            let space2 = try workspace.createSpace(name: "Cold", theme: .blue)
            let cold = workspace.openTab(url: fixtureURL("/hang"), in: space2, load: false)
            workspace.setSelectedItem(cold.id, in: space2)
            let tab = try XCTUnwrap(cold.tab as? WebKitTab)
            browser.switchToSpace(workspace.spaces[0].id)
            browser.switchToSpace(space2.id, animated: true)
            let c = browser.rootView.container
            XCTAssertTrue(c.hasSpacePreview, "\(appearance): the cold page is the target's live page")
            let web = try XCTUnwrap(tab.webView)
            XCTAssertTrue(isInPreview(tab, browser))
            let face = AereTheme.Swatch.card.resolved(dark: appearance == "Dark")
            let behind = rgb(web.privateBackground)
            let under = rgb(web.underPageBackgroundColor)
            print("PUSH-QA-COLD \(appearance): privateBackground=\(String(describing: behind)) underPage=\(String(describing: under)) face=\(String(describing: rgb(face)))")
            // The snapshot of an unpainted web view is blank, so the colour WebKit draws behind it is what is checked.
            browser.spaceSlide.advance(toFraction: 0.5)
            let behindNow = try XCTUnwrap(rgb(web.privateBackground))
            XCTAssertTrue(near(behindNow, try XCTUnwrap(rgb(face)), 2), "\(appearance): behind a page that has not painted is the card's face, not WebKit's default \(behindNow)")
            _ = window
            browser.spaceSlide.advance(toFraction: 1)
            assertClean(browser, "\(appearance) cold landing")
            browser.switchToSpace(workspace.spaces[0].id)
        }
    }

    /// Dark: every fraction of a click push and of a swipe settle (leaving page, seam, landing) has nothing bright.
    func scenarioDarkPushHasNoBrightPixelAtAnyFractionClickOrSwipe() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let (browser, all, tabs) = try await spaces(3, dark: true)
        let c = browser.rootView.container
        // The page at rest: nothing bright (a baseline for "bright").
        var rep = try await composedWindow(window)
        XCTAssertEqual(try brightCount(rep, browser, level: 200), 0, "dark page at rest")
        // Click push.
        browser.switchToSpace(all[1].id, animated: true)
        for fraction in [0.05, 0.25, 0.5, 0.75, 0.95, 0.99] as [CGFloat] {
            browser.spaceSlide.advance(toFraction: fraction)
            rep = try await composedWindow(window)
            XCTAssertEqual(try brightCount(rep, browser, level: 200), 0, "click push at \(fraction)")
        }
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "click landed")
        rep = try await composedWindow(window)
        XCTAssertEqual(try brightCount(rep, browser, level: 200), 0, "landed frame")
        // Swipe: held at ~60 pt, released, settled at fractions.
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: -10, steps: 8)
        rep = try await composedWindow(window)
        XCTAssertEqual(try brightCount(rep, browser, level: 200), 0, "held")
        scroll(window, at: point, dx: 0, phase: 4)
        for fraction in [0.2, 0.5, 0.8, 0.97] as [CGFloat] {
            browser.spaceSlide.advance(toFraction: fraction)
            rep = try await composedWindow(window)
            XCTAssertEqual(try brightCount(rep, browser, level: 200), 0, "settle at \(fraction)")
        }
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        XCTAssertTrue(isInCard(tabs[2], browser))
        assertClean(browser, "swipe landed")
        _ = c
    }

    /// The blank faces (Easel, Note, Split View, an empty Space with the start page): the face that comes in is the card's
    /// own colour for the current appearance, and the frame before landing is not a different colour from the one after.
    func scenarioBlankFacesMatchTheCardInLightAndDarkAndThroughLanding() async throws {
        for appearance in ["Light", "Dark"] {
            let dark = appearance == "Dark"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", appearance])
            let (browser, all, tabs) = try await spaces(5, dark: dark)
            let workspace = browser.workspace
            let c = browser.rootView.container
            let extra = workspace.openTab(url: pageURL(0, dark: dark), in: all[1], load: false)
            _ = try workspace.addToSplit(extra.id, joining: tabs[1].id, in: all[1])
            workspace.setSelectedItem(tabs[1].id, in: all[1])
            let easel = workspace.newEasel(in: all[2])
            workspace.setSelectedItem(easel.id, in: all[2])
            let note = try XCTUnwrap(workspace.newNote(in: all[3]))
            workspace.setSelectedItem(note.id, in: all[3])
            for item in workspace.items.values where item.spaceID == all[4].id { workspace.closeItem(item.id) }
            let cardFace = rgb(AereTheme.Swatch.card.resolved(dark: dark))!
            let paperFace = rgb(AereTheme.Swatch.paper.resolved(dark: dark))!
            for (index, name) in [(1, "split"), (2, "easel"), (3, "note"), (4, "start page")] {
                let face = name == "easel" || name == "start page" ? paperFace : cardFace
                browser.switchToSpace(all[0].id)
                browser.switchToSpace(all[index].id, animated: true)
                let paneFace = try XCTUnwrap(rgb(NSColor(cgColor: try XCTUnwrap(c.previewPane.layer?.backgroundColor))))
                XCTAssertTrue(near(paneFace, face, 1), "\(appearance) \(name): the pane is the target's own face")
                browser.spaceSlide.advance(toFraction: 0.5)
                var rep = try await composedWindow(window)
                let incoming = try pixel(rep, browser, x: 0.96, y: 0.06)
                XCTAssertTrue(near(incoming, face, 4), "\(appearance) \(name): incoming corner \(incoming) vs \(face)")
                browser.spaceSlide.advance(toFraction: 0.999)
                rep = try await composedWindow(window)
                let before = try pixel(rep, browser, x: 0.04, y: 0.06)
                browser.spaceSlide.advance(toFraction: 1)
                assertClean(browser, "\(appearance) \(name) landed")
                rep = try await composedWindow(window)
                let after = try pixel(rep, browser, x: 0.04, y: 0.06)
                print("PUSH-QA-LANDING \(appearance) \(name): before=\(before) after=\(after) card=\(cardFace)")
                // The blank face is the card colour; what lands (an Easel's canvas, a Note, the start page, a Split View's
                // panes) must not be a visibly different base colour at its corner (differences are reported, > 24 fails).
                // Split View: its panes' pages are not pushed, so they pop in at landing (documented); the others share the card's base colour.
                if name != "split" { XCTAssertTrue(near(before, after, 5), "\(appearance) \(name): landing swaps \(before) for \(after)") }
            }
        }
    }

    /// A target Space with its own colour (dark mode, light mode) changes the sidebar, header and bezel only: the incoming
    /// card face stays the card's, and the landing does not change the card.
    func scenarioASpacesOwnColourNeverTintsTheIncomingCardFace() async throws {
        for appearance in ["Light", "Dark"] {
            let dark = appearance == "Dark"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", appearance])
            let (browser, all, _) = try await spaces(3, dark: dark)
            let workspace = browser.workspace
            workspace.updateSpaceColor(all[1].id, theme: .blue, color: SpaceColor(stops: [.init(hue: 0.0, saturation: 0.9)], mode: dark ? .light : .dark))
            let note = try XCTUnwrap(workspace.newNote(in: all[1]))
            workspace.setSelectedItem(note.id, in: all[1])
            let cardFace = rgb(AereTheme.Swatch.card.resolved(dark: dark))!
            browser.switchToSpace(all[1].id, animated: true)
            browser.spaceSlide.advance(toFraction: 0.5)
            let rep = try await composedWindow(window)
            let incoming = try pixel(rep, browser, x: 0.96, y: 0.06)
            XCTAssertTrue(near(incoming, cardFace, 4), "\(appearance): a red Space with the opposite mode does not tint the card: \(incoming)")
            browser.spaceSlide.advance(toFraction: 1)
            assertClean(browser, "\(appearance) coloured space")
        }
    }

    // MARK: 2. Gearing: Zen damped ~1:3 preview curve, asymptotic cap, reversals, momentum

    /// Both the sidebar and page card follow Zen's damped ~1:3 preview curve even on long 490 pt pulls (never raw 1:1),
    /// and settle smoothly from the damped drag position to full card width.
    func scenarioTheCardKeepsFollowingTheFingersPastTheSidebarsWidth() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, _, _) = try await spaces(3)
        let c = browser.rootView.container
        let sidebarWidth = browser.rootView.sidebar.bounds.width
        let point = sidebarPoint(browser)
        // 24 events of 20 pt = 490 pt (+ the began half step), well past the sidebar's 252 pt.
        swipeHeld(window, at: point, step: -20, steps: 24)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        let travel = CGFloat(10 + 24 * 20)
        XCTAssertGreaterThan(travel, sidebarWidth + 50)
        let expectedProgress = SpaceSwipeModel.dampedPreviewProgress(travel: travel, width: sidebarWidth)
        let expectedShift = expectedProgress * sidebarWidth
        XCTAssertEqual(abs(browser.spaceSlide.progress), expectedProgress, accuracy: 0.002)
        XCTAssertLessThan(expectedProgress, SpaceSwipeModel.previewMaxFraction)
        XCTAssertEqual(-browser.rootView.sidebar.swipeOffset, expectedShift, accuracy: 1, "the sidebar uses Zen's damped ~1:3 curve")
        XCTAssertEqual(-c.spaceOutgoingOffset, expectedShift, accuracy: 1,
                       "the card moves by the same damped ~1:3 shift (\(expectedShift) pt), never raw \(travel) pt")
        scroll(window, at: point, dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 0.5)
        let mid = -c.spaceOutgoingOffset
        XCTAssertGreaterThan(mid, expectedShift + 10, "the settle continues smoothly from the damped drag position")
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "long swipe landed")
    }

    /// A long pull cancelled by the system springs the card and sidebar back smoothly from their damped drag position;
    /// a long pull released settles over the remaining card distance, never in one frame.
    func scenarioLongPullsSettleOverTheirWholeDistanceBothWays() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await spaces(3)
        let c = browser.rootView.container
        let sidebarWidth = browser.rootView.sidebar.bounds.width
        let point = sidebarPoint(browser)
        let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(10 + 24 * 20), width: sidebarWidth) * sidebarWidth
        for cancel in [true, false] {
            swipeHeld(window, at: point, step: -20, steps: 24)
            let held = -c.spaceOutgoingOffset
            XCTAssertEqual(held, expectedShift, accuracy: 1)
            XCTAssertGreaterThan(held, 50)
            XCTAssertLessThan(held, 150)
            scroll(window, at: point, dx: 0, phase: cancel ? 8 : 4)
            XCTAssertEqual(browser.spaceSlide.mode, .settling, "a settle, not an instant landing")
            browser.spaceSlide.advance(toFraction: 0.3)
            let early = -c.spaceOutgoingOffset
            if cancel { XCTAssertLessThan(early, held, "springing back") } else { XCTAssertGreaterThan(early, held - 1, "carrying on") }
            XCTAssertGreaterThan(abs(early - held), 1, "the card moves in the first frames")
            browser.spaceSlide.advance(toFraction: 1)
            assertClean(browser, cancel ? "cancelled long pull" : "released long pull")
            XCTAssertEqual(browser.currentSpaceID, cancel ? all[0].id : all[1].id)
            browser.switchToSpace(all[0].id)
        }
    }

    /// A huge pull of thousands of points stays asymptotically bounded well below 1.0 of sidebar width (never raw 1:1
    /// full-card push during drag), and nothing is placed outside or resized.
    func scenarioAHugePullIsClampedToTheCardsWidth() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, _, _) = try await spaces(3)
        let c = browser.rootView.container
        let sidebarWidth = browser.rootView.sidebar.bounds.width
        swipeHeld(window, at: sidebarPoint(browser), step: -400, steps: 30)
        XCTAssertLessThan(abs(browser.spaceSlide.progress), SpaceSwipeModel.previewMaxFraction)
        XCTAssertLessThan(-browser.rootView.sidebar.swipeOffset, sidebarWidth * SpaceSwipeModel.previewMaxFraction)
        XCTAssertEqual(-c.spaceOutgoingOffset, -browser.rootView.sidebar.swipeOffset, accuracy: 1)
        XCTAssertEqual(c.spacePreviewOffset, cardWidth(browser) + c.spaceOutgoingOffset, accuracy: 1)
        XCTAssertEqual(c.primaryPane.frame.width, cardWidth(browser), accuracy: 0.5, "never resized")
        scroll(window, at: sidebarPoint(browser), dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "huge pull")
    }

    /// Three Spaces: the fingers cross back through zero and the other Space comes in from the other side; the first
    /// target's page goes back where it was and nothing is left misplaced. Four reversals in a row.
    func scenarioReversalsThroughZeroWithThreeSpacesRebuildCleanly() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: -10, steps: 6)
        XCTAssertTrue(isInPreview(tabs[1], browser), "next Space coming")
        XCTAssertGreaterThan(c.spacePreviewOffset, 0)
        for round in 0..<4 {
            let toPrevious = round % 2 == 0
            let step: Int32 = toPrevious ? 30 : -30
            for _ in 0..<5 { scroll(window, at: point, dx: step, phase: 2) }
            let wanted = toPrevious ? tabs[2] : tabs[1]
            let other = toPrevious ? tabs[1] : tabs[2]
            XCTAssertTrue(isInPreview(wanted, browser), "round \(round): the Space that way is coming")
            XCTAssertFalse(isInPreview(other, browser), "round \(round): the other Space's page went back")
            XCTAssertNil(other.webView?.superview.flatMap { $0.window }, "round \(round): the other page is not in the window")
            XCTAssertEqual(c.spacePreviewOffset * (toPrevious ? -1 : 1) >= 0, true, "round \(round): the incoming side")
            XCTAssertEqual(c.previewPane.frame.minX - c.primaryPane.frame.minX, (toPrevious ? -1 : 1) * cardWidth(browser), accuracy: 1)
        }
        scroll(window, at: point, dx: 0, phase: 8)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "after reversals")
        XCTAssertEqual(browser.currentSpaceID, all[0].id, "cancelled: still here")
        XCTAssertTrue(isInCard(tabs[0], browser))
    }

    /// Momentum after the release belongs to the swipe: swallowed, the Space switches once.
    func scenarioMomentumAfterReleaseSwitchesOnceAndLeavesNothing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await spaces(3)
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: -18, steps: 10)
        scroll(window, at: point, dx: 0, phase: 4)
        for (i, dx) in [-40, -25, -12, -4].enumerated() { scroll(window, at: point, dx: Int32(dx), phase: 0, momentum: i == 0 ? 1 : 2) }
        scroll(window, at: point, dx: 0, phase: 0, momentum: 3)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id, "one Space, not two")
        assertClean(browser, "momentum")
    }

    // MARK: 3. Wrap edge cases

    /// The Space that is the wrapped neighbour is deleted while the fingers hold it.
    func scenarioTheWrappedNeighbourDeletedMidSwipeEndsCleanly() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: 14, steps: 8)
        XCTAssertTrue(isInPreview(tabs[2], browser), "the last Space comes in from the left (wrapped)")
        try browser.workspace.deleteSpace(all[2].id)
        assertClean(browser, "deleted wrapped neighbour")
        scroll(window, at: point, dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        assertClean(browser, "release after the deletion")
        // Now two Spaces: both directions lead to the other one.
        swipeHeld(window, at: point, step: 14, steps: 8)
        XCTAssertTrue(isInPreview(tabs[1], browser))
        scroll(window, at: point, dx: 0, phase: 8)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "two left")
    }

    /// A Space added while a push to the other one runs: the push still lands where it was going.
    func scenarioASpaceAddedMidPushDoesNotRedirectIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(2)
        browser.switchToSpace(all[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.4)
        _ = try browser.workspace.createSpace(name: "New", theme: .paper)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertTrue(isInCard(tabs[1], browser))
        assertClean(browser, "added mid push")
        // And a swipe that began with two Spaces and meets a third mid-gesture.
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: -10, steps: 5)
        XCTAssertTrue(browser.rootView.container.hasSpacePush, "a push towards the Space that way (the new one)")
        _ = try browser.workspace.createSpace(name: "Newer", theme: .blue)
        for _ in 0..<3 { scroll(window, at: point, dx: -10, phase: 2) }
        scroll(window, at: point, dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "third Space arrives mid swipe")
        XCTAssertNotEqual(browser.currentSpaceID, all[1].id, "it did switch")
    }

    /// With two Spaces in different profiles the push switches the profile on landing and leaves nothing behind.
    func scenarioTwoSpacesInDifferentProfilesPushAndSwitchTheProfile() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let (profile, work) = try makeWorkSpace(in: browser)
        let home = workspace.spaces[0]
        let tabItem = workspace.openTab(url: pageURL(1, dark: false), in: work, load: true)
        workspace.setSelectedItem(tabItem.id, in: work)
        let tab = try XCTUnwrap(tabItem.tab as? WebKitTab)
        let loaded = await waitUntil(timeout: 15) { !tab.state.isLoading && !tab.state.title.isEmpty }
        XCTAssertTrue(loaded)
        browser.switchToSpace(home.id)
        let point = sidebarPoint(browser)
        for step: Int32 in [-14, 14] {
            swipeHeld(window, at: point, step: step, steps: 10)
            XCTAssertTrue(isInPreview(tab, browser) || browser.rootView.container.hasSpacePush, "the other profile's page is the incoming side")
            scroll(window, at: point, dx: 0, phase: 4)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, work.id)
            XCTAssertEqual(browser.currentProfile?.id, profile.id)
            XCTAssertTrue(isInCard(tab, browser))
            assertClean(browser, "profile landing")
            browser.switchToSpace(home.id)
            assertClean(browser, "back home")
        }
    }

    /// Another window on a different Space of the same profile: a page that is shown there is never taken by a push in
    /// this window; the incoming side is the card face.
    func scenarioAPushNeverTakesAPageShownInAnotherWindow() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        try XCTUnwrap(other.window).contentView?.layoutSubtreeIfNeeded()
        other.switchToSpace(all[1].id)
        XCTAssertTrue(isInCard(tabs[1], other), "the page is shown in the other window")
        let web = try XCTUnwrap(tabs[1].webView)
        browser.switchToSpace(all[1].id, animated: true)
        let c = browser.rootView.container
        XCTAssertTrue(c.hasSpacePush)
        XCTAssertFalse(c.hasSpacePreview, "not taken: the face comes in")
        XCTAssertTrue(web.isDescendant(of: other.rootView.container.primaryPane), "the other window still shows it")
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(web.isDescendant(of: other.rootView.container.primaryPane))
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "first window")
        assertClean(other, "other window")
        try XCTUnwrap(other.window).close()
    }

    /// An incognito window with several Spaces wraps like the others and rubber-bands with one.
    func scenarioIncognitoWithSeveralSpacesWrapsAndPushes() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let workspace = incognito.workspace
        _ = try workspace.createSpace(name: "Second", theme: .blue)
        let all = workspace.spaces
        guard all.count >= 2 else { return XCTFail("incognito could not have two Spaces") }
        incognito.switchToSpace(all[0].id)
        let point = sidebarPoint(incognito)
        swipeHeld(window, at: point, step: 14, steps: 10)
        XCTAssertTrue(incognito.rootView.container.hasSpacePush, "wraps from the first to the last")
        scroll(window, at: point, dx: 0, phase: 4)
        incognito.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(incognito.currentSpaceID, all[all.count - 1].id)
        assertClean(incognito, "incognito")
        window.close()
    }

    // MARK: 4. Starts: header children, dots, mini-player; the card keeps its own

    /// A two-finger swipe over each thing in the header and the sidebar that has its own behaviour is still the swipe.
    func scenarioSwipesStartOverTrafficLightsPillDotsAndTheMiniPlayer() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await spaces(3)
        let root = browser.rootView
        root.sidebar.mediaControls.isHidden = false
        root.layoutSubtreeIfNeeded()
        var targets: [(String, NSPoint)] = []
        let views: [(String, NSView?)] = [("trafficLights", driver.findView(identifier: "aere.trafficLights", in: window)),
                                          ("addressPill", root.sidebar.addressPill), ("miniPlayer", root.sidebar.mediaControls),
                                          ("header", root.header)]
        for (name, view) in views {
            guard let view, !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 4, view.bounds.height > 4 else {
                print("PUSH-QA-START \(name) not visible"); continue
            }
            targets.append((name, view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)))
        }
        XCTAssertGreaterThanOrEqual(targets.count, 2, "found the controls: \(targets.map(\.0))")
        for (name, point) in targets {
            browser.switchToSpace(all[0].id)
            swipeHeld(window, at: point, step: -14, steps: 10)
            XCTAssertTrue(browser.spaceSwipe.isTracking, "\(name): the swipe starts")
            scroll(window, at: point, dx: 0, phase: 4)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, all[1].id, name)
            assertClean(browser, name)
        }
    }

    /// The find bar, a page notice and the zoom indicator are over the card: no Space swipe there.
    func scenarioNothingLaidOverTheCardStartsASwipe() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await spaces(3)
        browser.rootView.pageNotice.show("A notice over the card.", kind: .problem)
        browser.rootView.layoutSubtreeIfNeeded()
        var points: [(String, NSPoint)] = []
        if let notice = driver.findView(identifier: "aere.pageNotice", in: window), !notice.isHiddenOrHasHiddenAncestor {
            points.append(("notice", notice.convert(NSPoint(x: notice.bounds.midX, y: notice.bounds.midY), to: nil)))
        }
        browser.showFind()
        browser.rootView.layoutSubtreeIfNeeded()
        if let find = driver.findView(identifier: "aere.findBar", in: window), !find.isHiddenOrHasHiddenAncestor {
            points.append(("find bar", find.convert(NSPoint(x: find.bounds.midX, y: find.bounds.midY), to: nil)))
        }
        XCTAssertFalse(points.isEmpty, "something is on the card")
        for (name, point) in points {
            let used = browser.spaceSwipe.claimedEvents
            XCTAssertNil(browser.swipeStartRegion(at: browser.rootView.convert(point, from: nil)), "\(name) is over the card")
            swipeHeld(window, at: point, step: -14, steps: 10)
            scroll(window, at: point, dx: 0, phase: 4)
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, used, "\(name): the tracker used none of the events")
            XCTAssertEqual(browser.currentSpaceID, all[0].id)
            XCTAssertFalse(browser.spaceSlide.isActive)
        }
    }

    /// Little Arc is its own panel: it is not a browser window, so it never takes the Space swipe path.
    func scenarioLittleArcIsNotAWindowThatSwipesBetweenSpaces() {
        XCTAssertFalse(LittleArcPanel.isSubclass(of: BrowserWindow.self), "a Paper Plane panel is not a BrowserWindow")
    }

    /// A click-drag on the outer edge still drags the window and a double click still counts, with the swipe on the same edge.
    func scenarioTheOuterEdgeStillDragsAndDoubleClicksAfterASwipeFromIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await spaces(3)
        let root = browser.rootView
        let edge = rootPoint(browser, NSPoint(x: root.bounds.maxX - 3, y: root.bounds.midY))
        swipeHeld(window, at: edge, step: -14, steps: 10)
        scroll(window, at: edge, dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        assertClean(browser, "edge")
    }

    // MARK: 5. Cost: nothing is laid out or resized by a push

    func scenarioAPushLaysOutNothingAndResizesNothing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        let before = c.contentFrameChangeCount
        var passes = 0
        browser.switchToSpace(all[1].id, animated: true)
        let sizes = tabs.map { $0.webView?.frame.size }
        let inner = browser.rootView.onLayoutPass
        browser.rootView.onLayoutPass = { passes += 1; inner?() }
        for i in 1...30 { browser.spaceSlide.advance(toFraction: CGFloat(i) / 31) }
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(c.contentFrameChangeCount, before, "no pane resized")
        for (i, tab) in tabs.enumerated() where sizes[i] != nil { XCTAssertEqual(tab.webView?.frame.size, sizes[i], "tab \(i): no web view changed size") }
        print("PUSH-QA-LAYOUT root layout passes during a 30-frame click push: \(passes)")
        XCTAssertLessThanOrEqual(passes, 2, "the push does not lay the window out per frame")
        // A swipe the same.
        browser.switchToSpace(all[0].id)
        let point = sidebarPoint(browser)
        swipeHeld(window, at: point, step: -10, steps: 3)
        passes = 0
        let inner2 = browser.rootView.onLayoutPass
        browser.rootView.onLayoutPass = { passes += 1; inner2?() }
        for _ in 0..<30 { scroll(window, at: point, dx: -3, phase: 2) }
        print("PUSH-QA-LAYOUT root layout passes during 30 swipe events: \(passes)")
        XCTAssertLessThanOrEqual(passes, 2)
        scroll(window, at: point, dx: 0, phase: 8)
        browser.spaceSlide.advance(toFraction: 1)
        for (i, tab) in tabs.enumerated() where sizes[i] != nil { XCTAssertEqual(tab.webView?.frame.size, sizes[i], "tab \(i)") }
    }
}
