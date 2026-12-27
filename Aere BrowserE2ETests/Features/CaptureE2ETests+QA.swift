@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit
import XCTest

/// Scenarios merged out of `AdversarialCaptureQAE2ETests` (see the test list in `CaptureE2ETests.swift`).
@MainActor
extension CaptureE2ETests {
    func partEveryWayOutOfThePickerLeavesNoOverlayAndGivesTheKeyboardBack() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        let other = try await openTabAndWait(fixtureURL("/capture/blocks?t=Other"))
        browser.selectTab(id: try XCTUnwrap(browser.selectedTabID))
        _ = other
        let first = try XCTUnwrap(browser.selectedTabID)
        _ = first
        AereMotion.durationOverride = 0.2
        AereMotion.holdsClock = true

        func settle() { AereMotion.finishAll(); window.layoutIfNeeded() }
        let current = try XCTUnwrap(browser.selectedTab as? WebKitTab)
        let view = try XCTUnwrap(current.webView)
        _ = webView

        // Esc, right click, ⇧⌘2 again, a command that moves the selection (new tab), Command Bar command.
        let ways: [(String, () -> Void)] = [
            ("Esc", { self.driver.pressKey("\u{1b}", keyCode: 53, in: window) }),
            ("right click", { self.rightClick(at: self.windowPoint(100, 100, in: view), in: window) }),
            ("second shortcut", { self.pressCaptureShortcut(in: window) }),
            ("run captureRegion again", { browser.run(.captureRegion) }),
        ]
        for (name, act) in ways {
            window.makeFirstResponder(view)
            let finished = browser.capture.finishedCount
            let up = await openPicker(in: browser, window: window)
            XCTAssertTrue(up, "\(name): picker opens")
            XCTAssertEqual(overlays(in: window).count, 1, "\(name): exactly one overlay")
            act()
            XCTAssertNil(browser.capture.overlay, "\(name): the picker is over at once")
            XCTAssertEqual(browser.capture.finishedCount, finished + 1, "\(name): one finish")
            XCTAssertEqual(browser.capture.lastOutcome, .cancelled, "\(name)")
            XCTAssertFalse(browser.capture.isRunning, "\(name): not running")
            XCTAssertNil(browser.capture.card, "\(name): no card")
            // It fades; while it does it takes no events.
            for ghost in overlays(in: window) {
                XCTAssertNil(ghost.hitTest(NSPoint(x: 100, y: 100)), "\(name): a fading overlay takes no clicks")
            }
            settle()
            XCTAssertEqual(overlays(in: window).count, 0, "\(name): nothing left behind")
            XCTAssertTrue(isInside(window.firstResponder, view), "\(name): the page has the keyboard back (\(String(describing: window.firstResponder)))")
        }
        // The same without animation (the usual test-host path).
        AereMotion.holdsClock = false
        AereMotion.durationOverride = nil
        window.makeFirstResponder(view)
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertEqual(overlays(in: window).count, 0)
    }

    func partChangingTheSelectionWhilePickingCancelsAndLeavesNothing() async throws {
        let window = start()
        let browser = try browser
        let a = try await openTabAndWait(fixtureURL("/capture/blocks?t=A"))
        let b = try await openTabAndWait(fixtureURL("/capture/blocks?t=B"))
        browser.selectTab(id: a.id)
        // Another tab.
        var up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        browser.selectTab(id: b.id)
        XCTAssertNil(browser.capture.overlay, "A tab switch ends the picker")
        XCTAssertEqual(overlays(in: window).count, 0)
        // Closing the tab under it.
        up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        browser.closeTab(id: b.id)
        window.layoutIfNeeded()
        XCTAssertNil(browser.capture.overlay, "Closing the page ends the picker")
        XCTAssertEqual(overlays(in: window).count, 0)
        // Another Space.
        let workspace = try workspace
        let second = try workspace.createSpace(name: "Second", theme: .blue, profileID: browser.currentSpace.profileID)
        browser.selectTab(id: a.id)
        up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        browser.switchToSpace(second.id, animated: false)
        window.layoutIfNeeded()
        XCTAssertNil(browser.capture.overlay, "A Space switch ends the picker")
        XCTAssertEqual(overlays(in: window).count, 0)
        XCTAssertFalse(browser.capture.isRunning)
    }

    func partAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage() async throws {
        let window = start()
        let browser = try browser
        let (_, _) = try await openCapturePage("/capture/blocks")
        // A Peek opens while the picker is up on the tab.
        var up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        browser.showPeek(fixtureURL("/capture/blocks?r=ffa500&t=Peeked"))
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened)
        window.layoutIfNeeded()
        XCTAssertNil(browser.capture.overlay, "Opening a Fold ends a picker over the page under it")
        XCTAssertEqual(overlays(in: window).count, 0)
        let session = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: session.tab, title: "Peeked")
        XCTAssertTrue(loaded)

        // The Peek closes while the picker is over it.
        up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        XCTAssertTrue(browser.capture.tab === (session.tab as? WebKitTab))
        browser.dismissOverlay()
        let gone = await waitUntil(timeout: 5) { browser.peek == nil }
        XCTAssertTrue(gone)
        window.layoutIfNeeded()
        let ended = await waitUntil(timeout: 3) { browser.capture.overlay == nil }
        XCTAssertTrue(ended, "A picker over a Fold that closed must not linger over the page under it")
        if !ended { browser.cancelCapture() }
        XCTAssertEqual(overlays(in: window).count, 0)
        XCTAssertFalse(browser.capture.isRunning)
    }

    func partCollapsingTheSidebarWhilePickingKeepsTheVeilOnThePage() async throws {
        let window = start()
        let browser = try browser
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        let (_, webView) = try await openCapturePage("/capture/blocks")
        let root = browser.rootView
        window.layoutIfNeeded()
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let before = overlay.convert(webView.bounds, from: webView)
        // A point that is the sidebar now and the page once it is collapsed.
        let probe = NSPoint(x: before.minX / 2, y: before.midY)
        XCTAssertGreaterThan(try veilAlpha(of: overlay, at: probe), 0.1, "The sidebar is veiled too (the whole window can be picked)")
        XCTAssertGreaterThan(try veilAlpha(of: overlay, at: NSPoint(x: before.midX, y: before.midY)), 0.1, "The page is")

        browser.toggleSidebar()
        root.advanceTransition(toFraction: 1)
        window.layoutIfNeeded()
        BrowserRootView.holdsTransitionClock = false
        window.layoutIfNeeded()
        let after = overlay.convert(webView.bounds, from: webView)
        XCTAssertLessThan(after.minX, before.minX, "The page grew over the sidebar's place")
        XCTAssertNotNil(browser.capture.overlay, "The picker stays open over a page that moved")
        XCTAssertGreaterThan(try veilAlpha(of: overlay, at: probe), 0.1, "The veil follows the page into the collapsed sidebar's place")

        // A drag in the newly covered area works and captures the page there.
        let finished = browser.capture.finishedCount
        dragOverPage(from: NSPoint(x: 20, y: 40), to: NSPoint(x: 200, y: 160), in: webView, window: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        // Expanding again while picking.
        let again = await openPicker(in: browser, window: window)
        XCTAssertTrue(again)
        BrowserRootView.holdsTransitionClock = true
        browser.toggleSidebar()
        root.advanceTransition(toFraction: 1)
        BrowserRootView.holdsTransitionClock = false
        window.layoutIfNeeded()
        let ov2 = try XCTUnwrap(browser.capture.overlay)
        let restored = ov2.convert(webView.bounds, from: webView)
        XCTAssertEqual(restored.minX, before.minX, accuracy: 1)
        XCTAssertGreaterThan(try veilAlpha(of: ov2, at: probe), 0.1, "After expanding, the veil still covers the whole window")
        browser.cancelCapture()
    }

    func partResizingTheWindowAndTheCommandBarWhilePickingStayCoherent() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        var up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        // Start a drag, resize in the middle, finish: no crash, a valid capture inside the page.
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let start = windowPoint(30, 50, in: webView)
        let mid = windowPoint(200, 150, in: webView)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        }
        window.sendEvent(try XCTUnwrap(event(.leftMouseDown, start)))
        window.sendEvent(try XCTUnwrap(event(.leftMouseDragged, mid)))
        var frame = window.frame
        frame.size.width -= 160
        frame.size.height -= 120
        window.setFrame(frame, display: true)
        window.layoutIfNeeded()
        XCTAssertTrue(browser.capture.overlay === overlay, "Resizing doesn't end the picker")
        XCTAssertEqual(overlay.frame.size, browser.rootView.bounds.size)
        let finished = browser.capture.finishedCount
        window.sendEvent(try XCTUnwrap(event(.leftMouseUp, windowPoint(220, 160, in: webView))))
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let w, let h, _)? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        XCTAssertGreaterThan(w, 0)
        XCTAssertGreaterThan(h, 0)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // The Command Bar while picking: whatever happens, Esc twice leaves neither behind.
        up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        browser.showCommandBar(.newTab)
        window.layoutIfNeeded()
        for _ in 0..<2 {
            if let panel = commandBarPanel() { panel.orderOut(nil) }
            browser.commandBar.dismiss()
        }
        browser.cancelCapture()
        XCTAssertNil(browser.capture.overlay)
        XCTAssertEqual(overlays(in: window).count, 0)
        XCTAssertNil(commandBarPanel())
    }

    func partTwoWindowsEachHaveTheirOwnPicker() async throws {
        let window = start()
        let first = try browser
        // (A new window starts on the page the first one shows and takes its web view: open the second one first.)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        let tab2 = second.openTab(url: fixtureURL("/capture/blocks?t=Two"))
        let loaded2 = await waitForLoad(of: tab2, title: "Two")
        XCTAssertTrue(loaded2)
        let tab1 = first.openTab(url: fixtureURL("/capture/blocks?t=One"))
        let loaded1 = await waitForLoad(of: tab1, title: "One")
        XCTAssertTrue(loaded1)
        first.run(.captureRegion)
        let up1 = await waitForPicker(in: first)
        XCTAssertTrue(up1, "\(String(describing: first.capture.lastOutcome))")
        second.run(.captureRegion)
        let up2 = await waitForPicker(in: second)
        XCTAssertTrue(up2)
        XCTAssertNotNil(first.capture.overlay, "The first window's picker is still up")
        XCTAssertNotNil(second.capture.overlay)
        XCTAssertEqual(overlays(in: window).count, 1)
        XCTAssertEqual(overlays(in: secondWindow).count, 1)
        // The second completes; the first is untouched.
        let finished = second.capture.finishedCount
        dragOverPage(from: region.from, to: region.to, in: try webView(of: tab2), window: secondWindow)
        let outcome = await waitForCaptureOutcome(after: finished, in: second)
        guard case .captured? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        XCTAssertNotNil(first.capture.overlay)
        XCTAssertEqual(second.capture.picture?.title, "Two")
        // Closing a window with a picker up is quiet.
        first.cancelCapture()
        let again = await openPicker(in: first, window: window)
        XCTAssertTrue(again)
        window.close()
        _ = await waitUntil(timeout: 3) { AereAppController.shared.browserControllers.count == 1 }
        secondWindow.close()
    }

    func partDegenerateReversedAndOutOfBoundsDrags() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let finished = browser.capture.finishedCount

        // On bare page (no part to snap to), a click with no movement, a 1×1 and a 3×3 drag: still picking, nothing
        // selected, no capture.
        driver.clickInWindow(at: windowPoint(270, 220, in: webView), in: window)
        _ = await waitUntil(timeout: 5) { !overlay.isResolvingClick }
        XCTAssertTrue(browser.capture.overlay === overlay)
        dragOverPage(from: NSPoint(x: 270, y: 220), to: NSPoint(x: 271, y: 221), in: webView, window: window, steps: 1)
        _ = await waitUntil(timeout: 5) { !overlay.isResolvingClick }
        XCTAssertTrue(browser.capture.overlay === overlay)
        dragOverPage(from: NSPoint(x: 270, y: 220), to: NSPoint(x: 273, y: 223), in: webView, window: window, steps: 3)
        _ = await waitUntil(timeout: 5) { !overlay.isResolvingClick }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(browser.capture.overlay === overlay, "3 × 3 is too small")
        XCTAssertEqual(browser.capture.finishedCount, finished)
        XCTAssertEqual(driver.findView(identifier: "aere.captureSelection", in: window)?.accessibilityValue() as? String ?? "", "")

        // 4 × 4 is the smallest capture.
        dragOverPage(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 104, y: 104), in: webView, window: window, steps: 2)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let tinyW, let tinyH, _)? = outcome else { return XCTFail("4 × 4: \(String(describing: outcome))") }
        XCTAssertEqual(tinyW, tinyH)
        // A region is captured at the screen's backing scale (`PageCapture.captureScale`): 4 pt is 8 px on a Retina
        // screen but 4 px on a 1x display such as the 5120 x 1440 ultrawide, so the floor is 4 pt in pixels.
        XCTAssertGreaterThanOrEqual(CGFloat(tinyW), 4 * window.backingScaleFactor)

        // Forward and reverse drags give the same picture size.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        outcome = await pick(from: region.from, to: region.to, in: browser, window: window, webView: webView)
        guard case .captured(let fw, let fh, _)? = outcome else { return XCTFail("forward \(String(describing: outcome))") }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        outcome = await pick(from: region.to, to: region.from, in: browser, window: window, webView: webView)
        guard case .captured(let rw, let rh, _)? = outcome else { return XCTFail("reverse \(String(describing: outcome))") }
        XCTAssertEqual(rw, fw)
        XCTAssertEqual(rh, fh)
        let rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        let scale = Double(rep.pixelsWide) / 230
        XCTAssertTrue(try pixel(rep, x: Int(40 * scale), y: Int(30 * scale), is: 0xE02020), "The red block is where a reverse drag says")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // A drag that leaves the page (and the window) is clamped to it.
        let bounds = webView.bounds
        outcome = await pick(from: NSPoint(x: bounds.width - 100, y: bounds.height - 80), to: NSPoint(x: bounds.width + 4_000, y: bounds.height + 4_000),
                             in: browser, window: window, webView: webView)
        guard case .captured(let ow, let oh, _)? = outcome else { return XCTFail("out of bounds \(String(describing: outcome))") }
        XCTAssertEqual(Double(ow) / Double(fw) * 230, 100, accuracy: 3, "Clamped at the page's right edge")
        XCTAssertEqual(Double(oh) / Double(fh) * 150, 80, accuracy: 3, "Clamped at the page's bottom edge")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // Starting in the sidebar picks part of the window (chrome and page together).
        let finishedBefore = browser.capture.finishedCount
        let again = await openPicker(in: browser, window: window)
        XCTAssertTrue(again)
        driver.dragPath(from: NSPoint(x: 30, y: 300), to: windowPoint(200, 200, in: webView), in: window)
        let windowOutcome = await waitForCaptureOutcome(after: finishedBefore, in: browser)
        guard case .captured? = windowOutcome else { return XCTFail("From the sidebar: \(String(describing: windowOutcome))") }
        XCTAssertNil(browser.capture.picture?.sourceURL, "A picture of the window isn't kept as the page's")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
    }

    func partPickerAndCaptureWithReduceMotionAndOverASplitDivider() async throws {
        let window = start(arguments: ["--reduce-motion"])
        let browser = try browser
        let first = try await openTabAndWait(fixtureURL("/capture/blocks?t=Left"))
        let second = try await openTabAndWait(fixtureURL("/capture/blocks?r=ffa500&t=Right"))
        browser.selectTab(id: first.id)
        XCTAssertTrue(browser.addToSplit(second.id))
        browser.focusPane(0)
        let view = try webView(of: first)
        // A drag that starts in the left pane and ends over the other pane is clamped to the left pane.
        let width = view.bounds.width
        let outcome = await pick(from: NSPoint(x: width - 120, y: 60), to: windowPointToView(NSPoint(x: width + 400, y: 200)),
                                 in: browser, window: window, webView: view)
        guard case .captured(let w, _, _)? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        let picture = try XCTUnwrap(browser.capture.picture)
        XCTAssertEqual(picture.title, "Left")
        let scale = Double(picture.rendered.pixelWidth) / 120
        XCTAssertLessThanOrEqual(Double(w), 121 * scale, "Not wider than what is left of the pane")
        XCTAssertEqual(overlays(in: window).count, 0, "Reduce Motion: nothing fading")
    }

    func partPagesThatAreOdd() async throws {
        let window = start()
        let browser = try browser

        // about:blank has no page; a data: page can't be captured. Capture Whole Page refuses both; a region is picked
        // from the window instead (2026-12-14: capturing a region works everywhere).
        let blank = browser.openTab(url: URL(string: "about:blank")!)
        _ = await waitUntil { !blank.state.isLoading }
        browser.run(.captureRegion)
        var up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "about:blank: the picker is over the window")
        XCTAssertEqual(browser.capture.overlay?.pageless, true)
        XCTAssertTrue(browser.cancelCapture())
        var finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let blankOutcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(blankOutcome, .refused(.noPage))
        XCTAssertFalse(browser.capture.isRunning)
        let dataTab = browser.openTab(url: URL(string: "data:text/html,<title>Data</title><h1>hello</h1>")!)
        _ = await waitForLoad(of: dataTab, title: "Data")
        browser.run(.captureRegion)
        up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "A data: page: the picker is over the window")
        XCTAssertEqual(browser.capture.overlay?.pageless, true)
        XCTAssertTrue(browser.cancelCapture())
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let dataOutcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(dataOutcome, .refused(.unsupportedPage))

        // A crashed page: refused with the crash message; nothing left running.
        let (crashTab, _) = try await openCapturePage("/capture/blocks?t=Crash")
        let webTab = try XCTUnwrap(crashTab as? WebKitTab)
        let pid = try XCTUnwrap(webTab.webView?.value(forKey: "_webProcessIdentifier") as? Int32)
        kill(pid, SIGKILL)
        let crashed = await waitUntil(timeout: 10) { webTab.state.isCrashed }
        XCTAssertTrue(crashed)
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let crashOutcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(crashOutcome, .refused(.crashed))
        XCTAssertFalse(browser.capture.isRunning)
        XCTAssertEqual(browser.rootView.pageNotice.message, CaptureError.crashed.message)
        // A region of a crashed page's window (its crash notice) can still be picked.
        browser.run(.captureRegion)
        up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        XCTAssertEqual(browser.capture.overlay?.pageless, true)
        XCTAssertTrue(browser.cancelCapture())
        XCTAssertFalse(browser.capture.isRunning)
        _ = window
    }

    func partAPageThatCrashesMidCaptureIsRefusedNotHung() async throws {
        let window = start()
        let browser = try browser
        let (tab, webView) = try await openCapturePage("/capture/tall?h=3000")
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        WebKitTab.captureStageHook = { _ in
            if let pid = webTab.webView?.value(forKey: "_webProcessIdentifier") as? Int32 { kill(pid, SIGKILL) }
            _ = await self.waitUntil(timeout: 10) { webTab.state.isCrashed }
        }
        let finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        XCTAssertNotNil(outcome, "A crash mid-capture finishes the request")
        if case .captured? = outcome { XCTFail("A crashed page produced a picture") }
        XCTAssertFalse(browser.capture.isRunning)
        XCTAssertNil(browser.capture.card)
        _ = (window, webView)
    }

    func partZoomedWholePageAndCrossOriginFramesAndPDF() async throws {
        let window = start()
        let browser = try browser
        let (tab, webView) = try await openCapturePage("/capture/tall?h=3000")
        webView.pageZoom = 1.5
        var finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        guard case .captured(let width, let height, .page)? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        let scale = Double(width) / Double(webView.bounds.width)
        print("CAPTURE-QA-METRIC zoom 150%: \(width)x\(height) px, scale \(scale), view \(webView.bounds.size)")
        XCTAssertEqual(Double(height) / scale, 3000 * 1.5, accuracy: 6, "The whole zoomed page, top to bottom")
        let rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        XCTAssertTrue(try pixel(rep, x: 20, y: 20, is: 0xE02020), "Top: red")
        XCTAssertTrue(try pixel(rep, x: 20, y: rep.pixelsHigh - 20, is: 0x2040E0), "Bottom: blue")
        XCTAssertTrue(try pixel(rep, x: 20, y: Int(1_050 * 1.5 * scale), is: 0x20A020), "The green block is at 1000..1100 css px × zoom")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = tab

        // Iframes (same-origin and cross-origin): a region over one has its pixels.
        for (name, query, hex) in [("same-origin", "?same=1", 0xE02020), ("cross-origin", "", 0xE02020)] {
            let (_, frameView) = try await openCapturePage("/qa/frame\(query)")
            _ = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: "/capture/blocks") > 0 }
            try await Task.sleep(for: .milliseconds(500))
            let region = await pick(from: NSPoint(x: 50, y: 70), to: NSPoint(x: 250, y: 200), in: browser, window: window, webView: frameView)
            guard case .captured? = region else { return XCTFail("\(name) frame region \(String(describing: region))") }
            let frameRep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
            let frameScale = Double(frameRep.pixelsWide) / 200
            let hit = try pixel(frameRep, x: Int(60 * frameScale), y: Int(80 * frameScale), is: hex)
            print("CAPTURE-QA-METRIC \(name) iframe in a region capture: red block \(hit ? "present" : "MISSING")")
            XCTAssertTrue(hit, "\(name): the iframe's own red block is in the picture")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
        }
        let (_, _) = try await openCapturePage("/qa/frame")
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        guard case .captured? = outcome else { return XCTFail("frame page \(String(describing: outcome))") }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // A PDF document in the tab: finishes one way or the other, in bounded time, leaving nothing running.
        let pdf = browser.openTab(url: fixtureURL("/qa/doc.pdf"))
        _ = await waitUntil(timeout: 10) { !pdf.state.isLoading && pdf.state.url != nil }
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        print("CAPTURE-QA-METRIC pdf whole page: \(String(describing: outcome))")
        XCTAssertNotNil(outcome)
        XCTAssertFalse(browser.capture.isRunning)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
    }

    func partFixedHeaderWideAndEndlesslyGrowingPages() async throws {
        let window = start()
        let browser = try browser

        // A fixed header on a 10,000 pt page: how many times is it drawn?
        _ = try await openCapturePage("/qa/fixed")
        var finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 60)
        guard case .captured(let width, let height, _)? = outcome else { return XCTFail("fixed: \(String(describing: outcome))") }
        let rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        let scale = Double(height) / 10_000
        var redRows: [Int] = []
        var inRed = false
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            let red = try pixel(rep, x: 20, y: y, is: 0xE02020, tolerance: 30)
            if red && !inRed { redRows.append(y) }
            inRed = red
        }
        print("CAPTURE-QA-METRIC fixed header: \(width)x\(height), scale \(scale), red bands start at \(redRows.map { Int(Double($0) / scale) }) pt")
        XCTAssertTrue(try pixel(rep, x: 20, y: rep.pixelsHigh - 20, is: 0x2040E0), "The bottom block is there")
        XCTAssertEqual(redRows.count, 1, "A fixed header shows once, at the top (bands at \(redRows.map { Int(Double($0) / scale) }) pt)")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // A very wide page is captured at the window's width, from its left edge.
        let (_, wide) = try await openCapturePage("/qa/wide")
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        guard case .captured(let ww, _, _)? = outcome else { return XCTFail("wide: \(String(describing: outcome))") }
        let wideRep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        let wideScale = Double(ww) / Double(wide.bounds.width)
        XCTAssertTrue(try pixel(wideRep, x: Int(60 * wideScale), y: Int(60 * wideScale), is: 0xE02020), "The left edge is there")
        print("CAPTURE-QA-METRIC wide page: \(ww) px for a view \(wide.bounds.width) pt wide")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // A page that grows forever: the cap holds and the request finishes in bounded time.
        let (_, _) = try await openCapturePage("/qa/grow")
        try await Task.sleep(for: .seconds(1))
        finished = browser.capture.finishedCount
        let began = Date()
        browser.run(.captureWholePage)
        outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 90)
        let took = Date().timeIntervalSince(began)
        print("CAPTURE-QA-METRIC growing page: \(String(describing: outcome)) in \(String(format: "%.1f", took)) s")
        XCTAssertNotNil(outcome, "Finishes (picture or refusal)")
        if case .captured(_, let h, _)? = outcome { XCTAssertLessThanOrEqual(h, 16_384, "The pixel cap holds") }
        XCTAssertLessThan(took, 80)
        XCTAssertFalse(browser.capture.isRunning)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
    }

    func partAddToAnEaselThatWasDeletedArchivedOrDeletedWhileEncoding() async throws {
        let window = start()
        let browser = try browser
        let workspace = try workspace
        let (_, webView) = try await openCapturePage("/capture/blocks")
        _ = try await captureCard(in: browser, window: window, webView: webView)
        let space = browser.currentSpace
        let deleted = workspace.newEasel(in: space).id
        let archived = workspace.newEasel(in: space).id
        let racing = workspace.newEasel(in: space).id
        let gone = CaptureOutcome.refused(.failed("That Sketchbook is gone."))

        workspace.deleteForGood(deleted)
        var finished = browser.capture.finishedCount
        browser.addCaptureToEasel(nil, choice: .easel(deleted))
        XCTAssertEqual(browser.capture.lastOutcome, gone, "A deleted Sketchbook")
        XCTAssertEqual(browser.capture.finishedCount, finished + 1)
        XCTAssertFalse(browser.capture.card?.isBusy ?? true)

        workspace.archive(archived)
        finished = browser.capture.finishedCount
        browser.addCaptureToEasel(nil, choice: .easel(archived))
        XCTAssertEqual(browser.capture.lastOutcome, gone, "An archived Sketchbook")

        // Deleted while the picture is being encoded.
        finished = browser.capture.finishedCount
        browser.addCaptureToEasel(nil, choice: .easel(racing))
        workspace.deleteForGood(racing)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .refused(.failed("The picture couldn't be added to the Sketchbook.")))
        workspace.easelImages?.drain()
        let folder = try XCTUnwrap(workspace.easelImages?.root)
        let leftovers = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path))?.filter { $0.contains(racing.uuidString) && $0.hasSuffix(".png") } ?? []
        XCTAssertEqual(leftovers, [], "No picture file for a Sketchbook that is gone")
        XCTAssertFalse(browser.capture.card?.isBusy ?? true, "The card is usable again")
        // The card still works.
        finished = browser.capture.finishedCount
        browser.addCaptureToEasel(nil, choice: .new)
        let ok = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .addedToEasel? = ok else { return XCTFail("After the failures a new Sketchbook works: \(String(describing: ok))") }
    }

    func partAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows() async throws {
        let window = start()
        let first = try browser
        let workspace = try workspace
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let tab = first.openTab(url: fixtureURL("/capture/blocks"))
        let loaded = await waitForLoad(of: tab, title: "Capture Blocks")
        XCTAssertTrue(loaded)
        let webView = try webView(of: tab)
        for (zoom, scroll) in [(4.0, 5_000.0), (0.1, -3_000.0), (2.0, 0.0)] {
            let easel = workspace.newEasel(in: first.currentSpace).id
            var document = EaselDocument()
            document.view = .init(x: -10_000, y: -10_000, width: 30_000, height: 30_000, scrollX: scroll, scrollY: scroll, zoom: zoom)
            workspace.updateEasel(easel, document: document)
            second.selectTab(id: easel)
            second.window?.layoutIfNeeded()
            let canvas = try XCTUnwrap(second.easelCanvases[easel], "The second window shows the Sketchbook")
            XCTAssertEqual(Double(canvas.zoom), zoom, accuracy: 0.01)
            first.selectTab(id: tab.id)
            _ = try await captureCard(in: first, window: window, webView: webView)
            let finished = first.capture.finishedCount
            first.addCaptureToEasel(nil, choice: .easel(easel))
            let outcome = await waitForCaptureOutcome(after: finished, in: first)
            XCTAssertEqual(outcome, .addedToEasel(easel), "zoom \(zoom)")
            let seen = await waitUntil(timeout: 5) { canvas.document.clips.count == 1 }
            XCTAssertTrue(seen, "zoom \(zoom): the other window's canvas follows the save")
            let clip = try XCTUnwrap(workspace.easelDocument(easel).clips.first)
            let rect = CGRect(x: clip.x, y: clip.y, width: clip.width ?? 320, height: clip.height ?? 240)
            let visible = canvas.visibleCanvasRect
            print("CAPTURE-QA-METRIC easel zoom \(zoom): clip \(rect) visible \(visible)")
            XCTAssertTrue(visible.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)),
                          "zoom \(zoom): the new card's corner is on screen (clip \(rect), visible \(visible))")
            first.dismissCaptureCard()
        }
        second.window?.close()
    }

    func partFiftyCapturesInARowIntoOneEasel() async throws {
        let window = start()
        let browser = try browser
        let workspace = try workspace
        let (_, webView) = try await openCapturePage("/capture/blocks")
        var easelID: UUID?
        let began = Date()
        for i in 0..<50 {
            let finished = browser.capture.finishedCount
            browser.run(.captureToEasel)
            let up = await waitForPicker(in: browser)
            XCTAssertTrue(up, "capture \(i)")
            dragOverPage(from: NSPoint(x: 20, y: 20), to: NSPoint(x: 120 + CGFloat(i * 11), y: 90 + CGFloat(i * 7)), in: webView, window: window, steps: 2)
            // (The picture counts first, then the Sketchbook that got it.)
            let outcome = await waitForCaptureOutcome(after: finished + 1, in: browser, timeout: 20)
            guard case .addedToEasel(let id)? = outcome else { return XCTFail("capture \(i): \(String(describing: outcome))") }
            if let easelID { XCTAssertEqual(id, easelID, "Always the last used Sketchbook") } else { easelID = id }
        }
        XCTAssertNil(browser.capture.picture, "A direct capture's bytes are let go once it is delivered")
        print("CAPTURE-QA-METRIC 50 captures to a Sketchbook: \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        let id = try XCTUnwrap(easelID)
        let document = workspace.easelDocument(id)
        XCTAssertEqual(document.clips.count, 50)
        XCTAssertEqual(Set(document.clips.compactMap(\.imageFile)).count, 50, "A file each")
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, 1)
        workspace.easelImages?.drain()
        for clip in document.clips {
            let url = try XCTUnwrap(workspace.easelImageURL(easelID: id, fileName: try XCTUnwrap(clip.imageFile)))
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
            XCTAssertGreaterThan(size, 0)
            XCTAssertLessThanOrEqual(size, EaselImageStore.maxImageBytes)
            XCTAssertLessThanOrEqual(try bitmap(of: try Data(contentsOf: url)).pixelsWide, 1_280)
        }
        let json = try JSONEncoder().encode(document)
        print("CAPTURE-QA-METRIC 50-clip document: \(json.count) bytes")
        XCTAssertLessThan(json.count, 60_000, "The document holds names, not pictures")
        // The Library store has all 50 too, files and sidecars in step.
        let profile = browser.currentSpace.profileID
        let names = captureFiles(profileID: profile)
        XCTAssertEqual(names.filter { $0.hasSuffix(".png") }.count, 50)
        XCTAssertEqual(names.filter { $0.hasSuffix(".json") }.count, 50)
        XCTAssertEqual(Set(names.filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }),
                       Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }))
    }

    func partSaveFailuresAreNoticesAndCopyTouchesOnlyThePrivatePasteboard() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        _ = try await captureCard(in: browser, window: window, webView: webView)
        let folder = outputFolder!
        // A folder that doesn't exist, a directory, and a read-only folder.
        let readOnly = folder.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }
        let occupied = folder.appendingPathComponent("taken.png", isDirectory: true)
        try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: occupied.appendingPathComponent("inside.txt"))
        let targets = [URL(fileURLWithPath: "/nonexistent-aere-folder/x.png"), occupied, readOnly.appendingPathComponent("x.png")]
        for target in targets {
            try engine.savePanelResponder = { _ in target }
            let finished = browser.capture.finishedCount
            XCTAssertTrue(driver.pressElement(identifier: "aere.captureSaveButton", in: window))
            let outcome = await waitForCaptureOutcome(after: finished, in: browser)
            guard case .refused(.failed(let reason))? = outcome else { return XCTFail("\(target.path): \(String(describing: outcome))") }
            XCTAssertFalse(reason.isEmpty)
            XCTAssertTrue(browser.capture.card?.notice.hasPrefix("Couldn't save") ?? false, "\(target.path): a notice on the card")
            XCTAssertFalse(browser.capture.card?.isBusy ?? true, "The buttons wake up")
            XCTAssertNotNil(browser.capture.card, "The card stays")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: occupied.path), ["inside.txt"], "The directory was not replaced")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnly.path), [])
        // Copy: only the private board changes.
        let general = NSPasteboard.general.changeCount
        let finished = browser.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureCopyButton", in: window))
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .copied)
        XCTAssertEqual(NSPasteboard.general.changeCount, general, "The general pasteboard was not touched")
        XCTAssertNotNil(CapturePasteboard.board.data(forType: .png))
    }

    func partTheStoreHoldsItsCapsUnderRapidConcurrentSavesWithFilesAndSidecarsInStep() async throws {
        let root = URL(fileURLWithPath: "/tmp/aere-m14capqa-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureStore(storageRoot: root, maxCount: 5, maxBytes: 50_000_000)
        let profile = UUID()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let png = tinyPNG()
        var ids: [UUID] = []
        for _ in 0..<60 { ids.append(UUID()) }
        DispatchQueue.concurrentPerform(iterations: 60) { i in
            store.save(png: png, profileID: profile, sourceURL: "https://example.test/\(i)", title: "T\(i)", pixelWidth: 8, pixelHeight: 8,
                       kind: .region, date: base.addingTimeInterval(Double(i)), id: ids[i])
        }
        store.drain()
        let names = try FileManager.default.contentsOfDirectory(atPath: store.folder(profileID: profile).path).sorted()
        let pngs = names.filter { $0.hasSuffix(".png") }, jsons = names.filter { $0.hasSuffix(".json") }
        XCTAssertEqual(pngs.count, 5, "\(names)")
        XCTAssertEqual(jsons.count, 5)
        XCTAssertEqual(pngs.map { String($0.dropLast(4)) }, jsons.map { String($0.dropLast(5)) }, "In step")
        XCTAssertEqual(names.count, 10, "Nothing else is left behind (no temp files): \(names)")
        let titles = Set(store.list(profileID: profile).map(\.title))
        XCTAssertEqual(titles, Set((55..<60).map { "T\($0)" }), "The newest five stay")

        // Addresses are bounded: long queries go, then long paths.
        let long = URL(string: "https://example.test/a/b?q=" + String(repeating: "x", count: 5_000) + "#frag")!
        XCTAssertEqual(CaptureStore.bounded(long).absoluteString, "https://example.test/a/b")
        let longPath = URL(string: "https://example.test/" + String(repeating: "p", count: 5_000))!
        XCTAssertEqual(CaptureStore.bounded(longPath).absoluteString, "https://example.test/")
        XCTAssertEqual(CaptureStore.bounded(URL(string: "https://example.test/short?q=1")!).absoluteString, "https://example.test/short?q=1")

        // The byte cap.
        let big = tinyPNG(side: 120)
        store.setLimits(maxCount: 100, maxBytes: big.count * 2 + 10)
        for i in 0..<10 {
            store.save(png: big, profileID: profile, sourceURL: nil, title: "B\(i)", pixelWidth: 120, pixelHeight: 120, kind: .page,
                       date: base.addingTimeInterval(1_000 + Double(i)))
        }
        store.drain()
        let after = store.list(profileID: profile)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after.map(\.title), ["B9", "B8"])
        let left = try FileManager.default.contentsOfDirectory(atPath: store.folder(profileID: profile).path)
        XCTAssertEqual(left.count, 4)
        // A picture bigger than the byte cap on its own: the newest still stays.
        store.setLimits(maxCount: 100, maxBytes: 10)
        store.save(png: big, profileID: profile, sourceURL: nil, title: "Huge", pixelWidth: 120, pixelHeight: 120, kind: .page,
                   date: base.addingTimeInterval(5_000))
        store.drain()
        XCTAssertEqual(store.list(profileID: profile).map(\.title), ["Huge"])
    }

    func partTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar() async throws {
        let window = start()
        let browser = try browser
        let profile = browser.currentSpace.profileID
        let store = try XCTUnwrap(try workspace.captures)
        // Hostile title straight into the store.
        let hostile = "\u{202E}evil\u{0000}\u{1B}[31m\nsecond\u{2028}line \u{200F}" + String(repeating: "A", count: 10_000)
        let record = store.save(png: tinyPNG(), profileID: profile, sourceURL: nil, title: hostile, pixelWidth: 8, pixelHeight: 8, kind: .region)
        store.drain()
        XCTAssertLessThanOrEqual(record.title.count, CaptureStore.maxTitleLength)
        for scalar in record.title.unicodeScalars {
            XCTAssertFalse(scalar.properties.generalCategory == .control || [0x202E, 0x200F, 0x2028].contains(scalar.value), "U+\(String(scalar.value, radix: 16))")
        }
        let raw = try String(contentsOf: store.folder(profileID: profile).appendingPathComponent("\(record.id.uuidString).json"), encoding: .utf8)
        XCTAssertFalse(raw.unicodeScalars.contains { [0x202E, 0x200F, 0x2028].contains($0.value) || $0.value < 0x20 }, "No control or bidi character in the sidecar")
        store.delete(profileID: profile, id: record.id)

        // A page address with credentials and a huge query: nothing secret, nothing huge, in the sidecar or the Easel clip.
        let port = fixtureURL("/").port ?? 80
        let secretURL = URL(string: "http://alice:hunter2@127.0.0.1:\(port)/capture/blocks?t=Secret+Page&pad=\(String(repeating: "x", count: 60_000))")!
        let tab = browser.openTab(url: secretURL)
        let loaded = await waitForLoad(of: tab, title: "Secret Page")
        XCTAssertTrue(loaded)
        let webView = try webView(of: tab)
        let picture = try await captureCard(in: browser, window: window, webView: webView)
        XCTAssertFalse(picture.sourceURL?.absoluteString.contains("hunter2") ?? false)
        XCTAssertFalse(picture.sourceURL?.absoluteString.contains("alice") ?? false)
        let finished = browser.capture.finishedCount
        browser.addCaptureToEasel(nil, choice: .new)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .addedToEasel(let easel)? = outcome else { return XCTFail("\(String(describing: outcome))") }
        let clip = try XCTUnwrap(try workspace.easelDocument(easel).clips.first)
        XCTAssertFalse(clip.url.contains("hunter2"))
        store.drain()
        let files = captureFiles(profileID: profile)
        let sidecar = try XCTUnwrap(files.first { $0.hasSuffix(".json") })
        let size = (try FileManager.default.attributesOfItem(atPath: store.folder(profileID: profile).appendingPathComponent(sidecar).path)[.size] as? Int) ?? 0
        print("CAPTURE-QA-METRIC sidecar for a page with a 60 KB address: \(size) bytes; clip url \(clip.url.count) chars")
        let text = try String(contentsOf: store.folder(profileID: profile).appendingPathComponent(sidecar), encoding: .utf8)
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertLessThan(size, 8_192, "A sidecar is small however long the page's address is")
        XCTAssertLessThan(clip.url.count, 8_192, "…and so is the Sketchbook clip's address")
    }

    func partIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate() async throws {
        _ = start()
        let normal = try browser
        let root = try XCTUnwrap(normal.workspace.captures?.root.deletingLastPathComponent())
        func listing() -> Set<String> {
            Set((FileManager.default.subpaths(atPath: root.path) ?? []).filter { $0.hasSuffix(".png") || $0.hasSuffix(".json") || $0.contains("Captures") })
        }
        let before = listing()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/capture/blocks?t=Private"))
        let loaded = await waitForLoad(of: tab, title: "Private")
        XCTAssertTrue(loaded)
        let webView = try self.webView(of: tab)
        var outcome = await pick(from: region.from, to: region.to, in: incognito, window: window, webView: webView)
        XCTAssertNotNil(outcome)
        incognito.run(.captureWholePage)
        _ = await waitForCaptureOutcome(after: incognito.capture.finishedCount - 0, in: incognito, timeout: 1)
        let finished = incognito.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureCopyButton", in: window))
        outcome = await waitForCaptureOutcome(after: finished, in: incognito)
        XCTAssertEqual(outcome, .copied)
        normal.workspace.captures?.drain()
        XCTAssertEqual(listing().subtracting(before), [], "Incognito wrote no picture, sidecar or Captures folder")
        incognito.window?.close()

        // A normal capture: the folders are private to the person (pages can be banking pages).
        let (_, view) = try await openCapturePage("/capture/blocks")
        let kept = try await captureCard(in: normal, window: try XCTUnwrap(normal.window), webView: view)
        let store = try XCTUnwrap(normal.workspace.captures)
        let profile = normal.currentSpace.profileID
        _ = captureFiles(profileID: profile)
        func mode(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? Int) ?? -1 }
        let folder = store.folder(profileID: profile)
        XCTAssertEqual(mode(store.root) & 0o077, 0, "Captures/ is private (mode \(String(mode(store.root), radix: 8)))")
        XCTAssertEqual(mode(folder) & 0o077, 0, "The profile's folder is private")
        let record = try XCTUnwrap(kept.record)
        XCTAssertEqual(mode(store.fileURL(profileID: profile, id: record.id)) & 0o077, 0, "The picture is private")
        XCTAssertEqual(mode(folder.appendingPathComponent("\(record.id.uuidString).json")) & 0o077, 0, "…and so is its sidecar")
    }

    func partDeletingAProfileWhileACaptureIsInFlightLeavesNoFilesBehind() async throws {
        let window = start()
        let browser = try browser
        let workspace = try workspace
        let (profile, space) = try makeWorkSpace(in: browser)
        browser.switchToSpace(space.id, animated: false)
        let tab = try await openTabAndWait(fixtureURL("/capture/tall?h=3000"))
        XCTAssertEqual(browser.currentSpace.profileID, profile.id)
        let store = try XCTUnwrap(workspace.captures)
        WebKitTab.captureStageHook = { _ in
            try? workspace.deleteProfile(profile.id)
        }
        let finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        XCTAssertNotNil(outcome)
        store.drain()
        let folder = store.folder(profileID: profile.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "No Captures/ folder for a deleted profile (\(String(describing: outcome)))")
        XCTAssertFalse(browser.capture.isRunning)
        _ = (window, tab)
    }

    func partEveryCaptureRouteIsQuietOnANoteAndAPeekOverItGivesThePageBack() async throws {
        let window = start()
        let browser = try browser
        _ = try await openCapturePage("/capture/blocks")
        let noteID = try XCTUnwrap(browser.newNote())
        XCTAssertEqual(browser.selectedNoteID, noteID)
        let beeps = AereSound.silencedBeeps
        // (2026-12-14) Capture Whole Page needs a page: quiet on a note.
        XCTAssertFalse(browser.availableCommands.contains(.captureWholePage), "Capture Whole Page isn't offered on a note")
        var before = browser.ignoredPageRequests
        browser.run(.captureWholePage)
        XCTAssertEqual(browser.ignoredPageRequests, before + 1, "Capture Whole Page")
        XCTAssertFalse(browser.capture.isRunning)
        // A region can be captured anywhere: each region route opens the picker over the window, and Esc leaves nothing.
        for command in [AppCommand.captureRegion, .captureToClipboard, .captureToEasel] {
            XCTAssertTrue(browser.availableCommands.contains(command), "\(command.title) is offered on a note")
            before = browser.ignoredPageRequests
            browser.run(command)
            let up = await waitForPicker(in: browser)
            XCTAssertTrue(up, "\(command.title) opens the picker on a note")
            XCTAssertEqual(browser.capture.overlay?.pageless, true, command.title)
            XCTAssertEqual(browser.ignoredPageRequests, before, command.title)
            XCTAssertTrue(browser.cancelCapture(), command.title)
            XCTAssertFalse(browser.capture.isRunning, command.title)
        }
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "⇧⌘2 opens the picker on a note")
        XCTAssertTrue(browser.cancelCapture())
        XCTAssertNil(browser.capture.overlay)
        XCTAssertNil(browser.capture.card)
        XCTAssertFalse(browser.capture.isRunning)
        XCTAssertEqual(browser.selectedNoteID, noteID, "Still on the note")
        XCTAssertEqual(AereSound.silencedBeeps, beeps, "Quiet")
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled)
        XCTAssertEqual(PageMenuModel.shared.menuItemIsEnabled("Capture Whole Page"), false, "Capture Whole Page")
        // The Command Bar doesn't list them either.
        browser.showCommandBar(.currentTab)
        browser.commandBar.dismiss()
        // A Peek over the note is a page.
        browser.showPeek(fixtureURL("/capture/blocks?t=Over+The+Note"))
        let session = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: session.tab, title: "Over The Note")
        XCTAssertTrue(loaded)
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
        let outcome = await pick(from: region.from, to: region.to, in: browser, window: window, webView: try webView(of: session.tab))
        guard case .captured? = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertEqual(browser.capture.picture?.title, "Over The Note")
        XCTAssertNotNil(browser.peek)
        XCTAssertEqual(browser.selectedNoteID, noteID, "The note is still selected")
    }

    func partAWholePageCaptureLeavesNothingBehindOnceTheCardCloses() async throws {
        let window = start()
        let browser = try browser
        let (_, _) = try await openCapturePage("/qa/noise?h=20000")
        func one() async -> Int {
            let finished = browser.capture.finishedCount
            browser.run(.captureWholePage)
            let outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 90)
            guard case .captured(_, let h, _)? = outcome else { XCTFail("\(String(describing: outcome))"); return 0 }
            _ = browser.capture.card
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            browser.workspace.captures?.drain()
            return h
        }
        _ = await one()  // warm up
        // A fixed 1 s sleep measured a transient once (305 -> 396 MB; 12 captures in a row stay flat within 1 MB, so
        // nothing piles up): wait until the footprint stops moving (3 samples within 4 MB), then measure.
        // A settled footprint can still be about 90 MB higher once, and stay so or not. What piles up comes with every
        // capture. So the four are measured in two halves, and only a rise in both is growth.
        func settledFootprintMB() async throws -> Double {
            var samples: [Double] = []
            for _ in 0..<40 {  // at most 10 s
                try await Task.sleep(for: .milliseconds(250))
                samples.append(footprintMB())
                if samples.count >= 3, let low = samples.suffix(3).min(), let high = samples.suffix(3).max(), high - low < 4 { break }
            }
            return samples.last ?? footprintMB()
        }
        var footprints = [try await settledFootprintMB()]
        var height = 0
        for _ in 0..<2 {
            for _ in 0..<2 { height = await one() }
            footprints.append(try await settledFootprintMB())
        }
        let steps = footprints.map { String(format: "%.0f", $0) }.joined(separator: " -> ")
        print("CAPTURE-QA-METRIC memory: 2 + 2 whole-page captures (\(height) px tall) footprint \(steps) MB (card closed)")
        XCTAssertNil(browser.capture.card)
        XCTAssertNil(browser.capture.picture, "The picture's bytes are let go when its card closes")
        let rises = zip(footprints, footprints.dropFirst()).map { $1 - $0 }
        // 60 MB for four captures, as before: 30 for each two.
        XCTAssertLessThan(rises.min() ?? .infinity, 30, "Repeated captures don't pile up: \(steps) MB")
    }

}
